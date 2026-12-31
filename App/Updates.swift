import AppKit
import MossMailCore
import Sparkle
import SwiftUI

// Updates (DESIGN.md §43.8). Sparkle checks the feed, downloads, verifies and installs; this is the app's own face for
// it, in Settings → General, the menus and the title bar, instead of Sparkle's windows. With automatic updates on, a
// downloaded update installs at a quiet moment. A build without a feed address (scripts/install.sh) never updates.

@MainActor
final class Updates: NSObject, ObservableObject {
    static let shared = Updates()

    enum Phase: Equatable {
        case idle, checking
        /// Asked, and nothing is newer.
        case current
        case found(String)
        case downloading(String, Double?)
        case preparing(String)
        /// Downloaded and checked: it installs at a quiet moment, at quit, or now if asked.
        case ready(String)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle {
        didSet {
            switch (oldValue, phase) {
            case (.downloading, .downloading), (.failed, .failed), (.idle, .idle): break
            default: if phase != oldValue { AppLog.info("update", line) }
            }
        }
    }
    @Published private(set) var automatic = true
    @Published private(set) var lastCheck: Date?

    /// What a found version brings (Markdown, from the signed feed).
    private(set) var notes: (version: String, text: String)?

    /// No window is open, nothing waits to be sent, no agent works (set by the app delegate).
    var isQuiet: () -> Bool = { false }

    /// This build has a feed address.
    let available: Bool
    /// `testUpdates`: a made-up mailbox's copy that really updates, from a feed on this Mac.
    private let pretends = UserDefaults.standard.bool(forKey: "previewOnly") && !UserDefaults.standard.bool(forKey: "testUpdates")
    private var updater: SPUUpdater?
    private var answer: ((SPUUserUpdateChoice) -> Void)?
    private var install: (() -> Void)?
    private var version = ""
    private var expected: UInt64 = 0
    private var received: UInt64 = 0
    /// The person pressed Restart to Update while there was still a step to do.
    private var restartWanted = false
    private var quietTimer: Timer?

    private override init() {
        let info = Bundle.main.infoDictionary
        available = !(info?["SUFeedURL"] as? String ?? "").isEmpty && !(info?["SUPublicEDKey"] as? String ?? "").isEmpty
            || UserDefaults.standard.string(forKey: "updatePhase") != nil
        super.init()
        if let p = UserDefaults.standard.string(forKey: "updatePhase") { phase = Self.drawn(p) }
    }

    /// Called a moment after launch, and by the first check if that comes sooner.
    func start() {
        guard available, !pretends, updater == nil else { return }
        let u = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: self, delegate: self)
        do {
            try u.start()
            updater = u
            automatic = u.automaticallyChecksForUpdates
            lastCheck = u.lastUpdateCheckDate
        } catch {
            phase = .failed(error.localizedDescription)
            AppLog.shared.write(.error, "update", "the updater didn't start: \(error.localizedDescription)")
        }
    }

    /// `u`: the next step, whatever it is.
    func press() {
        guard available else { return }
        start()
        switch phase {
        case .idle, .current, .failed:
            guard let updater, updater.canCheckForUpdates else { return }
            phase = .checking
            updater.checkForUpdates()
        case .found(let v):
            phase = .downloading(v, nil)
            reply(.install)
        case .ready: restart()
        case .checking, .downloading, .preparing, .installing: break
        }
    }

    /// The library couldn't be updated: a newer version may have the fix.
    func lookForFix() {
        switch phase {
        case .idle, .current, .failed: press()
        default: break
        }
    }

    func setAutomatic(_ on: Bool) {
        start()
        automatic = on
        updater?.automaticallyChecksForUpdates = on
        updater?.automaticallyDownloadsUpdates = on
    }

    private func reply(_ choice: SPUUserUpdateChoice) {
        let a = answer
        answer = nil
        a?(choice)
    }

    private func restart(quietly: Bool = false) {
        guard case .ready(let v) = phase else { return }
        // The new copy opens as this one was: with its window, or only in the menu bar.
        if quietly { UserDefaults.standard.set(Date(), forKey: Self.quietKey) }
        AppLog.shared.write(.info, "update", "installing \(v)\(quietly ? " at a quiet moment" : "")")
        phase = .installing(v)
        if let install { install() } else { restartWanted = true; reply(.install) }
    }

    // MARK: the quiet moment

