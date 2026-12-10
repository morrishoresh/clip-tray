import Foundation

/// How often each type and source app is used: copied in another app, or pasted, copied or dragged out of the tray.
/// The tray puts the most used groups first. Saved in UserDefaults.
final class UsageStats: ObservableObject {
    @Published private(set) var kinds: [String: Int]
    @Published private(set) var apps: [String: Int]

    private static let kindsKey = "usage.kinds"
    private static let appsKey = "usage.apps"

    init() {
        kinds = UserDefaults.standard.dictionary(forKey: Self.kindsKey) as? [String: Int] ?? [:]
        apps = UserDefaults.standard.dictionary(forKey: Self.appsKey) as? [String: Int] ?? [:]
    }

    var isEmpty: Bool { kinds.isEmpty && apps.isEmpty }

    func record(_ items: [ClipItem]) {
        guard !items.isEmpty else { return }
        for item in items {
            kinds[item.kindName, default: 0] += 1
            apps[item.sourceKey, default: 0] += 1
        }
        save()
    }

    func reset() {
        kinds = [:]
        apps = [:]
        save()
    }

    private func save() {
        UserDefaults.standard.set(kinds, forKey: Self.kindsKey)
        UserDefaults.standard.set(apps, forKey: Self.appsKey)
    }
}
