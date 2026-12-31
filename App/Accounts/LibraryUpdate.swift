import AppKit
import MossMailCore
import SwiftUI

/// The library's update as the window shows it (DESIGN.md §45): a page that waits for answers, a step that failed, an
/// agent that repairs it, and the note about an optional step that didn't work.
@MainActor
final class LibraryUpdate: ObservableObject {
    typealias Failure = LibraryUpdater.Failure

    enum Page: Equatable {
        case none
        case working
        /// Names for the accounts that have none.
        case names
        case failed(Failure)
        case repairing(Failure)
    }

    weak var hub: AccountHub?
    @Published private(set) var page = Page.none { didSet { if page != oldValue { AppLog.info("library", "update page: \(logName)") } } }
    /// Optional steps that didn't work, until the person closes the note.
    @Published private(set) var notes: [Failure] = []
    @Published private(set) var busy = false
    /// What the check after a repair still misses.
    @Published private(set) var missing: [String] = []
    @Published private(set) var error: String?
    /// The accounts that need a name, one page each.
    @Published private(set) var forms: [AccountForm] = []
    @Published private(set) var formIndex = 0
    @Published var picker: AgentPicker?

    private var pageNumber = 0
    /// An agent's repair passed the check; said when the window is back.
    private var repaired = false
    private var watch: Timer?

    /// The page lies over the window and takes its keys.
    var covers: Bool { page != .none }
    var form: AccountForm? { forms.indices.contains(formIndex) ? forms[formIndex] : nil }
    var failure: Failure? {
        switch page {
        case .failed(let f), .repairing(let f): return f
        default: return nil
        }
    }

    private var logName: String {
        switch page {
        case .none: return "none"
        case .working: return "working"
        case .names: return "names"
        case .failed(let f): return "step \(f.number) failed"
        case .repairing(let f): return "an agent repairs step \(f.number)"
        }
    }

    private func updater(_ folder: DataFolder) -> LibraryUpdater { LibraryUpdater(folder: folder, appVersion: Diagnostics.version) }

    // MARK: running

    func run(_ folder: DataFolder) {
        // An agent is at work on it: its check decides.
        if case .repairing = page { return }
        page = .working
        let u = updater(folder)
        work { u.run() }
    }

