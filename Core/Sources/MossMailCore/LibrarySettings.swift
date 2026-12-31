import Foundation

/// The settings that belong to a library (DESIGN.md §44): `settings.json` in the data folder, so a library opened again,
/// moved, or restored from a backup looks and works as it was left.
///
/// The app and the CLI go on reading the Mac's preferences, which hold a copy of the open library's settings. That copy
/// is what lets the app start and look right while the library's disk is away. `follow` loads a library's settings into
/// the preferences, `keep` writes the preferences' changes back.
public final class LibrarySettings {
    public static let fileName = "settings.json"
    static let damagedName = "settings.damaged.json"

    /// A new setting goes here, unless it is about the Mac (window places, open at login, where agent tools are).
    static let names: Set<String> = [
        "look", "appearance", "mailShowList", "trackedByStatus", "dimInactiveSide", "inlineImages",
        "replyWindow", "fetchForegroundSeconds", "fetchBackgroundSeconds",
        "wrapWidth", "wrapOnOpen", "joinOnSave", "vimEditing", "keepVersions",
        "accountOrder", "accountLast", "addAccountInSwitcher",
        "autoSummary", "autoMessageSummaries", "messageSummariesSince", "summaryAgent", "summaryModel", "summaryEffort",
        "agentLast", "loginKind",
    ]
    static let prefixes = ["agentModel-", "agentEffort-", "rulesStepDone-"]
    /// Dates are text in the file.
    static let dates: Set<String> = ["messageSummariesSince"]

    /// In the preferences: the library their copy belongs to, and that it has changes the library doesn't have yet.
    static let ownerKey = "settingsLibrary"
    static let unsavedKey = "settingsUnsaved"

    public static func belongs(_ key: String) -> Bool { names.contains(key) || prefixes.contains(where: key.hasPrefix) }

    private let store: UserDefaults
    private let domain: String
    /// The settings as they were last read from or written to the library (or found at launch).
    private var last: Data

    public init(store: UserDefaults, domain: String) {
        self.store = store
        self.domain = domain
        last = Data()
        last = Self.encode(current)
    }

    /// Only what is saved: a launch argument (`-look mail`) is for one run.
    private var current: [String: Any] {
        (store.persistentDomain(forName: domain) ?? [:]).filter { Self.belongs($0.key) }
    }

    /// The library can be used: at launch, or when its disk came back. Its settings go into the preferences. Returns
    /// whether that changed any. A library that has no settings yet gets this Mac's, if they were its own.
    @discardableResult
    public func follow(_ folder: DataFolder) -> Bool {
        guard folder.check().isReady else { return false }
        let before = Self.encode(current)
        let owner = store.string(forKey: Self.ownerKey)
        let file = folder.path + "/" + Self.fileName
        let exists = FileManager.default.fileExists(atPath: file)
        // Before libraries had settings, the preferences were the settings of the one data folder.
        let own = owner == nil || owner == folder.path
        // Changed here while the disk was away: those changes win, and are saved below.
        let unsaved = owner == folder.path && store.bool(forKey: Self.unsavedKey)
        if !(own && !exists), !unsaved {
            if let values = Self.read(file) { apply(values) } else if !own { apply([:]) }
        }
        store.set(folder.path, forKey: Self.ownerKey)
        last = Data()
        keep(in: folder)
        return Self.encode(current) != before
    }

    /// After a setting changed: written to the library, or noted for later while its disk is away.
    public func keep(in folder: DataFolder) {
        guard store.string(forKey: Self.ownerKey) == folder.path else { return }
        let values = current, data = Self.encode(values)
        guard data != last else { return }
        do {
            let file = folder.path + "/" + Self.fileName
            let known = Self.read(file)
            // A file that can't be read is put aside, not written over: somebody may want to look at it.
            if known == nil, FileManager.default.fileExists(atPath: file) {
                AppLog.warn("library", "\(Self.fileName) could not be read; it is kept as \(Self.damagedName)")
                try? FileManager.default.removeItem(atPath: folder.path + "/" + Self.damagedName)
                try FileManager.default.moveItem(atPath: file, toPath: folder.path + "/" + Self.damagedName)
            }
            // What a newer version of the app put there stays.
            var all = (known ?? [:]).filter { !Self.belongs($0.key) }
            all.merge(values) { _, new in new }
            let text = Self.encode(["version": 1, "settings": Self.plain(all)])
            if FileManager.default.contents(atPath: file) != text { try folder.write(text, to: file) }
            last = data
            if store.bool(forKey: Self.unsavedKey) { store.removeObject(forKey: Self.unsavedKey) }
        } catch {
            if !store.bool(forKey: Self.unsavedKey) { store.set(true, forKey: Self.unsavedKey) }
        }
    }

    private func apply(_ values: [String: Any]) {
        for key in current.keys where values[key] == nil { store.removeObject(forKey: key) }
        for (key, value) in values where Self.belongs(key) {
            if Self.dates.contains(key) {
                if let date = (value as? String).flatMap(Self.date) { store.set(date, forKey: key) }
            } else if value is String || value is NSNumber || value is [String] {
                store.set(value, forKey: key)
            }
        }
    }

    // MARK: the file

    static func read(_ file: String) -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: file),
              let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return all["settings"] as? [String: Any]
    }

    private static func plain(_ values: [String: Any]) -> [String: Any] {
        values.mapValues { v in (v as? Date).map { ISO8601DateFormatter().string(from: $0) } ?? v }
    }

    private static func encode(_ values: [String: Any]) -> Data {
        let plain = plain(values)
        guard JSONSerialization.isValidJSONObject(plain) else { return Data() }
        return (try? JSONSerialization.data(withJSONObject: plain, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    private static func date(_ text: String) -> Date? { ISO8601DateFormatter().date(from: text) }
}

/// The libraries opened on this Mac, the latest first (File → Open Recent).
public enum RecentLibraries {
    static let key = "recentLibraries"
    static let limit = 8

    public static func list(_ store: UserDefaults) -> [String] { store.stringArray(forKey: key) ?? [] }

    /// `path` as the setting has it (`~/…`).
    public static func note(_ path: String, in store: UserDefaults) {
        let known = list(store)
        let new = Array(([path] + known.filter { $0 != path }).prefix(limit))
        if new != known { store.set(new, forKey: key) }
    }

    public static func forget(_ path: String, in store: UserDefaults) { store.set(list(store).filter { $0 != path }, forKey: key) }
}
