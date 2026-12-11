import Foundation

/// 环境列表持久化（Application Support/profiles.json）
final class ProfileRepository {
    static let shared = ProfileRepository()

    private let fileURL: URL
    private let lock = NSLock()

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("profiles.json")
    }

    private var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return e
    }

    private var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    func load() -> [Profile] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let profiles = (try? decoder.decode([Profile].self, from: data)) ?? []
        // 老版本配置可能缺 storageKey，解码时会生成新的：立刻回写，
        // 否则每次启动都会指向新的 WebsiteDataStore，表现为"登录态丢失"。
        if !profiles.isEmpty, let encoded = try? encoder.encode(profiles), encoded != data {
            try? encoded.write(to: fileURL, options: .atomic)
        }
        return profiles
    }

    func save(_ profiles: [Profile]) {
        lock.lock()
        defer { lock.unlock() }
        guard let data = try? encoder.encode(profiles) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
