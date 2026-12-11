import Foundation
import SwiftUI

/// 同时打开多个环境：每个环境一个常驻 BrowserEngine（标签页、滚动位置、媒体状态都保留），
/// 关闭浏览器界面只是"最小化"，环境仍在运行，可随时恢复。
@MainActor
final class EnvironmentRuntime: ObservableObject {
    static let shared = EnvironmentRuntime()

    @Published private(set) var runningIDs: Set<UUID> = []

    private var engines: [UUID: BrowserEngine] = [:]

    func isRunning(_ id: UUID) -> Bool {
        engines[id] != nil
    }

    func engine(for profile: Profile) -> BrowserEngine {
        if let existing = engines[profile.id] {
            return existing
        }
        let engine = BrowserEngine(profile: profile)
        engines[profile.id] = engine
        runningIDs.insert(profile.id)
        return engine
    }

    /// 真正关闭环境：暂停媒体并释放所有标签页
    func close(_ id: UUID) {
        guard let engine = engines.removeValue(forKey: id) else { return }
        Task { @MainActor in
            for tab in engine.tabs { tab.pauseMedia() }
        }
        runningIDs.remove(id)
    }

    func closeAll() {
        for id in Array(engines.keys) { close(id) }
    }
}
