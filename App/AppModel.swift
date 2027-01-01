import AppKit
import Combine
import MossMailCore
import SwiftUI

/// The app's state: which screen is shown, overlays, settings, and the key map (DESIGN.md §7).
@MainActor
final class AppModel: ObservableObject {
    enum Screen: Equatable {
        case tab(Int)
        case settings(returnTo: Int)
        case thread(String, returnTo: Int)
        /// A draft; closing it goes back to the thread it answers (if opened there) or the tab.
        case draft(String, returnTo: Int, thread: String?)
    }

    /// "Send this email?" (DESIGN.md §6.4, §23.4).
    struct SendConfirm {
        var record: DraftRecord
        var body: String
        /// The thread already has a tracking label before this send.
        var tracked: Bool
        var requestedBy: String?
        /// The tracking label on this email (`⇧L`): after sending, the thread is tracked (true) or not (false).
        /// Starts on for a thread already tracked, otherwise from Settings → Track every email I send.
        var track = false
        /// "Done" or "Cancelled" when the thread is finished (it stays finished when sent with the label on).
        var finished: String?
        /// An agent's request (`mossmail send`): the whole email is shown for review. A send you started in the
        /// app gets the short confirm.
        var full: Bool { requestedBy != nil }
        /// Thread subject, the quoted message, attachment sizes: for the full review.
        var threadSubject: String?
        var quoted: StoredMessage?
        var attachments: [(name: String, bytes: Int64)] = []
        /// Change Account is open, with this row under the cursor (AccountSending.swift).
        var picking: Int?
    }
    /// Scrolls the full send review's body.
    let reviewScroller = ScrollDriver()
    /// Send review: the body as plain text (default) or as the recipients' mail app draws it (`h`).
    @Published var reviewAsSent = false

    enum SettingsTab: Int, CaseIterable {
        // The app's settings, the accounts, then those of the account on screen (DESIGN.md §46).
        case general, sessions, editor, integrations, diagnostics, accounts, account, notifications, signatures, mailFilters, agentAccess

        /// Belongs to one account rather than to the app.
        var isAccount: Bool { rawValue >= Self.account.rawValue }

        var title: String {
            switch self {
            case .general: return "General"
            case .accounts: return "Accounts"
            case .account: return "Account"
            case .agentAccess: return "Agent access"
            case .sessions: return "Sessions"
            case .editor: return "Editor"
            case .notifications: return "Notifications"
            case .mailFilters: return "Mail filters"
            case .integrations: return "Integrations"
            case .diagnostics: return "Diagnostics"
            case .signatures: return "Signatures"
            }
        }
    }

    /// Rows of Settings → General, in keyboard order.
    enum GeneralRow: Int, CaseIterable { case dataFolder, look, replyWindow, fetchInterval, menuBar, openAtLogin, updates }

    static let tabNames = ["inbox", "tracked", "waiting", "drafts", "sent", "all", "sessions", "search", "finished"]
    /// 9:finished shows Done or Cancelled (`v` switches).
    @Published var finishedKind: TrackStatus = .done

    @Published var screen: Screen = .tab(1) {
        didSet {
            guard screen != oldValue else { return }
            AppLog.info("screen", screen.logName)
            searchIsBack()
            hub.all.tabMoved(self)
        }
    }
    @Published var showHelp = false
    /// The help page's search and key lookup (DESIGN.md §40).
    let help = HelpState()
    /// The new-session picker (agent, model, effort), open before any new agent session starts.
    @Published var agentPicker: AgentPicker?
    @Published var settingsTab: SettingsTab = .general
    @Published var generalRow: GeneralRow = .dataFolder
    /// Settings → Accounts in the Terminal look: the row the keys are on, and the name or description being changed.
    @Published var accountsRow = 0
    @Published var accountEdit: AccountEdit?
    /// Settings → Notifications: 0 tracked replies, 1 wait for the summary, 2 replies in any thread, 3 every email.
    @Published var notificationsRow = 0
    /// Rows of Settings → Editor and Settings → Sessions, in keyboard order.
    enum EditorRow: Int, CaseIterable { case lineWidth, keepVersions, vim, wrapOnOpen, joinOnSave }
    enum SessionsRow: Int, CaseIterable { case newSessions, summaryAgent, topicSummaries, messageSummaries, threadSessions }
    @Published var editorRow: EditorRow = .lineWidth
    /// Settings → Integrations: 0 the CLI, then one row per agent (AgentSkillInstall.targets).
    @Published var integrationsRow = 0
    @Published var integrationsRevision = 0
    @Published var integrationError: String?

    // Settings → Account → Tracking labels (tracking, done, cancelled).
    /// The names being edited; empty while they match the account.
    @Published var labelDraft: [String] = []
    @Published var labelRow = 0
    @Published var labelEditing = false
    // Settings → Signatures (the account's): rows 0 insert toggle, 1 share toggle, then one per signature.
    @Published var signatures = SignatureSettings()
    @Published var signaturesRow = 0
    enum SignatureField { case name, text }
    @Published var signatureEditing: SignatureField?
    @Published var signatureDeleteArmed = false
    private var labelEditStart = ""
    /// What a running apply / migrate is doing.
    @Published var labelBusy: String?

    var currentLabelNames: [String] {
        guard let a = mail.account else { return ["tracked", "tracked-done", "tracked-cancelled"] }
        return [a.mossLabelName, a.doneName, a.cancelledName]
    }
    var labelNames: [String] { labelDraft.isEmpty ? currentLabelNames : labelDraft }
    var labelsChanged: Bool { !labelDraft.isEmpty && labelDraft != currentLabelNames }
    /// Why the edited names can't be used, or nil.
    var labelProblem: String? {
        let n = labelNames.map { $0.trimmingCharacters(in: .whitespaces) }
        if n.contains(where: \.isEmpty) { return "a label needs a name" }
        if Set(n.map { $0.lowercased() }).count < 3 { return "the three labels need different names" }
        let system = ["inbox", "sent", "draft", "drafts", "spam", "trash", "starred", "important", "unread", "chat"]
        if let s = n.first(where: { system.contains($0.lowercased()) }) { return "\(s) is a Gmail system label" }
        return nil
    }

    var signatureStore: MailStore? {
        guard let a = mail.account, mail.folder.state.isReady else { return nil }
        return MailStore(folder: mail.dataFolder, accountId: a.id)
    }

    func loadSignatures() {
        signatures = signatureStore?.loadSignatures() ?? SignatureSettings()
        signaturesRow = min(signaturesRow, signatures.signatures.count + 1)
    }

    func saveSignatures() {
        do { try signatureStore?.saveSignatures(signatures) } catch { mail.failed("settings", "signatures: \(error)") }
        signatures = signatureStore?.loadSignatures() ?? signatures
    }

    /// The signature row picked, if a signature row.
    var signatureIndex: Int? {
        let i = signaturesRow - 2
        return signatures.signatures.indices.contains(i) ? i : nil
    }

    private func handleSignatures(chars: String, isReturn: Bool) {
        guard mail.account != nil else { return }
        let armed = signatureDeleteArmed
        signatureDeleteArmed = false
        switch chars {
        case "j": signaturesRow = min(signatures.signatures.count + 1, signaturesRow + 1)
        case "k": signaturesRow = max(0, signaturesRow - 1)
        case "a":
            signatures.signatures.append(Signature(name: "Signature \(signatures.signatures.count + 1)", text: ""))
            saveSignatures()
            signaturesRow = signatures.signatures.count + 1
            signatureEditing = .name
        case "r": if signatureIndex != nil { signatureEditing = .name }
        case "x":
            guard let i = signatureIndex else { break }
            if armed {
                let name = signatures.signatures[i].name
                signatures.signatures.remove(at: i)
                saveSignatures()
                signaturesRow = min(signaturesRow, signatures.signatures.count + 1)
                mail.notice = "signature removed · \(name)"
            } else {
                signatureDeleteArmed = true
                mail.notice = "press x again to remove \(signatures.signatures[i].name)"
            }
        case " ":
            switch signaturesRow {
            case 0: signatures.insertInNewDrafts.toggle(); saveSignatures()
            case 1: signatures.shareWithAgents.toggle(); saveSignatures()
            default:
                if let i = signatureIndex { signatures.defaultId = signatures.signatures[i].id; saveSignatures(); mail.notice = "default signature · \(signatures.signatures[i].name)" }
            }
        default:
            guard isReturn else { break }
            switch signaturesRow {
            case 0: signatures.insertInNewDrafts.toggle(); saveSignatures()
            case 1: signatures.shareWithAgents.toggle(); saveSignatures()
            default: if signatureIndex != nil { signatureEditing = .text }
            }
        }
    }

    /// Leaves the name or text field; what was typed is kept and saved.
    func endSignatureEdit() {
        signatureEditing = nil
        NSApp.keyWindow?.makeFirstResponder(nil)
        saveSignatures()
    }

    /// A new draft's body: the default signature when Settings → Signatures says so.
    var newDraftBody: String {
        let s = signatureStore?.loadSignatures() ?? SignatureSettings()
        return s.insertInNewDrafts ? SignatureSettings.draftBody(with: s.defaultSignature) : ""
    }

    private func beginLabelEdit() {
        guard labelBusy == nil, mail.account != nil else { return }
        if labelDraft.isEmpty { labelDraft = currentLabelNames }
        labelEditStart = labelDraft[labelRow]
        labelEditing = true
    }

    private func endLabelEdit(keep: Bool) {
        if !keep, labelDraft.indices.contains(labelRow) { labelDraft[labelRow] = labelEditStart }
        labelEditing = false
        NSApp.keyWindow?.makeFirstResponder(nil)
        if labelDraft == currentLabelNames { labelDraft = [] }
    }

    func applyLabels(migrate: Bool) {
        guard labelsChanged, labelBusy == nil else { return }
        if let p = labelProblem { mail.notice = p; return }
        let names = labelDraft.map { $0.trimmingCharacters(in: .whitespaces) }
        labelBusy = migrate ? "migrating" : "applying"
        Task {
            do {
                try await mail.changeTrackingLabels(names, migrate: migrate) { [weak self] step in self?.labelBusy = step }
                labelDraft = []
                mail.notice = migrate ? "tracking labels migrated" : "tracking labels applied as is"
            } catch {
                mail.failed("labels", "tracking labels: \(error)")
            }
            labelBusy = nil
            tracking.refresh()
        }
    }
    @Published var sessionsRow: SessionsRow = .newSessions
    /// Settings → Sessions `x`: asking whether to stop every running thread session (`y` stops them).
    @Published var stopAllArmed = false
    /// `t` and `d` on a tracked thread (DESIGN.md §26).
    @Published var statusPicker: StatusPicker?
    @Published var deferPicker: DeferPicker?
    @Published var lastError: String?
    @Published private(set) var settings: AppSettings
    @Published var imagePreview: InlineImagePreview?
    @Published var threadVM: ThreadViewModel? {
        didSet { imagePreview = nil }
    }
    /// Mail look: the selected row's thread, shown in full beside the list while the list has the keys
    /// (DESIGN.md §41). `o` / a click hands this same model to `threadVM`; esc hands it back.
    private(set) var peekVM: ThreadViewModel? {
        get { peek.vm }
        set { peek.vm = newValue }
    }
    /// The thread whose peek is being read: the one shown stays until it comes (MailWorkspace.detail).
    private(set) var peekLoading: String? {
        get { peek.loading }
        set { peek.loading = newValue }
    }
    /// Where those two live: apart from the model, so loading the next thread while j/k moves redraws only the
    /// right side (MailWorkspace watches it), not every view that watches the model.
    let peek = PeekState()
    private var peekTask: Task<Void, Never>?
    /// When the cursor last asked for a thread beside the list, in any account: a move soon after it is a held j/k.
    private static var peekMovedAt = Date.distantPast
    private var peekRowDate: Date?
    private var peekQueued = false
    /// Counts `openThread` calls: a click in the list that opened a row is not also a click that leaves the thread.
    private(set) var openCount = 0
    @Published var compose: ComposeModel?
    @Published var confirm: SendConfirm?
    @Published var deleteDraft: DraftRecord?
    /// `4:drafts` in display order (sections, then topics, newest first): `draftsRow` indexes it.
    @Published private(set) var draftList: [DraftRecord] = []
    @Published private(set) var draftSections: [DraftSection] = []
    /// `⌘O` in a draft: the topic's drafts (or the new emails) to load, preview or delete (DESIGN.md §39).
    @Published var draftPicker: DraftPickerState?
    /// `⌘Y` in a draft (or `y` in an agent's send review, read-only): the draft's versions.
    @Published var versionsView: VersionsState?
    @Published private(set) var sentList: [SentRecord] = []
    @Published var draftsRow = 0
    /// `g` was pressed; the next key picks a mailbox.
    @Published var goPending = false
    /// `z` was pressed: `z` `t` `b` next place the selected row (DESIGN.md §37).
    @Published var zPending = false
    /// One for the list of all accounts, so that another owner isn't a new command.
    var scrollCommand: ScrollCommand {
        get { hub.inAll ? hub.all.scrollCommand : ownScroll }
        set { if hub.inAll { hub.all.scrollCommand = newValue } else { ownScroll = newValue } }
    }
    @Published private var ownScroll = ScrollCommand(place: .center, tick: 0)
    /// `l`: marking related topics (DESIGN.md §31).
    @Published var link: LinkMode?
    /// `o` on a parent topic: its subtopic list, over the tab it was opened from.
    @Published var groupView: GroupViewState? { didSet { if groupView == nil, oldValue != nil { searchIsBack() } } }
    /// Vim is open on a draft (⌘E): it has every key and the rest of the window waits until `:wq` / `:q!`.
    @Published var vimEditing = false
    /// The cursor is in the draft's text (the bottom bar then shows esc, else `i` to go back to it).
    @Published var draftTextFocused = false
    /// A yes/no question in the bar (`y` yes, any other key no).
    @Published var question: Question?
    /// `y` was given to losing an agent's unsent text; the action behind it runs without asking again.
    private static var leavingAgreed = false
    /// The window's look (Mail or Terminal), appearance and the Mail look's layout (DESIGN.md §41).
    let look: LookPrefs
    /// ⌘K: the command list.
    @Published var paletteOpen = false
    /// The list tab to return to from `8:search`.
    var lastListTab = 1
    /// `⌘F` and `/` (DESIGN.md §47). All Accounts has one for all of them.
    var find: PageFind { hub.inAll ? hub.all.find : ownFind }
    let ownFind = PageFind()
    var findQueued = false
    /// This account's place in All Accounts is the one in use, or the one alone; the other one is kept.
    var placeIsAll = false
    var aside: Place?
    var isMoving = false
    /// All mail while linking (LinkFind.swift).
    private(set) lazy var linkResults: MailResults = {
        let r = MailResults { [weak self] in self.map { [$0] } ?? [] }
        r.objectWillChange.sink { [weak self] _ in self?.queueLink() }.store(in: &forwards)
        return r
    }()
    var linkQueued = false
    /// The Search tab.
    var results: MailResults { hub.inAll ? hub.global : ownResults }
    private(set) lazy var ownResults: MailResults = {
        let r = MailResults { [weak self] in self.map { [$0] } ?? [] }
        r.onOpen = { [weak self] _, result in self?.openResult(result) }
        r.onClose = { [weak self] in self?.closedResults() }
        r.objectWillChange.sink { [weak self] _ in self?.queueFind() }.store(in: &forwards)
        return r
    }()

    let dataFolder: DataFolderMonitor
    let mail: MailController
    let send: SendController
    let tracking: TrackingCenter
    let summaries: SummaryCenter
    let groups: GroupCenter
    /// Agent access: the Gmail MCP relay, Google's approvals and today's quota (DESIGN.md §37).
    let agentAccess: AgentAccess
    /// The agent-access step: after a fresh Google sign-in, or `g` in Settings → Agent access.
    @Published var agentStep = false
    /// The setup's Agent tools step, after agent access (AgentTools.swift).
    @Published var toolsStep = false
    /// The setup's name step (AccountSetup.swift).
    var keptNameForm: AccountForm?
    @Published var nameFormShown = false
    /// The sign-out dialog (SignOut.swift).
    @Published var signOutAsk: SignOutAsk?
    private(set) lazy var tools: AgentTools = {
        // `-testTools YES`: a copy with a home folder made for the test really installs them. Its .zshrc has to put
        // $HOME/.local/bin on the PATH, or the command goes into /opt/homebrew/bin of this Mac.
        let t = AgentTools(pretends: mail.previewOnly && !UserDefaults.standard.bool(forKey: "testTools")) { [unowned self] in self.mail.dataFolder }
        t.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        return t
    }()
    private var forwards: Set<AnyCancellable> = []
    unowned let hub: AccountHub
    /// This account is the one in the window (DESIGN.md §46).
    var isOnScreen = false
    var accountId: String? { mail.accountId }
    /// Set by the hub: opens (or brings forward) the main window.
    var openMainWindow: (() -> Void)?
    var isWindowInFront: () -> Bool = { false }

