import AppKit
import SwiftUI

/// The two looks of the app (DESIGN.md §41): Mail, a normal Mac mail app driven by buttons, menus and the mouse
/// (every key still works), and Terminal, the original keyboard-first look.
enum AppLook: String, CaseIterable {
    case mail, terminal

    var title: String { self == .mail ? "Mail" : "Terminal" }
}

/// Light, Dark or the Mac's own setting, for the Mail look. The Terminal look is always dark.
enum AppAppearance: String, CaseIterable {
    case automatic, light, dark

    var title: String { rawValue.capitalized }

    var nsAppearance: NSAppearance? {
        switch self {
        case .automatic: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// How the window looks. Stored in the app's defaults; a launch argument (`-look mail`) overrides for a run.
@MainActor
final class LookPrefs: ObservableObject {
    private let defaults = UserDefaults.standard

    /// nil until the person picks one on the first launch with this setting.
    @Published var look: AppLook? {
        didSet { if look != oldValue { defaults.set(look?.rawValue, forKey: Keys.look); onChange?() } }
    }
    @Published var appearance: AppAppearance {
        didSet { if appearance != oldValue { defaults.set(appearance.rawValue, forKey: Keys.appearance); onChange?() } }
    }
    /// The topic list beside the open thread (⌃⌘S). Off: the list and the thread take turns, like Gmail.
    @Published var showList: Bool {
        didSet { defaults.set(showList, forKey: Keys.showList) }
    }
    /// 2:tracked grouped by status instead of by time (only there, never on the Inbox).
    @Published var trackedByStatus: Bool {
        didSet { defaults.set(trackedByStatus, forKey: Keys.trackedByStatus) }
    }
    /// The list of 2:tracked is in groups now. Only the Mail look has them.
    var groupsTracked: Bool { look == .mail && trackedByStatus }
    /// With the list beside the thread, the side without the keys fades a little (Settings → General). It shows only
    /// while `keyboardActive`: with the mouse both sides take clicks, so neither looks inactive.
    @Published var dimInactiveSide: Bool {
        didSet { defaults.set(dimInactiveSide, forKey: Keys.dimInactiveSide) }
    }
    /// The last thing done in the main window was a key the app used (true) or a click (false). Set only when it
    /// changes: every set of a @Published value redraws the views that read it.
    @Published private(set) var keyboardActive = false

    func noteInput(keys: Bool) {
        if keyboardActive != keys { keyboardActive = keys }
    }

    /// The widest side pane open beside a thread or draft (the agent session 480, Help me write 360), 0 for none.
    /// In a narrow window the topic list steps aside while one is open (MailWorkspace).
    @Published private(set) var sidePaneWidth: CGFloat = 0
    private var sidePanes: [String: CGFloat] = [:]

    /// `owner` names the view showing the pane ("thread:<id>"), so one view closing never hides another's.
    func noteSidePane(_ owner: String, width: CGFloat?) {
        sidePanes[owner] = width
        let w = sidePanes.values.max() ?? 0
        if sidePaneWidth != w { sidePaneWidth = w }
    }

    /// Check boxes on every row (they also show while any row is selected).
    @Published var selecting = false
    /// Where the window's traffic lights end (window points from the left), measured from the zoom button after
    /// the look is applied: their size and spacing differ between macOS versions. 0 in full screen (hidden).
    @Published var trafficLightsEnd: CGFloat = 76

    /// The window applies the look and appearance when they change.
    var onChange: (() -> Void)?

    enum Keys {
        static let look = "look"
        static let appearance = "appearance"
        static let showList = "mailShowList"
        static let trackedByStatus = "trackedByStatus"
        static let dimInactiveSide = "dimInactiveSide"
    }

    init() {
        look = defaults.string(forKey: Keys.look).flatMap(AppLook.init(rawValue:))
        appearance = defaults.string(forKey: Keys.appearance).flatMap(AppAppearance.init(rawValue:)) ?? .automatic
        showList = defaults.object(forKey: Keys.showList) == nil ? true : defaults.bool(forKey: Keys.showList)
        trackedByStatus = defaults.bool(forKey: Keys.trackedByStatus)
        dimInactiveSide = defaults.object(forKey: Keys.dimInactiveSide) == nil ? true : defaults.bool(forKey: Keys.dimInactiveSide)
    }

    /// The library's settings were loaded after the start (its disk came back).
    func reload() {
        let now = LookPrefs()
        look = now.look
        appearance = now.appearance
        showList = now.showList
        trackedByStatus = now.trackedByStatus
        dimInactiveSide = now.dimInactiveSide
    }

    /// The look in use: the Mail look until one is picked (the picker shows on top of it).
    var current: AppLook { look ?? .mail }
    var isMail: Bool { current == .mail }
}

#if DEBUG
/// Test arguments for Mail look screenshots (`scripts/preview-shot.sh`), one function per area, each in its area's
/// file. They run once, 1.5 s after mail is ready, and only with `-previewOnly`.
@MainActor
enum MailPreviewHooks {
    static func runAll(_ model: AppModel) {
        thread(model)
        compose(model)
        overlays(model)
        settings(model)
        setup(model)
    }
}
#endif
