import Foundation
import UIKit
import SwiftUI

struct RemoteAgentConfig: Codable, Equatable {
    var host: String = "192.168.1.10"
    var port: Int = 8765
    var token: String = ""
    var browserPath: String = ""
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
    case conflict(String)

    var errorDescription: String? {
        switch self {
        case .invalidHost: return "请先填写 agent 地址"
        case let .badStatus(code, body): return "agent 返回 \(code)：\(body.prefix(160))"
        case .badPayload: return "agent 返回的数据无法解析"
        case let .timeout(what): return "连接超时：\(what)"
        case let .conflict(message): return message
        }
    }
}

/// 远端下载记录
struct RemoteDownload: Identifiable, Equatable {
    let guid: String
    let filename: String
    let state: String
    let receivedBytes: Int
    let totalBytes: Int
    let createdAt: Double

    var id: String { guid }
    var isFinished: Bool { state == "completed" }
    var isRunning: Bool { state == "inProgress" }
    var progress: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, Double(receivedBytes) / Double(totalBytes))
    }
    var sizeText: String {
        let bytes = totalBytes > 0 ? totalBytes : receivedBytes
        return ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}

/// 远端浏览器里的一个标签页
struct RemoteTarget: Identifiable, Equatable {
    let targetId: String
    let url: String
    let title: String
    let active: Bool

    var id: String { targetId }
    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if url.isEmpty || url == "about:blank" { return "新标签页" }
        return URL(string: url)?.host ?? url
    }
}

/// 远端已安装的扩展
struct RemoteExtension: Identifiable, Equatable {
    let id: String
    let name: String
    let version: String
    let manifestVersion: Int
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
    @Published var targets: [RemoteTarget] = []

    private var socket: URLSessionWebSocketTask?
    private let urlSession = URLSession(configuration: .default)
    private var pingTimer: Timer?
    private var config = RemoteAgentConfig()
    /// 等待画面通道 ready 的挂起点
    private var readyWaiter: CheckedContinuation<Void, Error>?
    private var readyTimeoutTask: Task<Void, Never>?
    /// 记住最近一次连接参数，切回前台 / 断线后据此重建
    private var lastConfig: RemoteAgentConfig?
    private var lastProfile: Profile?
    private var lastRetryAt: Date = .distantPast

