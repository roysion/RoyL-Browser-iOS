import SwiftUI

/// 连接远端 agent 的配置页
struct RemoteConnectView: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @StateObject private var client = RemoteAgentClient()
    @State private var config = RemoteAgentConfig.load()
    @State private var selectedProfileID: UUID?
    @State private var busy = false
    @State private var showingBrowser = false
    @State private var activeProfileKey = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("主机（局域网 IP 或域名）", text: $config.host)
                        .keyboardType(.URL)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    HStack {
                        Text("端口")
                        Spacer()
                        TextField("8765", value: $config.port, format: .number)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                    }
                    SecureField("令牌（agent 启动时打印）", text: $config.token)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Toggle("TLS 加密（https / wss）", isOn: Binding(
                        get: { config.tls == true },
                        set: { config.tls = $0 }
                    ))
                } header: {
                    Text("agent 地址")
                } footer: {
                    Text("在电脑上运行 `cd agent && npm start`，终端会打印局域网地址与令牌。走 Caddy 等反代时打开 TLS，端口填 443（或反代端口）。")
                }

                Section {
                    TextField("浏览器路径（可留空自动探测）", text: $config.browserPath)
                        .font(.system(size: 12))
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    HStack {
                        Text("VirtualBrowser workerId")
                        Spacer()
                        TextField("可选", text: $config.workerId)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                    }
                    HStack {
                        Text("视口")
                        Spacer()
                        TextField("1440", value: $config.width, format: .number)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                            .frame(width: 60)
                        Text("×")
                        TextField("900", value: $config.height, format: .number)
                            .multilineTextAlignment(.trailing)
                            .keyboardType(.numberPad)
                            .frame(width: 60)
                    }
                } header: {
                    Text("远端引擎")
                } footer: {
                    Text("填 workerId 时会把参数转成上游 VirtualBrowser 的 --worker-id，指纹由那个引擎决定。")
                }

                Section {
                    Picker("使用环境", selection: $selectedProfileID) {
                        Text("第一个环境").tag(UUID?.none)
                        ForEach(store.profiles) { profile in
                            Text(profile.name).tag(UUID?.some(profile.id))
                        }
                    }
                } footer: {
                    Text("监听时区、语言、代理会一起下发给远端 Chromium；UA 一律按桌面处理（服务器上跑的是桌面 Chromium，下发移动版 UA 会自相矛盾）。")
                }

                Section {
                    Button {
                        connect()
                    } label: {
                        HStack(spacing: 8) {
                            if busy { ProgressView().tint(.black) }
                            Text(busy ? "连接中…" : "连接并打开")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(Color.orange, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.black)
                    }
                    .disabled(busy)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)

                    if let error = client.errorText {
                        Text(error)
                            .font(.caption2)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("远端 Chromium")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("关闭") { dismiss() }
                }
            }
            .fullScreenCover(isPresented: $showingBrowser) {
                RemoteBrowserView(client: client, profileID: activeProfileKey) {
                    showingBrowser = false
                }
            }
        }
    }

    private var targetProfile: Profile? {
        if let id = selectedProfileID, let matched = store.profiles.first(where: { $0.id == id }) {
            return matched
        }
        return store.profiles.first
    }

    private func connect() {
        guard let profile = targetProfile else {
            client.errorText = "请先创建一个环境"
            return
        }
        config.save()
        busy = true
        client.errorText = nil
        activeProfileKey = profile.storageKey.isEmpty ? profile.id.uuidString : profile.storageKey
        Task {
            await client.connect(config: config, profile: profile)
            busy = false
            if client.connected {
                showingBrowser = true
            }
        }
    }
}
