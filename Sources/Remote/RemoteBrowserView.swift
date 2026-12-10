import SwiftUI
import UIKit

private enum RemoteDragMode {
    case idle
    case tapCandidate
    case mouse
    case scroll
}

/// 远端 Chromium 的画面 + 触摸转发
struct RemoteBrowserView: View {
    @ObservedObject var client: RemoteAgentClient
    var onClose: () -> Void

    @State private var addressField = ""
    @State private var dragMode: RemoteDragMode = .idle
    @State private var lastPoint: CGPoint = .zero
    @State private var scrollAccum: CGFloat = 0
    @State private var typingText = ""
    @State private var showKeyboard = false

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
            if !newValue.isEmpty, newValue != addressField {
                addressField = newValue
            }
        }
        .sheet(isPresented: $showKeyboard) {
            keyboardSheet
        }
    }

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
                .submitLabel(.go)
                .onSubmit { client.navigate(normalizedURL(addressField)) }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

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

    private func screen(size: CGSize) -> some View {
        ZStack {
            Color.black
            if let image = client.frame {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.medium)
                    .scaledToFit()
                    .frame(width: size.width, height: size.height)
            } else {
                VStack(spacing: 10) {
                    ProgressView().tint(.white)
                    Text(client.status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if let error = client.errorText {
                VStack {
                    Spacer()
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.white)
                        .padding(10)
                        .background(Color.red.opacity(0.75), in: RoundedRectangle(cornerRadius: 10))
                        .padding(12)
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .contentShape(Rectangle())
        .gesture(remoteGesture(in: size))
    }

    private var toolbar: some View {
        HStack(spacing: 0) {
            barButton("chevron.backward") { client.goBack() }
            barButton("chevron.forward") { client.goForward() }
            barButton("xmark.square") { client.stop() }
            barButton("keyboard") { showKeyboard = true }
            barButton("arrow.up.left.and.arrow.down.right") {
                client.send(["t": "screencast", "enabled": true, "quality": 75, "maxWidth": 1440])
            }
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
                guard client.connected else { return }
                if dragMode == .idle {
                    dragMode = .tapCandidate
                    lastPoint = value.startLocation
                    scrollAccum = 0
                }

                let dx = value.location.x - lastPoint.x
                let dy = value.location.y - lastPoint.y
                let distance = hypot(value.translation.width, value.translation.height)

                if dragMode == .tapCandidate && distance > 14 {
                    if abs(value.translation.width) > abs(value.translation.height) * 1.4 {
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
                defer {
                    dragMode = .idle
                    scrollAccum = 0
                }
                guard client.connected else { return }
                let point = normalized(value.location, in: size)
                switch dragMode {
                case .tapCandidate:
                    client.tap(x: Double(point.x), y: Double(point.y))
                case .mouse:
                    client.send(["t": "mouse", "type": "up", "x": Double(point.x), "y": Double(point.y), "button": "left"])
                default:
                    break
                }
            }
    }

    private func normalized(_ point: CGPoint, in size: CGSize) -> CGPoint {
        let viewport = client.viewport
        guard viewport.width > 0, viewport.height > 0, size.width > 0, size.height > 0 else {
            return CGPoint(x: 0.5, y: 0.5)
        }
        let scale = min(size.width / viewport.width, size.height / viewport.height)
        let drawWidth = viewport.width * scale
        let drawHeight = viewport.height * scale
        let offsetX = (size.width - drawWidth) / 2
        let offsetY = (size.height - drawHeight) / 2
        let x = (point.x - offsetX) / drawWidth
        let y = (point.y - offsetY) / drawHeight
        return CGPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    private func normalizedURL(_ input: String) -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("http://") || text.hasPrefix("https://") { return text }
        if text.contains("."), !text.contains(" ") { return "https://\(text)" }
        let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
        return "https://www.bing.com/search?q=\(encoded)"
    }
}
