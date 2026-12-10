import Foundation
import SwiftUI

// MARK: - 书签

struct Bookmark: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var title: String
    var url: String
    var createdAt: Date = Date()
}

final class BookmarkStore: ObservableObject {
    static let shared = BookmarkStore()
    private static let key = "royl.bookmarks"

    @Published private(set) var items: [Bookmark] = []

    private init() {
        load()
    }

    func contains(_ url: String) -> Bool {
        items.contains { $0.url == url }
    }

    @discardableResult
    func add(url: String, title: String) -> Bookmark? {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.hasPrefix("http") else { return nil }
        guard !contains(trimmed) else { return nil }
        let bookmark = Bookmark(
            title: title.isEmpty ? (URL(string: trimmed)?.host ?? trimmed) : title,
            url: trimmed
        )
        items.insert(bookmark, at: 0)
        save()
        return bookmark
    }

    func remove(_ bookmark: Bookmark) {
        items.removeAll { $0.id == bookmark.id }
        save()
    }

    func remove(url: String) {
        items.removeAll { $0.url == url }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        items.move(fromOffsets: source, toOffset: destination)
        save()
    }

    private func load() {
        guard let raw = UserDefaults.standard.data(forKey: Self.key),
              let decoded = try? JSONDecoder().decode([Bookmark].self, from: raw) else {
            return
        }
        items = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}

// MARK: - 历史

struct HistoryEntry: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var profileID: String
    var title: String
    var url: String
    var visitedAt: Date = Date()
}

final class HistoryStore: ObservableObject {
    static let shared = HistoryStore()
    private static let key = "royl.history"
    private static let limit = 800

    @Published private(set) var items: [HistoryEntry] = []

    private init() {
        load()
    }

    func record(profileID: String, url: String, title: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("http"), !trimmed.hasPrefix("https://start.royl.local") else { return }
        // 同一环境 + 同一 URL 只保留最近一条，避免刷屏
        items.removeAll { $0.profileID == profileID && $0.url == trimmed }
        items.insert(
            HistoryEntry(
                profileID: profileID,
                title: title.isEmpty ? (URL(string: trimmed)?.host ?? trimmed) : title,
                url: trimmed
            ),
            at: 0
        )
        if items.count > Self.limit {
            items.removeLast(items.count - Self.limit)
        }
        save()
    }

    func entries(for profileID: String?) -> [HistoryEntry] {
        guard let profileID else { return items }
        return items.filter { $0.profileID == profileID }
    }

    func remove(_ entry: HistoryEntry) {
        items.removeAll { $0.id == entry.id }
        save()
    }

    func clear(profileID: String? = nil) {
        if let profileID {
            items.removeAll { $0.profileID == profileID }
        } else {
            items.removeAll()
        }
        save()
    }

    private func load() {
        guard let raw = UserDefaults.standard.data(forKey: Self.key),
              let decoded = try? JSONDecoder().decode([HistoryEntry].self, from: raw) else {
            return
        }
        items = decoded
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(items) else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}

// MARK: - 下载

struct DownloadItem: Identifiable, Hashable {
    let id: UUID
    let filename: String
    let localURL: URL
    var state: State = .downloading
    var progress: Double = 0

    enum State: String {
        case downloading
        case finished
        case failed
    }
}

final class DownloadStore: ObservableObject {
    static let shared = DownloadStore()

    @Published private(set) var items: [DownloadItem] = []

    nonisolated init() {}

    func add(_ item: DownloadItem) {
        DispatchQueue.main.async {
            self.items.insert(item, at: 0)
        }
    }

    func update(id: UUID, state: DownloadItem.State? = nil, progress: Double? = nil) {
        DispatchQueue.main.async {
            guard let index = self.items.firstIndex(where: { $0.id == id }) else { return }
            if let state { self.items[index].state = state }
            if let progress { self.items[index].progress = progress }
        }
    }

    func remove(_ item: DownloadItem) {
        try? FileManager.default.removeItem(at: item.localURL)
        items.removeAll { $0.id == item.id }
    }

    static func downloadsDirectory() -> URL {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("Downloads", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
