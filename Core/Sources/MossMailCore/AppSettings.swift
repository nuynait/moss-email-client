import Foundation

/// The settings, read from the app's preferences on the Mac's own disk, so the app and the CLI can start, and explain a
/// missing library, while its disk is away. All but the library's place belong to the library, which keeps them in its
/// `settings.json` (LibrarySettings, DESIGN.md §44).
public struct AppSettings: Equatable, Sendable {
    /// The app's preferences domain; the CLI reads the same one.
    public static let domain = "com.bite.moss.email"

    public enum ReplyWindow: Equatable, Sendable {
        case nextBusinessDay
        case hours(Int)

        var stored: String {
            switch self {
            case .nextBusinessDay: return "next-business-day"
            case .hours(let h): return "hours:\(h)"
            }
        }

        init?(stored: String) {
            if stored == "next-business-day" { self = .nextBusinessDay; return }
            if stored.hasPrefix("hours:"), let h = Int(stored.dropFirst(6)), h > 0 { self = .hours(h); return }
            return nil
        }

        public var label: String {
            switch self {
            case .nextBusinessDay: return "next business day"
            case .hours(let h): return "\(h) h"
            }
        }
    }

    public var dataFolderPath: String
    public var replyWindow: ReplyWindow
    /// Seconds between fetches while the window is in front / otherwise (DESIGN.md §23.11).
    public var fetchForegroundSeconds: Int
    public var fetchBackgroundSeconds: Int
    /// The Vim editor (DESIGN.md §12): hard-wrap width, wrap when a draft opens, join wrapped lines on save.
    public var wrapWidth: Int = 72
    public var wrapOnOpen: Bool = true
    public var joinOnSave: Bool = true
    /// ⌘E opens a draft's text in the app's own Neovim (DESIGN.md §43.4). Off until the person turns it on.
    public var vimEditing: Bool = false
    /// Mac notifications for arriving mail (DESIGN.md §18). Each message notifies once, under the narrowest option
    /// that is on: a reply in a tracked thread, a reply in any thread, any new email.
    public var notifyTrackedReplies: Bool = true
    /// A tracked reply's notification waits for its message summary (shown in it) or for the summary to fail; at
    /// most 20 minutes. Only while automatic message summaries are on.
    public var notifyTrackedAfterSummary: Bool = true
    public var notifyThreadReplies: Bool = false
    public var notifyAllMail: Bool = false
    /// Versions kept per draft (DESIGN.md §39): the oldest goes when a new one passes the limit.
    public var keepVersions: Int = 50

    public static let defaults = AppSettings(
        dataFolderPath: "~/MossEmail",
        replyWindow: .nextBusinessDay,
        fetchForegroundSeconds: 20,
        fetchBackgroundSeconds: 60
    )

    enum Key {
        static let dataFolderPath = "dataFolderPath"
        static let replyWindow = "replyWindow"
        static let fetchForegroundSeconds = "fetchForegroundSeconds"
        static let fetchBackgroundSeconds = "fetchBackgroundSeconds"
        static let wrapWidth = "wrapWidth"
        static let wrapOnOpen = "wrapOnOpen"
        static let joinOnSave = "joinOnSave"
        static let vimEditing = "vimEditing"
        static let notifyTrackedReplies = "notifyTrackedReplies"
        static let notifyThreadReplies = "notifyThreadReplies"
        static let notifyTrackedAfterSummary = "notifyTrackedAfterSummary"
        static let notifyAllMail = "notifyAllMail"
        static let keepVersions = "keepVersions"
    }

    /// The app reads its own domain through `.standard` (a suite named after the app's own bundle id is refused);
    /// the CLI and tests read the app's domain as a suite.
    public static var store: UserDefaults? {
        // A preview of a copied folder (`-previewOnly`) keeps its settings in its own domain: a test build with
        // another bundle id never writes the real app's settings.
        if Bundle.main.bundleIdentifier != domain, UserDefaults.standard.bool(forKey: "previewOnly") { return .standard }
        return Bundle.main.bundleIdentifier == domain ? .standard : UserDefaults(suiteName: domain)
    }

    /// Which library is open. The app does this only while nothing is loaded: at launch, or as it quits.
    public static func setDataFolder(_ path: String) { store?.set(path, forKey: Key.dataFolderPath) }

    /// Just this one, for views that only show or hide the Vim button and hint.
    public static var vimEditingOn: Bool { store?.bool(forKey: Key.vimEditing) ?? false }

    public static func load(from store: UserDefaults? = AppSettings.store) -> AppSettings {
        var s = defaults
        guard let store else { return s }
        if let v = store.string(forKey: Key.dataFolderPath), !v.isEmpty { s.dataFolderPath = v }
        if let v = store.string(forKey: Key.replyWindow), let w = ReplyWindow(stored: v) { s.replyWindow = w }
        let fg = store.integer(forKey: Key.fetchForegroundSeconds)
        if fg >= 10 { s.fetchForegroundSeconds = fg }
        let bg = store.integer(forKey: Key.fetchBackgroundSeconds)
        if bg >= 30 { s.fetchBackgroundSeconds = bg }
        let w = store.integer(forKey: Key.wrapWidth)
        if (40...200).contains(w) { s.wrapWidth = w }
        if store.object(forKey: Key.wrapOnOpen) != nil { s.wrapOnOpen = store.bool(forKey: Key.wrapOnOpen) }
        if store.object(forKey: Key.joinOnSave) != nil { s.joinOnSave = store.bool(forKey: Key.joinOnSave) }
        if store.object(forKey: Key.vimEditing) != nil { s.vimEditing = store.bool(forKey: Key.vimEditing) }
        if store.object(forKey: Key.notifyTrackedReplies) != nil { s.notifyTrackedReplies = store.bool(forKey: Key.notifyTrackedReplies) }
        if store.object(forKey: Key.notifyTrackedAfterSummary) != nil { s.notifyTrackedAfterSummary = store.bool(forKey: Key.notifyTrackedAfterSummary) }
        if store.object(forKey: Key.notifyThreadReplies) != nil { s.notifyThreadReplies = store.bool(forKey: Key.notifyThreadReplies) }
        if store.object(forKey: Key.notifyAllMail) != nil { s.notifyAllMail = store.bool(forKey: Key.notifyAllMail) }
        let kv = store.integer(forKey: Key.keepVersions)
        if (5...500).contains(kv) { s.keepVersions = kv }
        return s
    }

    public func save(to store: UserDefaults? = AppSettings.store) {
        guard let store else { return }
        store.set(dataFolderPath, forKey: Key.dataFolderPath)
        store.set(replyWindow.stored, forKey: Key.replyWindow)
        store.set(fetchForegroundSeconds, forKey: Key.fetchForegroundSeconds)
        store.set(fetchBackgroundSeconds, forKey: Key.fetchBackgroundSeconds)
        store.set(wrapWidth, forKey: Key.wrapWidth)
        store.set(wrapOnOpen, forKey: Key.wrapOnOpen)
        store.set(joinOnSave, forKey: Key.joinOnSave)
        store.set(vimEditing, forKey: Key.vimEditing)
        store.set(notifyTrackedReplies, forKey: Key.notifyTrackedReplies)
        store.set(notifyThreadReplies, forKey: Key.notifyThreadReplies)
        store.set(notifyTrackedAfterSummary, forKey: Key.notifyTrackedAfterSummary)
        store.set(notifyAllMail, forKey: Key.notifyAllMail)
        store.set(keepVersions, forKey: Key.keepVersions)
    }

    public var dataFolder: DataFolder { DataFolder(path: dataFolderPath) }
}
