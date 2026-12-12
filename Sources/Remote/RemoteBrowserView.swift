import SwiftUI
import UIKit

private enum RemoteDragMode {
    case idle
    case tapCandidate
    case mouse
    case scroll
    case pan
}

/// 远端 Chromium 的画面 + 触摸转发
struct RemoteBrowserView: View {
    @ObservedObject var client: RemoteAgentClient
    @Environment(\.scenePhase) private var scenePhase
    /// 当前环境标识，用于把远端导航记进本地历史
    var profileID: String
    var onClose: () -> Void

    @ObservedObject private var bookmarks = BookmarkStore.shared
    @ObservedObject private var history = HistoryStore.shared

    @State private var addressField = ""
    @FocusState private var addressFocused: Bool
    @State private var dragMode: RemoteDragMode = .idle
    @State private var lastPoint: CGPoint = .zero
    @State private var scrollAccum: CGFloat = 0
    @State private var typingText = ""
    @State private var showKeyboard = false
    @State private var showBookmarks = false
    @State private var showFind = false
    @State private var findText = ""
    @State private var showHistory = false
    @State private var showDownloads = false
    @State private var showExtensions = false
    @State private var showTabs = false
    @State private var quality: Double = 75

    // 本地缩放（放大画面本身，不改变远端页面）
    @State private var zoom: CGFloat = 1
    @State private var pan: CGSize = .zero
    @State private var gestureZoom: CGFloat = 1
    @State private var panStart: CGSize = .zero
    /// 双指缩放期间不要让单指手势误发点击
    @State private var pinching = false

    private let maxZoom: CGFloat = 4

    var body: some View {
        VStack(spacing: 0) {
            header
            GeometryReader { geometry in
                screen(size: geometry.size)
            }
            toolbar
        }
        .background(Color.black.ignoresSafeArea())
        .onAppear {
            addressField = client.urlText
        }
        .onChange(of: client.urlText) { _, newValue in
            guard !newValue.isEmpty else { return }
            // 用户正在输入时不要覆盖，否则回车会跳回旧地址
            if !addressFocused, newValue != addressField {
                addressField = newValue
            }
            history.record(profileID: profileID, url: newValue, title: "")
        }
        .sheet(isPresented: $showKeyboard) {
            keyboardSheet
        }
        .sheet(isPresented: $showBookmarks) {
            BookmarksView { url in
                showBookmarks = false
                client.navigate(url.absoluteString)
            }
        }
        .sheet(isPresented: $showFind) {
            findSheet
        }
        .sheet(isPresented: $showHistory) {
            HistoryView(profileID: profileID) { url in
                showHistory = false
                client.navigate(url.absoluteString)
            }
        }
        .sheet(isPresented: $showDownloads) {
            RemoteDownloadsView(client: client)
        }
        .sheet(isPresented: $showExtensions) {
            RemoteExtensionsView(client: client)
        }
        .sheet(isPresented: $showTabs) {
            RemoteTabsView(client: client)
        }
        .onChange(of: scenePhase) { _, phase in
            // 从后台回来时 socket 基本已经死了，重建会话而不是干等
            if phase == .active {
                Task { await client.reconnectIfNeeded() }
            }
        }
    }

