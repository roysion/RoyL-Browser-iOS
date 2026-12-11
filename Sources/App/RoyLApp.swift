import SwiftUI

@main
struct RoyLApp: App {
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .preferredColorScheme(.dark)
                .task {
                    await AppMaintenance.runIfNeeded()
                    await UpdateCenter.shared.check()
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
