import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 系统分享面板（用于把下载好的文件丢出去）
struct RemoteShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

// MARK: - 下载

struct RemoteDownloadsView: View {
    @ObservedObject var client: RemoteAgentClient
    @Environment(\.dismiss) private var dismiss

    @State private var items: [RemoteDownload] = []
    @State private var loading = false
    @State private var savingGuid: String?
    @State private var errorText: String?
    @State private var shareItems: [Any] = []
    @State private var showShare = false

    var body: some View {
        NavigationStack {
            List {
                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                if items.isEmpty {
                    Section {
                        VStack(spacing: 8) {
                            Image(systemName: "arrow.down.circle")
                                .font(.system(size: 26))
                                .foregroundStyle(.secondary)
                            Text(loading ? "正在读取…" : "还没有下载记录")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Text("远端页面触发的下载会出现在这里")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 24)
                    }
                }

                Section {
                    ForEach(items) { item in
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(item.filename)
                                    .font(.system(size: 13))
                                    .lineLimit(1)
                                Text(subtitle(item))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if item.isFinished {
                                Button {
                                    Task { await save(item) }
                                } label: {
                                    if savingGuid == item.guid {
                                        ProgressView()
                                    } else {
                                        Text("保存")
                                    }
                                }
                                .buttonStyle(.bordered)
                                .disabled(savingGuid != nil)
                            } else if item.state == "canceled" {
                                Text("已取消")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            } else {
                                ProgressView(value: item.progress)
                                    .frame(width: 60)
                            }
                        }
                    }
                }
            }
            .navigationTitle("远端下载")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await load() }
            .task { await load() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        Task { await load() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showShare) {
                RemoteShareSheet(items: shareItems)
            }
        }
    }

    private func subtitle(_ item: RemoteDownload) -> String {
        if item.isFinished { return item.sizeText }
        if item.state == "canceled" { return "已取消" }
        return "\(item.sizeText) · \(Int(item.progress * 100))%"
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            items = try await client.fetchDownloads()
            errorText = nil
        } catch {
            errorText = "读取失败：\(error.localizedDescription)"
        }
    }

    private func save(_ item: RemoteDownload) async {
        savingGuid = item.guid
        defer { savingGuid = nil }
        do {
            let file = try await client.saveDownload(item)
            shareItems = [file]
            showShare = true
        } catch {
            errorText = "保存失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 扩展

struct RemoteExtensionsView: View {
    @ObservedObject var client: RemoteAgentClient
    @Environment(\.dismiss) private var dismiss

    @State private var items: [RemoteExtension] = []
    @State private var loading = false
    @State private var errorText: String?
    @State private var note: String?
    @State private var showImporter = false
    @State private var installing = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("上传解包后含 manifest.json 的 zip（Chrome 扩展目录打包即可）。扩展只在带完整图形栈的 Chromium 上生效，安装后需断开重连。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                if let note {
                    Section {
                        Text(note)
                            .font(.caption)
                            .foregroundStyle(.green)
                    }
                }
                if let errorText {
                    Section {
                        Text(errorText)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("已安装 \(items.count) 个") {
                    if items.isEmpty {
                        Text(loading ? "正在读取…" : "还没有安装扩展")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(items) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.name)
                                .font(.system(size: 13))
                            Text("v\(item.version) · MV\(item.manifestVersion) · \(item.id)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                Task { await remove(item) }
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
            }
            .navigationTitle("扩展")
            .navigationBarTitleDisplayMode(.inline)
            .refreshable { await load() }
            .task { await load() }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showImporter = true
                    } label: {
                        if installing {
                            ProgressView()
                        } else {
                            Label("导入", systemImage: "square.and.arrow.down")
                        }
                    }
                    .disabled(installing)
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.zip],
                allowsMultipleSelection: false
            ) { result in
                Task { await importZip(result) }
            }
        }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            items = try await client.fetchExtensions()
            errorText = nil
        } catch {
            errorText = "读取失败：\(error.localizedDescription)"
        }
    }

    private func importZip(_ result: Result<[URL], Error>) async {
        installing = true
        defer { installing = false }
        do {
            guard let url = try result.get().first else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let data = try Data(contentsOf: url)
            let message = try await client.installExtension(zipData: data)
            note = message
            errorText = nil
            await load()
        } catch {
            errorText = "导入失败：\(error.localizedDescription)"
        }
    }

    private func remove(_ item: RemoteExtension) async {
        do {
            try await client.deleteExtension(id: item.id)
            note = "已删除 \(item.name)"
            await load()
        } catch {
            errorText = "删除失败：\(error.localizedDescription)"
        }
    }
}

// MARK: - 标签页

struct RemoteTabsView: View {
    @ObservedObject var client: RemoteAgentClient
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        client.openNewTarget()
                    } label: {
                        Label("新建标签页", systemImage: "plus.circle.fill")
                    }
                }

                if client.targets.isEmpty {
                    Section {
                        Text("还没有标签，点上面新建一个")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }

                Section("已打开 \(client.targets.count) 个") {
                    ForEach(client.targets) { tab in
                        Button {
                            client.selectTarget(tab.targetId)
                            dismiss()
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(tab.displayTitle)
                                        .font(.system(size: 13))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(tab.url.isEmpty ? "about:blank" : tab.url)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                Spacer()
                                if tab.active {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.orange)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            if !tab.active {
                                Button(role: .destructive) {
                                    client.closeTarget(tab.targetId)
                                } label: {
                                    Label("关闭", systemImage: "xmark")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("标签页")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
