import SwiftUI

struct ProfileEditView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var draft: Profile
    @State private var pastedProxy = ""
    @State private var sshTesting = false
    @State private var sshTestResult: String?

    init(profile: Profile) {
        _draft = State(initialValue: profile)
    }

    var body: some View {
        NavigationStack {
            Form {
                basicSection
                uaSection
                proxySection
                regionSection
                layoutSection
                screenSection
                protectionSection
                locationSection
                cookieSection
                dangerSection
            }
            .navigationTitle("编辑环境")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("取消") { dismiss() }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("保存") {
                        store.upsert(draft)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: 基础

    private var basicSection: some View {
        Section("基础") {
            HStack {
                Text("名称")
                Spacer()
                TextField("环境名称", text: $draft.name)
                    .multilineTextAlignment(.trailing)
            }

            HStack {
                Text("分组")
                Spacer()
                TextField("分组", text: $draft.group)
                    .multilineTextAlignment(.trailing)
            }
            if store.groups.count > 1 {
                Menu("选择已有分组") {
                    ForEach(store.groups, id: \.self) { group in
                        Button(group) { draft.group = group }
                    }
                }
                .font(.footnote)
            }

            HStack {
                Text("主页")
                Spacer()
                TextField("留空使用内置起始页", text: $draft.homepage)
                    .multilineTextAlignment(.trailing)
                    .keyboardType(.URL)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }
        }
    }

    // MARK: UA

    private var uaSection: some View {
        Section {
            Picker("操作系统", selection: $draft.os) {
                ForEach(FingerprintCatalog.osList, id: \.self) { os in
                    Text(os).tag(os)
                }
            }
            Picker("Chrome 版本", selection: $draft.chromeVersion) {
                ForEach(FingerprintCatalog.chromeVersions, id: \.self) { version in
                    Text("Chrome \(version)").tag(version)
                }
            }
            Picker("UA 模式", selection: $draft.uaMode) {
                Text("自动生成").tag("auto")
                Text("自定义").tag("custom")
            }
            .pickerStyle(.segmented)

            Button {
                draft.uaMode = "custom"
                draft.customUA = FingerprintCatalog.iOSSafariUA
                draft.os = "iOS"
                draft.viewportMode = "adaptive"
            } label: {
                Label("改用真实 iPhone Safari 身份（兼容性最好）", systemImage: "safari")
                    .font(.footnote)
            }

            if draft.uaMode == "custom" {
                TextEditor(text: $draft.customUA)
                    .font(.system(size: 11, design: .monospaced))
                    .frame(minHeight: 80)
            } else {
                Text(draft.effectiveUA)
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
        } header: {
            Text("浏览器标识")
        } footer: {
            Text("UA 会同时写入请求头与 navigator.userAgent；Sec-CH-UA 由注入脚本提供。")
        }
    }

    // MARK: 代理

    private var proxySection: some View {
        Section {
            Picker("模式", selection: $draft.proxy.mode) {
                ForEach(ProxyMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if draft.proxy.mode == .custom {
                Picker("协议", selection: $draft.proxy.proto) {
                    ForEach(ProxyProtocol.allCases) { proto in
                        Text(proto.rawValue).tag(proto)
                    }
                }
                .pickerStyle(.segmented)

                HStack {
                    TextField("主机:端口:账号:密码 粘贴自动识别", text: $pastedProxy)
                        .font(.system(size: 12))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Button("识别") {
                        draft.proxy.parse(pasted: pastedProxy)
                        pastedProxy = ""
                    }
                    .font(.footnote)
                    .buttonStyle(.borderless)
                }

                HStack {
                    Text("主机")
                    Spacer()
                    TextField("proxy.example.com", text: $draft.proxy.host)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                HStack {
                    Text("端口")
                    Spacer()
                    TextField("8080", value: $draft.proxy.port, format: .number)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                }
                HStack {
                    Text("账号")
                    Spacer()
                    TextField("可选", text: $draft.proxy.username)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                }
                HStack {
                    Text("密码")
                    Spacer()
                    SecureField("可选", text: $draft.proxy.password)
                        .multilineTextAlignment(.trailing)
                }

                if draft.proxy.proto == .ssh {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("SSH 动态转发：App 会在手机本地启动 SOCKS5，把 WebKit 的全部流量经 SSH 隧道转发到目标站点的 443 端口。仅支持密码认证，主机密钥首次连接自动信任。")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Button {
                            testSSH()
                        } label: {
                            HStack(spacing: 6) {
                                if sshTesting { ProgressView().controlSize(.small) }
                                Text(sshTesting ? "测试中…" : "测试 SSH 隧道")
                            }
                            .font(.footnote.weight(.semibold))
                        }
                        .disabled(sshTesting || !draft.proxy.isUsable)
                        if let result = sshTestResult {
                            Text(result)
                                .font(.caption2)
                                .foregroundStyle(result.hasPrefix("成功") ? Color.green : Color.red)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Picker("IP 协议", selection: $draft.ipPreference) {
                ForEach(IPPreference.allCases) { item in
                    Text(item.title).tag(item.rawValue)
                }
            }
        } header: {
            Text("代理")
        } footer: {
            Text("每个环境独立的 WKWebsiteDataStore，代理按环境隔离。IP 协议强制：直连走 App 内置本地代理；外部代理只影响连接代理服务器这一步；SSH 模式下会改为在手机侧按指定协议族解析域名再交给 sshd（DNS 查询会走手机网络）。")
        }
    }

    // MARK: 区域

    private var regionSection: some View {
        Section {
            Picker("语言", selection: $draft.language) {
                ForEach(FingerprintCatalog.languages, id: \.code) { item in
                    Text("\(item.name)  \(item.code)").tag(item.code)
                }
            }
            .onChange(of: draft.language) { _, newValue in
                draft.languages = [newValue, String(newValue.prefix(2))]
            }

            Picker("时区", selection: $draft.timezone) {
                ForEach(FingerprintCatalog.timezones, id: \.self) { zone in
                    Text(zone).tag(zone)
                }
            }
        } header: {
            Text("语言与时区")
        } footer: {
            Text("会同时改写 navigator.language(s)、Date 时区偏移、toLocaleString 与 Intl.DateTimeFormat 默认时区。")
        }
    }

    // MARK: 排版

    private var layoutSection: some View {
        Section {
            Picker("页面排版", selection: $draft.viewportMode) {
                Text("自适应屏幕").tag("adaptive")
                Text("PC 1920×1080").tag("desktop")
            }
            .pickerStyle(.segmented)
        } header: {
            Text("排版")
        } footer: {
            Text("很多网站在手机宽度下会切成移动端排版。选「PC 1920×1080」会把页面按 1920 宽的桌面视口渲染，再整体适配屏幕；双指缩放（以手指中心为锚点），放大后双指拖动平移。修改后需重新打开环境。")
        }
    }

    // MARK: 屏幕与硬件

    private var screenSection: some View {
        Section {
            Picker("屏幕", selection: $draft.screenMode) {
                Text("跟随设备").tag("device")
                Text("自定义").tag("custom")
            }
            .pickerStyle(.segmented)

            if draft.screenMode == "custom" {
                Menu {
                    ForEach(Array(FingerprintCatalog.screenPresets.enumerated()), id: \.offset) { _, preset in
                        Button("\(preset.width)×\(preset.height)") {
                            draft.screenWidth = preset.width
                            draft.screenHeight = preset.height
                        }
                    }
                } label: {
                    LabeledContent("常用分辨率", value: "\(draft.screenWidth)×\(draft.screenHeight)")
                }

                HStack {
                    Text("宽度")
                    Spacer()
                    TextField("1920", value: $draft.screenWidth, format: .number)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                }
                HStack {
                    Text("高度")
                    Spacer()
                    TextField("1080", value: $draft.screenHeight, format: .number)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numberPad)
                }
                HStack {
                    Text("像素比")
                    Spacer()
                    TextField("1", value: $draft.devicePixelRatio, format: .number)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.decimalPad)
                }
            }

            Stepper("CPU 核心：\(draft.cpuCores)", value: $draft.cpuCores, in: 2...32)
            Picker("内存", selection: $draft.memoryGB) {
                ForEach([2.0, 4.0, 8.0, 16.0, 32.0], id: \.self) { size in
                    Text("\(Int(size)) GB").tag(size)
                }
            }
        } header: {
            Text("屏幕与硬件")
        } footer: {
            Text("受 iOS 限制，window.innerWidth / innerHeight 仍为真实视口尺寸，screen 尺寸与真实视口不一致属于已知差异。")
        }
    }

    // MARK: 指纹防护

    private var protectionSection: some View {
        Section {
            Toggle("Canvas 噪声", isOn: $draft.canvasNoise)
            Toggle("WebGL 噪声", isOn: $draft.webglNoise)
            Toggle("AudioContext 噪声", isOn: $draft.audioNoise)
            Toggle("ClientRects 噪声", isOn: $draft.clientRectsNoise)
            Toggle("Do Not Track", isOn: $draft.dnt)

            Menu {
                ForEach(Array(FingerprintCatalog.webglPresets.enumerated()), id: \.offset) { _, preset in
                    Button("\(preset.vendor) · \(shortRenderer(preset.renderer))") {
                        draft.webglVendor = preset.vendor
                        draft.webglRenderer = preset.renderer
                    }
                }
            } label: {
                LabeledContent("WebGL 预设", value: shortRenderer(draft.webglRenderer))
            }

            HStack {
                Text("WebGL 渲染器")
                Spacer()
                TextField("renderer", text: $draft.webglRenderer)
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 11))
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
            }

            Picker("WebRTC", selection: $draft.webrtcMode) {
                Text("直接禁用").tag("block")
                Text("过滤内网 IP").tag("replace")
            }
            .pickerStyle(.segmented)
        } header: {
            Text("指纹防护")
        } footer: {
            Text("噪声由环境种子决定：同一环境结果稳定，不同环境互不相同。WebRTC「过滤内网 IP」会丢弃 host 候选。")
        }
    }

    // MARK: 地理位置

    private var locationSection: some View {
        Section {
            Picker("模式", selection: $draft.geoMode) {
                Text("拒绝").tag("block")
                Text("自定义坐标").tag("custom")
            }
            .pickerStyle(.segmented)

            if draft.geoMode == "custom" {
                HStack {
                    Text("纬度")
                    Spacer()
                    TextField("40.7128", value: $draft.geoLat, format: .number)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numbersAndPunctuation)
                }
                HStack {
                    Text("经度")
                    Spacer()
                    TextField("-74.0060", value: $draft.geoLon, format: .number)
                        .multilineTextAlignment(.trailing)
                        .keyboardType(.numbersAndPunctuation)
                }
            }
        } header: {
            Text("地理位置")
        }
    }

    // MARK: Cookie

    private var cookieSection: some View {
        Section {
            TextEditor(text: $draft.cookiesJSON)
                .font(.system(size: 11, design: .monospaced))
                .frame(minHeight: 90)
                .overlay(alignment: .topLeading) {
                    if draft.cookiesJSON.isEmpty {
                        Text("[{\"name\":\"a\",\"value\":\"b\",\"domain\":\".example.com\",\"path\":\"/\"}]")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .padding(.top, 8)
                            .padding(.leading, 5)
                            .allowsHitTesting(false)
                    }
                }
        } header: {
            Text("Cookie 导入")
        } footer: {
            Text("打开环境时会写入该环境的独立 Cookie 存储。")
        }
    }

    // MARK: 危险操作

    private var dangerSection: some View {
        Section {
            Button(role: .destructive) {
                let session = WebSession(profile: draft)
                session.clearAllData {}
            } label: {
                Label("清除此环境的全部数据", systemImage: "trash")
            }
        } header: {
            Text("危险操作")
        } footer: {
            Text("环境 ID：\(draft.id.uuidString)")
        }
    }

    private func testSSH() {
        sshTestResult = nil
        sshTesting = true
        let key = "test-\(draft.id.uuidString)"
        let host = draft.proxy.host.trimmingCharacters(in: .whitespaces)
        let port = draft.proxy.port
        let user = draft.proxy.username
        let pass = draft.proxy.password
        Task {
            do {
                let localPort = try await SSHTunnelManager.shared.start(
                    key: key, host: host, port: port, username: user, password: pass
                )
                // 隧道建起来 ≠ 能带流量：再走一次 SOCKS 探测，把数据面的结果也报出来
                let probe = await SOCKSProbe.check(port: localPort)
                switch probe {
                case let .success(code):
                    sshTestResult = "成功：本地 SOCKS5 127.0.0.1:\(localPort)，出口探测 HTTP \(code)"
                case let .failure(error):
                    sshTestResult = "隧道已建立（127.0.0.1:\(localPort)），但通过隧道访问外网失败：\(error.localizedDescription)"
                }
            } catch {
                sshTestResult = "失败：\(error.localizedDescription)"
            }
            sshTesting = false
            SSHTunnelManager.shared.stop(key: key)
        }
    }

    private func shortRenderer(_ renderer: String) -> String {
        if renderer.count <= 34 { return renderer }
        return String(renderer.prefix(34)) + "…"
    }
}
