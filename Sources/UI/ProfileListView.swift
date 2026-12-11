import Foundation
import SwiftUI

struct ActiveEnvironment: Identifiable {
    let profile: Profile
    let engine: BrowserEngine
    var id: UUID { profile.id }
}

struct ProfileRow: View {
    let profile: Profile
    var isRunning: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 1.0, green: 0.52, blue: 0.26), Color(red: 0.86, green: 0.18, blue: 0.16)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 40, height: 40)
                Text(String(profile.name.prefix(1)))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(profile.name)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(profile.os) · Chrome \(profile.chromeVersion) · \(profile.proxy.summary)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text("\(profile.timezone) · \(profile.language)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if isRunning {
                VStack(spacing: 2) {
                    Circle()
                        .fill(Color.green)
                        .frame(width: 6, height: 6)
                    Text("运行中")
                        .font(.system(size: 8))
                        .foregroundStyle(.green)
                }
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }
}

struct ProfileListView: View {
    @EnvironmentObject private var store: AppStore
    @State private var showingSettings = false
    @State private var showingRemote = false
    @State private var editing: Profile?
    @State private var active: ActiveEnvironment?
    @ObservedObject private var runtime = EnvironmentRuntime.shared

    @ObservedObject private var updates = UpdateCenter.shared

    var body: some View {
        List {
            if updates.hasUpdate, let latest = updates.latest {
                Section {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.down.circle.fill")
                            .foregroundStyle(.orange)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("有新版本 \(latest.version)")
                                .font(.footnote.weight(.semibold))
                            Text("设置 → 软件更新 查看")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }
            ForEach(store.groups, id: \.self) { group in
                Section {
                    ForEach(store.profiles.filter { $0.group == group }) { profile in
                        Button {
                            active = ActiveEnvironment(
                                profile: profile,
                                engine: runtime.engine(for: profile)
                            )
                        } label: {
                            ProfileRow(profile: profile, isRunning: runtime.isRunning(profile.id))
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("envCell")
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                store.delete(profile)
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                            Button {
                                editing = profile
                            } label: {
                                Label("编辑", systemImage: "slider.horizontal.3")
                            }
                            .tint(.blue)
                            Button {
                                store.duplicate(profile)
                            } label: {
                                Label("克隆", systemImage: "plus.square.on.square")
                            }
                            .tint(.gray)
                            if runtime.isRunning(profile.id) {
                                Button(role: .destructive) {
                                    runtime.close(profile.id)
                                } label: {
                                    Label("关闭环境", systemImage: "stop.circle")
                                }
                            }
                        }
                    }
                } header: {
                    Text(group)
                } footer: {
                    Text("\(store.profiles.filter { $0.group == group }.count) 个环境")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("RoyL 浏览器")
        .overlay {
            if store.profiles.isEmpty {
                ContentUnavailableView(
                    "还没有环境",
                    systemImage: "rectangle.on.rectangle.slash",
                    description: Text("点击右上角 + 创建第一个浏览器指纹环境")
                )
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button {
                    showingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    showingRemote = true
                } label: {
                    Image(systemName: "antenna.radiowaves.left.and.right")
                }
                Button {
                    editing = store.makeDraft()
                } label: {
                    Image(systemName: "plus.circle.fill")
                }
            }
        }
        .sheet(isPresented: $showingSettings) {
            SettingsView().environmentObject(store)
        }
        .sheet(isPresented: $showingRemote) {
            RemoteConnectView().environmentObject(store)
        }
        .sheet(item: $editing) { profile in
            ProfileEditView(profile: profile).environmentObject(store)
        }
        .fullScreenCover(item: $active) { item in
            BrowserSceneView(engine: item.engine) { active = nil }
                .environmentObject(store)
        }
    }
}

struct SettingsView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var showingImport = false
    @State private var showingRemote = false
    @State private var showingClearConfirm = false
    @ObservedObject private var updates = UpdateCenter.shared
    @State private var showingShare = false
    @State private var purging = false
    @State private var cacheMessage: String?

    var body: some View {
        NavigationStack {
            List {
                Section("关于") {
                    LabeledContent("名称", value: "RoyL 浏览器")
                    LabeledContent("版本", value: "0.1.0 (iOS)")
                    LabeledContent("引擎", value: "WebKit / WKWebView")
                }

                Section("环境配置") {
                    ShareLink(
                        item: store.exportJSON(),
                        subject: Text("RoyL 环境配置"),
                        message: Text("导出全部浏览器环境（JSON）")
                    ) {
                        Label("导出全部环境", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        showingImport = true
                    } label: {
                        Label("导入环境（粘贴 JSON）", systemImage: "square.and.arrow.down")
                    }
                }

                Section("远端") {
                    Button {
                        showingRemote = true
                    } label: {
                        Label("远端 Chromium（真引擎）", systemImage: "antenna.radiowaves.left.and.right")
                    }
                }

                Section("软件更新") {
                    LabeledContent("当前版本", value: AppVersion.current)
                    if let latest = updates.latest {
                        LabeledContent("最新版本", value: latest.version)
                    }
                    Button {
                        Task { await updates.check() }
                    } label: {
                        HStack(spacing: 6) {
                            if updates.checking { ProgressView().controlSize(.small) }
                            Text(updates.checking ? "检查中…" : "检查更新")
                        }
                    }
                    .disabled(updates.checking)

                    if updates.hasUpdate, let latest = updates.latest {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("发现新版本 \(latest.version)")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.orange)
                            if !latest.notes.isEmpty {
                                Text(latest.notes)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(6)
                            }

                            switch updates.downloadState {
                            case let .downloading(progress):
                                HStack(spacing: 8) {
                                    ProgressView(value: max(0.02, progress))
                                        .progressViewStyle(.linear)
                                        .tint(.orange)
                                    Text("\(Int(progress * 100))%")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 40, alignment: .trailing)
                                }
                            case let .ready(url):
                                Button {
                                    showingShare = true
                                } label: {
                                    Label("打开安装菜单（用其他 App 打开 IPA）", systemImage: "square.and.arrow.up")
                                        .font(.footnote.weight(.semibold))
                                }
                                Text(url.lastPathComponent)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                            case let .failed(message):
                                Text(message).font(.caption2).foregroundStyle(.red)
                                Button("重新下载") {
                                    updates.resetDownload()
                                    Task { await updates.downloadUpdate(latest) }
                                }
                                .font(.footnote)
                            case .idle:
                                Button {
                                    Task { await updates.downloadUpdate(latest) }
                                } label: {
                                    Label("在当前 App 内下载更新包", systemImage: "arrow.down.circle")
                                        .font(.footnote.weight(.semibold))
                                }
                            }

                            Text("下载完成后会弹出系统菜单，可直接用爱思助手 / 文件 / 证书签名工具打开这个 IPA 覆盖安装。环境配置、书签、历史都会保留，升级时自动清理 Web 缓存。")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 4)
                    }
                    if let message = updates.checkMessage {
                        Text(message)
                            .font(.caption2)
                            .foregroundStyle(message.hasPrefix("发现") ? Color.orange : Color.secondary)
                    }
                    if let checked = updates.lastChecked {
                        Text("上次检查：\(checked.formatted(date: .omitted, time: .shortened))")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }

                Section("维护") {
                    Button {
                        Task {
                            purging = true
                            cacheMessage = nil
                            AppMaintenance.purgeFileCaches()
                            await AppMaintenance.purgeWebCaches()
                            purging = false
                            cacheMessage = "已清理缓存，环境配置、书签、历史、下载文件都保留"
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if purging { ProgressView().controlSize(.small) }
                            Label("清理缓存（保留环境与设置）", systemImage: "eraser")
                        }
                    }
                    .disabled(purging)
                    if let cacheMessage {
                        Text(cacheMessage).font(.caption2).foregroundStyle(.green)
                    }
                }

                Section("数据") {
                    Button(role: .destructive) {
                        showingClearConfirm = true
                    } label: {
                        Label("清空全部环境", systemImage: "trash")
                    }
                }

                Section("iOS 版本的能力边界") {
                    VStack(alignment: .leading, spacing: 8) {
                        Bullet(text: "iOS 上所有浏览器都必须基于 WebKit，无法运行 Chromium，因此本应用通过注入脚本改写 JS 层指纹。")
                        Bullet(text: "已覆盖：UA / UA-CH、语言、时区、屏幕、CPU 内存、Canvas、WebGL、Audio、ClientRects、DNT、WebRTC、地理位置。")
                        Bullet(text: "无法覆盖：字体表、WebRTC 完整栈、TLS/HTTP2 指纹、GPU 驱动行为差异。")
                        Bullet(text: "代理由 WebKit 的 ProxyConfiguration 实现，支持 HTTP / HTTPS / SOCKS5，无需越狱。")
                    }
                    .padding(.vertical, 4)
                }

                Section("安装方式") {
                    Text("本应用以未签名 IPA 发布：用 Sideloadly / AltStore 使用你自己的 Apple ID 或开发者证书签名安装。免费 Apple ID 每 7 天需重签一次。")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Section("项目") {
                    if let url = URL(string: "https://github.com/roysion/RoyL-Browser-iOS") {
                        Link(destination: url) {
                            Label("GitHub 仓库", systemImage: "chevron.left.forwardslash.chevron.right")
                        }
                    }
                    if let url = URL(string: "https://github.com/Virtual-Browser/VirtualBrowser") {
                        Link(destination: url) {
                            Label("上游 VirtualBrowser（Chromium 内核）", systemImage: "link")
                        }
                    }
                }
            }
            .navigationTitle("设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .sheet(isPresented: $showingRemote) {
                RemoteConnectView().environmentObject(store)
            }
            .sheet(isPresented: $showingShare) {
                if let file = updates.downloadedFile {
                    ActivityView(items: [file])
                        .ignoresSafeArea()
                }
            }
            .sheet(isPresented: $showingImport) {
                ImportView { text, replace in
                    let count = store.importJSON(text, replace: replace)
                    store.banner = count > 0 ? "已导入 \(count) 个环境" : "导入失败：不是合法的环境 JSON"
                    showingImport = false
                }
            }
            .confirmationDialog("确定清空全部环境？此操作不可恢复。", isPresented: $showingClearConfirm, titleVisibility: .visible) {
                Button("清空全部", role: .destructive) { store.clearAll() }
                Button("取消", role: .cancel) {}
            }
            .alert("提示", isPresented: Binding(
                get: { store.banner != nil },
                set: { if !$0 { store.banner = nil } }
            )) {
                Button("好", role: .cancel) { store.banner = nil }
            } message: {
                Text(store.banner ?? "")
            }
        }
    }
}

struct Bullet: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Text("•").foregroundStyle(.secondary)
            Text(text).font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct ImportView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var replace = false
    var onImport: (String, Bool) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                TextEditor(text: $text)
                    .font(.system(size: 12, design: .monospaced))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(Color(white: 0.12), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(Color.white.opacity(0.08), lineWidth: 1)
                    )
                Toggle("覆盖现有环境（关闭则追加）", isOn: $replace)
                    .font(.footnote)
                Button {
                    onImport(text, replace)
                } label: {
                    Text("导入")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.orange, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.black)
                }
                .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding()
            .background(Color.black.ignoresSafeArea())
            .navigationTitle("粘贴 JSON 导入")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
            }
        }
    }
}
