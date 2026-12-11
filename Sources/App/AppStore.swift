import Foundation
import SwiftUI

final class AppStore: ObservableObject {
    @Published var profiles: [Profile] = []
    @Published var banner: String?

    init() {
        let loaded = ProfileRepository.shared.load()
        if loaded.isEmpty {
            var first = Profile()
            first.name = "环境 1"
            first.group = "默认分组"
            first.homepage = ""
            profiles = [first]
            ProfileRepository.shared.save(profiles)
        } else {
            profiles = loaded
        }
    }

    var groups: [String] {
        var seen: [String] = []
        for profile in profiles where !seen.contains(profile.group) {
            seen.append(profile.group)
        }
        return seen.isEmpty ? ["默认分组"] : seen.sorted()
    }

    func save() {
        ProfileRepository.shared.save(profiles)
    }

    @discardableResult
    func add() -> Profile {
        var profile = Profile()
        profile.name = "环境 \(profiles.count + 1)"
        profile.group = groups.first ?? "默认分组"
        profile.storageKey = UUID().uuidString
        profiles.append(profile)
        save()
        return profile
    }

    /// 新增或更新（编辑页保存时统一走这里）
    func upsert(_ profile: Profile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
        }
        save()
    }

    /// 生成一个尚未入库的环境草稿（取消编辑不会留下空环境）
    func makeDraft() -> Profile {
        var draft = Profile()
        draft.name = "环境 \(profiles.count + 1)"
        draft.group = groups.first ?? "默认分组"
        draft.storageKey = UUID().uuidString
        return draft
    }

    func update(_ profile: Profile) {
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }) else { return }
        profiles[index] = profile
        save()
    }

    func duplicate(_ profile: Profile) {
        var copy = profile
        copy.id = UUID()
        copy.storageKey = UUID().uuidString
        copy.name = profile.name + " 副本"
        copy.createdAt = Date()
        profiles.append(copy)
        save()
    }

    func delete(_ profile: Profile) {
        profiles.removeAll { $0.id == profile.id }
        save()
        WebSession.wipeStore(identifier: profile.storageKey) {}
    }

    func clearAll() {
        let all = profiles
        profiles = []
        save()
        for profile in all {
            WebSession.wipeStore(identifier: profile.storageKey) {}
        }
    }

    func exportJSON() -> String {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(profiles),
              let text = String(data: data, encoding: .utf8) else {
            return "[]"
        }
        return text
    }

    /// 返回成功导入的数量
    func importJSON(_ text: String, replace: Bool) -> Int {
        guard let data = text.data(using: .utf8) else { return 0 }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601

        if let list = try? decoder.decode([Profile].self, from: data), !list.isEmpty {
            if replace {
                profiles = list
            } else {
                profiles.append(contentsOf: list)
            }
            save()
            return list.count
        }
        if let single = try? decoder.decode(Profile.self, from: data) {
            profiles.append(single)
            save()
            return 1
        }
        return 0
    }
}
