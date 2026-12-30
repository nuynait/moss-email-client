import Foundation

/// The app's bundle id changed from `com.bite.ai.mossmail.mac` to `com.bite.moss.email` (DESIGN.md §43.1). macOS
/// keeps preferences per bundle id, so the first launch under the new id copies the old ones over, once.
public enum SettingsCarryOver {
    public static let oldDomain = "com.bite.ai.mossmail.mac"
    static let doneKey = "settingsCarriedOver"
    /// Settings that no longer exist.
    static let dropped: Set<String> = ["mossRepoPath", "neovimPath"]

    /// Copies what `new` doesn't have yet. Returns the copied keys: empty when it ran before, or when this Mac
    /// never had the old app.
    @discardableResult
    public static func run(old: [String: Any]?, into new: UserDefaults, newDomain: String) -> [String] {
        let existing = new.persistentDomain(forName: newDomain) ?? [:]
        guard existing[doneKey] == nil else { return [] }
        var copied: [String] = []
        for (key, value) in old ?? [:] where existing[key] == nil && !dropped.contains(key) {
            new.set(value, forKey: key)
            copied.append(key)
        }
        new.set(true, forKey: doneKey)
        return copied.sorted()
    }

    /// At launch, before anything reads a setting. Only the real app does this: a test or debug copy has its own id.
    public static func runAtLaunch() {
        guard Bundle.main.bundleIdentifier == AppSettings.domain else { return }
        run(old: UserDefaults.standard.persistentDomain(forName: oldDomain), into: .standard, newDomain: AppSettings.domain)
    }
}