    /// Asked only while an update waits: once a minute, and twice in a row so a window just closed isn't enough.
    private func waitForQuiet() {
        guard quietTimer == nil, automatic else { return }
        var quiet = 0
        let every = max(2, UserDefaults.standard.object(forKey: "updateQuietSeconds") as? Double ?? 60)
        let t = Timer(timeInterval: every, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, case .ready = self.phase, self.automatic else {
                    timer.invalidate()
                    self?.quietTimer = nil
                    return
                }
                quiet = self.isQuiet() ? quiet + 1 : 0
                if quiet >= 2 { self.restart(quietly: true) }
            }
        }
        t.tolerance = every / 4
        RunLoop.main.add(t, forMode: .common)
        quietTimer = t
    }

    private static let quietKey = "updateRestartedQuietly"
    /// This launch follows an update at a quiet moment: no window opens. Read once.
    static func restartedQuietly() -> Bool {
        let at = UserDefaults.standard.object(forKey: quietKey) as? Date
        UserDefaults.standard.removeObject(forKey: quietKey)
        return at.map { abs($0.timeIntervalSinceNow) < 300 } ?? false
    }

    // MARK: words

    /// The state in one line, without a full stop.
    var line: String {
        switch phase {
        case .idle: return lastCheck.map { "Checked \(Self.when($0))" } ?? "Not checked yet"
        case .checking: return "Checking…"
        case .current: return "This is the latest version"
        case .found(let v): return "\(v) is available"
        case .downloading(let v, let part): return "Downloading \(v)" + (part.map { " · \(Int($0 * 100))%" } ?? "…")
        case .preparing(let v): return "Getting \(v) ready…"
        case .ready(let v): return automatic ? "\(v) is ready · it installs by itself while no window is open" : "\(v) is ready"
        case .installing(let v): return "Restarting into \(v)…"
        case .failed(let why): return why
        }
    }

    /// What `u` does now; nil while it works.
    var action: String? {
        switch phase {
        case .idle, .current, .failed: return "Check for Updates"
        case .found(let v): return "Download \(v)"
        case .ready: return "Restart to Update"
        case .checking, .downloading, .preparing, .installing: return nil
        }
    }

    var readyVersion: String? { if case .ready(let v) = phase { return v } else { return nil } }

    static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?" }

    private static func when(_ d: Date) -> String {
        let f = RelativeDateTimeFormatter()
        return Date().timeIntervalSince(d) < 60 ? "just now" : f.localizedString(for: d, relativeTo: Date())
    }

    /// `-updatePhase ready` draws a state without an updater (screenshots).
    private static func drawn(_ s: String) -> Phase {
        switch s {
        case "checking": return .checking
        case "current": return .current
        case "found": return .found("1.0.1")
        case "downloading": return .downloading("1.0.1", 0.43)
        case "ready": return .ready("1.0.1")
        case "failed": return .failed("The update feed can't be reached. Check the internet connection and try again")
        default: return .idle
        }
    }
}

// MARK: Sparkle asks, the app answers

extension Updates: SPUUserDriver {
    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) { phase = .checking }

    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        guard !item.isInformationOnlyUpdate else { reply(.dismiss); return }
        note(item)
        answer = reply
        if state.stage == .notDownloaded {
            // The person asked, so the download starts; one found by a check in the background waits for them.
            if state.userInitiated { phase = .downloading(version, nil); self.reply(.install) } else { phase = .found(version) }
        } else {
            phase = .ready(version)
            waitForQuiet()
        }
    }

    private func note(_ item: SUAppcastItem) {
        version = item.displayVersionString
        notes = item.itemDescription.map { (version, $0) }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let reason = ((error as NSError).userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.int32Value
        if reason == SPUNoUpdateFoundReason.systemIsTooOld.rawValue {
            phase = .failed("A newer MOSS Mail needs a newer macOS")
        } else { phase = .current }
        lastCheck = Date()
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        let e = error as NSError
        phase = .failed(e.localizedDescription)
        // Sparkle's own reason is one level down.
        let under = (e.userInfo[NSUnderlyingErrorKey] as? NSError)?.localizedDescription
        AppLog.shared.write(.error, "update", "\(e.localizedDescription) (\(e.code))" + (under.map { " · \($0)" } ?? ""))
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        expected = 0
        received = 0
        phase = .downloading(version, nil)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) { expected = expectedContentLength }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        received += length
        guard expected > 0 else { return }
        // In whole percents: the data comes in thousands of pieces.
        let part = (Double(min(received, expected)) / Double(expected) * 100).rounded(.down) / 100
        if phase != .downloading(version, part) { phase = .downloading(version, part) }
    }

    func showDownloadDidStartExtractingUpdate() { phase = .preparing(version) }
    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        if restartWanted { restartWanted = false; reply(.install); return }
        answer = reply
        phase = .ready(version)
        waitForQuiet()
    }

    /// The app is about to quit for the update. If the quit is called off (an agent's unsent text), the update stays
    /// ready and `u` tries again.
    func showInstallingUpdate(withApplicationTerminated applicationTerminated: Bool, retryTerminatingApplication: @escaping () -> Void) {
        guard !applicationTerminated else { return }
        install = retryTerminatingApplication
        phase = .ready(version)
    }

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement() }

    func dismissUpdateInstallation() {
        answer = nil
        restartWanted = false
        switch phase {
        case .current, .failed, .idle: break
        case .ready where install != nil: break
        default: phase = .idle
        }
    }
}

