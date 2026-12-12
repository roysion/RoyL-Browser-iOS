import Foundation
import UIKit
import SwiftUI

struct RemoteAgentConfig: Codable, Equatable {
    var host: String = "192.168.1.10"
    var port: Int = 8765
    var token: String = ""
    var browserPath: String = ""
    var workerId: String = ""
    var width: Int = 1440
    var height: Int = 900
    /// 由 Caddy 等反代终止 TLS 时打开；旧配置没有这个字段，nil 按关闭处理。
    var tls: Bool?

    static let storageKey = "royl.remote.config"

    var usesTLS: Bool { tls == true }

    var baseURL: URL? {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, (1...65535).contains(port) else { return nil }
        var components = URLComponents()
        components.scheme = usesTLS ? "https" : "http"
        components.host = trimmed
        components.port = port
        return components.url
    }

    static func load() -> RemoteAgentConfig {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let data = raw.data(using: .utf8),
              let config = try? JSONDecoder().decode(RemoteAgentConfig.self, from: data) else {
            return RemoteAgentConfig()
        }
        return config
    }

    func save() {
        guard let data = try? JSONEncoder().encode(self),
              let text = String(data: data, encoding: .utf8) else { return }
        UserDefaults.standard.set(text, forKey: Self.storageKey)
    }
}

enum RemoteError: LocalizedError {
    case invalidHost
    case badStatus(Int, String)
    case badPayload
    case timeout(String)

    var errorDescription: String? {
        switch self {
        case .invalidHost: return "请先填写 agent 地址"
        case let .badStatus(code, body): return "agent 返回 \(code)：\(body.prefix(160))"
        case .badPayload: return "agent 返回的数据无法解析"
        case let .timeout(what): return "连接超时：\(what)"
        }
    }
}

@MainActor
final class RemoteAgentClient: ObservableObject {
    @Published var connected = false
    @Published var status = "未连接"
    @Published var frame: UIImage?
    @Published var urlText = ""
    @Published var sessionId: String?
    @Published var viewport = CGSize(width: 1440, height: 900)
    @Published var errorText: String?
    @Published var logs: [String] = []

    private var socket: URLSessionWebSocketTask?
    private let urlSession = URLSession(configuration: .default)
    private var pingTimer: Timer?
    private var config = RemoteAgentConfig()
    /// 等待画面通道 ready 的挂起点
    private var readyWaiter: CheckedContinuation<Void, Error>?
    private var readyTimeoutTask: Task<Void, Never>?

    func connect(config: RemoteAgentConfig, profile: Profile) async {
        await disconnect()
        goOffline()
        self.config = config
        errorText = nil
        status = "正在创建环境…"

        do {
            let created = try await createSession(config: config, profile: profile)
            sessionId = created.id
            status = "正在建立画面通道…"
            try openSocket(config: config, path: created.wsPath)
            // openSocket 只是 resume 任务，真正连通要等服务器的 ready 帧。
            // 这里必须等到 ready 再返回，否则调用方立刻读 connected 一定是 false。
            try await waitForReady()
        } catch {
            goOffline()
            await disconnect()
            if error is CancellationError {
                status = "已取消"
            } else {
                errorText = error.localizedDescription
                status = "连接失败"
            }
        }
    }

