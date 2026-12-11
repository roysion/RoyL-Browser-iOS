import SwiftUI
import WebKit

struct MacWebView: NSViewRepresentable {
    let webView: WKWebView
    func makeNSView(context: Context) -> WKWebView { webView }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

struct MacRootView: View {
    @EnvironmentObject private var model: MacModel

    var body: some View {
        NavigationSplitView {
            List(selection: $model.selectedID) {
                ForEach(model.profiles) { profile in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(profile.name).font(.system(size: 13, weight: .medium))
                        Text("\(profile.os) · Chrome \(profile.chromeVersion) · \(profile.proxy.summary)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .tag(profile.id as UUID?)
                    .contextMenu {
                        Button("删除") { model.delete(profile) }
                    }
                }
            }
            .frame(minWidth: 240)
            .toolbar {
                Button {
                    model.createProfile()
                } label: {
                    Image(systemName: "plus")
                }
            }
        } detail: {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Button { model.goBack() } label: { Image(systemName: "chevron.backward") }
                    Button { model.goForward() } label: { Image(systemName: "chevron.forward") }
                    Button { model.reload() } label: { Image(systemName: "arrow.clockwise") }
                    TextField("输入网址", text: $model.addressText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { model.submit(model.addressText) }
                    if model.isLoading { ProgressView().controlSize(.small) }
                }
                .padding(8)

                Text(model.proxyMessage)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.bottom, 4)

                if let error = model.errorText {
                    Text(error).font(.system(size: 11)).foregroundStyle(.red).padding(6)
                }

                if let webView = model.webViewForDisplay {
                    MacWebView(webView: webView)
                } else {
                    ContentUnavailableView("选择一个环境开始浏览", systemImage: "globe")
                }
            }
        }
        .task(id: model.selectedID) {
            if let profile = model.selectedProfile {
                await model.open(profile)
            }
        }
    }
}