    /// `first`: the one the launch arguments of tests and screenshots are for.
    init(hub: AccountHub, accountId: String?, first: Bool) {
        self.hub = hub
        settings = AppSettings.load()
        look = hub.look
        let folder = hub.folder
        dataFolder = folder
        let mailController = MailController(folder: folder, accountId: accountId, settings: { AppSettings.load() })
        mail = mailController
        send = SendController(mail: mailController)
        tracking = TrackingCenter(mail: mailController)
        mailController.onArrivals = { [weak tracking] in tracking?.notifyArrivals($0) }
        agentAccess = AgentAccess(mail: mailController)
        agentAccess.tracking = tracking
        summaries = SummaryCenter(mail: mailController)
        let groupCenter = GroupCenter(mail: mailController)
        groups = groupCenter
        tracking.groups = groupCenter
        summaries.groups = groupCenter
        tracking.summaries = summaries
        summaries.onMessageSettled = { [weak tracking] in tracking?.refresh() }
        mailController.fold = { [weak groupCenter] rows in groupCenter?.fold(rows) ?? rows }
        mailController.sessions.topicOf = { [weak groupCenter] id in groupCenter?.groupOf[id] }
        // Views that watch only the model (mode badge, tab bar, key hints) read the folder's and the mail state;
        // forward their changes so those views redraw.
        folder.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        mail.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        mail.windowInFront = { [weak self] in self?.isWindowInFront() ?? false }
        send.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        // A send's hold starting or ending (sent: the draft folder is gone; undone or failed: a draft again) changes
        // the drafts: the lists and a thread's draft card follow. After the turn, so the status change is on disk.
        send.$hold.map { $0?.draftId }.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.reloadDrafts() }
        }.store(in: &forwards)
        tracking.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        summaries.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        groups.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        agentAccess.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        agentAccess.present = { [weak self] in
            self?.showMainWindow()
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
        }
        mailController.onAccount = { [weak self] id in self.map { $0.hub.signedIn($0, as: id) } ?? true }
        mailController.trackSent = { [weak hub] in hub?.models.compactMap { $0.mail.account?.trackSent }.first }
        mailController.onSignedIn = { [weak self] in
            guard let self else { return }
            self.agentAccess.reload()
            if !self.agentAccess.signedIn { self.agentStep = true }
            // The rest of the setup, once per account.
            if self.mail.accountState == .filtersStep, !self.isAdding { self.tools.reload(); self.toolsStep = true }
        }
        mail.sessions.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &forwards)
        mail.openDrafts = { [weak self] in self?.openDrafts.map(\.record.draftId) ?? [] }
        mail.holdsCursor = { [weak self] id in
            guard let self else { return false }
            if self.isMoving || self.linkHolds(id) { return true }
            guard self.hub.inAll, self.link == nil else { return false }
            self.hub.all.checkSoon()
            return true
        }
        mail.picked = { [weak self] id in self.map { $0.hub.all.chose(id, in: $0) } }
        mail.rowsGo = { [weak self] ids in self.map { $0.hub.all.going(ids, of: $0) } ?? false }
        mail.passNotice = { [weak hub] text in
            guard let hub, hub.inAll else { return false }
            hub.all.notice = text
            return true
        }
        mail.onDraftsSettled = { [weak self] in self?.reloadDrafts() }
        // The Mail look's thread beside the list follows the selection, the screen and new mail.
        // Marked as loading in the same moment the selection moves, so the right side never draws the new row
        // without its thread (MailWorkspace.detail keeps the shown thread until it comes).
        mail.selection.$id.removeDuplicates().sink { [weak self] id in
            guard let self else { return }
            if let id, !ThreadGroup.isGroupId(id), self.peekVM != nil, self.peekVM?.threadId != id { self.peekLoading = id }
            self.hub.all.chose(id, in: self)
            self.queuePeek()
        }.store(in: &forwards)
        mail.$rows.sink { [weak self] _ in self?.queuePeek() }.store(in: &forwards)
        $screen.sink { [weak self] _ in self?.queuePeek() }.store(in: &forwards)
        look.$showList.sink { [weak self] _ in self?.queuePeek() }.store(in: &forwards)
        look.$look.sink { [weak self] _ in self?.queuePeek() }.store(in: &forwards)
        // The search follows its words, the screen and the rows.
        for change in [ownFind.$text.map { _ in }.eraseToAnyPublisher(), ownFind.$mode.map { _ in }.eraseToAnyPublisher(),
                       ownFind.$isOpen.map { _ in }.eraseToAnyPublisher(), $screen.map { _ in }.eraseToAnyPublisher(),
                       $groupView.map { $0?.gid }.removeDuplicates().map { _ in }.eraseToAnyPublisher(), $link.map { _ in }.eraseToAnyPublisher(),
                       $draftList.map { _ in }.eraseToAnyPublisher(), mail.$rows.map { _ in }.eraseToAnyPublisher(),
                       mail.$hidden.map { _ in }.eraseToAnyPublisher()] {
            change.sink { [weak self] _ in if let self, self.find.isOpen || self.find.list.found != nil { self.queueFind() } }.store(in: &forwards)
        }
        $confirm.sink { [weak self] c in if let self { self.sendFind.show(c, asSent: c?.full == true && self.reviewAsSent) } }.store(in: &forwards)
        $reviewAsSent.sink { [weak self] on in if let self { self.sendFind.show(self.confirm, asSent: self.confirm?.full == true && on) } }.store(in: &forwards)
        tracking.onRefresh = { [weak self] in
            guard let self else { return }
            self.summaries.autoSummarize(self.tracking)
        }
        send.reopen = { [weak self] id in
            guard let self else { return }
            self.hub.bring(self) { self.openDraft(id) }
        }
        // A crash or quit during a send hold sent nothing; those drafts say so (§23.3).
        // The drafts list is read once here and kept current after (every app change reloads it, and `mossmail draft`
        // signals the app): the Drafts count and each thread's draft card come from it, not from the disk.
        mail.$accountState.filter { $0 == .ready }.sink { [weak self] _ in
            guard let self else { return }
            let ids = self.mail.drafts?.markInterruptedSends() ?? []
            DispatchQueue.main.async { [weak self] in self?.reloadDrafts() }
            guard !ids.isEmpty else { return }
            self.mail.notice = "\(ids.count) send\(ids.count == 1 ? " was" : "s were") interrupted · nothing was sent · see 4:drafts"
        }.store(in: &forwards)
        // The Google setup session's work ends at sign-in. Once signed in (now, or already at launch), it is
        // deleted like `X` would: agent stopped, its browser closed, its folder and history removed. Tests that
        // start a setup session while signed in (-testAgentSession) keep theirs.
        mail.$accountState.filter { $0 == .ready }.sink { [weak self] _ in
            guard UserDefaults.standard.string(forKey: "testAgentSession") == nil else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                guard let self, self.mail.accountState == .ready else { return }
                let sessions = self.mail.sessions
                sessions.reload()
                let setup = sessions.sessions.filter { $0.kind == .googleSetup }
                guard !setup.isEmpty else { return }
                setup.forEach(sessions.delete)
                self.mail.notice = "signed in · the setup agent session is done and deleted"
            }
        }.store(in: &forwards)
        filterTab = currentTab
        mail.rowFilter = rowFilter(forTab: currentTab)
        guard first else { return }
        // For screenshots and tests: `open "MOSS Mail.app" --args -startScreen settings` (or 1…8).
        if let start = UserDefaults.standard.string(forKey: "startScreen") {
            if start == "settings" { screen = .settings(returnTo: 1) } else if let n = Int(start), (1...9).contains(n) { screen = .tab(n) }
        }
        // The first tab's filter (finished tracked threads out of the inbox, etc.): set by goTab when switching,
        // so it is set here for the tab the app opens on.
        filterTab = currentTab
        mail.rowFilter = rowFilter(forTab: currentTab)
        // Screenshots and tests: `-startThread <id>`, `-startOverlay help`, `-startSearch <query>`.
        let d = UserDefaults.standard
        if ["startThread", "startOverlay", "startSearch", "startReply", "startDraft", "testSummarize", "renderIcons", "startScreen", "startSettings", "startConfirm", "renderMenu"].contains(where: { d.string(forKey: $0) != nil }) {
            mail.$accountState.first { $0 == .ready }.sink { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.applyStartArguments() }
            }.store(in: &forwards)
        }
        // Mail look previews (`-previewOnly`): each area's test arguments, once mail is ready (MailPreviewHooks).
        #if DEBUG
        if mail.previewOnly {
            mail.$accountState.first { $0 == .ready }.sink { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    guard let self else { return }
                    MailPreviewHooks.runAll(self)
                    UIScript.startIfAsked(self)
                }
            }.store(in: &forwards)
            // A first launch (no folder yet) or a signed-out copy never gets ready: the script starts anyway.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, self.isPaused || self.mail.accountState == .signedOut || self.hub.update.covers else { return }
                UIScript.startIfAsked(self)
            }
        }
        #endif
        // `-startStorageFailed folder|index`: the screen for an unusable data folder or index, once signed in.
        if let kind = d.string(forKey: "startStorageFailed") {
            mail.$accountState.first { $0 == .ready }.sink { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                    self?.mail.showStorageFailedForTest(inaccessible: kind == "folder")
                }
            }.store(in: &forwards)
        }
        // Tests without key presses (signed out, on the Login screen):
        //   -startOverlay agent           the new-session picker; a choice does nothing
        //   -testAgentSession <agent>     a setup-kind session with a harmless one-line prompt, using that agent's
        //                                 default model/effort; the previous setup session is deleted first
        //                                 ("none" only deletes it); -testAgentPrompt browser opens example.com
        if d.string(forKey: "startOverlay") == "agent" || d.string(forKey: "testAgentSession") != nil {
            mail.$accountState.first { state in
                if case .failed = state { return true }
                return state == .signedOut || state == .ready
            }.sink { [weak self] _ in
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.applyAgentTestArguments() }
            }.store(in: &forwards)
        }
    }

    /// Another account comes on the screen. What takes every key and belongs to the moment is closed; the rest stays.
    func leftScreen() {
        isOnScreen = false
        paletteOpen = false
        showHelp = false
        goPending = false
        zPending = false
        MailHintState.shared.clearUndo()
    }

    /// `owner`: false for the accounts of All Accounts whose rows are only listed.
    func cameOnScreen(owner: Bool = true) {
        isOnScreen = owner
        settingsLoaded()
        queuePeek()
        reloadDrafts()
        // Off the screen it fetches less often.
        if let last = mail.lastFetchAt, Date().timeIntervalSince(last) > 20 { mail.fetchSoon() }
    }

    /// The library's settings, which every account shares, were read again or changed in another one.
    func settingsLoaded() {
        let now = AppSettings.load()
        if now != settings { settings = now }
    }

    /// Tracked emails that need the person: a new response, or a reply owed.
    var attention: Int { tracking.newResponses.count + tracking.repliesOwed.count }

    /// `u` would undo here: no dialog, no setup, no Settings.
    var takesUndo: Bool {
        if case .settings = screen { return false }
        return noDialog && mail.accountState == .ready && !agentStep && !paletteOpen && !showHelp && imagePreview == nil
    }

    private func applyAgentTestArguments() {
        let d = UserDefaults.standard
        if d.string(forKey: "startOverlay") == "agent" {
            agentPicker = AgentPicker(title: "preview · a choice starts nothing") { _ in }
        }
        if let name = d.string(forKey: "testAgentSession") {
            let sessions = mail.sessions
            if let old = sessions.session(kind: .googleSetup) { sessions.delete(old) }
            guard let agent = AgentSessionRecord.Agent(rawValue: name) else { return } // "none": delete only
            do {
                try sessions.start(kind: .googleSetup, choice: AgentCatalog.defaultChoice(for: agent),
                                   title: "pane test · \(agent.title)",
                                   prompt: d.string(forKey: "testAgentPrompt") == "wake"
                                       ? "Wake test: follow skills/mossmail-wake-up/SKILL.md. Wake me with --browser and the message: Wake test from the setup agent. Then wait for my reply and answer with exactly one line: wake test ok: <my reply>."
                                       : d.string(forKey: "testAgentPrompt") == "browser"
                                       ? "Browser test: follow the browser rules in your AGENTS.md or CLAUDE.md. Open https://example.com with agent-browser, read the page title, then reply with exactly one line: browser test ok: <title>. Do nothing else."
                                       : "Reply with exactly one line: pane test ok, and name the skills listed in your AGENTS.md or CLAUDE.md. Use no tools.",
                                   allowedTools: ["Bash(agent-browser:*)"])
            } catch {
                mail.notice = "test session: \(error)"
            }
        }
    }

    private func applyStartArguments() {
        let d = UserDefaults.standard
        // Tests: -testSummarize <thread id> asks for a summary with the summary agent (no picker);
        // -renderIcons <folder> writes the menu bar icon in each state as PNG.
        if let id = d.string(forKey: "testSummarize") { summaries.request(id, choice: SummarySettings.choice) }
        if let dir = d.string(forKey: "renderIcons") {
            let states: [(String, Bool, MenuBarLabel.Alert)] = [("plain", true, .none), ("new2", true, .newResponse(2)), ("new3", true, .newResponse(3)),
                                                                ("owed2", true, .replyOwed(2)), ("new12", true, .newResponse(12)),
                                                                ("problem", false, .none)]
            // Each state on a light and a dark menu bar; a template is tinted as macOS would.
            for (name, ready, alert) in states {
                let img = MenuBarLabel.icon(ready: ready, alert: alert)
                for dark in [false, true] {
                    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(img.size.width * 8), pixelsHigh: Int(img.size.height * 8),
                                               bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                               colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                    rep.size = img.size
                    let rect = NSRect(origin: .zero, size: img.size)
                    NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
                        NSGraphicsContext.saveGraphicsState()
                        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                        NSColor(white: dark ? 0.13 : 0.93, alpha: 1).setFill()
                        rect.fill()
                        if img.isTemplate {
                            NSImage(size: img.size, flipped: false) { r in
                                img.draw(in: r)
                                NSColor(white: dark ? 1 : 0, alpha: dark ? 0.92 : 0.85).set()
                                r.fill(using: .sourceIn)
                                return true
                            }.draw(in: rect)
                        } else {
                            img.draw(in: rect)
                        }
                        NSGraphicsContext.restoreGraphicsState()
                    }
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/icon-\(name)\(dark ? "-dark" : "").png"))
                }
            }
        }
        // -renderMenu <file.png> writes the menu bar dropdown as it is now (tracking counts loaded), for screenshots.
        if let file = d.string(forKey: "renderMenu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self else { return }
                let view = MenuBarView(hub: self.hub)
                let r = ImageRenderer(content: view)
                r.scale = 2
                if let img = r.nsImage, let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) {
                    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
                }
            }
        }
        // -startScreen <1…8> once mail is ready: through goTab, so the tab's mailbox and filter load.
        if let n = Int(d.string(forKey: "startScreen") ?? ""), (1...9).contains(n) { goTab(n) }
        // Tests: -startStopAll YES shows the stop-all question in Settings → Sessions (no key needed to see it).
        if d.bool(forKey: "startStopAll") { openSettings(); settingsTab = .sessions; sessionsRow = .threadSessions; stopAllArmed = true }
        // Tests: -startConfirm <draft id> opens the send confirm for it (nothing is sent without ↩);
        // -startConfirmToggle YES then flips the moss label once, as ⇧L does.
        if let id = d.string(forKey: "startConfirm") {
            // -startConfirmAgent <name>: shown as that agent's review (nothing is requested or sent);
            // -startConfirmVersions YES then opens its versions (as y).
            requestSend(draftId: id, requestedBy: d.string(forKey: "startConfirmAgent"))
            if d.bool(forKey: "startConfirmVersions") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in self?.openVersions(draftId: id, readOnly: true) }
            }
            if d.bool(forKey: "startConfirmToggle") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.toggleSendTracking() }
            }
        }
        // Tests: -startSettings <tab title, e.g. signatures> opens Settings on that tab.
        if let t = d.string(forKey: "startSettings"), let tab = SettingsTab.allCases.first(where: { $0.title.lowercased() == t.lowercased() }) {
            openSettings(); settingsTab = tab
            MailSettingsWindow.shown?.settingsTab = tab
            if tab == .signatures { loadSignatures() }
        }
        // Tests: -testLink a,b,c starts link mode on a and checks b, c; -testLinkFinish YES then presses ↩;
        // -testOpenGroup <gid|first> opens a topic's subtopic list.
        if let ids = d.string(forKey: "testLink")?.split(separator: ",").map(String.init), let first = ids.first {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                self.startLink(first)
                for id in ids.dropFirst() { self.link?.set(id, true) }
                self.mail.selectedId = ids.last
                if d.bool(forKey: "testLinkFinish") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.finishLink() }
                }
            }
        }
        if let g = d.string(forKey: "testOpenGroup") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self else { return }
                let gid = g == "first" ? (self.groups.groups.keys.sorted().first ?? "") : g
                self.mail.selectedId = gid
                self.openGroup(gid)
            }
        }
        // Tests: -testSetStatus <thread>=done|cancelled|auto sets a status like `t`, then -startScreen shows the tab.
        if let spec = d.string(forKey: "testSetStatus"), let eq = spec.firstIndex(of: "=") {
            let id = String(spec[..<eq]), value = String(spec[spec.index(after: eq)...])
            tracking.setStatus(id, value == "auto" ? nil : TrackStatus(rawValue: value))
            if let n = Int(d.string(forKey: "startScreen") ?? "") { goTab(n) }
        }
        // Tests: -testEdge last|first acts like `G` / `gg` a moment after the tab loads.
        if let edge = d.string(forKey: "testEdge") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.selectEdge(last: edge == "last") }
        }
        if let q = d.string(forKey: "startSearch") {
            goTab(8)
            find.text = q
            enterFind(gmail: true)
            // Tests: -testStopSearch <seconds> presses `.` after that long.
            let after = d.double(forKey: "testStopSearch")
            if after > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in self?.results.stop() } }
        }
        // Screenshots: -testScroll center|top|bottom runs zz / zt / zb 4 s after launch (with -testEdge last etc.).
        if let place = ["center": ScrollPlace.center, "top": .top, "bottom": .bottom][d.string(forKey: "testScroll") ?? ""] {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
                guard let self else { return }
                self.scrollCommand = ScrollCommand(place: place, tick: self.scrollCommand.tick + 1)
            }
        }
        // Screenshots: -testMark <n> marks the first n rows (x); -testMarkAction archive then asks e's question.
        let markCount = d.integer(forKey: "testMark")
        if markCount > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self else { return }
                self.mail.marked = Set(self.mail.visibleRows.prefix(markCount).map(\.id))
                if d.string(forKey: "testMarkAction") == "archive" { self.archiveMarked() }
            }
        }
        if let id = d.string(forKey: "startThread") {
            openThread(id == "first" ? (mail.visibleRows.first?.id ?? "") : id)
            if let n = Int(d.string(forKey: "startMessage") ?? ""), let vm = threadVM { vm.selected = n; vm.openSelected() }
            if d.bool(forKey: "startHTML") { threadVM?.showHTML = true }
            // Screenshots: -startFull YES opens the full view; -startScroll <n> scrolls n half pages down after 5 s.
            if d.bool(forKey: "startFull") { threadVM?.full = true }
            if d.bool(forKey: "startImages") { threadVM?.inlineImages = true }
            // -startRemote YES: as if `i` was pressed (remote images loaded).
            if d.bool(forKey: "startRemote") { threadVM?.remoteImages = true }
            // -startOverlay status|defer opens that picker on the thread; -startPane YES its session pane.
            if let vm = threadVM {
                if d.string(forKey: "startOverlay") == "status" { openStatusPicker(vm.threadId) }
                if d.string(forKey: "startOverlay") == "defer" { openDeferPicker(vm.threadId) }
                // -startOverlay archive: `e`'s Done / Cancelled question (esc leaves it unarchived).
                if d.string(forKey: "startOverlay") == "archive" { archiveTracked(vm.threadId) }
                if d.bool(forKey: "startPane") { vm.showPane = true }
                // -testSummarizeMessage YES: ⇧S on the selected message (with -startMessage <n>).
                if d.bool(forKey: "testSummarizeMessage") { summarizeMessage(vm) }
            }
            let pages = d.integer(forKey: "startScroll")
            if pages > 0, let vm = threadVM {
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { for _ in 0..<pages { vm.scroller.halfPage(down: true) } }
            }
        }
        // Tests: -startDraft <draft id> opens that draft; -startDraftList YES then opens ⌘O, -startVersions YES ⌘Y
        // (-startOverlayRow <n> moves the cursor there); -startCodeBlock YES inserts a code block as ⌘⇧C does.
        if let id = d.string(forKey: "startDraft") { openDraft(id) }
        if d.string(forKey: "startDraft") != nil || d.string(forKey: "startReply") != nil {
            let row = d.integer(forKey: "startOverlayRow")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self, let c = self.compose else { return }
                if d.bool(forKey: "startCodeBlock") { c.insertCode?() }
                if d.bool(forKey: "startDraftList") { self.openDraftPicker() }
                if d.bool(forKey: "startVersions") { self.openVersions(draftId: c.record.draftId, readOnly: false) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    if row > 0 { self.draftPicker?.row = row; self.versionsView?.row = row }
                    if d.bool(forKey: "startRollbackAsk") { self.versionsView?.confirmRollback = self.versionsView.map { $0.rows[$0.row].n } }
                }
            }
        }
        // Tests: -startActions "n,type:hello,leave" runs draft actions 1.5 s apart (n = ⌘N, type: adds text as
        // typing does, leave = esc, load:<row> = ⌘O then ↩ on that row, settle = ⌘S).
        if let actions = d.string(forKey: "startActions")?.split(separator: ",").map(String.init) {
            for (i, a) in actions.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5 + Double(i) * 1.5) { [weak self] in
                    guard let self else { return }
                    if a == "n" { self.newDraftHere() }
                    if a == "leave" { Task { await self.closeDraft() } }
                    if a == "settle", let c = self.compose { Task { await c.settle() } }
                    if a == "versions", let c = self.compose { self.openVersions(draftId: c.record.draftId, readOnly: false) }
                    if a.hasPrefix("vrow:"), let n = Int(a.dropFirst(5)) { self.versionsView?.row = n }
                    if a == "vreturn", let v = self.versionsView { self.handleVersions(v, chars: "", isEscape: false, isReturn: true) }
                    if a.hasPrefix("type:"), let c = self.compose { c.body += String(a.dropFirst(5)); c.bodyChanged() }
                    if a.hasPrefix("load:"), let row = Int(a.dropFirst(5)), let c = self.compose, let ds = self.mail.drafts {
                        let rows = ds.siblings(of: c.record)
                        if rows.indices.contains(row) {
                            self.draftPicker = DraftPickerState(title: "", rows: rows, row: row, openId: c.record.draftId)
                            self.handleDraftPicker(self.draftPicker!, chars: "\r", isEscape: false, isReturn: true)
                        }
                    }
                    NSLog("MOSSTEST action %@ → open %@ · %@", a, self.compose?.record.draftId ?? "none", self.mail.notice ?? "")
                }
            }
        }
        if let id = d.string(forKey: "startReply"), let m = latestMessage(id == "first" ? (mail.visibleRows.first?.id ?? "") : id) {
            answer(m, all: d.bool(forKey: "startReplyAll"))
            // Tests: -startVim YES opens the reply's body in Vim (as ⌘E).
            if d.bool(forKey: "startVim") { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.compose?.openVim() } }
            if d.bool(forKey: "startConfirm") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.requestSend() }
            }
        }
        switch d.string(forKey: "startOverlay") {
        case "help":
            openHelp()
            // Tests: -startHelpKeys "g i" presses those keys in the help page (spec as in KeySheetData), one per
            // 0.4 s; -startHelpSearch reply types a text search.
            if let keys = d.string(forKey: "startHelpKeys") {
                for (i, token) in keys.split(separator: " ").enumerated() {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5 + Double(i) * 0.4) { [weak self] in
                        for s in KeyStroke.sequence(String(token)) { if let e = s.testEvent { _ = self?.help.handle(e) } }
                    }
                }
            }
            if let q = d.string(forKey: "startHelpSearch") { help.searching = true; help.query = q }
        default: break
        }
    }

    var isPaused: Bool { !dataFolder.state.isReady }

    /// Opens the help page on the section of the screen it is opened from.
    func openHelp() {
        help.reset(context: helpContext)
        showHelp = true
    }

    /// The `KeySection` id of what is on screen now.
    var helpContext: String {
        if find.isOpen, find.mode == .page { return "find" }
        if imagePreview != nil { return "imagePreview" }
        if let id = mailHelpContext { return id }
        switch screen {
        case .draft: return "draft"
        case .thread: return "thread"
        case .settings:
            switch settingsTab {
            case .general: return "settingsGeneral"
            case .sessions: return "settingsSessions"
            case .editor: return "settingsEditor"
            case .notifications: return "settingsNotifications"
            case .mailFilters: return "settingsFilters"
            case .integrations: return "settingsIntegrations"
            case .diagnostics: return "settingsDiagnostics"
            case .accounts: return "settingsAccounts"
            case .account: return "settingsAccount"
            case .agentAccess: return "settingsAccess"
            case .signatures: return "settingsSignatures"
            }
        case .tab(let n):
            switch mail.accountState {
            case .signedOut, .signingIn, .failed: return "signIn"
            case .filtersStep where nameStep, .ready where nameStep: return "nameStep"
            case .filtersStep where agentStep: return "agentAccess"
            case .filtersStep: return toolsStep ? "agentTools" : "filtersStep"
            default: break
            }
            if agentStep { return "agentAccess" }
            if link != nil { return "link" }
            if n == 8 { return "searchTab" }
            if markedCount > 0, Self.mailbox(forTab: n) != nil { return "marked" }
            if groupView != nil { return "topicList" }
            if n == 4 { return "draftsTab" }
            if n == 7 { return "sessionsTab" }
            return "list"
        }
    }

    var currentTab: Int {
        switch screen {
        case .tab(let n): return n
        case .settings(let n): return n
        case .thread(_, let n): return n
        case .draft(_, let n, _): return n
        }
    }

    /// The bottom bar's mode badge.
    var mode: (String, Color) {
        if showHelp { return ("HELP", Theme.amber) }
        if paletteOpen { return ("COMMANDS", Theme.amber) }
        if confirm != nil { return ("CONFIRM", Theme.amber) }
        if deleteDraft != nil { return ("DELETE", Theme.red) }
        if case .settings = screen { return ("SETTINGS", Theme.amber) }
        if isPaused { return ("PAUSED", Theme.red) }
        switch mail.accountState {
        case .signedOut, .signingIn, .failed: return ("LOGIN", Theme.amber)
        case .storageFailed(_, let inaccessible): return (inaccessible ? "FOLDER" : "INDEX", Theme.red)
        case .filtersStep where nameStep, .ready where nameStep: return ("NAME", Theme.amber)
        case .filtersStep: return (agentStep ? "AGENTS" : toolsStep ? "TOOLS" : "FILTERS", Theme.amber)
        default: break
        }
        if hub.shown.contains(where: \.mail.showsBanner) { return ("STALLED", Theme.red) }
        if vimEditing { return ("VIM", Theme.green) }
        if case .draft = screen { return ("DRAFT", Theme.amber) }
        if send.isHolding { return ("SENDING", Theme.amber) }
        if link != nil, case .tab(let n) = screen, Self.mailbox(forTab: n) != nil, groupView == nil { return ("LINKING", Theme.blue) }
        if case .thread = screen { return ("THREAD", Theme.amber) }
        if case .tab(let n) = screen {
            if n == 8 { return ("SEARCH", Theme.amber) }
            // A list of email topics reads TOPIC (THREAD inside one); a parent topic's list (`o`) reads SUBTOPIC.
            if Self.mailbox(forTab: n) != nil { return (groupView != nil ? "SUBTOPIC" : "TOPIC", Theme.amber) }
            return (Self.tabNames[n - 1].uppercased(), Theme.amber)
        }
        return ("", Theme.amber)
    }

    static func mailbox(forTab n: Int) -> Mailbox? {
        switch n {
        case 1: return .inbox
        case 2, 3, 9: return .moss
        case 5: return .sent
        case 6: return .all
        default: return nil
        }
    }

    // MARK: navigation

    func showMainWindow() { openMainWindow?() }

    func openPalette() {
        showHelp = false
        MailPalette.shared.reset(model: self)
        paletteOpen = true
    }

    func openSettings() {
        // The Mail look has its own Settings window.
        if look.isMail, MailSettingsWindow.open(model: self) { return }
        switch screen {
        case .tab(let n), .thread(_, let n): screen = .settings(returnTo: n)
        case .draft(_, let n, _):
            Task { await closeDraft() }
            screen = .settings(returnTo: n)
        case .settings: break
        }
        threadVM = nil
        showHelp = false
        showMainWindow()
    }

    /// Settings → General, ⌘K and View → Look, in both looks. The Terminal look's Settings are a screen and the Mail
    /// look's a window, so each closes its own first.
    func switchLook(to new: AppLook) {
        guard look.current != new else { return }
        closeSettings()
        AppLog.info("look", new.rawValue)
        // Never animated: both looks would be in the window for a moment and set its title bar against each other, until
        // AppKit gives up on the layout and the app quits (2026-12-30).
        look.look = new
        mail.notice = new == .mail ? "the Mail look · Settings → General switches back" : "the Terminal look · Settings → General switches back"
    }

    /// Every thread of a parent topic is read.
    func markTopicRead(_ gid: String) {
        let unread = groups.children(gid).filter(\.unread)
        guard !unread.isEmpty else { mail.notice = "every thread of this topic is read already"; return }
        for k in unread { mail.setUnread(false, k.id) }
        if !mail.devReadOnly { mail.notice = "\(unread.count) thread\(unread.count == 1 ? "" : "s") marked as read" }
    }

    func closeSettings() {
        if case .settings(let n) = screen { goTab(n) }
    }

    /// Leaving an agent's pane stops its session (DESIGN.md §43.3), so text typed there and not sent would be lost:
    /// asked first, and `y` runs `go`. Without such text `go` runs at once.
    func leavingPane(_ go: @escaping () -> Void) {
        // The question is asked in the window, which is about the account under the cursor.
        if hub.inAll, placeIsAll, self !== hub.current { hub.current.leavingPane(go); return }
        guard !Self.leavingAgreed, let text = AgentFocus.unsent() else { go(); return }
        let line = text.split(separator: "\n").first.map(String.init) ?? text
        let window = NSApp.windows.first { $0.identifier?.rawValue == "main" }
        let pane = window?.firstResponder as? AgentTerminalView
        // The answer's key must reach the app, not the agent.
        if pane != nil { window?.makeFirstResponder(nil) }
        question = Question(text: "Leave and lose the text you didn't send?",
                            detail: "“\(line.count > 70 ? String(line.prefix(70)) + "…" : line)” is still in the agent's input box",
                            noNotice: "nothing lost · the text is still there",
                            yes: {
                                Self.leavingAgreed = true
                                go()
                                Self.leavingAgreed = false
                            },
                            no: { if let pane, let window { window.makeFirstResponder(pane) } })
    }

    func goTab(_ n: Int) {
        leavingPane { self.goTabNow(n) }
    }

    private func goTabNow(_ n: Int) {
        if screen != .tab(n) { leaveFind() }
        if Self.mailbox(forTab: n) != nil { lastListTab = n }
        if currentTab != n { clearMarks() }
        screen = .tab(n)
        threadVM = nil
        groupView = nil
        if showList(ofTab: n), hub.inAll { hub.all.start() }
        if hub.inAll { hub.all.checkDraft(); hub.all.checkSession() }
        // Nothing searched yet: the cursor is in the box.
        if n == 8, results.current == nil { find.open(.mail, home: .results) }
    }

    /// The rows of a list tab. true: it is another list now.
    @discardableResult
    func showList(ofTab n: Int) -> Bool {
        let filterChanged = filterTab != n
        filterTab = n
        mail.rowFilter = rowFilter(forTab: n)
        guard let box = Self.mailbox(forTab: n), mail.mailbox != box || filterChanged else { return false }
        mail.show(box)
        return true
    }

    var filterTab = 1

    /// 2:tracked hides finished topics; 3:waiting shows follow-ups and waiting; 9:finished shows Done or Cancelled.
    func rowFilter(forTab n: Int) -> (([ThreadRow]) -> [ThreadRow])? {
        switch n {
        case 2: return { [weak self] rows in
            guard let self else { return rows }
            let open = rows.filter { !self.tracking.isFinished($0.id) }
            return self.hub.look.groupsTracked ? self.tracking.byStatus(open) : open
        }
        case 3: return { [weak self] rows in self?.tracking.waitingRows(rows) ?? rows }
        case 9: return { [weak self] rows in
            guard let self else { return rows }
            return rows.filter { self.tracking.state($0.id)?.status == self.finishedKind }
        }
        default: return nil
        }
    }

    /// `v` on 9:finished.
    func switchFinished() {
        let kind = finishedKind == .done ? TrackStatus.cancelled : .done
        for m in hub.shown {
            m.finishedKind = kind
            m.mail.selectedId = nil
            m.mail.reloadRows()
        }
        if hub.inAll { hub.all.start() }
    }

    func openThread(_ id: String) {
        leavingPane { self.openThreadNow(id) }
    }

    private func openThreadNow(_ id: String) {
        openCount += 1
        if hub.inAll { hub.all.take(self) }
        // Opening one thread ends a batch selection (DESIGN.md §35).
        clearMarks()
        // A draft that was open is left as `esc` leaves it.
        if let c = compose { compose = nil; Task { await leave(c); reloadDrafts() } }
        if ThreadGroup.isGroupId(id) { openGroup(id); return }
        // Only in Gmail (`f`): it downloads, then opens if it is still the one under the cursor.
        if mail.filteredRow(id) != nil {
            mail.filtered.download(id) { [weak self] in
                guard let self, case .tab = self.screen, self.mail.selectedId == id else { return }
                self.openThread(id)
            }
            return
        }
        // The thread already shown beside the list keeps its place (no reload flash, same scroll).
        let shown = peekVM.flatMap { $0.threadId == id && $0.returnTab == currentTab ? $0 : nil }
        let vm = shown ?? ThreadViewModel(threadId: id, returnTab: currentTab)
        vm.load(from: mail)
        // WebKit starts now, so `h` shows the HTML at once.
        if vm.messages.contains(where: { $0.htmlBody != nil }) {
            HTMLWeb.prepare(in: NSApp.windows.first { $0.identifier?.rawValue == "main" })
        }
        guard vm.thread != nil else { mail.notice = "this thread is not on this Mac"; return }
        // The search of the list goes along into its email.
        if find.isOpen, find.mode == .page { find.blur(); find.entered = true }
        threadVM = vm
        screen = .thread(id, returnTo: currentTab)
        // Reading marks it read (a user action, DESIGN.md §23.5).
        if vm.thread?.unread == true, !mail.devReadOnly { mail.setUnread(false, id) }
    }

    func closeThread() {
        leavingPane { self.closeThreadNow() }
    }

    private func closeThreadNow() {
        guard case .thread(let id, let n) = screen else { return }
        // Mail look with the list showing: the thread stays on the right; the keys go back to the list.
        if look.isMail, look.showList, let vm = threadVM, vm.returnTab == n { peekVM = vm; peekRowDate = mail.rows.first { $0.id == id }?.lastDate }
        screen = .tab(n)
        threadVM = nil
        // An email that was archived here is on its way out of the list: the cursor is on the next one already.
        if n != 8, !mail.leaving.contains(id) { mail.selectedId = id }
        mail.reloadRows()
        if hub.inAll { hub.all.pageClosed() }
    }

    // MARK: the Mail look's thread beside the list (DESIGN.md §41)

    /// The thread the right side should show while the list has the keys: the selected row, on a list tab, with the
    /// list showing; nil otherwise (a linked topic's row shows its topic instead).
    var peekWanted: String? {
        guard look.isMail, look.showList, case .tab(let n) = screen, AppModel.mailbox(forTab: n) != nil,
              groupView == nil, let id = mail.selectedId, !ThreadGroup.isGroupId(id), mail.filteredRow(id) == nil, !linkIsFar(id) else { return nil }
        return id
    }

    /// One update per turn of the run loop, after the published values have changed.
    func queuePeek() {
        guard !peekQueued else { return }
        peekQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.peekQueued = false
            self?.updatePeek()
        }
    }

    /// Its thread isn't wanted beside the list anymore.
    func stopPeek() {
        peekTask?.cancel()
        if peekLoading != nil { peekLoading = nil }
    }

    /// The thread beside the list right now, for a key that came before it was read.
    func showPeekNow() {
        guard let id = peekWanted, peekVM?.threadId != id else { return }
        stopPeek()
        let vm = ThreadViewModel(threadId: id, returnTab: currentTab)
        vm.load(from: mail)
        peekRowDate = mail.rows.first { $0.id == id }?.lastDate
        peekVM = vm.thread == nil ? nil : vm
        if find.isOpen { queueFind() }
    }

    /// Moves closer than 0.12 s are a held j/k (key repeat).
    private func isHeldMove() -> Bool {
        let now = Date()
        defer { Self.peekMovedAt = now }
        return now.timeIntervalSince(Self.peekMovedAt) < 0.12
    }

    /// In All Accounts the cursor is on this account's row: the window is about it once its thread can be shown, or at
    /// once when there is none to show.
    private func comeAlong(held: Bool) {
        guard hub.all.pending === self else { return }
        peekTask?.cancel()
        guard held else { hub.all.arrived(self); return }
        peekTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            if !Task.isCancelled, let self { self.hub.all.arrived(self) }
        }
    }

    private func updatePeek() {
        guard isOnScreen || hub.all.pending === self else { return }
        guard let id = peekWanted else {
            if hub.all.pending === self { comeAlong(held: isHeldMove()); return }
            peekTask?.cancel()
            if peekLoading != nil { peekLoading = nil }
            // Kept while a thread is open (esc hands it back); dropped when nothing is selected or the list is gone.
            if case .tab = screen, mail.selectedId == nil || !look.showList || !look.isMail { peekVM = nil }
            return
        }
        // Same thread: reload only when new mail changed its row.
        if let vm = peekVM, vm.threadId == id {
            let date = mail.rows.first { $0.id == id }?.lastDate
            guard date != nil, date != peekRowDate else {
                if peekLoading != nil { stopPeek() }
                comeAlong(held: isHeldMove())
                return
            }
        }
        peekTask?.cancel()
        if peekLoading != id { peekLoading = id }
        // A move on its own loads at once. Moves closer than 0.12 s are a held j/k (key repeat): the thread waits until
        // the keys stop, so the list moves without drawing every thread it passes (each one cost as much as the
        // move, keeping the main thread busy the whole time). Files are read off the main thread.
        let wait: UInt64 = isHeldMove() ? 120_000_000 : 0
        peekTask = Task { [weak self] in
            if wait > 0 { try? await Task.sleep(nanoseconds: wait) }
            guard !Task.isCancelled, let self else { return }
            guard let store = self.mail.readStore else { self.peekLoading = nil; return }
            let loaded = await Task.detached(priority: .userInitiated) { () -> (StoredThread, [StoredMessage], RichDocument?)? in
                guard let t = store.loadThread(id) else { return nil }
                let msgs = store.loadMessages(of: t).filter { !$0.isDraft }
                // The message that opens (the newest) is parsed here too, not while drawing.
                return (t, msgs, msgs.last?.htmlBody.map(RichText.parse))
            }.value
            guard !Task.isCancelled, self.peekWanted == id, self.isOnScreen || self.hub.all.pending === self else { return }
            self.peekLoading = nil
            guard let (t, msgs, doc) = loaded else { self.peekVM = nil; self.hub.all.arrived(self); return }
            if let doc, let last = msgs.last { RichCache.put(last.id, doc) }
            let vm = self.peekVM?.threadId == id ? self.peekVM! : ThreadViewModel(threadId: id, returnTab: self.currentTab)
            vm.apply(t, msgs)
            if self.find.isOpen { self.queueFind() }
            self.peekRowDate = self.mail.rows.first { $0.id == id }?.lastDate
            if self.peekVM !== vm { self.peekVM = vm }
            self.hub.all.arrived(self)
        }
    }

    // MARK: drafts (DESIGN.md §6.4, §10)

    func reloadDrafts() {
        draftSections = DraftSection.build(mail.drafts?.list() ?? [])
        draftList = draftSections.flatMap { $0.groups.flatMap(\.drafts) }
        sentList = mail.drafts?.sent(since: Date().addingTimeInterval(-7 * 86400)) ?? []
        draftsRow = min(draftsRow, max(0, draftList.count - 1))
        // An agent's request that was withdrawn (draft deleted or no longer asking to send) closes its review.
        if let c = confirm, c.full, !draftList.contains(where: { $0.draftId == c.record.draftId && $0.status == .sendRequested }) {
            confirm = nil
            hub.current.mail.notice = "send request withdrawn · \(c.requestedBy ?? "the agent")"
            DispatchQueue.main.async { [weak self] in self?.checkSendRequests() }
        }
    }

    /// A draft's first line for the draft lists. Read from `draft.md` once per revision (every body write bumps
    /// `rev`), not on every redraw of every row.
    func firstLine(of d: DraftRecord) -> String {
        if let c = firstLines[d.draftId], c.rev == d.rev { return c.line }
        let line = MarkdownLite.gist(mail.drafts?.body(d.draftId) ?? "")
        firstLines[d.draftId] = (d.rev, line)
        return line
    }
    private var firstLines: [String: (rev: Int, line: String)] = [:]

    /// `c` anywhere: a new email (not on a topic). Your newest new-email draft opens if there is one (§39).
    func composeNew() {
        // In All Accounts it goes out from the first account; From changes that.
        if hub.inAll, let first = hub.all.models.first(where: { $0.mail.drafts != nil }), first !== self {
            var back: (AppModel, String)?
            if case .thread(let id, _) = screen { back = (self, id) }
            leavingPane { [hub] in
                hub.all.take(first)
                first.composeNew()
                hub.all.draftBack = back
            }
            return
        }
        guard let drafts = mail.drafts, let me = mail.account?.email else { return }
        if let c = compose, case .draft = screen, c.record.threadId == nil, c.record.kind == .new { c.focusEditor(); return }
        if let d = drafts.resume(thread: nil) {
            openDraft(d.draftId)
            resumedNotice(d)
            return
        }
        startDraft(DraftRecord(kind: .new, from: me, createdBy: "user"))
    }

    /// `r` / `⇧R` / `F`: your newest reply (or forward) draft on the topic opens, with its own recipients; else a
    /// new one. An agent's draft you never opened waits in the list (`⌘O`).
    func answer(_ message: StoredMessage, all: Bool, forward: Bool = false) {
        guard let drafts = mail.drafts, let me = mail.account?.email else { return }
        let mode = forward ? "forward" : (all ? "reply-all" : "reply")
        if let d = drafts.resume(thread: message.threadId, mode: mode) {
            openDraft(d.draftId)
            resumedNotice(d)
            return
        }
        startDraft(forward ? ReplyBuilder.forward(message, me: me) : ReplyBuilder.reply(to: message, all: all, me: me))
    }

    private func resumedNotice(_ d: DraftRecord) {
        let others = (mail.drafts?.siblings(of: d).count ?? 1) - 1
        mail.notice = "your \(d.modeLabel) draft from \(Format.ago(d.recency)) · ⌘N starts a new one"
            + (others > 0 ? " · ⌘O lists \(others) more" : "")
    }

    /// ⌘⇧R in a reply: reply ⇄ reply all. Reply all adds the message's other recipients (To and Cc) to what is
    /// there; back to reply removes the ones it added. The draft's sort changes with it (so `⇧R` reopens it).
    func toggleReplyAll() {
        guard let c = compose, c.record.kind == .reply, let me = mail.account?.email,
              let m = c.quoted ?? c.record.threadId.flatMap(latestMessage) else {
            mail.notice = "⌘⇧R works in a reply"
            return
        }
        let toAll = c.record.mode != "reply-all"
        let r = ReplyBuilder.switchAll(to: ComposeModel.split(c.to), cc: ComposeModel.split(c.cc), message: m, me: me, toAll: toAll)
        let (to, cc) = (r.to, r.cc)
        c.record.replyMode = toAll ? "reply-all" : "reply"
        mail.notice = toAll ? "reply all · \(r.changed) added · ⌘⇧R back to reply" : "reply · \(r.changed) removed · ⌘⇧R reply all again"
        c.to = to.joined(separator: ", ")
        c.cc = cc.joined(separator: ", ")
        c.headersChanged()
        Task { await c.save(force: true) }
    }

    /// A new draft started here (`r`, `c`, `⌘N`): removed on leaving if nothing was typed.
    func startDraft(_ r: DraftRecord) {
        guard let drafts = mail.drafts else { return }
        do {
            try drafts.create(r, body: newDraftBody)
            openDraft(r.draftId, fresh: true)
        } catch {
            mail.failed("drafts", "no draft: \(error)")
        }
    }

    /// The latest message of a thread (`r` in the list answers it).
    func latestMessage(_ threadId: String) -> StoredMessage? {
        guard let (_, msgs) = mail.thread(threadId) else { return nil }
        return msgs.last { $0.from?.email != mail.account?.email } ?? msgs.last
    }

    func openDraft(_ id: String, fresh: Bool = false) {
        if !Self.leavingAgreed, AgentFocus.unsent() != nil { leavingPane { self.openDraft(id, fresh: fresh) }; return }
        if hub.inAll { hub.all.take(self); hub.all.draftBack = nil }
        // It waits behind a search of all mail: back to it.
        if find.back?.compose?.record.draftId == id { backFromMail(); return }
        closeAside(draft: id)
        // The draft open now is left first (saved, settled, its open time set), so the one opened is the newest.
        if let open = compose, open.record.draftId != id {
            Task {
                await leave(open)
                if compose === open { compose = nil }
                openDraft(id, fresh: fresh)
            }
            return
        }
        guard let drafts = mail.drafts else { return }
        drafts.markOpened(id)
        // Gone (sent or deleted elsewhere): the lists and draft cards that still showed it are brought up to date.
        guard let r = drafts.load(id) else { mail.notice = "draft not found · it was sent or deleted"; reloadDrafts(); return }
        if let open = compose, open.record.draftId == id, case .draft = screen { open.focusEditor(); return }
        let quoted = r.quotedMessageId.flatMap { q in r.threadId.flatMap { MailStore(folder: mail.dataFolder, accountId: mail.account?.id ?? "").loadMessage($0, q) } }
        let c = ComposeModel(record: r, body: drafts.body(id), store: drafts, quoted: quoted, settings: AppSettings.load())
        c.onVimChanged = { [weak self] open in
            self?.vimEditing = open
            // Vim has a search of its own.
            if open { self?.find.close() }
        }
        c.fresh = fresh
        // The search of the Drafts tab goes along into its draft. Anywhere else a draft begins without one.
        if find.isOpen, find.mode == .page, screen == .tab(4), !fresh {
            find.blur()
            find.entered = true
            c.start = .nowhere
        } else if find.isOpen || find.back != nil { leaveFind() }
        countSiblings(c)
        compose = c
        var thread: String?
        if case .thread(let t, _) = screen { thread = t }
        // Switching drafts (⌘N, ⌘O) keeps where esc goes back to.
        if case .draft(_, _, let t) = screen { thread = t }
        screen = .draft(id, returnTo: currentTab, thread: thread)
        reloadDrafts()
        threadVM = nil
    }

    /// `esc`: saves and closes the draft (it is kept). An untouched new draft is removed.
    /// The draft stops being open: saved and settled as a version, or removed when it was started by this open
    /// and nothing was typed (a new email left empty too).
    @discardableResult
    func leave(_ c: ComposeModel) async -> String {
        guard mail.drafts != nil else { c.close(); return "" }
        if removeIfUntouched(c) { return "nothing written · no draft kept" }
        guard let drafts = mail.drafts else { return "" }
        let v = await c.settle()
        c.close()
        drafts.markOpened(c.record.draftId)
        if let v { return "kept in drafts · saved as v\(v.n)" }
        return "kept in drafts" + (c.latestVersion.map { " · v\($0)" } ?? "")
    }

    /// A draft this open started with nothing written in it (or a new email left empty) is closed and removed.
    func removeIfUntouched(_ c: ComposeModel) -> Bool {
        guard let drafts = mail.drafts, c.untouchedFresh || (c.record.kind == .new && c.isEmpty) else { return false }
        c.close()
        try? drafts.delete(c.record.draftId, by: "user")
        return true
    }

    func closeDraft(returning: Bool = true) async {
        guard let c = compose else { return }
        let note = await leave(c)
        if compose === c { compose = nil }
        if returning { mail.notice = note }
        guard returning, case .draft = screen else { return }
        backFromDraft()
        reloadDrafts()
    }

    /// The draft's page goes: back to the email it was opened from, or to its list.
    func backFromDraft() {
        guard case .draft(_, let n, let thread) = screen else { return }
        if let thread {
            screen = .thread(thread, returnTo: n)
            let vm = ThreadViewModel(threadId: thread, returnTab: n)
            vm.load(from: mail)
            threadVM = vm
        } else if find.isOpen, find.home == .list {
            // The search of its list goes on there.
            screen = .tab(n)
            if hub.inAll { hub.all.pageClosed() }
        } else {
            goTab(n)
            guard hub.inAll else { return }
            // A new email over another account's open thread.
            if let back = hub.all.draftBack, back.model.placeIsAll {
                hub.all.draftBack = nil
                back.model.openThread(back.thread)
            } else { hub.all.pageClosed() }
        }
    }

    /// Counts the plain `↩` presses on the confirm: it doesn't send, and the window says what does.
    @Published var sendHint = 0
    /// The search in the email about to go out.
    let sendFind = SendFind()

    /// `⌘↩`: save, then the confirm sheet.
    func requestSend(draftId: String? = nil, requestedBy: String? = nil) {
        Task {
            var id = draftId
            if id == nil, let c = compose {
                guard await c.save() else { return }
                id = c.record.draftId
            }
            if let id { askToSend(id, requestedBy: requestedBy) }
        }
    }

    func askToSend(_ id: String, requestedBy: String? = nil, track: Bool? = nil) {
        guard let drafts = mail.drafts, let r = drafts.load(id) else { return }
        guard r.recipientCount > 0 else { mail.notice = "add at least one recipient"; return }
        var c = withTracking(SendConfirm(record: r, body: drafts.body(id), tracked: false, requestedBy: requestedBy))
        if let track { c.track = track }
        confirm = c
        // The keys go to the question, not to the text behind it.
        (compose?.find.text?.window ?? NSApp.keyWindow)?.makeFirstResponder(nil)
    }

    /// `esc` on the question: back to the draft.
    func cancelSend() {
        confirm = nil
        compose?.focusEditor()
    }

    /// The thread's tracking before the send, and where the `⇧L` toggle starts.
    private func withTracking(_ c: SendConfirm) -> SendConfirm {
        var c = c
        let row = c.record.threadId.flatMap { mail.thread($0)?.0 }
        c.tracked = row.map { mail.isTracked(labels: $0.labelIds) } ?? false
        c.finished = row.flatMap { tracking.state($0.id)?.status }.flatMap { $0.isFinished ? $0.title : nil }
        c.track = c.tracked || mail.account?.trackSent == true
        return c
    }

    /// `⇧L` on the send confirm or an agent's request: attach or detach the tracking label.
    func toggleSendTracking() {
        guard var c = confirm else { return }
        c.track.toggle()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.8)) { confirm = c }
    }

    /// Whether sends start with the tracking label (and mail sent elsewhere is tracked): one switch for all accounts.
    func toggleTrackSent() {
        let on = !(mail.account?.trackSent ?? false)
        for m in hub.models {
            guard var a = m.mail.account, a.trackSent != on else { continue }
            a.trackSent = on
            do { try m.mail.saveAccount(a) } catch { mail.failed("settings", "not saved: \(error)"); return }
        }
        mail.notice = on ? "sent emails are tracked by default" : "sent emails are not tracked by default"
    }

    /// Send requests from `mossmail send` (an agent): the oldest is shown, full, with the app in front. Called on the
    /// CLI's signal, at launch, when the app comes forward, and after a confirm closes.
    func checkSendRequests() { hub.checkSendRequests() }

    func showSendRequest(_ r: DraftRecord, track: Bool? = nil, forward: Bool = true) {
        guard let drafts = mail.drafts else { return }
        var c = withTracking(SendConfirm(record: r, body: drafts.body(r.draftId), tracked: false, requestedBy: r.sendRequestedBy ?? "agent"))
        c.threadSubject = r.threadId.flatMap { mail.thread($0)?.0.subject }
        if let q = r.quotedMessageId, let t = r.threadId {
            c.quoted = MailStore(folder: mail.dataFolder, accountId: mail.account?.id ?? "").loadMessage(t, q)
        }
        c.attachments = r.attachments.map { rel in
            let size = (try? FileManager.default.attributesOfItem(atPath: drafts.dir(r.draftId) + "/" + rel)[.size] as? Int64) ?? 0
            return ((rel as NSString).lastPathComponent, size ?? 0)
        }
        if let track { c.track = track }
        confirm = c
        guard forward, !AccountHub.previewOnly else { return }
        showMainWindow()
        NSApp.activate(ignoringOtherApps: true)
        // Keys go to the review, not to a draft editor or a field that had focus.
        DispatchQueue.main.async { NSApp.keyWindow?.makeFirstResponder(nil) }
    }

    /// `esc` on an agent's request: not sent; the draft goes back to a draft and `mossmail send` answers "declined".
    /// With `edit` the draft opens for the user to change, and `mossmail send` keeps waiting to report what they did.
    func declineSendRequest(edit: Bool) {
        guard let c = confirm, c.full else { return }
        confirm = nil
        try? mail.drafts?.setStatus(c.record.draftId, .draft, declined: edit ? "edit" : "no")
        reloadDrafts()
        if edit { hub.bring(self) { self.openDraft(c.record.draftId) } } else { hub.current.mail.notice = "not sent · \(c.requestedBy ?? "the agent") is told it was declined" }
        DispatchQueue.main.async { [weak self] in self?.checkSendRequests() }
    }

    /// `s` on an agent's send request: the signature at the end becomes the next one (then none, then the first);
    /// the draft is saved, so the email sent is the one on screen.
    func swapReviewSignature() {
        guard var c = confirm, c.full, let drafts = mail.drafts, let store = signatureStore else { return }
        let sigs = store.loadSignatures()
        guard !sigs.signatures.isEmpty else { mail.notice = "no signatures yet · Settings → Accounts → Signatures"; return }
        let next = sigs.following(sigs.current(in: c.body))
        let body = sigs.swap(in: c.body, to: next)
        guard let r = drafts.load(c.record.draftId) else { return }
        do {
            c.record = try drafts.save(r, body: body, by: "user")
            try? drafts.settle(r.draftId, keep: AppSettings.load().keepVersions)
            c.body = body
            confirm = c
            hub.current.mail.notice = next.map { "signature · \($0.name)" } ?? "no signature"
        } catch {
            mail.failed("drafts", "signature: \(error)")
        }
    }

    /// `⌘↩` on the confirm: the 10 s hold starts and the draft closes.
    func confirmSend() {
        guard let c = confirm else { return }
        confirm = nil
        if let open = compose, open.record.draftId == c.record.draftId {
            open.close()
            compose = nil
            backFromDraft()
        }
        send.start(draftId: c.record.draftId, track: c.track)
        reloadDrafts()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.checkSendRequests() }
    }

    func confirmDelete() {
        guard let d = deleteDraft else { return }
        deleteDraft = nil
        if let c = compose, c.record.draftId == d.draftId {
            c.close()
            compose = nil
            backFromDraft()
        }
        do {
            try mail.drafts?.delete(d.draftId, by: "user")
            mail.notice = "draft deleted"
        } catch {
            mail.failed("drafts", "not deleted: \(error)")
        }
        reloadDrafts()
    }

    // MARK: settings

    func update(_ change: (inout AppSettings) -> Void) {
        // From the store: the editor and notification switches save straight to it, and this saves every field.
        var s = AppSettings.load()
        change(&s)
        guard s != settings else { return }
        let pathChanged = s.dataFolderPath != settings.dataFolderPath
        settings = s
        s.save()
        if pathChanged { dataFolder.setPath(s.dataFolderPath) }
    }

    /// Settings → Integrations: the command, linked off the main thread (it asks the person's shell for its PATH).
    func installCLI() {
        Task {
            let r = await Task.detached { Result { try AgentSkillInstall.installCLI() } }.value
            switch r {
            case .success(let off): mail.notice = off.map { "mossmail linked in \($0) · add that folder to your PATH" } ?? "mossmail installed"
            case .failure(let e): integrationError = "\(e)"
            }
            integrationsRevision += 1
        }
    }

    /// `↩` on the welcome card: on a new Mac, the data folder is made here, once the person has seen where it goes.
    func leaveLookPicker() {
        let flow = MailSetupFlow.shared
        do { try dataFolder.makeFirst() } catch { flow.folderError = "The folder could not be made: \(error)"; return }
        flow.folderError = nil
        look.look = flow.lookChoice  // not animated, as in switchLook
    }

    /// `c` on the welcome card: another place for the mail. A folder with other things in it gets a MossEmail folder.
    /// Once there is a library, or when the person picks one, that library is opened instead.
    func chooseSetupFolder() {
        if dataFolder.state.isReady { openLibrary(); return }
        guard !mail.previewOnly else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        panel.prompt = "Choose"
        panel.message = "Where should MOSS Mail keep your mail?"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        MailSetupFlow.shared.folderError = nil
        let place = DataFolderMonitor.place(in: url.path)
        if DataFolder(path: place).check().isReady { switchLibrary(to: place); return }
        update { $0.dataFolderPath = Self.tildePath(place) }
    }

    func initializeDataFolder() {
        do {
            try dataFolder.initialize()
            lastError = nil
        } catch {
            lastError = "\(error)"
            AppLog.error("library", "not made: \(error)")
        }
    }

    func cycleReplyWindow() {
        update { s in
            switch s.replyWindow {
            case .nextBusinessDay: s.replyWindow = .hours(24)
            case .hours(24): s.replyWindow = .hours(48)
            default: s.replyWindow = .nextBusinessDay
            }
        }
    }

    nonisolated static func tilde(_ path: String) -> String {
        path.hasPrefix(NSHomeDirectory() + "/") ? "~" + path.dropFirst(NSHomeDirectory().count) : path
    }

    static func tildePath(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: a Gmail filter for a sender (E)

    /// Opens Gmail's "create filter" page with the sender of the message under the cursor. A filter made there that
    /// skips the inbox is followed like the others (DESIGN.md §43.5).
    func filterSender() {
        guard mail.accountState == .ready else { return }
        var from: String?
        if case .thread = screen, let vm = threadVM, vm.messages.indices.contains(vm.selected) {
            from = vm.messages[vm.selected].from?.email
        } else if let id = mail.selectedId, let r = mail.filteredRow(id) {
            from = r.lastFromEmail
        } else if let row = mail.selectedRow, let (_, msgs) = mail.thread(row.id) {
            from = (msgs.last { $0.from?.email != mail.account?.email } ?? msgs.last)?.from?.email
        }
        guard let from, !from.isEmpty else { mail.notice = "no sender to filter"; return }
        mail.filters.openNewFilter(from: from)
    }

    /// `L` on a row that is only in Gmail: downloaded, then tracked.
    func trackFiltered(_ id: String) {
        mail.notice = "downloading, then tracking…"
        Task {
            do { _ = try await mail.setTracked(id, true); mail.notice = "downloaded and tracked" }
            catch { mail.failed("tracking", "\(error)") }
        }
    }

    // MARK: keys

    /// Handles a key press in the main window. Returns false to let the system (or a focused field) have it.
    /// `inText`: a text field has focus; only `esc`, ⌘-combinations and the search keys are taken.
    func handle(_ event: NSEvent, inText: Bool = false, inEditor: Bool = false) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = event.charactersIgnoringModifiers ?? ""
        let isEscape = event.keyCode == 53
        let isReturn = event.keyCode == 36 || event.keyCode == 76
        let isTab = event.keyCode == 48

        // The help page takes every key: esc closes it, `/` searches, any other key is looked up (§40).
        if showHelp {
            if help.handle(event) { showHelp = false }
            return true
        }
        // ⌘K's command list also takes every key while open; Google's approval, drawn over it, first.
        if paletteOpen, agentAccess.approval == nil {
            MailPalette.shared.handle(event, model: self)
            return true
        }

        if let preview = imagePreview, agentAccess.approval == nil {
            if event.characters == "?" { openHelp(); return true }
            if isEscape { imagePreview = nil; return true }
            if flags.subtracting(.shift).isEmpty && chars.lowercased() == "s" {
                if !event.isARepeat { preview.save() }
                return true
            }
            if flags.subtracting([.command, .shift]).isEmpty, let command = ImagePreviewCanvas.Command(key: event) {
                preview.canvas?.perform(command)
                return true
            }
            // Keep the standard window commands available while mail shortcuts are suspended.
            if flags != [.command] || !["w", "q"].contains(chars.lowercased()) { return true }
        }

        // Vim on a draft keeps every key, ⌘ shortcuts too, until `:wq` or `:q!` closes it.
        if vimEditing, let c = compose, c.vim != nil {
            if inEditor { return false }
            c.vim?.focusEditor?()
            return true
        }

        // A held ↩ does one thing: it doesn't go on to open what the first press found, linked or selected.
        if isReturn, event.isARepeat, !inText, !inEditor { return true }

        // ⌃⌘S: the topic list beside the thread (Mail look).
        if flags == [.control, .command], chars.lowercased() == "s", look.isMail {
            look.showList.toggle()
            return true
        }
        // The library isn't there: look again, or open another one. (In Settings the keys are Settings'.)
        if isPaused, !inText, !flags.contains(.command), !showHelp, look.look != nil {
            if case .settings = screen {} else if isReturn { dataFolder.recheck(); return true } else if chars == "o" { openLibrary(); return true }
        }
        // Mail look: the look picker, the first-download card (MailSetup.swift).
        if let r = mailEarlyKeys(chars: chars, keyCode: event.keyCode, flags: flags, isEscape: isEscape, isReturn: isReturn,
                                 inText: inText) { return r }
        // ⌘K: the command list, when no dialog is open.
        if flags == [.command], chars.lowercased() == "k", noDialog {
            openPalette()
            return true
        }

        // The question before sending has a search of its own, in its email.
        if flags == [.command], chars.lowercased() == "f", confirm != nil, confirm?.picking == nil, agentAccess.approval == nil, question == nil, versionsView == nil {
            sendFind.open()
            return true
        }
        // The search on this page (DESIGN.md §47); `/` where nothing is typed.
        if flags == [.command], chars.lowercased() == "f", !isSettingsScreen, noDialog {
            openFind()
            return true
        }

        // The draft list (⌘O) and the version list (⌘Y) take every key while open.
        if let v = versionsView { handleVersions(v, chars: chars, isEscape: isEscape, isReturn: isReturn); return true }
        if let p = draftPicker { handleDraftPicker(p, chars: chars, isEscape: isEscape, isReturn: isReturn); return true }
        // The account list of a draft's From line; a ⌘ key closes it and does what it does.
        if let c = compose, c.picking != nil, confirm == nil {
            if !flags.contains(.command) { draftAccountKey(c, chars, keyCode: event.keyCode, isEscape: isEscape, isReturn: isReturn); return true }
            closeDraftAccounts(c)
        }

        if flags.contains(.command) && !flags.contains(.option) && !flags.contains(.control) {
            let shifted = flags.contains(.shift)
            // ⌘⇧↩ during a send's 10 s: it goes out now (`u` calls it back).
            if isReturn, shifted, send.canUndo, confirm == nil { send.sendNow(); return true }
            // The question before sending: only ⌘↩ sends, and never the press that opened it, held down.
            if isReturn, !shifted, let c = confirm, agentAccess.approval == nil, question == nil {
                if !event.isARepeat, c.picking == nil { confirmSend() }
                return true
            }
            if confirm == nil, deleteDraft == nil,
               handleDraftCommand(event, chars: chars.lowercased(), shifted: shifted, isReturn: isReturn, inText: inText) {
                return true
            }
            if chars.lowercased() == "j", !shifted, case .thread = screen, let vm = threadVM {
                if mail.sessions.session(for: vm.threadId) == nil { askAgent(vm); return true }
                if !vm.showPane { vm.showPane = true; return true }
            }
            if chars.lowercased() == "j", !shifted, AgentFocus.toggle(in: NSApp.keyWindow) { return true }
            switch (chars.lowercased(), shifted) {
            case (",", false): openSettings(); return true
            case ("q", false): NSApp.terminate(nil); return true
            case ("w", false): NSApp.keyWindow?.performClose(nil); return true
            case ("r", false): fetchNow(); return true
            case ("[", false):
                if case .settings = screen { stepSettingsTab(-1); return true }
            case ("]", false):
                if case .settings = screen { stepSettingsTab(1); return true }
            default: break
            }
            return false
        }

        // In the draft editor every other key belongs to Vim.
        if inEditor { return false }

        // ⌃D / ⌃U: half a page down / up (thread: scroll; lists: move the selection). Not in a text field, where
        // they edit text.
        if flags == [.control], !inText, ["d", "u"].contains(chars.lowercased()) {
            let down = chars.lowercased() == "d"
            if let c = confirm, c.full { reviewScroller.halfPage(down: down); return true }
            if case .thread = screen, let vm = threadVM { vm.scroller.halfPage(down: down); return true }
            if case .tab(let n) = screen, Self.mailbox(forTab: n) != nil { moveCursor(down ? 10 : -10); return true }
            return false
        }

        // Overlays first. Google's approval for an agent's call comes before everything else.
        if let a = agentAccess.approval {
            let choices = a.approval.choices.map(\.id)
            if isReturn, choices.contains("ALLOW_ONCE") { agentAccess.answer("ALLOW_ONCE"); return true }
            if isEscape { agentAccess.answer("DENY_ONCE"); return true }
            if chars == "a", choices.contains("ALLOW_TOOL_ALWAYS") { agentAccess.answer("ALLOW_TOOL_ALWAYS"); return true }
            if let n = Int(chars), n >= 1, n <= choices.count { agentAccess.answer(choices[n - 1]); return true }
            return true
        }
        if let p = agentPicker {
            let r = p.handle(chars: chars, keyCode: event.keyCode, shifted: flags.contains(.shift))
            if r.close {
                agentPicker = nil
                if let choice = r.start { p.onChoose(choice) }
            }
            return true
        }
        if let q = question {
            question = nil
            if chars == "y" && !isEscape { q.yes() } else { mail.notice = q.noNotice; q.no?() }
            return true
        }
        if let p = statusPicker {
            handleStatusPicker(p, chars: chars, isEscape: isEscape, isReturn: isReturn)
            return true
        }
        if let p = deferPicker {
            handleDeferPicker(p, event: event, chars: chars, isEscape: isEscape, isReturn: isReturn)
            return true
        }
        if let c = confirm {
            if sendAccountKey(chars, keyCode: event.keyCode, isEscape: isEscape, isReturn: isReturn) { return true }
            if let r = sendFindKey(chars: chars, keyCode: event.keyCode, flags: flags, isReturn: isReturn) { return r }
            // Read the email (⌃D ⌃U, j k, g G), then ⌘↩ sends (above). An agent's request is also turned to how it is
            // sent (h), gets another signature (s), is changed first (e) or declined (esc).
            if flags == [.control], chars.lowercased() == "d" || chars.lowercased() == "u" {
                reviewScroller.halfPage(down: chars.lowercased() == "d"); return true
            }
            switch chars {
            case "j": reviewScroller.scroll(by: 60)
            case "k": reviewScroller.scroll(by: -60)
            case "g": reviewScroller.scroll(by: -1_000_000)
            case "G": reviewScroller.scroll(by: 1_000_000)
            case "a": pickSendAccount()
            case "L": toggleSendTracking()
            case "e" where c.full: declineSendRequest(edit: true)
            case "y" where c.full: openVersions(draftId: c.record.draftId, readOnly: true)
            case "h" where c.full: reviewAsSent.toggle()
            case "s" where c.full: swapReviewSignature()
            default:
                if isEscape { if c.full { declineSendRequest(edit: false) } else { cancelSend() } }
                if isReturn { sendHint += 1 }
            }
            return true
        }
        if signOutAsk != nil { handleSignOut(chars: chars, isEscape: isEscape, isReturn: isReturn); return true }
        if deleteDraft != nil {
            if isEscape { deleteDraft = nil; return true }
            if isReturn { confirmDelete(); return true }
            return true
        }

        if let r = findKeys(chars: chars, keyCode: event.keyCode, flags: flags, isReturn: isReturn, inText: inText, inEditor: inEditor) { return r }
        // A signature's name or text in Settings → Signatures: esc leaves the field (kept); ↩ in the name goes on
        // to the text.
        if case .settings = screen, signatureEditing != nil, inText {
            if isEscape { endSignatureEdit(); return true }
            if isReturn, signatureEditing == .name { saveSignatures(); signatureEditing = .text; return true }
            return false
        }
        if case .settings = screen, let edit = accountEdit, inText {
            if isReturn { saveIdentity(name: edit.field == .name ? edit.text : nil, about: edit.field == .about ? edit.text : nil) }
            if isReturn || isEscape { accountEdit = nil; NSApp.keyWindow?.makeFirstResponder(nil); return true }
            return false
        }
        // A tracking label name in Settings → Account.
        if case .settings = screen, labelEditing, inText {
            if isEscape { endLabelEdit(keep: false); return true }
            if isReturn { endLabelEdit(keep: true); return true }
            return false
        }
        if nameStep, !isSettingsScreen, let r = handleNameStep(chars: chars, flags: flags, isEscape: isEscape, isReturn: isReturn, inText: inText) { return r }
        if inText {
            // `esc` leaves a field first (§7); a second `esc` closes.
            if isEscape, case .draft = screen { NSApp.keyWindow?.makeFirstResponder(nil); compose?.field = nil; return true }
            return isEscape ? closeAnything() : false
        }

        if event.characters == "?" { openHelp(); return true }

        // Screens without mail.
        if case .settings = screen { return handleSettings(chars: chars, isEscape: isEscape, isReturn: isReturn) }
        if isPaused { return false }
        if nameStep { return false }
        if agentStep, mail.accountState == .ready || mail.accountState == .filtersStep {
            return handleAgentStep(chars: chars, isEscape: isEscape, isReturn: isReturn)
        }
        switch mail.accountState {
        case .signedOut, .failed:
            let setup = mail.clientSetup
            if chars == "h" { GuideWindow.open(self, "google-client"); return true }
            if isEscape, isAdding { finishLater(); return true }
            if chars == "x", isAdding { hub.dropSetup(self); return true }
            if chars == "n", setup.canStartOver { setup.startOver(); return true }
            if chars == "w" { setup.kind = .workspace; return true }
            if chars == "p" { setup.kind = .personal; return true }
            if chars == "X", let agent = mail.sessions.session(kind: .googleSetup) {
                mail.sessions.delete(agent); mail.notice = "setup agent ended and deleted"; return true
            }
            if chars == "b", let agent = mail.sessions.session(kind: .googleSetup), mail.sessions.isLive(agent) {
                mail.sessions.reopenBrowser(agent); return true
            }
            if chars == "a", let agent = mail.sessions.session(kind: .googleSetup), mail.sessions.isLive(agent) {
                _ = AgentFocus.toggle(in: NSApp.keyWindow); return true
            }
            if !setup.hasClient {
                switch chars {
                case "i": setup.importClient(); return true
                case "a":
                    let sessions = mail.sessions
                    agentPicker = AgentPicker(title: "Google client setup · \(setup.kind.title)") { choice in
                        if let old = sessions.session(kind: .googleSetup) { sessions.delete(old) }
                        setup.startAgent(sessions: sessions, choice: choice)
                    }
                    return true
                case "o": setup.openConsole(); return true
                case "y": setup.copyPath(); mail.notice = "path copied"; return true
                default: if isReturn { setup.check(); return true }
                }
                return false
            }
            if chars == "o", mail.gmailAPIOff { setup.openGmailAPI(); return true }
            if isReturn { mail.beginSignIn(); return true }
            return false
        case .storageFailed:
            if isReturn { mail.loadAccount(); return true }
            return false
        case .signingIn:
            if isEscape { mail.cancelSignIn(); return true }
            if chars == "r" { mail.reopenBrowser() }
            if chars == "y" { mail.copySignInLink() }
            if chars == "h" { GuideWindow.open(self, "sign-in") }
            return true
        case .filtersStep where toolsStep:
            return handleToolsStep(chars: chars, isEscape: isEscape, isReturn: isReturn)
        case .filtersStep:
            if isReturn { mail.finishFiltersStep(); return true }
            if chars == "h" { GuideWindow.open(self, "mail-filters"); return true }
            if isEscape, isAdding { finishLater(); return true }
            if chars == "l", !look.isMail, !isAdding { LoginItem.shared.toggle(); return true }
            return ["j", "k", " ", "a", "o", "r"].contains(chars) && mail.filters.handleKey(chars)
        case .unknown:
            return false
        case .ready:
            break
        }

        // The Session Center (7) and the grouped search results (8) (MailSessions.swift, MailSearch.swift).
        if flags.subtracting(.shift).isEmpty, !isEscape {
            if case .tab(7) = screen, let r = handleMailSessionsTab(chars: chars, keyCode: event.keyCode, isReturn: isReturn) { return r }
            if case .tab(8) = screen, !goPending, !zPending,
               let r = handleResults(chars: chars, keyCode: event.keyCode, isReturn: isReturn, shift: flags.contains(.shift)) { return r }
        }

        if goPending {
            goPending = false
            switch chars {
            case "i": goTab(1)
            case "m": goTab(2)
            case "w": goTab(3)
            case "d": goTab(4)
            case "t": goTab(5)
            case "a": goTab(6)
            case "s": goTab(7)
            case "/": goTab(8)
            case "f": goTab(9)
            case "g": selectEdge(last: false)
            default: break
            }
            return true
        }
        if zPending {
            zPending = false
            let places: [String: ScrollPlace] = ["z": .center, "t": .top, "b": .bottom]
            if let place = places[chars], flags.isEmpty { scrollCommand = ScrollCommand(place: place, tick: scrollCommand.tick + 1) }
            return true
        }
        if chars == "z", flags.isEmpty, hasScrollList { zPending = true; return true }

        // `u` during a send hold cancels it and reopens the draft (§23.3).
        if chars == "u", flags.isEmpty, send.canUndo { send.cancel(); return true }
        if case .draft = screen {
            if isEscape { leavingPane { Task { await self.closeDraft() } }; return true }
            // `i` puts the cursor back in the text (after esc left it), with a search at its match.
            if chars == "i", flags.isEmpty { compose?.find.placeCursor(); compose?.focusEditor(); return true }
            if chars == "a", flags.isEmpty { pickDraftAccount(); return true }
            if isTab { compose?.field = flags.contains(.shift) ? .subject : .to; return true }
            if isReturn { compose?.find.placeCursor(); compose?.focusEditor(); return true }
            return false
        }
        if isEscape, case .thread = screen, let vm = threadVM, vm.full { vm.full = false; return true }
        if isEscape, case .thread = screen, let vm = threadVM, vm.showPane { leavingPane { vm.showPane = false }; return true }
        if isEscape { return closeAnything() }

        if case .tab(4) = screen { return handleDraftsTab(chars: chars, isReturn: isReturn) }
        if case .thread = screen, let vm = threadVM { return handleThread(vm, chars: chars, shift: flags.contains(.shift), isReturn: isReturn) }
        // Tab switching and the list.
        if let n = Int(chars), (1...9).contains(n), flags.isEmpty { goTab(n); return true }
        if chars == "g" && flags.isEmpty { goPending = true; return true }
        if chars == "c", flags.isEmpty, case .tab(8) = screen { composeNew(); return true }
        guard case .tab(let n) = screen, Self.mailbox(forTab: n) != nil else { return false }
        let shift = flags.contains(.shift)
        if let g = groupView { return handleGroupView(g, chars: chars, shift: shift, isReturn: isReturn) }
        if let l = link { return handleLink(l, chars: chars, shift: shift, isReturn: isReturn) }
        if let id = mail.selectedId, ThreadGroup.isGroupId(id),
           ["r", "f"].contains(chars.lowercased()) || (shift && chars.lowercased() == "u") {
            mail.notice = "a parent topic is not an email · o opens its threads"
            return true
        }
        // A row that is only in Gmail (`f`): it has to be on this Mac first for anything but looking and downloading.
        if let id = mail.selectedId, mail.filteredRow(id) != nil {
            if chars.lowercased() == "l", shift { trackFiltered(id); return true }
            if ["x", "l", "t", "d", "r"].contains(chars.lowercased()) || (chars.lowercased() == "e" && !shift)
                || (shift && ["s", "u", "i"].contains(chars.lowercased())) {
                mail.notice = "not on this Mac yet · ↩ downloads it"
                return true
            }
        }
        // Rows marked with `x`: ⇧S, l and e act on all of them; every other key on the row under the cursor.
        if markedCount > 0 {
            switch (chars.lowercased(), shift) {
            case ("s", true): summarizeMarked(); return true
            case ("l", false): linkMarked(); return true
            case ("e", false): archiveMarked(); return true
            default: break
            }
        }
        switch (chars.lowercased(), shift) {
        case ("x", false): mail.toggleMarked()
        case ("l", false): if let id = mail.selectedId { startLink(id) }
        case ("v", false) where n == 9: switchFinished()
        case ("j", false): moveCursor(1)
        case ("k", false): moveCursor(-1)
        case ("g", true): selectEdge(last: true)
        case ("o", false): if let id = mail.selectedId { openThread(id) }
        case ("e", false): if let id = mail.selectedId { archiveTracked(id) }
        case ("u", false): undoLast()
        case ("l", true): if let id = mail.selectedId { toggleTracked(id) }
        case ("t", false): if let id = mail.selectedId { openStatusPicker(id) }
        case ("d", false): if let id = mail.selectedId { openDeferPicker(id) }
        case ("s", true): if let id = mail.selectedId { summarize(id) }
        case ("u", true): mail.setUnread(true)
        case ("i", true): if let id = mail.selectedId, ThreadGroup.isGroupId(id) { markTopicRead(id) } else { mail.setUnread(false) }
        case ("e", true): filterSender()
        case ("c", false): composeNew()
        case ("r", false), ("r", true):
            if let id = mail.selectedId, let m = latestMessage(id) { answer(m, all: shift) }
        case ("f", false):
            if n != 6 { mail.notice = "f shows filtered-out mail in 6:all and 8:search" }
            else { toggleFilteredMail() }
        case ("s", false): mail.notice = laterNotice("s")
        default:
            if isReturn, let id = mail.selectedId { openThread(id); return true }
            return false
        }
        return true
    }

    /// ⌘ keys in the draft view and the Drafts tab (§7 Draft view).
    private func handleDraftCommand(_ event: NSEvent, chars: String, shifted: Bool, isReturn: Bool, inText: Bool) -> Bool {
        let isDelete = event.keyCode == 51
        if case .draft = screen, let c = compose {
            switch (chars, shifted) {
            case _ where isReturn && !shifted: if !event.isARepeat { requestSend() }; return true
            case ("s", false):
                Task {
                    let v = await c.settle()
                    mail.notice = v.map { "saved as v\($0.n) · editing goes on as the next version" } ?? "saved · nothing changed since v\(c.latestVersion ?? 0)"
                }
                return true
            case ("e", false):
                if AppSettings.vimEditingOn { c.openVim() } else { mail.notice = "Vim editing is off · Settings → Editor" }
                return true
            case ("n", false): newDraftHere(); return true
            case ("o", false): openDraftPicker(); return true
            case ("r", true): toggleReplyAll(); return true
            case ("y", false): openVersions(draftId: c.record.draftId, readOnly: false); return true
            case ("c", true): c.insertCode?(); return true
            case ("a", true): c.attach(); return true
            case ("b", true): c.showBcc.toggle(); if c.showBcc { c.field = .bcc }; return true
            // In the text (or a field) ⌘⌫ deletes to the start of the line, as everywhere on the Mac.
            case _ where isDelete && !shifted && inText: return false
            case _ where isDelete && !shifted: deleteDraft = c.record; return true
            case _ where isDelete && shifted: c.removeLastAttachment(); return true
            case ("l", false), ("j", false): mail.notice = laterNotice("s"); return true
            default: return false
            }
        }
        if case .tab(4) = screen, draftList.indices.contains(draftsRow) {
            if isReturn && !shifted { if !event.isARepeat { requestSend(draftId: draftList[draftsRow].draftId) }; return true }
            if isDelete && !shifted { deleteDraft = draftList[draftsRow]; return true }
        }
        return false
    }

    private func handleDraftsTab(chars: String, isReturn: Bool) -> Bool {
        if let n = Int(chars), (1...9).contains(n) { goTab(n); return true }
        switch chars {
        case "j": moveDraftRow(1)
        case "k": moveDraftRow(-1)
        case "c": composeNew()
        case "g": goPending = true
        case "G": selectEdge(last: true)
        default:
            if isReturn, draftList.indices.contains(draftsRow) { openDraft(draftList[draftsRow].draftId); return true }
            return false
        }
        return true
    }

    /// `gg` / `G` (vim): the first or last row of the list on screen.
    /// A screen with a list that `zz` `zt` `zb` move: the list tabs, drafts, search, and a thread's messages.
    private var hasScrollList: Bool {
        switch screen {
        case .thread: return true
        case .tab(let n): return Self.mailbox(forTab: n) != nil || n == 4 || n == 8
        default: return false
        }
    }

    func selectEdge(last: Bool) {
        guard case .tab(let n) = screen else { return }
        if groupView != nil { groupView?.row = last ? max(0, (groupView.map { groups.children($0.gid).count } ?? 1) - 1) : 0; return }
        if link != nil { let items = linkItems(); mail.selectedId = last ? items.last?.id : items.first?.id; return }
        switch n {
        case 4: moveDraftRow(last ? 1_000_000 : -1_000_000)
        case 8: results.selectEdge(last: last)
        default: if Self.mailbox(forTab: n) != nil { if hub.inAll { hub.all.edge(last: last) } else { mail.selectEdge(last: last) } }
        }
    }

    var runningThreadSessions: [AgentSessionRecord] {
        mail.sessions.sessions.filter { $0.kind == .thread && mail.sessions.isLive($0) }
    }

    /// Settings → Sessions `x` then `y`: stops every running thread session. Records and history stay; a thread's
    /// next summary starts its session again.
    func stopAllThreadSessions() {
        let running = runningThreadSessions
        for s in running { mail.sessions.stop(s) }
        mail.notice = "stopped \(running.count) thread session\(running.count == 1 ? "" : "s") · their conversations are kept"
    }

    private func laterNotice(_ key: String) -> String {
        "follow-up drafts by an agent arrive in phase 6"
    }

    /// `esc`: the innermost thing closes.
    private func closeAnything() -> Bool {
        if hub.shown.contains(where: \.mail.showsBanner) { hub.shown.forEach { if $0.mail.showsBanner { $0.mail.bannerHidden = true } }; return true }
        if markedCount > 0, case .tab = screen, link == nil, groupView == nil {
            clearMarks()
            mail.notice = "selection cleared"
            return true
        }
        if case .thread = screen { closeThread(); return true }
        if let g = groupView, case .tab = screen { groupView = nil; mail.selectedId = g.gid; return true }
        if case .link = findPlace { cancelLink(); return true }
        if case .tab(8) = screen {
            if find.back != nil { backFromMail() } else { goTab(lastListTab) }
            return true
        }
        return false
    }

    // MARK: tracking status and summaries (DESIGN.md §26)

    func row(_ id: String) -> ThreadRow? {
        if ThreadGroup.isGroupId(id) { return groups.parentRow(id) }
        return mail.visibleRows.first { $0.id == id } ?? tracking.trackedRows.first { $0.id == id } ?? groups.row(id)
    }

    func subject(_ id: String) -> String {
        let s = row(id)?.subject ?? threadVM?.thread?.subject ?? ""
        return s.isEmpty ? "(no subject)" : s
    }

    func isTracked(_ id: String) -> Bool {
        if ThreadGroup.isGroupId(id) { return groups.children(id).contains(where: mail.isTracked) }
        if let r = row(id) { return mail.isTracked(r) }
        return threadVM?.thread.map { mail.isTracked(labels: $0.labelIds) } ?? false
    }

    /// `L`: removing the label finishes the thread, so its status goes too.
    func toggleTracked(_ id: String) {
        if ThreadGroup.isGroupId(id) { toggleGroupTracked(id); return }
        if isTracked(id) { tracking.forget(id) }
        mail.toggleMoss(id)
    }

    /// `e` takes the tracking label off as well (§23.2): the thread is finished.
    /// `e`: a tracked thread still open asks Done or Cancelled first, then is archived keeping its moss label
    /// (user rule 2026-12-10); a finished or untracked one is archived at once. On a parent: every thread.
    func archiveTracked(_ id: String) {
        let open = tracking.targets(id).filter { !(tracking.state($0)?.status.isFinished ?? true) }
        if !open.isEmpty {
            statusPicker = StatusPicker(threadId: id, subject: subject(id), state: tracking.state(id), archiving: true)
            return
        }
        archiveNow(id)
    }

    /// Archives what is in Gmail's inbox; a tracked thread that isn't (it was listed only because it is tracked)
    /// just leaves the inbox tab now that it is finished.
    private func archiveNow(_ id: String) {
        let ids = ThreadGroup.isGroupId(id) ? groups.children(id).map(\.id) : [id]
        let inInbox = ids.filter { mail.anyRow($0)?.labelIds.contains(Gmail.SystemLabel.inbox) ?? false }
        for t in inInbox { mail.archive(t, keepMoss: true) }
        if inInbox.isEmpty { mail.reloadRows() }
    }

    func openStatusPicker(_ id: String) {
        if ThreadGroup.isGroupId(id) {
            mail.notice = "a topic's status comes from its threads · o opens them · e archives them as done or cancelled"
            return
        }
        guard isTracked(id), let st = tracking.state(id) else { mail.notice = "not tracked · L tracks it, then it has a status"; return }
        statusPicker = StatusPicker(threadId: id, subject: subject(id), state: st)
    }

    func openDeferPicker(_ id: String) {
        guard isTracked(id) else { mail.notice = "not tracked · L tracks it, then it can be deferred"; return }
        if !ThreadGroup.isGroupId(id), tracking.isFinished(id) { mail.notice = "finished · t changes it first"; return }
        if ThreadGroup.isGroupId(id), tracking.targets(id).isEmpty { mail.notice = "every thread of this topic is finished"; return }
        deferPicker = DeferPicker(threadId: id, subject: subject(id))
    }

    private func handleStatusPicker(_ p: StatusPicker, chars: String, isEscape: Bool, isReturn: Bool) {
        func set(_ i: Int) {
            guard p.choices.indices.contains(i) else { return }
            let status = p.choices[i]
            statusPicker = nil
            if !p.batch.isEmpty {
                // Marked rows: the choice goes to every tracked thread among them; all of them are archived.
                var tracked = 0
                for part in p.batch {
                    for t in part.model.trackedThreads(in: part.ids) { part.model.tracking.setStatus(t, status); tracked += 1 }
                }
                archive(p.batch)
                clearMarks()
                mail.notice = "\(p.batch.total) archived · \(tracked) tracked marked \(status?.title.lowercased() ?? "done") · u brings them all back"
                return
            }
            tracking.setStatus(p.threadId, status)
            if p.archiving {
                archiveNow(p.threadId)
                mail.notice = "\(status?.title.lowercased() ?? "done") · out of the inbox · kept in 9:finished"
                return
            }
            if let s = status, s.isFinished {
                mail.notice = "\(s.title.lowercased()) · it leaves 2:tracked and stays in 9:finished · t changes it"
                return
            }
            mail.notice = status.map { "status set by hand: \($0.title) · t then a goes back to auto" } ?? "status follows the rules again"
        }
        if isEscape { statusPicker = nil; if p.archiving { mail.notice = "not archived" }; return }
        if isReturn { set(p.row); return }
        let keys = p.choices.map(p.key)
        switch chars {
        case "j": p.row = min(p.choices.count - 1, p.row + 1)
        case "k": p.row = max(0, p.row - 1)
        default: if let i = keys.firstIndex(of: chars) { set(i) }
        }
    }

    // MARK: marked rows (`x`, DESIGN.md §35)

    /// Marked rows in list order (a parent topic stands for its threads).
    var markedInOrder: [String] {
        let order = mail.visibleRows.map(\.id)
        let listed = order.filter(mail.marked.contains)
        return listed + mail.marked.filter { !order.contains($0) }.sorted()
    }

    /// Threads behind list rows: a parent's threads, else the thread.
    private func threads(of ids: [String]) -> [String] {
        ids.flatMap { ThreadGroup.isGroupId($0) ? (groups.group($0)?.threadIds ?? []) : [$0] }
    }

    private func trackedThreads(in ids: [String]) -> [String] {
        threads(of: ids).filter { tracking.state($0) != nil }
    }

    /// `⇧S` with marked rows: each topic's summary in its own session. Topics without a session share one agent
    /// picker; the agent, model and effort picked there start all of them.
    func summarizeMarked() {
        var ready: [(of: SummaryCenter, id: String)] = [], needSession = ready, skipped = 0
        for part in markedParts {
            let m = part.model
            var seen = Set<String>()
            for id in part.ids {
                let newest = ThreadGroup.isGroupId(id) ? nil : m.mail.thread(id)?.1.last?.id
                // A thread inside a topic is summarized as that topic.
                let target = ThreadGroup.isGroupId(id) ? id : (m.groups.group(of: id)?.id ?? id)
                if seen.contains(target) { continue }
                if m.summaries.refusal(target, newestId: target == id ? newest : nil) != nil { skipped += 1; continue }
                seen.insert(target)
                if m.mail.sessions.session(thread: target) != nil { ready.append((m.summaries, target)) } else { needSession.append((m.summaries, target)) }
            }
        }
        clearMarks()
        let skippedText = skipped > 0 ? " · \(skipped) skipped (already summarized or queued)" : ""
        for r in ready { r.of.request(r.id, choice: nil) }
        guard !needSession.isEmpty else {
            mail.notice = ready.isEmpty ? "nothing to summarize\(skippedText)" : "\(ready.count) summar\(ready.count == 1 ? "y" : "ies") queued in their sessions\(skippedText)"
            return
        }
        let count = ready.count, waiting = needSession
        agentPicker = AgentPicker(title: "summary · \(needSession.count) topic\(needSession.count == 1 ? "" : "s") without a session · each gets its own",
                                  initial: SummarySettings.choice) { [weak self] choice in
            for r in waiting { r.of.request(r.id, choice: choice) }
            self?.mail.notice = "\(count + waiting.count) summaries queued · \(waiting.count) new session\(waiting.count == 1 ? "" : "s")\(skippedText)"
        }
    }

    /// `l` with marked rows: they become one topic. A marked parent keeps its id and takes the others in.
    func linkMarked() {
        let parts = markedParts
        if parts.count > 1 {
            mail.notice = "nothing linked · the marked emails are in \(parts.map(\.model.accountTitle).formatted(.list(type: .and))) · a topic can only have emails of one account"
            return
        }
        // The one account they are in, when the cursor is on another one's row.
        if let m = parts.first?.model, m !== self { hub.all.take(m); m.linkMarked(); return }
        let ids = markedInOrder
        guard threads(of: ids).count >= 2 else { mail.notice = "mark two or more threads with x to link them"; return }
        if let gid = ids.first(where: ThreadGroup.isGroupId) {
            let kids = groups.group(gid)?.threadIds ?? []
            link = LinkMode(anchor: gid, editing: gid, checked: kids + ids.filter { $0 != gid && !kids.contains($0) })
        } else {
            link = LinkMode(anchor: ids[0], editing: nil, checked: Array(ids.dropFirst()))
        }
        clearMarks()
        finishLink()
    }

    /// `e` with marked rows: tracked ones still open first ask Done or Cancelled (for every tracked one marked);
    /// then all are archived together, and `u` brings them all back.
    func archiveMarked() {
        let parts = markedParts
        guard let first = parts.first?.ids.first else { return }
        let tracked = parts.flatMap { p in p.model.trackedThreads(in: p.ids).map { (p.model, $0) } }
        if tracked.contains(where: { m, id in !(m.tracking.state(id)?.status.isFinished ?? true) }) {
            statusPicker = StatusPicker(threadId: first, subject: "\(parts.total) marked · \(tracked.count) tracked get this status",
                                        state: nil, archiving: true, batch: parts)
            return
        }
        archive(parts)
        clearMarks()
        mail.notice = "\(parts.total) archived · u brings \(parts.total == 1 ? "it" : "them all") back"
    }

    /// Marked rows of every account that has some, each archived in its own: one undo.
    private func archive(_ parts: [MarkedPart]) {
        // The cursor goes past all of them, not from one account's to the next one's.
        if hub.inAll { hub.all.skip(Set(parts.flatMap { p in p.ids.map(p.model.rowKey) })) }
        MailController.asOneUndo { for p in parts { p.model.archiveBatch(p.ids) } }
        if parts.count > 1 { MailHintState.shared.noteUndoable(archived: parts.reduce(0) { $0 + $1.model.threads(of: $1.ids).count }) }
    }

    /// Archives list rows together. Threads not in Gmail's inbox just leave the inbox tab.
    private func archiveBatch(_ ids: [String]) {
        let all = threads(of: ids)
        let inInbox = all.filter { mail.anyRow($0)?.labelIds.contains(Gmail.SystemLabel.inbox) ?? false }
        if inInbox.isEmpty { mail.reloadRows(); return }
        mail.archive(inInbox, keepMoss: true, listed: ids)
    }

    private func handleDeferPicker(_ p: DeferPicker, event: NSEvent, chars: String, isEscape: Bool, isReturn: Bool) {
        func confirm() {
            guard let date = p.chosen else { mail.notice = "type a date first: 3d · fri · dec 18 · 12/18 15:00"; return }
            tracking.deferThread(p.threadId, until: date)
            deferPicker = nil
            mail.notice = "deferred · waiting for a reply until \(Format.full(date))"
        }
        if p.typing {
            if isEscape { p.typing = false; return }
            if isReturn { confirm(); return }
            if event.keyCode == 51 { if !p.text.isEmpty { p.text.removeLast() }; return }
            if let c = event.characters, c.count == 1, let u = c.unicodeScalars.first, u.value >= 32, u.value < 127 { p.text += c }
            return
        }
        if isEscape { deferPicker = nil; return }
        if isReturn {
            if p.row == p.presets.count && p.text.isEmpty { p.typing = true } else { confirm() }
            return
        }
        switch chars {
        case "j": p.row = min(p.presets.count, p.row + 1)
        case "k": p.row = max(0, p.row - 1)
        case "1", "2", "3", "4": p.row = Int(chars)! - 1; confirm()
        case "c": p.row = p.presets.count; p.typing = true
        default: break
        }
    }

    /// `⇧S`: a summary by the thread's own session; with none yet, the picker asks which agent (preset to the
    /// summary agent).
    func summarize(_ id: String) {
        if !ThreadGroup.isGroupId(id), let g = groups.group(of: id) {
            mail.notice = "this thread is part of a topic · its summary is the topic's"
            summarize(g.id)
            return
        }
        if ThreadGroup.isGroupId(id) {
            if let why = summaries.refusal(id, newestId: nil) { mail.notice = why; return }
            summaries.request(id, choice: nil)
            mail.notice = "the topic's agent is writing its title and description"
            return
        }
        let newest = mail.thread(id)?.1.last?.id
        if let why = summaries.refusal(id, newestId: newest) { mail.notice = why; return }
        if mail.sessions.session(thread: id) != nil {
            summaries.request(id, choice: nil)
            mail.notice = "summarizing with this thread's agent session"
            return
        }
        let summaries = summaries
        agentPicker = AgentPicker(title: "summary · \(subject(id))", initial: SummarySettings.choice) { choice in
            summaries.request(id, choice: choice)
        }
    }

    /// Ask Agent, `⌘J`: starts the agent of a topic that has none and opens it beside the thread. It begins with the
    /// topic's summary, also when there is one already: that is how it gets to know the topic.
    func askAgent(_ vm: ThreadViewModel) {
        let owner = summaries.owner(of: vm.threadId)
        if summaries.isBusy(owner) { mail.notice = "the topic's agent is starting"; return }
        agentPicker = AgentPicker(title: "agent · \(subject(vm.threadId))", initial: SummarySettings.choice) { [weak self, weak vm] choice in
            self?.summaries.request(owner, choice: choice)
            vm?.showPane = true
        }
    }

    /// `⇧S` in a thread: a summary of the selected message by the topic's session, queued behind its other jobs.
    /// The topic's summary is asked from the list.
    func summarizeMessage(_ vm: ThreadViewModel) {
        guard vm.messages.indices.contains(vm.selected) else { return }
        let m = vm.messages[vm.selected]
        let thread = vm.threadId
        if let why = summaries.messageRefusal(thread: thread, message: m.id) { mail.notice = why; return }
        let summaries = summaries
        let owner = summaries.owner(of: thread)
        if mail.sessions.session(thread: owner) != nil {
            summaries.requestMessage(thread: thread, message: m.id, choice: nil, automatic: false)
            let n = summaries.ahead(SummaryCenter.messageKey(m.id))
            mail.notice = n == 0 ? "summarizing this message with the topic's session" : "queued · \(n) ahead in the topic's session"
            return
        }
        agentPicker = AgentPicker(title: "message summary · \(subject(thread))", initial: SummarySettings.choice) { choice in
            summaries.requestMessage(thread: thread, message: m.id, choice: choice, automatic: false)
        }
    }

    /// The agent, model and effort the picker starts on for a new session.
    private func chooseDefaultAgent() {
        agentPicker = AgentPicker(title: "agent for new sessions · every new session still asks",
                                  initial: AgentCatalog.defaultChoice(for: AgentCatalog.lastAgent)) { [weak self] choice in
            AgentCatalog.remember(choice)
            self?.objectWillChange.send()
        }
    }

    private func chooseSummaryAgent() {
        agentPicker = AgentPicker(title: "summary agent · used for automatic summaries", initial: SummarySettings.choice) {
            [weak self] choice in
            SummarySettings.choice = choice
            self?.objectWillChange.send()
        }
    }

    private func handleThread(_ vm: ThreadViewModel, chars: String, shift: Bool, isReturn: Bool) -> Bool {
        switch (chars.lowercased(), shift) {
        case ("j", false): if vm.full { vm.scroller.scroll(by: 72) } else { vm.move(1) }
        case ("k", false): if vm.full { vm.scroller.scroll(by: -72) } else { vm.move(-1) }
        case ("v", false):
            if vm.open == nil { vm.openSelected() }
            vm.showHTML = false
            vm.full.toggle()
        case ("o", false):
            // `o` on the message that is already open closes it.
            if vm.open == vm.selected { vm.collapse() } else { vm.openSelected() }
        case ("m", false):
            vm.inlineImages.toggle()
            if vm.inlineImages { vm.showHTML = false }
            mail.notice = vm.inlineImages ? "images shown in the text · remote images load with i" : "images hidden"
        case ("o", true): vm.collapse()
        case ("e", false): archiveTracked(vm.threadId); closeThread()
        case ("l", true): toggleTracked(vm.threadId); refreshThreadSoon(vm)
        case ("l", false) where link != nil: toggleLinkInside(vm.threadId)
        case ("t", false): openStatusPicker(vm.threadId)
        case ("d", false): openDeferPicker(vm.threadId)
        case ("s", true): summarizeMessage(vm)
        case ("x", true):
            guard let s = mail.sessions.session(for: vm.threadId) else { mail.notice = "this thread has no agent session"; return true }
            if let armed = vm.deleteArmedAt, Date().timeIntervalSince(armed) < 4 {
                vm.deleteArmedAt = nil
                vm.showPane = false
                mail.sessions.delete(s)
                mail.notice = "agent session deleted · its history is gone · the summary stays"
            } else {
                vm.deleteArmedAt = Date()
                mail.notice = "⇧X again to delete this thread's agent session (\(s.agent.title)) and its history"
            }
        case ("u", true): mail.setUnread(true, vm.threadId); closeThread()
        case ("i", true): mail.setUnread(false, vm.threadId)
        case ("u", false): undoLast()
        case ("a", false): vm.nextAttachment()
        case ("s", false):
            if vm.chosenAttachment != nil { vm.useAttachment(mail, save: true) } else { mail.notice = laterNotice("s") }
        case ("h", false): if vm.openMessage?.htmlBody != nil { vm.showHTML.toggle(); vm.full = false }  // `i` holds for the message
        case ("i", false): if vm.showHTML || vm.inlineImages { vm.remoteImages = true }
        case ("e", true): filterSender()
        case ("c", false): composeNew()
        case ("r", false), ("r", true):
            if vm.messages.indices.contains(vm.selected) { answer(vm.messages[vm.selected], all: shift) }
        case ("f", true):
            if vm.messages.indices.contains(vm.selected) { answer(vm.messages[vm.selected], all: false, forward: true) }
        case ("d", true):
            if let d = mail.drafts?.draft(forThread: vm.threadId) { openDraft(d.draftId) } else { mail.notice = "this topic has no draft"; reloadDrafts() }
        case ("f", false): mail.notice = laterNotice("s")
        default:
            // 1–9 switch tabs from a thread too; coming back to its tab shows the list.
            if let n = Int(chars), (1...9).contains(n) { goTab(n); return true }
            if isReturn {
                if vm.chosenAttachment != nil { vm.useAttachment(mail, save: false) } else { vm.openSelected() }
                return true
            }
            return false
        }
        return true
    }

    private func refreshThreadSoon(_ vm: ThreadViewModel) {
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            vm.load(from: mail)
        }
    }


    private func handleSettings(chars: String, isEscape: Bool, isReturn: Bool) -> Bool {
        // The stop-all question takes the next key: `y` stops, anything else keeps them running.
        if stopAllArmed {
            stopAllArmed = false
            if chars == "y" { stopAllThreadSessions() } else { mail.notice = "thread sessions kept running" }
            return true
        }
        if isEscape, settingsTab == .account, labelsChanged, labelBusy == nil {
            labelDraft = []
            mail.notice = "label changes discarded"
            return true
        }
        if isEscape { closeSettings(); return true }
        switch settingsTab {
        case .general:
            switch chars {
            case "j": stepRow(1)
            case "k": stepRow(-1)
            case " ": if generalRow == .replyWindow { cycleReplyWindow() } else if generalRow == .look { switchLook(to: .mail) } else if generalRow == .openAtLogin { LoginItem.shared.toggle() } else if generalRow == .updates { toggleAutomaticUpdates() }
            case "u": Updates.shared.press()
            case "a": toggleAutomaticUpdates()
            case "l": LoginItem.shared.toggle()
            case "o": openLibrary()
            case "n": newLibrary()
            case "b": backUpLibrary()
            case "i":
                if generalRow == .dataFolder, case .unavailable(_, let p) = dataFolder.state, p.canInitialize {
                    initializeDataFolder()
                }
            default:
                if isReturn {
                    switch generalRow {
                    case .dataFolder: openLibrary()
                    case .look: switchLook(to: .mail)
                    case .replyWindow: cycleReplyWindow()
                    case .openAtLogin: LoginItem.shared.toggle()
                    case .updates: Updates.shared.press()
                    default: break
                    }
                }
            }
        case .mailFilters: _ = mail.filters.handleKey(chars, isReturn: isReturn)
        case .accounts:
            if chars == "L" { toggleTrackSent() }
            else if isReturn { if hub.models.indices.contains(accountsRow) { hub.show(hub.models[accountsRow]) } }
            else { _ = accountsKey(chars, row: accountsRow) { accountsRow = $0 } }
        case .agentAccess:
            if chars == "g", mail.account != nil { closeSettings(); agentAccess.reload(); agentStep = true }
            if chars == "t", agentAccess.signedIn { agentAccess.test() }
        case .diagnostics: _ = diagnosticsKey(chars)
        case .sessions:
            switch chars {
            case "j": sessionsRow = SessionsRow(rawValue: sessionsRow.rawValue + 1) ?? sessionsRow
            case "k": sessionsRow = SessionsRow(rawValue: sessionsRow.rawValue - 1) ?? sessionsRow
            case "x":
                let running = runningThreadSessions.count
                if running == 0 { mail.notice = "no thread session is running" } else { sessionsRow = .threadSessions; stopAllArmed = true }
            case " ": toggleSessionsRow()
            default:
                if isReturn {
                    switch sessionsRow {
                    case .newSessions: chooseDefaultAgent()
                    case .summaryAgent: chooseSummaryAgent()
                    default: toggleSessionsRow()
                    }
                }
            }
        case .editor:
            var st = AppSettings.load()
            switch chars {
            case "j": editorRow = EditorRow(rawValue: min((st.vimEditing ? EditorRow.joinOnSave : .vim).rawValue, editorRow.rawValue + 1)) ?? editorRow
            case "k": editorRow = EditorRow(rawValue: editorRow.rawValue - 1) ?? editorRow
            case "-", "+", "=":
                let step = chars == "-" ? -1 : 1
                switch editorRow {
                case .lineWidth: st.wrapWidth = min(120, max(50, st.wrapWidth + step))
                case .keepVersions: st.keepVersions = min(500, max(10, st.keepVersions + 10 * step))
                default: return true
                }
                st.save(); objectWillChange.send()
            case " ":
                switch editorRow {
                case .vim: st.vimEditing.toggle()
                case .wrapOnOpen where st.vimEditing: st.wrapOnOpen.toggle()
                case .joinOnSave where st.vimEditing: st.joinOnSave.toggle()
                default: break
                }
                st.save(); objectWillChange.send()
            default: break
            }
        case .notifications:
            switch chars {
            case "j": notificationsRow = min(3, notificationsRow + 1)
            case "k": notificationsRow = max(0, notificationsRow - 1)
            case " ": toggleNotificationsRow()
            default: if isReturn { toggleNotificationsRow() }
            }
        case .integrations:
            let last = AgentSkillInstall.targets.count
            switch chars {
            case "j": integrationsRow = min(last, integrationsRow + 1)
            case "k": integrationsRow = max(0, integrationsRow - 1)
            default:
                let backspace = chars == "\u{7F}" || chars == "\u{08}"
                guard isReturn || backspace else { break }
                integrationError = nil
                do {
                    if integrationsRow == 0 {
                        if isReturn, AgentSkillInstall.cliLinks.isEmpty { installCLI() }
                    } else {
                        let t = AgentSkillInstall.targets[integrationsRow - 1]
                        let df = mail.dataFolder
                        switch AgentSkillInstall.state(t, df) {
                        case .notInstalled, .other:
                            if isReturn { try AgentSkillInstall.install(t, df); mail.notice = "Gmail skill installed for \(t.title)" }
                        case .installed(nil):
                            if backspace { AgentSkillInstall.uninstall(t, df); mail.notice = "Gmail skill link removed for \(t.title)" }
                        default: break
                        }
                    }
                } catch {
                    integrationError = "\(error)"
                    AppLog.error("agents", "skill or command not installed: \(error)")
                }
                integrationsRevision += 1
            }
        case .signatures:
            handleSignatures(chars: chars, isReturn: isReturn)
        case .account:
            guard labelBusy == nil else { return true }
            switch chars {
            case "j": labelRow = min(2, labelRow + 1)
            case "k": labelRow = max(0, labelRow - 1)
            case "a": applyLabels(migrate: false)
            case "m": applyLabels(migrate: true)
            case "n": accountEdit = AccountEdit(field: .name, text: mail.account?.name ?? "")
            case "d": accountEdit = AccountEdit(field: .about, text: mail.account?.description ?? "")
            case "c":
                let all = AccountColor.allCases, i = mail.account?.color.flatMap(all.firstIndex) ?? -1
                saveIdentity(color: all[(i + 1) % all.count])
            case "i": mail.signInAgain()
            default: if isReturn, mail.account != nil { beginLabelEdit() }
            }
            if chars == "x" { askSignOut() }
            // Only the person's own client file; the one built into the app is nothing to look at.
            if chars == "f", let a = mail.account,
               let path = AccountClient(folder: mail.dataFolder, accountId: a.id).resolved(a.googleClient), path != a.googleClient.bundledPath {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
            if isReturn, mail.account == nil { closeSettings(); mail.beginSignIn() }
        default: break
        }
        return true
    }

    /// The agent-access step (DESIGN.md §37): `↩` signs in (or continues), `i` imports the client JSON, `a` the setup
    /// agent, `t` tests, `s` skips.
    private func handleAgentStep(chars: String, isEscape: Bool, isReturn: Bool) -> Bool {
        let access = agentAccess
        let sessions = mail.sessions
        if chars == "X", let agent = sessions.session(kind: .googleSetup) {
            sessions.delete(agent); mail.notice = "setup agent ended and deleted"; return true
        }
        if chars == "b", let agent = sessions.session(kind: .googleSetup), sessions.isLive(agent) {
            sessions.reopenBrowser(agent); return true
        }
        if access.signingIn {
            if isEscape { access.cancelSignIn() }
            return true
        }
        switch chars {
        case "h": GuideWindow.open(self, "agent-access"); return true
        case "s": leaveAgentStep(); return true
        case "i": if !access.hasClient { access.importClient() }; return true
        case "o": access.openConsole(); return true
        case "t": access.test(); return true
        case "a":
            if let agent = sessions.session(kind: .googleSetup), sessions.isLive(agent) { _ = AgentFocus.toggle(in: NSApp.keyWindow); return true }
            guard !access.hasClient else { return true }
            agentPicker = AgentPicker(title: "Agent access setup · Gmail MCP client") { choice in
                if let old = sessions.session(kind: .googleSetup) { sessions.delete(old) }
                access.startSetupAgent(sessions: sessions, choice: choice)
            }
            return true
        default: break
        }
        if isReturn {
            if access.signedIn {
                agentStep = false
                if let agent = sessions.session(kind: .googleSetup) { sessions.delete(agent) }
            } else if access.hasClient {
                access.beginSignIn()
            }
            return true
        }
        return isEscape ? { agentStep = false; return true }() : false
    }

    func toggleNotificationsRow() {
        guard var a = mail.account else { return }
        var n = a.notify
        switch notificationsRow {
        case 0: n.trackedReplies.toggle()
        case 1: n.afterSummary.toggle()
        case 2: n.threadReplies.toggle()
        case 3: n.allMail.toggle()
        default: return
        }
        a.notifications = n
        do { try mail.saveAccount(a) } catch { mail.failed("settings", "not saved: \(error)") }
    }

    func toggleSessionsRow() {
        switch sessionsRow {
        case .topicSummaries: SummarySettings.auto.toggle()
        case .messageSummaries:
            SummarySettings.autoMessages.toggle()
            if SummarySettings.autoMessages { summaries.autoSummarize(tracking) }
        default: return
        }
        objectWillChange.send()
    }

    private func stepSettingsTab(_ delta: Int) {
        let all = SettingsTab.allCases
        accountEdit = nil
        settingsTab = all[(settingsTab.rawValue + delta + all.count) % all.count]
        if settingsTab == .mailFilters { mail.filters.refresh() }
        if settingsTab == .signatures { loadSignatures() }
    }

    func toggleAutomaticUpdates() {
        if Updates.shared.available { Updates.shared.setAutomatic(!Updates.shared.automatic) }
    }

    /// From a menu: the check shows its progress in Settings → General. An update that is ready installs.
    func updateFromMenu() {
        if Updates.shared.readyVersion == nil {
            openSettings()
            settingsTab = .general
        }
        Updates.shared.press()
    }

    private func stepRow(_ delta: Int) {
        let all = GeneralRow.allCases
        generalRow = all[max(0, min(all.count - 1, generalRow.rawValue + delta))]
    }
}

/// The Mail look's thread beside the list and the one being read (AppModel.peekVM / peekLoading).
@MainActor
final class PeekState: ObservableObject {
    @Published fileprivate(set) var vm: ThreadViewModel?
    @Published fileprivate(set) var loading: String?
}