    /// File work off the main thread, one at a time; what comes out decides the page.
    private func work(_ go: @escaping @Sendable () -> LibraryUpdater.Outcome) {
        guard !busy else { return }
        busy = true
        error = nil
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { go() }.value
            busy = false
            show(outcome)
        }
    }

    private func show(_ outcome: LibraryUpdater.Outcome) {
        guard let hub, hub.folder.state.isReady else { clear(); return }
        switch outcome {
        case .ready(let failed):
            notes = failed
            finishRepair()
            page = .none
            hub.updateDone()
            // Its session stays: what it restored, and what to look at.
            if repaired { hub.current.mail.notice = "your library is repaired · what the agent did is in Sessions" }
            repaired = false
        case .page(let number, _):
            finishRepair()
            pageNumber = number
            // The mail is loaded behind the page, and new mail keeps coming in.
            hub.updateDone()
            let used = hub.models.compactMap { $0.mail.account?.color }
            var taken = used
            forms = LibraryAccounts(hub.dataFolder, order: hub.order).active.filter { !$0.isNamed }.map { a in
                let f = AccountForm(a, color: a.color ?? AccountColor.free(taken))
                taken.append(f.color)
                return f
            }
            formIndex = 0
            page = forms.isEmpty ? .none : .names
        case .failed(let f):
            if case .repairing = page { page = .repairing(f); return }
            page = .failed(f)
            // A newer version may have the fix already.
            Updates.shared.lookForFix()
        }
    }

    /// The folder went away.
    func clear() {
        finishRepair()
        page = .none
        notes = []
        forms = []
        error = nil
    }

    // MARK: the names

    func saveNames() {
        guard page == .names, let form, !busy else { return }
        guard form.isComplete else { form.showsMissing = true; return }
        if formIndex + 1 < forms.count { formIndex += 1; return }
        guard let hub else { return }
        let answers = Dictionary(uniqueKeysWithValues: forms.map { ($0.id, $0.answers) })
        let done = forms, u = updater(hub.dataFolder), number = pageNumber
        busy = true
        Task {
            let outcome = await Task.detached(priority: .userInitiated) { u.answer(number, answers) }.value
            busy = false
            // The accounts are loaded already: their records in memory get the answers too, or the next save would undo them.
            if case .failed = outcome {} else { for f in done { hub.model(f.id).map { f.save(to: $0.mail) } } }
            show(outcome)
        }
    }

    // MARK: a step that failed

    func tryAgain() {
        guard let hub, !busy, case .failed = page else { return }
        let u = updater(hub.dataFolder)
        work { u.run(again: true) }
    }

    func askAgent() {
        guard case .failed(let f) = page, f.agentCanHelp, !busy else { return }
        picker = AgentPicker(title: "Repair the library") { [weak self] in self?.repair(f, with: $0) }
    }

    private func repair(_ f: Failure, with choice: AgentChoice) {
        guard let hub, let step = LibraryMigrations.all.first(where: { $0.number == f.number }) else { return }
        let sessions = hub.current.mail.sessions
        sessions.attach(folder: hub.dataFolder)
        if let old = sessions.session(kind: .repair) { sessions.delete(old) }
        do {
            try sessions.start(kind: .repair, choice: choice, title: "Library repair", prompt: Self.prompt(f, step, hub.dataFolder.path))
            missing = []
            error = nil
            page = .repairing(f)
            watchRepair()
        } catch { self.error = "The agent didn't start: \(error)" }
    }

    static func prompt(_ f: Failure, _ step: LibraryMigration, _ library: String) -> String {
        """
        MOSS Mail, a Mac mail app, could not update its library (a folder of files) at \(library). Repair it with me.

        The step that stopped: \(f.title) (number \(f.number))
        The reason: \(f.why)
        \(f.restored ? "The app put everything back as it was before." : "Putting it back failed as well. The old files are in \(library)/migrations/\(f.number)/old.")

        What this step has to reach:

        \(step.guide)

        How to work:
        1. Look first, and change nothing. Then tell me in a few plain sentences what you found and what you would change, and ask me.
        2. After my yes, and before you change, add or delete a file: `./library-repair keep \(f.number) <path in the library>`. It keeps the old one, so that all of it can be undone.
        3. Change only what this step needs. Never touch `threads/`, `drafts/` or `index.sqlite` unless the step above is about them.
        4. Never open or print anything in an `auth/` or `clients/` folder: those are sign-ins.
        5. At the end run `./library-repair check \(f.number)`. It says what is still missing. The app does the same check by itself and opens when everything is right.
        """
    }

    /// While an agent works: once it has changed something and waits, the app checks.
    private func watchRepair() {
        watch?.invalidate()
        watch = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let hub = self.hub, case .repairing(let f) = self.page, !self.busy else { return }
                hub.current.mail.sessions.refreshLive()
                self.objectWillChange.send()
                guard let s = self.repairSession, !self.updater(hub.dataFolder).agentChanged(f.number).isEmpty else { return }
                Task {
                    guard await Task.detached(priority: .utility, operation: { AgentSessions.waits(s) }).value else { return }
                    self.check(asked: false)
                }
            }
        }
        watch?.tolerance = 1
    }

    var agentChangedSomething: Bool {
        guard let hub, case .repairing(let f) = page else { return false }
        return !updater(hub.dataFolder).agentChanged(f.number).isEmpty
    }

    var repairSession: AgentSessionRecord? { hub?.current.mail.sessions.session(kind: .repair) }

    func check(asked: Bool = true) {
        guard let hub, case .repairing(let f) = page, !busy else { return }
        let u = updater(hub.dataFolder)
        busy = true
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { try u.checkRepair(f.number) } }.value
            busy = false
            switch r {
            case .success(let left) where left.isEmpty:
                repaired = true
                work { u.run(again: true) }
            case .success(let left): missing = left
            case .failure(let e): if asked { missing = ["\(e)"] }
            }
        }
    }

    /// Back to the page: what the agent changed is put back.
    func stopAgent() {
        guard let hub, case .repairing(let f) = page, !busy else { return }
        finishRepair()
        if let s = repairSession { hub.current.mail.sessions.delete(s) }
        do { try updater(hub.dataFolder).undoAgent(f.number) } catch { self.error = "Not everything could be put back: \(error)" }
        page = f.optional ? .none : .failed(f)
    }

    private func finishRepair() {
        watch?.invalidate()
        watch = nil
        missing = []
    }

    // MARK: the note about an optional step

    func tryNoteAgain() {
        guard let hub, let f = notes.first, !busy else { return }
        let u = updater(hub.dataFolder)
        busy = true
        Task {
            let worked = await Task.detached(priority: .userInitiated) { u.tryAgain(f.number) }.value
            busy = false
            notes = u.openFailures()
            hub.models.forEach { $0.mail.readAccountAgain() }
            hub.current.mail.notice = worked ? "that part of the update worked now" : "it didn't work this time either"
        }
    }

    /// The same repair as for a required step; the page is only there while the agent works.
    func askAgentAboutNote() {
        guard let hub, let f = notes.first, f.agentCanHelp, !busy else { return }
        hub.current.agentPicker = AgentPicker(title: "Repair the library") { [weak self] in self?.repair(f, with: $0) }
    }

    func closeNote() { notes = [] }

    // MARK: keys

    func handle(_ e: NSEvent, inText: Bool, inEditor: Bool) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = e.charactersIgnoringModifiers ?? ""
        let isReturn = e.keyCode == 36 || e.keyCode == 76, isEscape = e.keyCode == 53
        // ⌘Q, ⌘W and the menus stay the Mac's.
        if flags.contains(.command) {
            if isReturn, page == .names { saveNames(); return true }
            if chars == "j", case .repairing = page { _ = AgentFocus.toggle(in: NSApp.keyWindow); return true }
            return false
        }
        if let p = picker {
            let r = p.handle(chars: chars, keyCode: e.keyCode, shifted: flags.contains(.shift))
            if r.close { picker = nil }
            if let c = r.start { p.onChoose(c) }
            return true
        }
        // The agent's pane has the keyboard.
        if inEditor { return false }
        switch page {
        case .names:
            if isReturn, !(inText && flags.contains(.shift)) { saveNames(); return true }
            if inText { return false }
            if chars == "h" { hub.map { GuideWindow.open($0.current, "accounts") }; return true }
        case .failed(let f):
            switch chars {
            case "a" where f.agentCanHelp: askAgent()
            case "r": tryAgain()
            case "u": Updates.shared.press()
            case "p": Diagnostics.report()
            default: break
            }
            return true
        case .repairing:
            if isReturn { _ = AgentFocus.toggle(in: NSApp.keyWindow) }
            switch chars {
            case "r": check()
            case "p": Diagnostics.report()
            default: break
            }
            return true
        case .working, .none: return !isEscape
        }
        return false
    }
}

