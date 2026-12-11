import Foundation
import SwiftUI
import WebKit

// MARK: - 版本比较

enum AppVersion {
    static var current: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    static var currentShort: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    /// 语义化比较：0.5.0 > 0.4.1
    static func isNewer(_ lhs: String, than rhs: String) -> Bool {
        let left = lhs.split(separator: ".").map { Int($0) ?? 0 }
        let right = rhs.split(separator: ".").map { Int($0) ?? 0 }
        let count = max(left.count, right.count)
        for index in 0..<count {
            let l = index < left.count ? left[index] : 0
            let r = index < right.count ? right[index] : 0
            if l != r { return l > r }
        }
        return false
    }
}

// MARK: - 更新检查

struct AppRelease: Equatable {
    let version: String
    let title: String
    let notes: String
    let pageURL: URL?
    let downloadURL: URL?
}

@MainActor
final class UpdateCenter: ObservableObject {
    static let shared = UpdateCenter()

    private static let repo = "roysion/RoyL-Browser-iOS"

    enum DownloadState: Equatable {
        case idle
        case downloading(Double)
        case ready(URL)
        case failed(String)
    }

    @Published private(set) var latest: AppRelease?
    @Published private(set) var checking = false
    @Published var error: String?
    @Published private(set) var lastChecked: Date?
    @Published private(set) var checkMessage: String?
    @Published private(set) var downloadState: DownloadState = .idle
    /// 是否显示右下角的升级浮窗
    @Published var showPrompt = false
    /// 下载完成后自动弹出的系统共享菜单
    @Published var autoShare = false

    var downloadedFile: URL? {
        if case let .ready(url) = downloadState { return url }
        return nil
    }

    var isDownloading: Bool {
        if case .downloading = downloadState { return true }
        return false
    }

    var hasUpdate: Bool {
        guard let latest else { return false }
        return AppVersion.isNewer(latest.version, than: AppVersion.currentShort)
    }

    /// 下载更新包到本地 Downloads，之后用系统分享/打开菜单交给其它 App 安装
    func downloadUpdate(_ release: AppRelease) async {
        guard let url = release.downloadURL else {
            downloadState = .failed("该版本没有 IPA 资源")
            return
        }
        if case let .downloading(current) = downloadState, current > 0 { return }

        downloadState = .downloading(0)
        do {
            let (bytes, response) = try await URLSession.shared.bytes(from: url)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                downloadState = .failed("下载失败：HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1)")
                return
            }
            let total = max(http.expectedContentLength, 0)
            var data = Data()
            data.reserveCapacity(total > 0 ? Int(total) : 4 * 1024 * 1024)
            var lastReport = 0.0
            for try await byte in bytes {
                data.append(byte)
                if total > 0 {
                    let ratio = Double(data.count) / Double(total)
                    if ratio - lastReport > 0.02 {
                        lastReport = ratio
                        let snapshot = min(0.99, ratio)
                        await MainActor.run { self.downloadState = .downloading(snapshot) }
                    }
                }
            }
            let directory = DownloadStore.downloadsDirectory()
            let file = directory.appendingPathComponent("RoyLBrowser-\(release.version).ipa")
            try? FileManager.default.removeItem(at: file)
            try data.write(to: file, options: .atomic)
            downloadState = .ready(file)
            showPrompt = false
            autoShare = true
        } catch {
            downloadState = .failed(error.localizedDescription)
        }
    }

    func resetDownload() {
        downloadState = .idle
    }

    func dismissPrompt() {
        showPrompt = false
    }

    func check() async {
        guard !checking else { return }
        checking = true
        error = nil
        checkMessage = nil
        defer { checking = false }

        guard let url = URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest") else { return }
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("RoyL-Browser-iOS", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode == 404 {
                // 仓库没有 release 时不算错误
                latest = nil
                lastChecked = Date()
                return
            }
            guard
                let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                let tag = object["tag_name"] as? String
            else {
                error = "更新信息格式异常"
                return
            }
            let version = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            var download: URL?
            if let assets = object["assets"] as? [[String: Any]] {
                for asset in assets {
                    if let name = asset["name"] as? String,
                       name.hasSuffix(".ipa"),
                       let link = asset["browser_download_url"] as? String {
                        download = URL(string: link)
                        break
                    }
                }
            }
            latest = AppRelease(
                version: version,
                title: object["name"] as? String ?? tag,
                notes: object["body"] as? String ?? "",
                pageURL: (object["html_url"] as? String).flatMap { URL(string: $0) },
                downloadURL: download
            )
            lastChecked = Date()
            if let latest, AppVersion.isNewer(latest.version, than: AppVersion.currentShort) {
                checkMessage = "发现新版本 v\(latest.version)"
                showPrompt = true
            } else {
                checkMessage = "已是最新版本（v\(AppVersion.currentShort)）"
            }
        } catch {
            self.error = error.localizedDescription
            checkMessage = "检查失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 升级维护（保留配置，清缓存）

enum AppMaintenance {
    private static let lastVersionKey = "royl.lastLaunchedVersion"

    /// 版本变化时清理缓存（保留环境配置、书签、历史、下载文件）
    @MainActor
    static func runIfNeeded() async {
        let last = UserDefaults.standard.string(forKey: lastVersionKey)
        let current = AppVersion.currentShort
        guard last != current else { return }

        purgeFileCaches()
        await purgeWebCaches()
        UserDefaults.standard.set(current, forKey: lastVersionKey)
    }

    /// 只清理 App 自己的缓存与临时文件，**不动** WebKit 的站点数据目录，
    /// 避免误伤 Cookie / localStorage / IndexedDB（那才是登录态）。
    static func purgeFileCaches() {
        let fileManager = FileManager.default
        let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first

        if let caches {
            let ownSuffixes = ["RoyL", "RoyLBrowser", "com.royl"]
            guard let items = try? fileManager.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil) else { return }
            for item in items {
                let name = item.lastPathComponent
                guard ownSuffixes.contains(where: { name.localizedCaseInsensitiveContains($0) }) else { continue }
                try? fileManager.removeItem(at: item)
            }
        }
        let tmp = fileManager.temporaryDirectory
        if let items = try? fileManager.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil) {
            for item in items {
                try? fileManager.removeItem(at: item)
            }
        }
    }

    /// 清所有环境的 Web 缓存（不动 Cookie / localStorage / IndexedDB）
    @MainActor
    static func purgeWebCaches(profileStorageKeys: [String]? = nil) async {
        let keys = profileStorageKeys ?? ProfileRepository.shared.load().map(\.storageKey)
        let types: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeOfflineWebApplicationCache,
            WKWebsiteDataTypeFetchCache
        ]
        let since = Date.distantPast
        for key in keys {
            guard let uuid = UUID(uuidString: key) else { continue }
            let store = WKWebsiteDataStore(forIdentifier: uuid)
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                store.removeData(ofTypes: types, modifiedSince: since) {
                    continuation.resume()
                }
            }
        }
    }

    /// 清理单个环境的数据缓存（供设置页手动调用）
    @MainActor
    static func purgeWebCaches(profile: Profile) async {
        await purgeWebCaches(profileStorageKeys: [profile.storageKey])
    }
}

extension Notification.Name {
    /// 退到后台：隧道/本地代理即将失效，主动释放
    static let roylProxyShouldStop = Notification.Name("royl.proxy.stop")
    /// 回到前台：需要重建代理并把页面重新接上
    static let roylProxyShouldReconnect = Notification.Name("royl.proxy.reconnect")
}