    func connect(config: RemoteAgentConfig, profile: Profile) async {
        lastConfig = config
        lastProfile = profile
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

    /// 切回前台 / 连接中断后重建会话；已连着就什么也不做
    @discardableResult
    func reconnectIfNeeded() async -> Bool {
        if connected { return true }
        guard let config = lastConfig, let profile = lastProfile else { return false }
        await connect(config: config, profile: profile)
        return connected
    }

    /// 断线后自动重试一次，避免用户手动点
    private func scheduleAutoReconnect() {
        guard let config = lastConfig, let profile = lastProfile else { return }
        guard Date().timeIntervalSince(lastRetryAt) > 5 else { return }
        lastRetryAt = Date()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard let self, !self.connected else { return }
            await self.connect(config: config, profile: profile)
        }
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

        var (data, response) = try await urlSession.data(for: request)
        var status = (response as? HTTPURLResponse)?.statusCode ?? -1

        if status == 409, let base = config.baseURL {
            // 服务端还挂着这个环境（上次 App 被杀 / 断网留下的僵尸连接），踢掉再建一次
            let sessionID = remoteProfile["id"] as? String
                ?? (profile.storageKey.isEmpty ? profile.id.uuidString : profile.storageKey)
            var delete = URLRequest(url: base.appendingPathComponent("api/sessions/\(sessionID)"))
            delete.httpMethod = "DELETE"
            delete.timeoutInterval = 10
            delete.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
            _ = try? await urlSession.data(for: delete)

            (data, response) = try await urlSession.data(for: request)
            status = (response as? HTTPURLResponse)?.statusCode ?? -1
        }

        if status == 409 {
            throw RemoteError.conflict("这个环境正在被另一个客户端使用。请先在另一台设备上断开，或等待 3 分钟自动释放。")
        }
        guard (200..<300).contains(status) else {
            let body = String(data: data, encoding: .utf8) ?? ""
            throw RemoteError.badStatus(status, body)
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
                    let nsError = error as NSError
                    if nsError.domain == NSURLErrorDomain {
                        self.errorText = "连接已断开（切到后台或网络切换导致）。正在自动重连，也可以点「重连」。"
                        self.scheduleAutoReconnect()
                    } else {
                        self.errorText = error.localizedDescription
                    }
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

        case "targets":
            if let list = object["targets"] as? [[String: Any]] {
                targets = list.compactMap { item in
                    guard let targetId = item["targetId"] as? String else { return nil }
                    return RemoteTarget(
                        targetId: targetId,
                        url: item["url"] as? String ?? "",
                        title: item["title"] as? String ?? "",
                        active: item["active"] as? Bool ?? false
                    )
                }
            }

        case "targetChanged":
            if let url = object["url"] as? String, !url.isEmpty, url != "about:blank" {
                urlText = url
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

    func selectTarget(_ targetId: String) {
        send(["t": "selectTarget", "targetId": targetId])
    }

    func openNewTarget(_ url: String = "about:blank") {
        send(["t": "newTarget", "url": url])
    }

    func closeTarget(_ targetId: String) {
        send(["t": "closeTarget", "targetId": targetId])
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

    // MARK: - 下载

    private func authorizedRequest(_ path: String, method: String = "GET") throws -> URLRequest {
        guard let base = config.baseURL else { throw RemoteError.invalidHost }
        var request = URLRequest(url: base.appendingPathComponent(path))
        request.httpMethod = method
        request.timeoutInterval = 30
        request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
        return request
    }

    func fetchDownloads() async throws -> [RemoteDownload] {
        let (data, _) = try await urlSession.data(for: try authorizedRequest("api/downloads"))
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["downloads"] as? [[String: Any]] else {
            throw RemoteError.badPayload
        }
        return list.compactMap { item in
            guard let guid = item["guid"] as? String else { return nil }
            return RemoteDownload(
                guid: guid,
                filename: item["filename"] as? String ?? guid,
                state: item["state"] as? String ?? "",
                receivedBytes: item["receivedBytes"] as? Int ?? 0,
                totalBytes: item["totalBytes"] as? Int ?? 0,
                createdAt: item["createdAt"] as? Double ?? 0
            )
        }
    }

    /// 把远端文件下载到本地临时目录，返回可直接分享的文件 URL
    func saveDownload(_ item: RemoteDownload) async throws -> URL {
        let request = try authorizedRequest("api/downloads/\(item.guid)/file")
        let (temp, response) = try await urlSession.download(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw RemoteError.badStatus(http.statusCode, "下载失败")
        }
        let safeName = item.filename.isEmpty ? "\(item.guid).bin" : item.filename
        let dest = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
        try? FileManager.default.removeItem(at: dest)
        try FileManager.default.moveItem(at: temp, to: dest)
        return dest
    }

    // MARK: - 扩展

    func fetchExtensions() async throws -> [RemoteExtension] {
        let (data, _) = try await urlSession.data(for: try authorizedRequest("api/extensions"))
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = object["extensions"] as? [[String: Any]] else {
            throw RemoteError.badPayload
        }
        return list.compactMap { item in
            guard let id = item["id"] as? String else { return nil }
            return RemoteExtension(
                id: id,
                name: item["name"] as? String ?? id,
                version: item["version"] as? String ?? "0",
                manifestVersion: item["manifestVersion"] as? Int ?? 3
            )
        }
    }

    func installExtension(zipData: Data) async throws -> String {
        var request = try authorizedRequest("api/extensions", method: "POST")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 120
        let body: [String: Any] = ["zipBase64": zipData.base64EncodedString()]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await urlSession.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw RemoteError.badStatus(http.statusCode, text)
        }
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return object?["note"] as? String ?? "已安装"
    }

    func deleteExtension(id: String) async throws {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        let request = try authorizedRequest("api/extensions/\(encoded)", method: "DELETE")
        let (data, response) = try await urlSession.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            let text = String(data: data, encoding: .utf8) ?? ""
            throw RemoteError.badStatus(http.statusCode, text)
        }
    }
}