    /// 等第一帧 ready；超时或失败就抛错，让调用方拿到可读的原因
    private func waitForReady(timeout: TimeInterval = 30) async throws {
        if connected { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            readyWaiter = continuation
            readyTimeoutTask?.cancel()
            readyTimeoutTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self?.failReady(RemoteError.timeout("\(Int(timeout)) 秒内没有收到画面通道的 ready 消息"))
                }
            }
        }
    }

    private func resolveReady() {
        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        guard let waiter = readyWaiter else { return }
        readyWaiter = nil
        waiter.resume()
    }

    private func failReady(_ error: Error) {
        readyTimeoutTask?.cancel()
        readyTimeoutTask = nil
        guard let waiter = readyWaiter else { return }
        readyWaiter = nil
        waiter.resume(throwing: error)
    }

    private struct CreatedSession {
        let id: String
        let wsPath: String
    }

    private func createSession(config: RemoteAgentConfig, profile: Profile) async throws -> CreatedSession {
        guard let base = config.baseURL else { throw RemoteError.invalidHost }

        var request = URLRequest(url: base.appendingPathComponent("api/sessions"))
        request.httpMethod = "POST"
        request.timeoutInterval = 45
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var remoteProfile: [String: Any] = [
            "id": profile.storageKey.isEmpty ? profile.id.uuidString : profile.storageKey,
            "name": profile.name,
            "width": config.width,
            "height": config.height,
            "timezone": profile.timezone,
            "locale": profile.language,
            "userAgent": profile.remoteUserAgent,
            "startUrl": profile.homepage.isEmpty ? "https://www.bing.com" : profile.homepage
        ]
        if !config.browserPath.trimmingCharacters(in: .whitespaces).isEmpty {
            remoteProfile["browserPath"] = config.browserPath.trimmingCharacters(in: .whitespaces)
        }
        if let workerId = Int(config.workerId) {
            remoteProfile["workerId"] = workerId
        }
        if profile.proxy.isUsable {
            remoteProfile["proxy"] = [
                "protocol": profile.proxy.proto.rawValue,
                "host": profile.proxy.host,
                "port": profile.proxy.port,
                "username": profile.proxy.username,
                "password": profile.proxy.password
            ]
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: ["profile": remoteProfile])

        let (data, response) = try await urlSession.data(for: request)
        let http = response as? HTTPURLResponse
        guard let code = http?.statusCode, (200..<300).contains(code) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw RemoteError.badStatus(http?.statusCode ?? -1, body)
        }
        guard
            let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
            let session = object["session"] as? [String: Any],
            let id = session["id"] as? String,
            let wsPath = object["wsPath"] as? String
        else {
            throw RemoteError.badPayload
        }
        if let viewportObject = session["viewport"] as? [String: Any],
           let width = viewportObject["width"] as? Int,
           let height = viewportObject["height"] as? Int {
            viewport = CGSize(width: width, height: height)
        }
        return CreatedSession(id: id, wsPath: wsPath)
    }

    private func openSocket(config: RemoteAgentConfig, path: String) throws {
        let trimmed = config.host.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw RemoteError.invalidHost }
        var components = URLComponents()
        components.scheme = config.usesTLS ? "wss" : "ws"
        components.host = trimmed
        components.port = config.port
        components.path = path
        components.queryItems = [URLQueryItem(name: "token", value: config.token)]
        guard let url = components.url else { throw RemoteError.invalidHost }

        let task = urlSession.webSocketTask(with: url)
        task.maximumMessageSize = 16 * 1024 * 1024
        socket = task
        task.resume()
        receiveLoop()
        startPing()
    }

    private func receiveLoop() {
        guard let socket else { return }
        socket.receive { [weak self] result in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch result {
                case let .success(message):
                    switch message {
                    case let .string(text):
                        self.handle(text)
                    case let .data(data):
                        if let text = String(data: data, encoding: .utf8) { self.handle(text) }
                    @unknown default:
                        break
                    }
                    self.receiveLoop()
                case let .failure(error):
                    self.failReady(error)
                    self.goOffline()
                    self.status = "连接已断开"
                    self.errorText = error.localizedDescription
                }
            }
        }
    }

    private func handle(_ text: String) {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = object["t"] as? String else { return }

        switch type {
        case "ready":
            connected = true
            errorText = nil
            status = "已连接"
            resolveReady()
            if let session = object["session"] as? [String: Any] {
                if let id = session["id"] as? String { sessionId = id }
                if let viewportObject = session["viewport"] as? [String: Any],
                   let width = viewportObject["width"] as? Int,
                   let height = viewportObject["height"] as? Int {
                    viewport = CGSize(width: width, height: height)
                }
            }
            // 手机端尺寸有限，降低串流规格
            send(["t": "screencast", "enabled": true, "quality": 55, "maxWidth": 900])

        case "frame":
            guard let base64 = object["data"] as? String,
                  let raw = Data(base64Encoded: base64),
                  let image = UIImage(data: raw) else { return }
            frame = image
            if let width = object["width"] as? Int, let height = object["height"] as? Int {
                let size = CGSize(width: width, height: height)
                if size != viewport { viewport = size }
            }

        case "url":
            if let url = object["url"] as? String, !url.isEmpty {
                urlText = url
            }

        case "log":
            if let line = object["text"] as? String {
                logs.append(line)
                if logs.count > 100 { logs.removeFirst(logs.count - 100) }
            }

        case "error":
            errorText = object["msg"] as? String

        case "dialog":
            if let message = object["message"] as? String {
                logs.append("弹窗：\(message)")
            }

        default:
            break
        }
    }

    private func startPing() {
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.send(["t": "ping", "ts": Int(Date().timeIntervalSince1970)])
            }
        }
    }

    func send(_ payload: [String: Any]) {
        guard let socket else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else { return }
        socket.send(.string(text)) { [weak self] error in
            guard let error else { return }
            Task { @MainActor [weak self] in
                self?.errorText = error.localizedDescription
            }
        }
    }

    func tap(x: Double, y: Double) {
        send(["t": "tap", "x": x, "y": y])
    }

    func wheel(deltaY: Double, deltaX: Double = 0, x: Double = 0.5, y: Double = 0.5) {
        send(["t": "mouse", "type": "wheel", "x": x, "y": y, "deltaY": deltaY, "deltaX": deltaX])
    }

    func navigate(_ url: String) {
        send(["t": "navigate", "url": url])
    }

    func goBack() { send(["t": "back"]) }
    func goForward() { send(["t": "forward"]) }
    func reload() { send(["t": "reload"]) }
    func stop() { send(["t": "stop"]) }

    func typeText(_ text: String) {
        guard !text.isEmpty else { return }
        send(["t": "text", "text": text])
    }

    func pressKey(_ key: String, keyCode: Int, text: String? = nil) {
        var down: [String: Any] = ["t": "key", "type": "down", "key": key, "keyCode": keyCode]
        if let text { down["text"] = text }
        send(down)
        send(["t": "key", "type": "up", "key": key, "keyCode": keyCode])
    }

    private func goOffline() {
        pingTimer?.invalidate()
        pingTimer = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        failReady(CancellationError())
        connected = false
        frame = nil
    }

    func disconnect() async {
        let id = sessionId
        let config = self.config
        goOffline()
        status = "未连接"
        sessionId = nil
        guard let id, let base = config.baseURL else { return }
        var request = URLRequest(url: base.appendingPathComponent("api/sessions/\(id)"))
        request.httpMethod = "DELETE"
        request.timeoutInterval = 10
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        _ = try? await urlSession.data(for: request)
    }
}
