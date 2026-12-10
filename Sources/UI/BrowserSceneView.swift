import SwiftUI
import WebKit

struct WebContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView.allowsBackForwardNavigationGestures = true
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

/// 打开一个环境后的全屏浏览器
struct BrowserSceneView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var engine: BrowserEngine
    @State private var addressField: String = ""

    init(profile: Profile) {
        _engine = StateObject(wrappedValue: BrowserEngine(profile: profile))
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Group {
                if let webView = engine.webView {
                    WebContainer(webView: webView)
                        .background(Color.black)
                        .overlay(alignment: .top) {
                            if engine.isLoading && engine.progress < 1 {
                                ProgressView(value: max(engine.progress, 0.02))
                                    .progressViewStyle(.linear)
                                    .tint(Color.orange)
                                    .frame(height: 2)
                            }
                        }
                } else {
                    preparingView
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if let error = engine.lastError {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(Color.red.opacity(0.9))
                    .lineLimit(2)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.red.opacity(0.08))
            }
            toolbar
        }
        .background(Color.black.ignoresSafeArea())
        .sheet(isPresented: $engine.showProbeSheet) {
            FingerprintCheckView(rows: engine.probeRows, error: engine.probeError) {
                engine.runProbe()
            }
        }
        .onChange(of: engine.addressText) { _, newValue in
            if addressField != newValue {
                addressField = newValue
            }
        }
        .task {
            await engine.prepare()
        }
        .onAppear {
            addressField = engine.addressText
        }
    }

    private var preparingView: some View {
        VStack(spacing: 14) {
            if engine.preparing {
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
                    Task { await engine.prepare() }
                }
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 18)
                .padding(.vertical, 8)
                .background(Color.orange, in: Capsule())
                .foregroundStyle(.black)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.08), in: Circle())
            }

            TextField("输入网址或搜索", text: $addressField)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.go)
                .onSubmit { engine.submit(addressField) }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Button {
                engine.reload()
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.08), in: Circle())
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(Color(red: 0.06, green: 0.07, blue: 0.10))
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            barButton("chevron.backward", enabled: engine.canGoBack) { engine.goBack() }
            barButton("chevron.forward", enabled: engine.canGoForward) { engine.goForward() }
            barButton("house", enabled: true) { engine.openStartPage() }
            barButton("shield.lefthalf.filled", enabled: true) {
                engine.runProbe()
                engine.showProbeSheet = true
            }
            barButton(engine.isLoading ? "xmark" : "arrow.clockwise", enabled: true) {
                if engine.isLoading { engine.stop() } else { engine.reload() }
            }
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
        .background(Color(red: 0.06, green: 0.07, blue: 0.10))
        .overlay(alignment: .top) {
            Text(engine.proxyMessage)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .offset(y: -14)
        }
    }

    private func barButton(_ symbol: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(enabled ? Color.primary : Color.secondary.opacity(0.35))
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .contentShape(Rectangle())
        }
        .disabled(!enabled)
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
