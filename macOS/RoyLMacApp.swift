import SwiftUI

@main
struct RoyLMacApp: App {
    @StateObject private var model = MacModel()

    var body: some Scene {
        WindowGroup("RoyL 浏览器") {
            MacRootView()
                .environmentObject(model)
                .frame(minWidth: 960, minHeight: 640)
        }
        .commands {
            CommandGroup(after: .newItem) {
                Button("新建环境") { model.createProfile() }
                    .keyboardShortcut("n", modifiers: [.command])
            }
        }
    }
}