    // MARK: - 顶部地址栏

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                Task {
                    await client.disconnect()
                    onClose()
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.08), in: Circle())
            }

            TextField("输入网址", text: $addressField)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .keyboardType(.URL)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($addressFocused)
                .submitLabel(.go)
                .onSubmit { submitAddress() }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            Button {
                submitAddress()
            } label: {
                Image(systemName: "arrow.right.circle.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 32, height: 32)
                    .background(Color.white.opacity(0.08), in: Circle())
            }

            Button {
                client.reload()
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

    // MARK: - 画面

    private func screen(size: CGSize) -> some View {
        ZStack {
            Color.black
            if let image = client.frame {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(zoom)
                    .offset(pan)
            } else {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text(client.status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if zoom > 1.01 {
                VStack {
                    HStack {
                        Spacer()
                        Text(String(format: "%.1f×", zoom))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.black.opacity(0.55), in: Capsule())
                    }
                    Spacer()
                }
                .padding(8)
                .allowsHitTesting(false)
            }

            if let error = client.errorText {
                VStack(spacing: 8) {
                    Spacer()
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(10)
                        .background(Color.red.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
                        .padding(.horizontal, 16)
                    if !client.connected {
                        HStack(spacing: 10) {
                            Button {
                                Task { await client.reconnectIfNeeded() }
                            } label: {
                                Label("重连", systemImage: "arrow.triangle.2.circlepath")
                                    .font(.caption.weight(.semibold))
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.orange)

                            Button("收起") { client.errorText = nil }
                                .font(.caption)
                                .buttonStyle(.bordered)
                                .tint(.gray)
                        }
                        .padding(.bottom, 14)
                    }
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
        .contentShape(Rectangle())
        .gesture(remoteGesture(in: size))
        .simultaneousGesture(magnifyGesture)
    }

    private var magnifyGesture: some Gesture {
        MagnifyGesture(minimumScaleDelta: 0.01)
            .onChanged { value in
                pinching = true
                zoom = min(maxZoom, max(1, gestureZoom * value.magnification))
                if zoom <= 1.01 {
                    pan = .zero
                }
            }
            .onEnded { _ in
                zoom = min(maxZoom, max(1, zoom))
                if zoom <= 1.01 {
                    zoom = 1
                    pan = .zero
                }
                gestureZoom = zoom
                // 等这一轮触摸序列结束再恢复单指手势
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                    pinching = false
                }
            }
    }

    // MARK: - 底栏

    private var toolbar: some View {
        HStack(spacing: 0) {
            barButton("chevron.backward") { client.goBack() }
            barButton("chevron.forward") { client.goForward() }
            barButton(isCurrentBookmarked ? "star.fill" : "star") { toggleBookmark() }
            barButton("doc.text.magnifyingglass") { showFind = true }
            tabsButton
            moreMenu
            barButton("keyboard") { showKeyboard = true }
        }
        .padding(.top, 6)
        .padding(.bottom, 2)
        .background(Color(red: 0.06, green: 0.07, blue: 0.10))
        .overlay(alignment: .top) {
            Text(client.status)
                .font(.system(size: 9))
                .foregroundStyle(.tertiary)
                .offset(y: -14)
        }
    }

    private var tabsButton: some View {
        Button {
            showTabs = true
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "square.on.square")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Color.primary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 40)
                if client.targets.count > 1 {
                    Text("\(client.targets.count)")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.orange, in: Capsule())
                        .offset(x: -10, y: 8)
                }
            }
            .contentShape(Rectangle())
        }
    }

    private var moreMenu: some View {
        Menu {
            Section("缩放") {
                Button {
                    setZoom(zoom + 1)
                } label: {
                    Label("放大", systemImage: "plus.magnifyingglass")
                }
                Button {
                    setZoom(zoom - 1)
                } label: {
                    Label("缩小", systemImage: "minus.magnifyingglass")
                }
                Button {
                    setZoom(1)
                } label: {
                    Label("重置缩放", systemImage: "arrow.counterclockwise")
                }
                .disabled(zoom <= 1.001 && pan == .zero)
            }

            Section("画质") {
                qualityButton("流畅", 45)
                qualityButton("均衡", 75)
                qualityButton("清晰", 90)
            }

            Section {
                Button {
                    UIPasteboard.general.string = currentURL
                } label: {
                    Label("复制链接", systemImage: "doc.on.doc")
                }
                if let url = URL(string: currentURL), url.scheme?.hasPrefix("http") == true {
                    ShareLink(item: url) {
                        Label("分享链接", systemImage: "square.and.arrow.up")
                    }
                }
                Button {
                    showBookmarks = true
                } label: {
                    Label("书签列表", systemImage: "bookmark")
                }
            }

            Section("更多") {
                Button {
                    showTabs = true
                } label: {
                    Label("标签页（\(client.targets.count)）", systemImage: "square.on.square")
                }
                Button {
                    showHistory = true
                } label: {
                    Label("历史记录", systemImage: "clock.arrow.circlepath")
                }
                Button {
                    showDownloads = true
                } label: {
                    Label("下载", systemImage: "arrow.down.circle")
                }
                Button {
                    showExtensions = true
                } label: {
                    Label("扩展", systemImage: "puzzlepiece.extension")
                }
            }

            Section {
                Button(role: .destructive) {
                    Task {
                        await client.disconnect()
                        onClose()
                    }
                } label: {
                    Label("断开连接", systemImage: "wifi.slash")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .contentShape(Rectangle())
        }
    }

    private func qualityButton(_ title: String, _ value: Double) -> some View {
        Button {
            quality = value
            client.send([
                "t": "screencast", "enabled": true,
                "quality": Int(value), "maxWidth": 1440
            ])
        } label: {
            if abs(quality - value) < 0.1 {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    private func barButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .foregroundStyle(Color.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .contentShape(Rectangle())
        }
    }

    // MARK: - 缩放控制

    private func setZoom(_ value: CGFloat) {
        let next = min(maxZoom, max(1, value))
        withAnimation(.easeOut(duration: 0.18)) {
            zoom = next
            gestureZoom = next
            if next <= 1.01 {
                pan = .zero
            }
        }
    }

    private func clampPan(_ value: CGSize, in size: CGSize) -> CGSize {
        let limitX = max(0, size.width * (zoom - 1) / 2) + 40
        let limitY = max(0, size.height * (zoom - 1) / 2) + 40
        // 画面上下的黑边也算进可拖动范围
        return CGSize(
            width: min(limitX, max(-limitX, value.width)),
            height: min(limitY, max(-limitY, value.height))
        )
    }

    // MARK: - 书签

    private var currentURL: String {
        let text = client.urlText.isEmpty ? addressField : client.urlText
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isCurrentBookmarked: Bool {
        let url = currentURL
        guard !url.isEmpty else { return false }
        return bookmarks.contains(url)
    }

    private func toggleBookmark() {
        let url = currentURL
        guard url.hasPrefix("http") else { return }
        if bookmarks.contains(url) {
            bookmarks.remove(url: url)
        } else {
            bookmarks.add(url: url, title: "")
        }
    }

    // MARK: - 页内查找

    private var findSheet: some View {
        NavigationStack {
            VStack(spacing: 14) {
                TextField("在页面内查找", text: $findText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .onSubmit { remoteFind(findText, backwards: false) }
                HStack(spacing: 10) {
                    Button {
                        remoteFind(findText, backwards: true)
                    } label: {
                        Label("上一个", systemImage: "chevron.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    Button {
                        remoteFind(findText, backwards: false)
                    } label: {
                        Label("下一个", systemImage: "chevron.down")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }
                .disabled(findText.isEmpty)
                Spacer()
            }
            .padding()
            .navigationTitle("页内查找")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showFind = false }
                }
            }
        }
        .presentationDetents([.height(240)])
    }

    private func remoteFind(_ text: String, backwards: Bool) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        let escaped = query
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
        let expr = "window.find(\"\(escaped)\", false, \(backwards ? "true" : "false"), true, false, false, false)"
        client.send(["t": "eval", "id": "find", "expr": expr])
    }

    // MARK: - 键盘

    private var keyboardSheet: some View {
        NavigationStack {
            VStack(spacing: 14) {
                TextField("要输入的文字", text: $typingText)
                    .textFieldStyle(.roundedBorder)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                HStack(spacing: 10) {
                    keyButton("回车", "Enter", 13, "\r")
                    keyButton("退格", "Backspace", 8, nil)
                    keyButton("Tab", "Tab", 9, "\t")
                }
                Button {
                    client.typeText(typingText)
                    typingText = ""
                } label: {
                    Text("发送文字")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color.orange, in: RoundedRectangle(cornerRadius: 12))
                        .foregroundStyle(.black)
                }
                .disabled(typingText.isEmpty)
                Spacer()
            }
            .padding()
            .navigationTitle("远端键盘")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { showKeyboard = false }
                }
            }
        }
        .presentationDetents([.height(280)])
    }

    private func keyButton(_ title: String, _ key: String, _ code: Int, _ text: String?) -> some View {
        Button(title) {
            client.pressKey(key, keyCode: code, text: text)
        }
        .font(.footnote)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: - 手势 → 归一化坐标

    private func remoteGesture(in size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { value in
                guard client.connected, !pinching else { return }

                if dragMode == .idle {
                    dragMode = .tapCandidate
                    lastPoint = value.startLocation
                    scrollAccum = 0
                    panStart = pan
                }

                let dx = value.location.x - lastPoint.x
                let dy = value.location.y - lastPoint.y
                let distance = hypot(value.translation.width, value.translation.height)

                // 只有真的拖动了才切换成平移/滑动，轻点仍然保留下来当点击
                if dragMode == .tapCandidate && distance > 10 {
                    if zoom > 1.01 {
                        dragMode = .pan
                    } else if abs(value.translation.width) > abs(value.translation.height) * 1.4 {
                        dragMode = .mouse
                        let point = normalized(value.startLocation, in: size)
                        client.send([
                            "t": "mouse", "type": "down",
                            "x": Double(point.x), "y": Double(point.y), "button": "left"
                        ])
                    } else {
                        dragMode = .scroll
                    }
                }

                switch dragMode {
                case .pan:
                    let next = CGSize(
                        width: panStart.width + value.translation.width,
                        height: panStart.height + value.translation.height
                    )
                    pan = clampPan(next, in: size)
                case .mouse:
                    let point = normalized(value.location, in: size)
                    client.send(["t": "mouse", "type": "move", "x": Double(point.x), "y": Double(point.y), "button": "left"])
                case .scroll:
                    scrollAccum += dy
                    let step: CGFloat = 26
                    while abs(scrollAccum) >= step {
                        let delta = scrollAccum > 0 ? step : -step
                        scrollAccum -= delta
                        let point = normalized(value.location, in: size)
                        client.wheel(deltaY: Double(-delta * 4), x: Double(point.x), y: Double(point.y))
                    }
                default:
                    break
                }

                _ = dx
                lastPoint = value.location
            }
            .onEnded { value in
                let finishedMode = dragMode
                defer {
                    dragMode = .idle
                    scrollAccum = 0
                }

                if finishedMode == .pan {
                    panStart = pan
                    return
                }
                guard client.connected, !pinching else { return }
                let point = normalized(value.location, in: size)
                switch finishedMode {
                case .tapCandidate:
                    client.tap(x: Double(point.x), y: Double(point.y))
                case .mouse:
                    client.send(["t": "mouse", "type": "up", "x": Double(point.x), "y": Double(point.y), "button": "left"])
                default:
                    break
                }
            }
    }

    /// 把视图坐标换算成远端视口的归一化坐标，需要先抵消本地缩放与平移
    private func normalized(_ point: CGPoint, in size: CGSize) -> CGPoint {
        let viewport = client.viewport
        guard viewport.width > 0, viewport.height > 0, size.width > 0, size.height > 0 else {
            return CGPoint(x: 0.5, y: 0.5)
        }
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let base = CGPoint(
            x: (point.x - pan.width - center.x) / zoom + center.x,
            y: (point.y - pan.height - center.y) / zoom + center.y
        )

        let scale = min(size.width / viewport.width, size.height / viewport.height)
        let drawWidth = viewport.width * scale
        let drawHeight = viewport.height * scale
        let offsetX = (size.width - drawWidth) / 2
        let offsetY = (size.height - drawHeight) / 2
        let x = (base.x - offsetX) / drawWidth
        let y = (base.y - offsetY) / drawHeight
        return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    private func submitAddress() {
        let input = addressField.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }
        addressFocused = false

        if input.lowercased().hasPrefix("javascript:") {
            let script = String(input.dropFirst("javascript:".count))
            client.send(["t": "eval", "id": "addrbar", "expr": script])
            return
        }

        let target = normalizedURL(input)
        // 回显真正要跳的地址，并把缩放归位，免得新页面还停在放大状态
        addressField = target
        if zoom > 1.01 { setZoom(1) }
        client.navigate(target)
    }

    private func normalizedURL(_ input: String) -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return text }
        if text.hasPrefix("http://") || text.hasPrefix("https://") { return text }

        // about: / chrome: / data: / file: / view-source: 等原样交给远端，
        // 否则会被拼成 https://about:blank 这类无效地址
        let passthrough: Set<String> = ["about", "chrome", "data", "file", "view-source", "blob", "mailto", "tel"]
        if let colon = text.firstIndex(of: ":") {
            let scheme = text[text.startIndex..<colon].lowercased()
            if passthrough.contains(scheme) { return text }
        }

        if text.contains("."), !text.contains(" ") { return "https://\(text)" }
        let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
        return "https://www.bing.com/search?q=\(encoded)"
    }
}
