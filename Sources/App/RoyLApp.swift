import AVFAudio
import SwiftUI

@main
struct RoyLApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var store = AppStore()

    init() {
        // WKWebView 内联播放需要 App 侧的音频会话处于播放类别
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
        try? session.setActive(true)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .task {
                    await AppMaintenance.runIfNeeded()
                    await UpdateCenter.shared.check()
                }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .background:
                        // iOS 挂起后 socket 基本都会失效，主动释放，回来再重建
                        SSHTunnelManager.shared.stopAll()
                        LocalProxyManager.shared.stopAll()
                        NotificationCenter.default.post(name: .roylProxyShouldStop, object: nil)
                    case .active:
                        NotificationCenter.default.post(name: .roylProxyShouldReconnect, object: nil)
                    default:
                        break
                    }
                }
                .tint(Color(red: 1.0, green: 0.45, blue: 0.22))
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var store: AppStore

    var body: some View {
        NavigationStack {
            ProfileListView()
        }
    }
}
