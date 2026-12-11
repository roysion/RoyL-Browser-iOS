import SwiftUI
import WebKit

/// 打开环境后的浏览器：多标签 + 书签 + 历史 + 下载
struct BrowserSceneView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var store: AppStore
    @ObservedObject var engine: BrowserEngine
    @State private var addressField: String = ""
    var onMinimize: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 0) {
            tabStrip
            addressBar
            if engine.showFindBar { findBar }
            statusBar
            Group {
                if engine.preparing {
                    preparingView
                } else if let tab = engine.activeTab {
                    TabHost(
                        engine: engine,
                        activeID: engine.activeTabID,
                        tabCount: engine.tabs.count,
                        mode: engine.profile.viewportMode
                    )
                        .overlay(alignment: .top) {
                            if tab.isLoading && tab.progress < 1 {
                                ProgressView(value: max(tab.progress, 0.02))
                                    .progressViewStyle(.linear)
                                    .tint(.orange)
                                    .frame(height: 2)
                            }
                        }
                        .overlay(alignment: .bottomTrailing) {
                            if engine.profile.viewportMode == "desktop" {
                                Text("PC 1920×1080 · 双指缩放")
                                    .font(.system(size: 9))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(.ultraThinMaterial, in: Capsule())
                                    .padding(8)
                            }
                        }
                } else {
                    emptyTabsView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.black)
            toolbar
        }
        .background(Color.black.ignoresSafeArea())
        .task { @MainActor in await engine.prepare() }
        .onDisappear { engine.shutdownMedia() }
        .onChange(of: engine.activeTabID) { _, _ in
            addressField = engine.addressText
        }
        .onChange(of: engine.addressText) { _, newValue in
            if !newValue.isEmpty, addressField != newValue {
                addressField = newValue
            }
        }
        .overlay(alignment: .bottom) {
            if let toast = engine.toast {
                Text(toast)
                    .font(.footnote)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 64)
                    .transition(.opacity)
            }
        }
        .sheet(isPresented: $engine.showProbeSheet) {
            FingerprintCheckView(rows: engine.probeRows, error: engine.probeError) {
                engine.runProbe()
            }
        }
        .sheet(isPresented: $engine.showBookmarks) {
            BookmarksView { url in
                engine.showBookmarks = false
                engine.load(url: url)
            }
        }
        .sheet(isPresented: $engine.showHistory) {
            HistoryView(profileID: store.profiles.first(where: { $0.id == engine.profile.id })?.storageKey ?? engine.profile.storageKey) { url in
                engine.showHistory = false
                engine.load(url: url)
            }
        }
        .sheet(isPresented: $engine.showDownloads) {
            DownloadsView()
        }
        .sheet(isPresented: $engine.showShareSheet) {
            if let url = URL(string: engine.activeTab?.urlString ?? ""), !(engine.activeTab?.urlString ?? "").isEmpty {
                ActivityView(items: [url]).ignoresSafeArea()
            } else {
                Text("当前页面没有可分享的链接")
                    .font(.footnote)
                    .padding()
            }
        }
        .sheet(isPresented: $engine.showDiagnostic) {
            DiagnosticView(text: engine.diagnostic ?? "无数据") {
                Task { await engine.diagnose() }
            }
        }
    }

    // MARK: - 标签条

    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(engine.tabs) { tab in
                    tabChip(tab)
                }
                Button {
                    engine.openTab()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                }
                .accessibilityIdentifier("addTab")
                .padding(.leading, 2)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .background(Color(red: 0.05, green: 0.06, blue: 0.09))
    }

    private func tabChip(_ tab: BrowserTab) -> some View {
        let isActive = tab.id == engine.activeTabID
        return HStack(spacing: 6) {
            Text(tab.displayTitle)
                .font(.system(size: 12, weight: isActive ? .semibold : .regular))
                .lineLimit(1)
                .frame(maxWidth: 130, alignment: .leading)
            if engine.tabs.count > 1 {
                Button {
                    engine.closeTab(tab)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8, weight: .bold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(isActive ? Color.white.opacity(0.14) : Color.white.opacity(0.05))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(isActive ? Color.orange.opacity(0.7) : Color.clear, lineWidth: 1)
        )
        .contentShape(Rectangle())
        .onTapGesture { engine.selectTab(tab) }
    }

    // MARK: - 地址栏

    private var addressBar: some View {
        HStack(spacing: 8) {
            TextField("搜索或输入网址", text: $addressField)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.go)
                .onSubmit { engine.submit(addressField) }
                .accessibilityIdentifier("addressField")
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Button {
                let text = addressField
                addressField = text
                engine.submit(text)
            } label: {
                Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(Color.orange)
                    .frame(width: 30, height: 30)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("goButton")

            Button {
                engine.toggleBookmark()
            } label: {
                Image(systemName: engine.isCurrentBookmarked ? "star.fill" : "star")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(engine.isCurrentBookmarked ? Color.orange : Color.secondary)
                    .frame(width: 32, height: 32)
            }
            .buttonStyle(.plain)

            Button {
                engine.shutdownMedia()
                if let onMinimize {
                    onMinimize()
                } else {
                    dismiss()
                }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("closeBrowser")
        }
        .padding(.horizontal, 10)
        .padding(.bottom, 6)
        .background(Color(red: 0.05, green: 0.06, blue: 0.09))
    }

    @ViewBuilder
    private var statusBar: some View {
        if let error = engine.lastError {
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                Text(error)
                    .font(.system(size: 11))
                    .lineLimit(2)
                Spacer(minLength: 4)
                Button("诊断") { Task { await engine.diagnose() } }
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Color.orange)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.red.opacity(0.10))
        } else if engine.slowLoading && (engine.activeTab?.isLoading ?? false) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.mini)
                Text("加载较慢，可能是代理不通")
                    .font(.system(size: 11))
                Spacer(minLength: 4)
                Button("诊断") { Task { await engine.diagnose() } }
                    .font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.06))
        }
    }

    private var findBar: some View {
        HStack(spacing: 8) {
            TextField("页面内查找", text: Binding(
                get: { engine.findText },
                set: { engine.findText = $0 }
            ))
            .textFieldStyle(.roundedBorder)
            .font(.system(size: 12))
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .onSubmit { engine.find(engine.findText, forward: true) }

            if let status = engine.findStatus {
                Text(status)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }

            Button("上一个") { engine.find(engine.findText, forward: false) }
                .font(.system(size: 11))
            Button("下一个") { engine.find(engine.findText, forward: true) }
                .font(.system(size: 11))
            Button {
                engine.showFindBar = false
                engine.findStatus = nil
                engine.findText = ""
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.white.opacity(0.06))
    }

    // MARK: - 底栏

    private var toolbar: some View {
        HStack(spacing: 0) {
            barButton("chevron.backward", enabled: engine.canGoBack) { engine.goBack() }
            barButton("chevron.forward", enabled: engine.canGoForward) { engine.goForward() }
            barButton(engine.isLoading ? "xmark" : "arrow.clockwise", enabled: true) {
                if engine.isLoading { engine.stop() } else { engine.reload() }
            }
            barButton("shield.lefthalf.filled", enabled: true) {
                engine.runProbe()
                engine.showProbeSheet = true
            }
            Menu {
                Button { engine.showFindBar.toggle() } label: { Label("站内查找", systemImage: "magnifyingglass") }
                Button { engine.copyCurrentLink() } label: { Label("复制链接", systemImage: "doc.on.doc") }
                Button { engine.showShareSheet = true } label: { Label("分享", systemImage: "square.and.arrow.up") }
                Button { engine.showBookmarks = true } label: { Label("书签", systemImage: "book") }
                Button { engine.showHistory = true } label: { Label("历史记录", systemImage: "clock.arrow.circlepath") }
                Button { engine.showDownloads = true } label: { Label("下载", systemImage: "arrow.down.circle") }
                Divider()
                Button { Task { await engine.diagnose() } } label: { Label("网络诊断", systemImage: "waveform.path.ecg") }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 38)
                    .contentShape(Rectangle())
            }
        }
        .padding(.top, 4)
        .padding(.bottom, 2)
        .background(Color(red: 0.05, green: 0.06, blue: 0.09))
        .overlay(alignment: .top) {
            Text(engine.proxyMessage)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .offset(y: -13)
        }
    }

    private func barButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.35))
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
    }

    // MARK: - 状态视图

    private var preparingView: some View {
        VStack(spacing: 14) {
            if engine.lastError == nil {
                ProgressView().tint(.white)
                Text(engine.proxyMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            } else {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 28))
                    .foregroundStyle(.orange)
                Text(engine.lastError ?? "环境启动失败")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Button("重试") {
                    Task { @MainActor in await engine.prepare() }
                }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Color.orange, in: Capsule())
                .foregroundStyle(.black)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyTabsView: some View {
        VStack(spacing: 12) {
            Image(systemName: "rectangle.on.rectangle")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text("没有打开的标签页")
                .font(.footnote)
                .foregroundStyle(.secondary)
            Button("新建标签页") { engine.openTab() }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color.orange, in: Capsule())
                .foregroundStyle(.black)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// 指纹自检结果
struct FingerprintCheckView: View {
    let rows: [ProbeRow]
    let error: String?
    var onRefresh: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let error {
                    Section {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                }
                if rows.isEmpty && error == nil {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("正在读取指纹…").font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                Section("当前环境 JS 层指纹") {
                    ForEach(rows) { row in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(row.name)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(row.value)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 2)
                    }
                }
                Section {
                    Text("Canvas / WebGL / Audio 噪声按环境种子稳定生成：同一环境反复刷新结果一致，不同环境互不相同。")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("指纹自检")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("重新检测") { onRefresh() }
                }
            }
        }
    }
}
