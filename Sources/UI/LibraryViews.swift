import SwiftUI

// MARK: - 书签

struct BookmarksView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = BookmarkStore.shared
    var onOpen: (URL) -> Void

    var body: some View {
        NavigationStack {
            List {
                if store.items.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: "star")
                                .font(.system(size: 26))
                                .foregroundStyle(.secondary)
                            Text("还没有书签")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text("在地址栏右侧点星标即可收藏当前页面")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                }
                Section {
                    ForEach(store.items) { item in
                        Button {
                            if let url = URL(string: item.url) { onOpen(url) }
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.title)
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(item.url)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                store.remove(item)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .navigationTitle("书签")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 历史

struct HistoryView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = HistoryStore.shared
    /// nil 表示只看当前环境
    let profileID: String?
    var onOpen: (URL) -> Void

    private var entries: [HistoryEntry] {
        store.entries(for: profileID)
    }

    private var grouped: [(String, [HistoryEntry])] {
        let formatter = DateFormatter()
        formatter.dateFormat = "M月d日"
        var order: [String] = []
        var buckets: [String: [HistoryEntry]] = [:]
        for entry in entries {
            let key = formatter.string(from: entry.visitedAt)
            if buckets[key] == nil {
                buckets[key] = []
                order.append(key)
            }
            buckets[key]?.append(entry)
        }
        return order.map { ($0, buckets[$0] ?? []) }
    }

    var body: some View {
        NavigationStack {
            List {
                if entries.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "还没有历史记录",
                            systemImage: "clock",
                            description: Text("浏览过的页面会记录在这里")
                        )
                    }
                }
                ForEach(grouped, id: \.0) { section in
                    Section(section.0) {
                        ForEach(section.1) { entry in
                            Button {
                                if let url = URL(string: entry.url) { onOpen(url) }
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(entry.title)
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    HStack(spacing: 6) {
                                        Text(entry.visitedAt, style: .time)
                                        Text("·")
                                        Text(entry.url)
                                            .lineLimit(1)
                                    }
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    store.remove(entry)
                                } label: {
                                    Label("删除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("历史记录")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("清空", role: .destructive) {
                        store.clear(profileID: profileID)
                    }
                    .disabled(entries.isEmpty)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 下载

struct DownloadsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = DownloadStore.shared

    var body: some View {
        NavigationStack {
            List {
                if store.items.isEmpty {
                    Section {
                        ContentUnavailableView(
                            "还没有下载",
                            systemImage: "arrow.down.circle",
                            description: Text("点网页里的下载链接，文件会保存到这里")
                        )
                    }
                }
                ForEach(store.items) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(item.filename)
                                .font(.footnote)
                                .lineLimit(1)
                            Spacer()
                            Text(stateText(item))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        if item.state == .downloading {
                            ProgressView(value: max(0.02, item.progress))
                                .progressViewStyle(.linear)
                                .tint(.orange)
                        }
                    }
                    .padding(.vertical, 4)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) {
                            store.remove(item)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        if item.state == .finished {
                            ShareLink(item: item.localURL) {
                                Label("分享", systemImage: "square.and.arrow.up")
                            }
                            .tint(.blue)
                        }
                    }
                }
            }
            .navigationTitle("下载")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }

    private func stateText(_ item: DownloadItem) -> String {
        switch item.state {
        case .downloading: return "\(Int(item.progress * 100))%"
        case .finished: return "已完成"
        case .failed: return "失败"
        }
    }
}
import SwiftUI

struct DiagnosticView: View {
    let text: String
    var onRefresh: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                Text(text)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
            .navigationTitle("网络诊断")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .topBarTrailing) { Button("重新检测") { onRefresh() } }
            }
        }
    }
}