extension Updates: SPUUpdaterDelegate {
    /// Downloaded by itself and verified. Sparkle installs it at quit; the app does it sooner, at a quiet moment.
    func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        note(item)
        install = immediateInstallHandler
        phase = .ready(version)
        AppLog.shared.write(.info, "update", "\(version) downloaded, waiting for a quiet moment")
        waitForQuiet()
        return true
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        lastCheck = updater.lastUpdateCheckDate
        guard let e = error as NSError?, e.code != Int(SUError.noUpdateError.rawValue) else {
            AppLog.info("update", "looked for a new version" + (error == nil ? "" : ": nothing newer"))
            return
        }
        AppLog.shared.write(.warn, "update", "check: \(e.localizedDescription) (\(e.code))")
    }
}

// MARK: Mail look

/// Settings → General → Updates.
struct MSUpdateRows: View {
    @ObservedObject private var updates = Updates.shared
    @EnvironmentObject private var model: AppModel

    var body: some View {
        SGroup("Updates") {
            SRow("MOSS Mail \(Updates.current)", sub: updates.available ? updates.line : "Built on this Mac, so it doesn't update itself", subColor: color) {
                MButton("What's New", kind: .ghost) { GuideWindow.openWhatsNew(model) }
                if updates.available {
                    if let action = updates.action {
                        MButton(action, icon: updates.readyVersion == nil ? nil : "arrow.clockwise", kind: updates.readyVersion == nil ? .normal : .primary,
                                help: "\(action) (u)", key: "u") { updates.press() }
                    } else { MSSpinner(size: 14) }
                }
            }
            if updates.available {
                SRow("Update automatically", sub: "Downloads a new version and installs it while no window is open and no agent is working") {
                    MSSwitch(updates.automatic, label: "Update automatically (a)") { updates.setAutomatic($0) }
                }
            }
        }
        .animation(MS.quick, value: updates.phase)
        .onAppear { updates.start() }
    }

    private var color: Color {
        switch updates.phase {
        case .failed: return MS.danger
        case .current: return MS.ok
        default: return updates.readyVersion == nil ? MS.muted : MS.accent
        }
    }
}

/// The menu bar menu's row, in the look's own item: check, or restart into a ready update.
struct UpdateMenuItem<Item: View>: View {
    @ObservedObject private var updates = Updates.shared
    @ViewBuilder let item: (String) -> Item

    var body: some View {
        if updates.available { item(updates.readyVersion.map { "Restart to Update to \($0)" } ?? "Check for Updates…") }
    }
}

/// In the title bar while an update waits: a click restarts into it.
struct UpdatePill: View {
    @ObservedObject private var updates = Updates.shared

    var body: some View {
        if let v = updates.readyVersion {
            Button { updates.press() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.down.circle.fill").font(MS.font(11, .semibold))
                    Text("Update").font(MS.font(12, .semibold))
                }
                .foregroundStyle(MS.accent).padding(.horizontal, 9).frame(height: 24)
                .background(Capsule().fill(MS.selBg))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain).fixedSize()
            .help("MOSS Mail \(v) is ready · click to restart into it")
            .transition(.scale(scale: 0.9).combined(with: .opacity))
        }
    }
}