/// The name, description and colour of an account: in the setup, on the update's page and in Settings.
@MainActor
final class AccountForm: ObservableObject {
    let id: String
    let email: String
    @Published var name: String
    @Published var about: String
    @Published var color: AccountColor
    /// Continue was pressed with something empty.
    @Published var showsMissing = false

    static let suggestions = ["Work", "Personal", "Family", "School"]
    static let example = "For example: doctor, bank and family. No shopping and no newsletters."

    init(_ a: AccountRecord, color: AccountColor) {
        id = a.id
        email = a.email
        name = a.name ?? ""
        about = a.description ?? ""
        self.color = color
    }

    private static func clean(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isComplete: Bool { !Self.clean(name).isEmpty && !Self.clean(about).isEmpty }
    var answers: [String: String] { ["name": Self.clean(name), "description": Self.clean(about), "color": color.rawValue] }
    /// The tile's letter while the name is typed.
    var letter: String { String((Self.clean(name).isEmpty ? email : Self.clean(name)).prefix(1)).uppercased() }

    func save(to mail: MailController) {
        guard var a = mail.account, a.id == id else { return }
        a.name = Self.clean(name)
        a.description = Self.clean(about)
        a.color = color
        do { try mail.saveAccount(a) } catch { mail.failed("account", "not saved: \(error)") }
    }
}
