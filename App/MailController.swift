import AppKit
import Combine
import MossMailCore
import Network
import SwiftUI
import UserNotifications


/// Account, sync schedule, list rows, undo and fetch health (DESIGN.md §5, §23.2, §23.3, §23.11).
@MainActor
final class MailController: ObservableObject {
    enum AccountState: Equatable {
        /// No data folder: nothing is known.
        case unknown
        case signedOut
        case signingIn(step: Int, url: URL?)
        /// Signed in; the mail filters step before the first download (DESIGN.md §43.5).
        case filtersStep
        case ready
        case failed(String)
        /// Signed in, but the data folder's files can't be used: `inaccessible` when they can't be read or written
        /// (the disk is gone or came back unusable), else the mail index itself failed. Not a sign-in problem: the
        /// screen says so, shows the folder path, and `↩` tries again.
        case storageFailed(String, inaccessible: Bool)
    }

    @Published private(set) var accountState: AccountState = .unknown {
        didSet { if accountState != oldValue { logState() } }
    }
    @Published private(set) var account: AccountRecord?
    @Published private(set) var progress = SyncProgress()
    @Published private(set) var rows: [ThreadRow] = []
    @Published private(set) var counts: [Mailbox: Int] = [:]
    /// Every thread in Gmail's inbox (for the 1:inbox count).
    @Published private(set) var inboxRows: [ThreadRow] = []
    /// The 1:inbox tab count: topics as the list shows them, a group of linked threads counted once (DESIGN.md §31).
    var inboxTopics: Int { (fold?(inboxRows) ?? inboxRows).count }
    @Published var mailbox: Mailbox = .inbox
    var selectedId: String? {
        get { selection.id }
        set { if selection.id != newValue { selection.id = newValue } }
    }
    /// Where the selection lives: apart from this controller's other published values, so a j/k move redraws only
    /// the views that show it (they watch this object), not every view that watches the mail or the model.
    let selection = ListSelection()
    /// Threads sliding out after `e`.
    @Published var leaving: Set<String> = []
    /// Rows coming back after `u`: they start where an archived row slides to and slide back in.
    @Published var returning: Set<String> = []
    /// The row `u` just brought back, highlighted for a moment.
    @Published var justRestored: String?
    private var restoreHighlightTask: Task<Void, Never>?
    @Published private(set) var lastFetchAt: Date?
    @Published private(set) var nextFetchAt: Date?
    @Published private(set) var fetching = false
    @Published private(set) var stalledSince: Date?
    @Published var bannerHidden = false
    @Published private(set) var budget = RateBudget.Snapshot(available: 0, inFlight: 0, waiting: 0)
    @Published private(set) var pendingIds: Set<String> = []
    @Published var notice: String?
    /// The account's Gmail filters and which of them are followed (DESIGN.md §43.5).
    let filters = MailFilterCenter()
    /// `f`: the mail those filters keep off this Mac, live in 6:all mail.
    let filtered = FilteredMail()
    /// Local search (`/`): the query typed in the search box. It lives in `searchText`, watched only by the
    /// search fields: a key sends no notice to the rest of the window (DESIGN.md §23.8). The list redraws when
    /// the results come, and shows the query they are for.
    var localQuery: String {
        get { searchText.text }
        set { if searchText.text != newValue { searchText.text = newValue } }
    }
    let searchText = SearchText()
    @Published var searchActive = false
    /// `/` while the search field is open but not focused: focus it again.
    /// New inbox messages after each fetch (the tracking center turns them into notifications).
    var onArrivals: (([SyncEngine.Arrival]) -> Void)?
    @Published var searchFocusTick = 0
    /// ↩ in the field: the cursor leaves it, through the field's focus state (see `refocus`).
    @Published var searchBlurTick = 0
    /// Set by `/` when it opens the field: the field takes the cursor as it appears. Only then: the field also
    /// appears when the list comes back (from a thread, another tab) and must not grab the cursor.
    var searchFocusOnAppear = false
    @Published private(set) var localResults: [ThreadRow]?
    let gmailSearch = GmailSearchController()

    /// The development token (`-devGmailMCP YES`): Gmail is read, never changed.
    let devGmailMCP = UserDefaults.standard.bool(forKey: "devGmailMCP")
    /// Screenshots of a copied data folder (`-previewOnly YES`): no Google at all, no fetching, no changes sent,
    /// no notifications, no automatic summaries. The window shows what is stored.
    let previewOnly = UserDefaults.standard.bool(forKey: "previewOnly")
    /// Gmail is never changed: the development token or a preview.
    var devReadOnly: Bool { devGmailMCP || previewOnly }

    private(set) var engine: SyncEngine?
    private(set) var index: MailIndex?
    private var api: LiveGmailClient?
    /// The account this controller works for; nil while it is being added (DESIGN.md §46).
    private(set) var accountId: String?
    /// An added account signed in: false when it is here already (its own model takes the sign-in).
    var onAccount: ((String) -> Bool)?
    private var signIn: GoogleSignIn?
    let folder: DataFolderMonitor
    private let settings: () -> AppSettings
    private var fetchLoop: Task<Void, Never>?
    /// `fetchSoon` during a fetch: fetch again right after it instead of cancelling it.
    private var fetchAgain = false
    private var backfillTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var undoList: [UndoEntry] = []
    private var asleep = false
    private var pathMonitor: NWPathMonitor?
    private var online = true
    private var stallNotified = false
    var windowInFront: () -> Bool = { false }

    /// Whose line it is in the log, once there are several.
    private var tag: String { AccountHub.shared?.several == true ? "\(accountId ?? "a new account") · " : "" }

    /// Something the person asked for failed: they see why, and the log keeps it.
    func failed(_ area: String, _ text: String) {
        notice = text
        AppLog.error(area, text)
    }

    /// What was asked of Gmail since the last call; nil without a sign-in.
    func requestTotals() -> RequestLog.Totals? { api?.requests.take() }

    struct UndoEntry {
        enum Kind { case archive, mossRemoved }
        var kind: Kind
        /// Every thread the action changed (a batch archive is one entry) and the labels to put back on each.
        var items: [(threadId: String, restore: [String])]
        var subject: String
        var threadId: String { items.first?.threadId ?? "" }

        init(kind: Kind, threadId: String, subject: String, restore: [String]) {
            self.kind = kind
            self.items = [(threadId, restore)]
            self.subject = subject
        }

        init(kind: Kind, items: [(threadId: String, restore: [String])], subject: String) {
            self.kind = kind
            self.items = items
            self.subject = subject
        }
    }

    /// `x` on the list: rows marked for a batch action (DESIGN.md §35). Cleared when a thread opens or the tab changes.
    @Published var marked: Set<String> = []

    func toggleMarked() {
        guard let id = selectedId else { return }
        if marked.contains(id) { marked.remove(id) } else { marked.insert(id) }
    }

    static let stallAfter: TimeInterval = 180

    init(folder: DataFolderMonitor, accountId: String?, settings: @escaping () -> AppSettings) {
        self.folder = folder
        self.accountId = accountId
        self.settings = settings
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.asleep = true }
        }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.asleep = false
                self?.fetchSoon()
            }
        }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let up = path.status == .satisfied
            let how = path.usesInterfaceType(.wifi) ? "Wi-Fi" : path.usesInterfaceType(.wiredEthernet) ? "cable" : path.usesInterfaceType(.cellular) ? "phone" : "other"
            let now = up ? "network: \(how)\(path.isConstrained ? ", low data mode" : "")" : "no network"
            // macOS reports a path again and again without a change that matters here, and to every account's monitor.
            if now != Self.knownPath { Self.knownPath = now; AppLog.info("mac", now) }
            Task { @MainActor in
                guard let self else { return }
                let wasDown = !self.online
                self.online = up
                if up && wasDown { self.fetchSoon() }
            }
        }
        monitor.start(queue: Self.pathQueue)
        pathMonitor = monitor
    }

    deinit { pathMonitor?.cancel() }

    nonisolated private static let pathQueue = DispatchQueue(label: "com.bite.moss.email.path")
    /// Only on `pathQueue`.
    nonisolated(unsafe) private static var knownPath = ""

    // MARK: data folder and account

    /// Made once per path: building one turns the path into a file URL, which asks the disk, and the views ask
    /// for it on every draw.
    var dataFolder: DataFolder {
        let raw = folder.path
        if let m = dataFolderMemo, m.raw == raw { return m.folder }
        let f = DataFolder(path: raw)
        dataFolderMemo = (raw, f)
        return f
    }
    private var dataFolderMemo: (raw: String, folder: DataFolder)?

    /// The folder went away, or the account leaves the app: everything that touches the folder stops, and the index file
    /// on it is closed.
    func close() {
        stopSync()
        engine = nil
        closeIndex()
        api = nil
        filters.detach()
        filtered.detach()
        rows = []
        if accountState != .unknown { accountState = .unknown }
    }

    /// Reads its `account.json` and `auth/sync.json`; starts sync when signed in.
    func loadAccount() {
        guard folder.state.isReady else { accountState = .unknown; return }
        let df = dataFolder
        if engine != nil { stopSync(); engine = nil }
        closeIndex()
        do {
            let start = Date()
            index = try MailIndex(path: df.path + "/" + MailIndex.fileName)
            indexRetries = 0
            AppLog.info("library", "index open · \(AppLog.took(since: start))")
        } catch {
            AppLog.warn("library", "the index didn't open, try \(indexRetries + 1): \(error)")
            // A disk that just came back can fail for a moment: try again a few times before saying so.
            if indexRetries < 3 {
                indexRetries += 1
                accountState = .unknown
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.loadAccount() }
            } else {
                indexRetries = 0
                accountState = .storageFailed("\(error)", inaccessible: isAccessProblem(error))
            }
            return
        }
        sessions.attach(folder: df)
        Task.detached(priority: .utility) { df.removeLeftovers() }
        let known = accountId.flatMap { MailStore(folder: df, accountId: $0).loadAccount() }
        if previewOnly {
            if let known { start(record: known, tokens: PreviewTokens(), readOnly: true) } else { accountState = .signedOut }
            return
        }
        if devGmailMCP {
            Task { await startDev(existing: known) }
            return
        }
        guard let record = known, let refresh = TokenFile.loadSync(folder: df, record: record),
              let config = try? AccountClient(folder: df, accountId: record.id).load(record.googleClient) else {
            accountState = .signedOut
            return
        }
        start(record: record, tokens: RefreshingTokenProvider(config: config, refreshToken: refresh), readOnly: false)
    }

    private var indexRetries = 0

    /// Its name, description, colour or notifications were changed outside this controller (an update's page).
    func readAccountAgain() {
        guard let id = accountId, account != nil, let r = MailStore(folder: dataFolder, accountId: id).loadAccount() else { return }
        account = r
        Task { await engine?.setAccount(r) }
    }

    /// `-startStorageFailed`: screenshots of the storage screen without unplugging a disk.
    func showStorageFailedForTest(inaccessible: Bool) {
        stopSync()
        accountState = .storageFailed(inaccessible ? "index: disk I/O error" : "index: database disk image is malformed",
                                      inaccessible: inaccessible)
    }

    /// `-previewOnly` screenshots of the setup screens (Mail look): any account state, without Google.
    private func logState() {
        let log = AppLog.shared
        switch accountState {
        case .unknown: break
        case .signedOut: log.write(.info, "account", "\(tag)signed out")
        case .signingIn(let step, _): log.write(.info, "account", "\(tag)signing in, step \(step)")
        case .filtersStep: log.write(.info, "account", "\(tag)signed in, setting up")
        case .ready: log.write(.info, "account", "\(tag)ready")
        case .failed(let why): log.write(.error, "account", "\(tag)sign-in failed: \(why)")
        case .storageFailed(let why, _): log.write(.error, "folder", "the mail files can't be used: \(why)")
        }
    }

    /// The first download's card over the inbox, from the moment the filters step ends until the person closes it.
    @Published var firstDownload = false
    /// Whether sent emails start tracked, one switch for all accounts.
    var trackSent: () -> Bool? = { nil }

    func forgetNameForPreview() {
        guard previewOnly else { return }
        account?.name = nil
        account?.description = nil
    }

    func showStateForPreview(_ state: AccountState) {
        guard previewOnly else { return }
        stopSync()
        accountState = state
    }

    /// The error came from the data folder's files not being readable or writable (rather than from Google or
    /// from inside the index): an I/O, permission or missing-file error, or the folder failing its own check now.
    func isAccessProblem(_ error: Error) -> Bool {
        if let e = error as? MailIndex.IndexError { return e.isAccessProblem }
        if !dataFolder.check().isReady { return true }
        var e: NSError? = error as NSError
        while let n = e {
            if n.domain == NSPOSIXErrorDomain, [EIO, ENXIO, ENOENT, EACCES, EPERM, EROFS, ENODEV, ESTALE].contains(Int32(n.code)) { return true }
            if n.domain == NSCocoaErrorDomain, [NSFileNoSuchFileError, NSFileReadNoSuchFileError, NSFileReadNoPermissionError,
                                                NSFileReadUnknownError, NSFileWriteNoPermissionError, NSFileWriteUnknownError,
                                                NSFileWriteVolumeReadOnlyError].contains(n.code) { return true }
            e = n.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Closes the index file for everyone holding it (sync engine, Gmail search), not only this reference.
    private func closeIndex() {
        index?.close()
        index = nil
        gmailSearch.detach()
    }

    /// Development: read Gmail with the gmail skill's token, read-only, before the app's own client exists.
    private func startDev(existing: AccountRecord?) async {
        do {
            let tokens = try RefreshingTokenProvider.gmailMCP()
            let client = LiveGmailClient(tokens: tokens, budget: RateBudget(), readOnly: true)
            let profile = try await client.profile()
            var record = existing ?? AccountRecord(email: profile.emailAddress)
            if record.mossLabelId == nil {
                try await SyncEngine.ensureTrackingLabel(api: client, for: &record, isNew: false, readOnly: true)
            }
            try MailStore(folder: dataFolder, accountId: record.id).saveAccount(record)
            start(record: record, tokens: tokens, readOnly: true, client: client)
        } catch {
            accountState = .failed("development sign-in: \(error)")
        }
    }

    private func start(record: AccountRecord, tokens: AccessTokenProvider, readOnly: Bool, client: LiveGmailClient? = nil) {
        guard let index else { return }
        let live = client ?? LiveGmailClient(tokens: tokens, budget: RateBudget(), readOnly: readOnly)
        self.api = live
        var api: GmailAPI = live
        #if DEBUG
        // A made-up mailbox (`demo-mailbox`) brings a made-up Gmail.
        if previewOnly, let demo = DemoGmail(folder: dataFolder, account: record, index: index) { api = demo }
        #endif
        account = record
        accountId = record.id
        engine = SyncEngine(api: api, folder: dataFolder, account: record, index: index, readOnly: readOnly) { [weak self] p in
            Task { @MainActor in self?.progressChanged(p) }
        }
        // Done / Cancelled labels made on another Mac (or before this account file): found by name, not created.
        if !previewOnly, record.doneLabelId == nil || record.cancelledLabelId == nil {
            Task { [weak self] in
                guard let labels = try? await api.labels(), let self, var r = self.account else { return }
                func find(_ name: String) -> String? { labels.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id }
                r.doneLabelId = r.doneLabelId ?? find(r.doneName)
                r.cancelledLabelId = r.cancelledLabelId ?? find(r.cancelledName)
                guard r != self.account else { return }
                try? MailStore(folder: self.dataFolder, accountId: r.id).saveAccount(r)
                self.account = r
                await self.engine?.setAccount(r)
                self.reloadRows()
                self.onRelabelled?()
            }
        }
        gmailSearch.attach(engine: engine!, api: api, index: index, accountId: record.id)
        filters.attach(self, engine: engine!)
        filtered.attach(self, engine: engine!)
        let sync = MailStore(folder: dataFolder, accountId: record.id).loadSync()
        progress.firstSyncDone = sync.firstSyncDone
        lastFetchAt = sync.lastSuccessAt
        if sync.historyId == nil && !UserDefaults.standard.bool(forKey: "rulesStepDone-\(record.id)") {
            accountState = .filtersStep
            filters.refresh()
        } else {
            LoginItem.shared.setUpBefore()
            accountState = .ready
            startSync()
        }
        reloadRows()
    }

    // MARK: sign-in (DESIGN.md §5)

    let clientSetup = GoogleClientSetup()
    /// After a fresh Google sign-in (not at launch): the agent-access step follows (DESIGN.md §37).
    var onSignedIn: (() -> Void)?
    /// Every agent session the app runs (DESIGN.md §25).
    let sessions = AgentSessions()

    /// Signs in with the client of the account kind the Login screen shows (`w` / `p`).
    func beginSignIn() {
        guard folder.state.isReady else { return }
        if account != nil { signInAgain(); return }
        let kind = clientSetup.kind
        let config: OAuthClientConfig
        do { config = try OAuthClientConfig.load(kind: kind) } catch {
            accountState = .failed("\(error)")
            return
        }
        let s = GoogleSignIn(config: config)
        signIn = s
        accountState = .signingIn(step: 1, url: nil)
        Task {
            do {
                let url = try await s.prepare()
                accountState = .signingIn(step: 1, url: url)
                NSWorkspace.shared.open(url)
                let tokens = try await s.waitForTokens()
                accountState = .signingIn(step: 2, url: url)
                guard let refresh = tokens.refresh_token else { throw AuthError.token("no refresh token") }
                let provider = RefreshingTokenProvider(config: config, refreshToken: refresh)
                let client = LiveGmailClient(tokens: provider, budget: RateBudget())
                let profile = try await client.profile()
                let id = AccountRecord.id(for: profile.emailAddress)
                try TokenFile.save(refresh, email: profile.emailAddress, scope: tokens.scope, folder: dataFolder, accountId: id, kind: .sync)
                try AccountClient(folder: dataFolder, accountId: id).keep(kind)
                clientSetup.check()
                // Its mail may be here from before it was removed: then it goes on from there.
                let known = MailStore(folder: dataFolder, accountId: id).loadAccount()
                var record = known ?? AccountRecord(email: profile.emailAddress)
                record.clientKind = kind
                record.removedAt = nil
                if known == nil { record.trackSent = trackSent() }
                try await SyncEngine.ensureTrackingLabel(api: client, for: &record, isNew: known == nil, readOnly: false)
                try MailStore(folder: dataFolder, accountId: record.id).saveAccount(record)
                accountState = .signingIn(step: 3, url: url)
                accountId = id
                if onAccount?(id) == false { return }
                if index == nil { index = try MailIndex(path: dataFolder.path + "/" + MailIndex.fileName) }
                start(record: record, tokens: provider, readOnly: false, client: client)
                onSignedIn?()
            } catch AuthError.cancelled {
                accountState = .signedOut
            } catch where isAccessProblem(error) {
                accountState = .storageFailed("\(error)", inaccessible: true)
            } catch let error as MailIndex.IndexError {
                accountState = .storageFailed("\(error)", inaccessible: false)
            } catch {
                accountState = .failed("\(error)")
            }
            signIn = nil
        }
    }

    /// Google doesn't take the stored sign-in any more: it was withdrawn there, or ran out. The stored mail stays readable.
    #if DEBUG
    /// `-testSignInEnded YES`: as if Google had ended the sign-in.
    @Published private(set) var signInEnded = UserDefaults.standard.bool(forKey: "testSignInEnded")
    #else
    @Published private(set) var signInEnded = false
    #endif
    @Published private(set) var signingInAgain = false

    /// A fresh sign-in for the account that is here, with its own client file. The window stays as it is.
    func signInAgain() {
        guard let record = account, !signingInAgain, !previewOnly else { return }
        let config: OAuthClientConfig
        do { config = try AccountClient(folder: dataFolder, accountId: record.id).load(record.googleClient) } catch {
            failed("account", "\(error)")
            return
        }
        let s = GoogleSignIn(config: config, loginHint: record.email)
        signIn = s
        signingInAgain = true
        notice = "sign in to \(record.email) in your browser"
        Task {
            do {
                NSWorkspace.shared.open(try await s.prepare())
                let tokens = try await s.waitForTokens()
                guard let refresh = tokens.refresh_token else { throw AuthError.token("no refresh token") }
                let client = LiveGmailClient(tokens: RefreshingTokenProvider(config: config, refreshToken: refresh), budget: RateBudget())
                let email = try await client.profile().emailAddress
                guard AccountRecord.id(for: email) == record.id else {
                    throw AgentOpError("you signed in as \(email), and this account is \(record.email)")
                }
                try TokenFile.save(refresh, email: email, scope: tokens.scope, folder: dataFolder, accountId: record.id, kind: .sync)
                signInEnded = false
                loadAccount()
                notice = "signed in again"
            } catch AuthError.cancelled {
            } catch { failed("account", "not signed in: \(error)") }
            signIn = nil
            signingInAgain = false
        }
    }

    /// The sign-in worked, but the client's Cloud project has the Gmail API switched off (`o` opens its page).
    var gmailAPIOff: Bool { accountState == .failed(GmailError.apiDisabled.description) }

    func reopenBrowser() {
        if case .signingIn(_, let url?) = accountState { NSWorkspace.shared.open(url) }
    }

    func copySignInLink() {
        if case .signingIn(_, let url?) = accountState {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
            notice = "sign-in link copied"
        }
    }

    func cancelSignIn() {
        signIn?.cancel()
        signIn = nil
        if account == nil { accountState = .signedOut }
    }

    /// Takes the account out of the app (§46). `deleteMail`: also everything it has on this Mac (§43.9); Gmail isn't touched.
    func remove(deleteMail: Bool = false) async throws {
        guard var account else { return }
        let loop = fetchLoop, older = backfillTask
        stopSync()
        if !deleteMail {
            account.removedAt = Date()
            try MailStore(folder: dataFolder, accountId: account.id).saveAccount(account)
        }
        TokenFile.delete(folder: dataFolder, accountId: account.id, kind: .sync)
        TokenKeychain.delete(for: account.email)
        engine = nil
        api = nil
        filters.detach()
        filtered.detach()
        self.account = nil
        rows = []
        counts = [:]
        selectedId = nil
        marked = []
        accountState = .signedOut
        guard deleteMail else { return }
        // A fetch that was under way still writes until it notices: waited for, so nothing comes back after.
        await loop?.value
        await older?.value
        let folder = dataFolder, index = index, id = account.id
        try await Task.detached(priority: .userInitiated) {
            try folder.deleteAccount(id)
            try index?.removeAccount(id)
        }.value
        // Signing in again starts from the beginning.
        UserDefaults.standard.removeObject(forKey: "rulesStepDone-\(id)")
        AppLog.shared.write(.info, "account", "the mail on this Mac was deleted")
    }

    /// The mail-filters step is done: the first sync starts.
    func finishFiltersStep() {
        guard let account else { return }
        LoginItem.shared.finishSetup()
        UserDefaults.standard.set(true, forKey: "rulesStepDone-\(account.id)")
        accountState = .ready
        startSync()
    }

    // MARK: fetching (DESIGN.md §23.11)

    var fetchInterval: TimeInterval {
        TimeInterval(windowInFront() ? settings().fetchForegroundSeconds : settings().fetchBackgroundSeconds)
    }

    /// Fetching should be happening now (signed in, data folder there, Mac awake).
    var shouldFetch: Bool { accountState == .ready && folder.state.isReady && !asleep && !paused }

    /// While the library is backed up: what is being fetched is finished or stopped, and nothing starts.
    private var paused = false

    func pauseFetching() async {
        paused = true
        let loop = fetchLoop, older = backfillTask
        stopSync()
        await loop?.value
        await older?.value
    }

    func resumeFetching() {
        paused = false
        if accountState == .ready { startSync() }
    }

    func startSync() {
        guard fetchLoop == nil, engine != nil, !previewOnly, !paused else { return }
        fetchLoop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.fetchOnce()
                if self.fetchAgain { self.fetchAgain = false; continue }
                let wait = self.fetchInterval
                self.nextFetchAt = Date().addingTimeInterval(wait)
                // Coalesced sleep; `fetchSoon` cancels it by restarting the loop.
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
            }
        }
        startBackfill()
    }

    func stopSync() {
        fetchLoop?.cancel()
        fetchLoop = nil
        backfillTask?.cancel()
        backfillTask = nil
        nextFetchAt = nil
    }

    /// Fetch at once (wake, network back, menu opened, after archive/label/send, ⌘R).
    func fetchSoon() {
        guard engine != nil, accountState == .ready else { return }
        // Never cancel a fetch in flight: it would be lost and count as a failure. Fetch again right after it.
        if fetching, fetchLoop != nil { fetchAgain = true; return }
        fetchLoop?.cancel()
        fetchLoop = nil
        startSync()
    }

    /// `⌘R`. Without a sign-in there is nothing to fetch with: Google's page opens.
    func retryNow() {
        if signInEnded { signInAgain(); return }
        filtered.refresh()
        Task {
            await api?.budget.retryNow()
            fetchSoon()
        }
    }

    private func fetchOnce() async {
        guard shouldFetch, let engine, !fetching else { checkStall(); return }
        fetching = true
        defer { fetching = false }
        do {
            let start = Date()
            let added = try await engine.fetch()
            if Date().timeIntervalSince(start) >= 5 { AppLog.info("fetch", "took \(AppLog.took(since: start))") }
            let arrived = await engine.takeArrivals()
            if !arrived.isEmpty { onArrivals?(arrived) }
            lastFetchAt = Date()
            if signInEnded { signInEnded = false }
            // Each publish redraws the window: assigned only when the value changes.
            if stalledSince != nil {
                AppLog.shared.write(.info, "fetch", "works again")
                recovered(newMessages: added)
                stalledSince = nil
            }
            if bannerHidden { bannerHidden = false }
            if !settledSent { settledSent = true; settleSentDrafts() }
        } catch is DataFolderUnavailable {
            // The folder monitor shows its own screen.
        } catch is CancellationError {
            // Stopped by the app (sign-out, folder gone); not a failure.
        } catch {
            AppLog.shared.write(.error, "fetch", "\(tag)failed: \(error)")
            await engine.noteFailure(error)
            if case GmailError.unauthorized = error, !signInEnded { signInEnded = true; bannerHidden = false }
        }
        let pending = await engine.pendingThreadIds
        if pending != pendingIds { pendingIds = pending }
        if let api { let b = await api.budget.snapshot; if b != budget { budget = b } }
        filters.reload()
        reloadRows()
        checkStall()
        ActivityLog.fetched(self)
    }

    /// The draft on screen, which is left alone here.
    var openDraft: () -> String? = { nil }
    var onDraftsSettled: (() -> Void)?
    private var settledSent = false

    /// Drafts whose email Gmail already has as sent, as in a library restored from a backup (DESIGN.md §44): looked for
    /// once Gmail was read, and again when the older mail is here.
    private func settleSentDrafts() {
        guard let drafts, let index else { return }
        let open = Set([openDraft()].compactMap { $0 })
        Task.detached(priority: .utility) { [weak self] in
            guard let n = try? drafts.settleAlreadySent(in: index, except: open), n > 0 else { return }
            await self?.settled(n)
        }
    }

    private func settled(_ n: Int) {
        AppLog.shared.write(.info, "drafts", "\(n) already sent, taken off the drafts")
        notice = n == 1 ? "a draft was already sent · it is in Sent now" : "\(n) drafts were already sent · they are in Sent now"
        onDraftsSettled?()
    }

    private func startBackfill() {
        guard backfillTask == nil, let engine else { return }
        backfillTask = Task { [weak self] in
            var failures = 0
            while !Task.isCancelled {
                guard let self else { return }
                guard self.shouldFetch else { try? await Task.sleep(nanoseconds: 10_000_000_000); continue }
                do {
                    if try await engine.backfill(pages: 1) { self.settleSentDrafts(); break }
                    failures = 0
                    self.reloadRows()
                } catch {
                    AppLog.shared.write(.error, "fetch", "older mail failed: \(error)")
                    failures += 1
                    try? await Task.sleep(nanoseconds: UInt64(min(300, 10 * failures)) * 1_000_000_000)
                }
            }
            self?.backfillTask = nil
            self?.reloadRows()
        }
    }

    private func progressChanged(_ p: SyncProgress) {
        progress = p
        if p.phase == .priority || p.phase == .backfill, p.done % 10 == 0 { reloadRows() }
    }

    /// No successful fetch for 3 minutes while fetching should work (DESIGN.md §23.11).
    func checkStall() {
        guard shouldFetch, let last = lastFetchAt ?? progress.lastSuccess else { return }
        if Date().timeIntervalSince(last) >= Self.stallAfter {
            if stalledSince == nil { stalledSince = last; AppLog.shared.write(.warn, "fetch", "nothing fetched for 3 minutes: \(stallCause)") }
            if !stallNotified {
                stallNotified = true
                Notifier.post(from: accountId, title: "Not fetching mail for 3 minutes", body: stallCause)
            }
        }
    }

    private func recovered(newMessages: Int) {
        if stallNotified {
            Notifier.post(from: accountId, title: "Fetching again", body: newMessages == 1 ? "1 new message" : "\(newMessages) new messages")
        }
        stallNotified = false
    }

    var stallCause: String {
        if let until = budget.pausedUntil, until > Date() {
            return "Gmail rate limited · retrying in \(Format.countdown(until.timeIntervalSinceNow))"
        }
        if !online { return "no network" }
        if signInEnded { return "Google ended the sign-in" }
        if let e = progress.lastError {
            return e
        }
        return "Gmail did not answer"
    }

    var isStalled: Bool { stalledSince != nil && shouldFetch }
    /// The banner under the title bar: nothing arrives, or Google ended the sign-in.
    var showsBanner: Bool { (isStalled || signInEnded) && !bannerHidden }

    // MARK: rows

    func reloadRows() {
        guard let index, let account else { rows = []; return }
        let moss = account.mossLabelId
        storedRows = (try? index.list(account: account.id, mailbox: mailbox, mossLabel: moss,
                                      finishedLabels: account.finishedLabelIds)) ?? []
        let shown = mailbox == .all ? filtered.merged(storedRows) : storedRows
        if rows != shown { rows = shown }
        // The inbox's threads, for the 1:inbox count (`inboxTopics`).
        inboxRows = (try? index.list(account: account.id, mailbox: .inbox, mossLabel: moss, limit: 5000)) ?? []
        // Settings → Account "stored threads".
        let stored = index.threadCount(account: account.id)
        if counts[.all] != stored { counts[.all] = stored }
        if searchActive { runLocalSearch() }
        if let sel = selectedId, !visibleRows.contains(where: { $0.id == sel }) { selectedId = visibleRows.first?.id }
        if selectedId == nil { selectedId = visibleRows.first?.id }
    }

    /// The mailbox as stored, before live rows go between them.
    private var storedRows: [ThreadRow] = []

    /// Live rows came or went (`f` in 6:all mail): the same mailbox with them in between. The selection stays on its mail.
    func mergeFiltered() {
        guard mailbox == .all else { return }
        rows = filtered.merged(storedRows)
        if let sel = selectedId, !visibleRows.contains(where: { $0.id == sel }) { selectedId = visibleRows.first?.id }
    }

    /// The row, when it is one that is only in Gmail (`f` in 6:all mail).
    func filteredRow(_ id: String) -> ThreadRow? {
        guard mailbox == .all, localResults == nil else { return nil }
        return filtered.row(id)
    }

    /// What the list shows: local search results while searching, else the mailbox.
    var visibleRows: [ThreadRow] {
        if let localResults { return localResults }
        let folded = fold?(rows) ?? rows
        let shown = rowFilter?(folded) ?? folded
        return hidden.isEmpty ? shown : shown.filter { !hidden.contains($0.id) }
    }

    /// Archived rows taken off the list right after they slide out, until the local index has them gone.
    @Published var hidden: Set<String> = []
    /// Puts each group's threads behind its parent row (DESIGN.md §31); search results stay unfolded.
    var fold: (([ThreadRow]) -> [ThreadRow])?

    /// A thread's row wherever it is: the list, the mailbox, or the index (a group's thread is only in the last).
    func anyRow(_ id: String) -> ThreadRow? {
        if let r = visibleRows.first(where: { $0.id == id }) ?? rows.first(where: { $0.id == id }) { return r }
        guard let index, let account else { return nil }
        return index.row(account: account.id, threadId: id)
    }
    /// Narrows the mailbox's rows (the Waiting tab: tracked threads by status).
    var rowFilter: (([ThreadRow]) -> [ThreadRow])?

    func show(_ box: Mailbox) {
        mailbox = box
        selectedId = nil
        reloadRows()
        if box == .all { filtered.refresh() }
    }

    /// The search now, on the main thread: ↩, a search started from elsewhere, the list reloading.
    func runLocalSearch() {
        guard let index, let account else { return }
        searchedQuery = localQuery
        searchGen &+= 1
        let q = localQuery.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { localResults = nil; return }
        let start = Date()
        let found = (try? index.search(account: account.id, query: q, labelIds: searchLabelNames(account))) ?? []
        Self.logSearch(q, found.count, since: start)
        showLocalResults(found)
    }

    /// The same search off the main thread, for typing: on a full mailbox one search held the main thread up to
    /// a quarter second, so the next keys waited. The results are shown only if no newer search or the end of the
    /// search came first (`searchGen`).
    private func runLocalSearchInBackground() {
        guard let index, let account else { return }
        searchedQuery = localQuery
        searchGen &+= 1
        let gen = searchGen
        let q = localQuery.trimmingCharacters(in: .whitespaces)
        if q.isEmpty { localResults = nil; return }
        let names = searchLabelNames(account), accountId = account.id
        Task.detached(priority: .userInitiated) { [weak self] in
            let start = Date()
            let found = (try? index.search(account: accountId, query: q, labelIds: names)) ?? []
            Self.logSearch(q, found.count, since: start)
            await MainActor.run {
                guard let self, self.searchGen == gen, self.searchActive else { return }
                self.showLocalResults(found)
            }
        }
    }

    /// The global search: the mail on this Mac, without touching the list on screen.
    func find(_ q: String) async -> [ThreadRow] {
        guard let index, let account else { return [] }
        let names = searchLabelNames(account), id = account.id
        return await Task.detached(priority: .userInitiated) { (try? index.search(account: id, query: q, labelIds: names)) ?? [] }.value
    }

    /// How many words, never which.
    nonisolated static func logSearch(_ query: String, _ found: Int, since start: Date, where place: String = "this Mac") {
        AppLog.info("search", "\(place): \(query.split(separator: " ").count) words, \(found) found · \(AppLog.took(since: start))")
    }

    /// Bumped by every search and by ending the search; a background search whose number is old is dropped.
    private var searchGen = 0

    private func searchLabelNames(_ account: AccountRecord) -> [String: String] {
        var names: [String: String] = ["inbox": "INBOX", "sent": "SENT", "unread": "UNREAD", "starred": "STARRED"]
        if let moss = account.mossLabelId { names[account.mossLabelName.lowercased()] = moss }
        if let d = account.doneLabelId { names[account.doneName.lowercased()] = d }
        if let c = account.cancelledLabelId { names[account.cancelledName.lowercased()] = c }
        return names
    }

    private func showLocalResults(_ found: [ThreadRow]) {
        localResults = found
        if let sel = selectedId, !found.contains(where: { $0.id == sel }) { selectedId = found.first?.id }
        if selectedId == nil { selectedId = found.first?.id }
    }

    /// Typing in the search box: the search runs once the typing pauses for 0.15 s instead of on every key, and
    /// off the main thread. ↩ runs it at once.
    func runLocalSearchSoon() {
        pendingSearch?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.pendingSearch = nil
                // Already searched (↩, or a search started from elsewhere): nothing new to look for.
                if self.searchedQuery != self.localQuery { self.runLocalSearchInBackground() }
            }
        }
        pendingSearch = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }

    /// A search still waiting for the typing to pause runs now.
    func flushLocalSearch() {
        guard let work = pendingSearch else { return }
        work.cancel()
        pendingSearch = nil
        runLocalSearch()
    }
    private var pendingSearch: DispatchWorkItem?
    /// The query the results are for.
    private var searchedQuery: String?

    func endLocalSearch() {
        pendingSearch?.cancel()
        pendingSearch = nil
        searchedQuery = nil
        searchGen &+= 1
        searchActive = false
        localQuery = ""
        localResults = nil
        reloadRows()
    }

    var selectedRow: ThreadRow? { visibleRows.first { $0.id == selectedId } }

    func moveSelection(_ delta: Int) {
        let list = visibleRows
        guard !list.isEmpty else { return }
        let i = list.firstIndex { $0.id == selectedId } ?? 0
        selectedId = list[max(0, min(list.count - 1, i + delta))].id
    }

    func selectEdge(last: Bool) { selectedId = last ? visibleRows.last?.id : visibleRows.first?.id }

    func isTracked(_ row: ThreadRow) -> Bool { account?.isTracked(row.labelIds) ?? false }
    func isTracked(labels: [String]) -> Bool { account?.isTracked(labels) ?? false }

    // MARK: finished labels

    /// Saves a change to the account's own settings (account.json) and hands it to the sync engine.
    func saveAccount(_ record: AccountRecord) throws {
        try MailStore(folder: dataFolder, accountId: record.id).saveAccount(record)
        account = record
        Task { await engine?.setAccount(record) }
    }

    /// Called after `relabel` changed labels here (the tracking center re-reads states).
    var onRelabelled: (() -> Void)?

    /// Finds or creates the Done and Cancelled labels (named in the account) and records their ids.
    private func ensureFinishedLabels() async throws -> AccountRecord? {
        guard var record = account, let api, let engine else { return nil }
        if record.doneLabelId != nil, record.cancelledLabelId != nil { return record }
        let labels = try await api.labels()
        func find(_ name: String) async throws -> String {
            if let l = labels.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return l.id }
            return try await api.createLabel(name: name).id
        }
        if record.doneLabelId == nil { record.doneLabelId = try await find(record.doneName) }
        if record.cancelledLabelId == nil { record.cancelledLabelId = try await find(record.cancelledName) }
        try MailStore(folder: dataFolder, accountId: record.id).saveAccount(record)
        account = record
        await engine.setAccount(record)
        return record
    }

    /// Settings → Account → Tracking labels. `names`: tracking, done, cancelled.
    /// Apply as is: the account uses labels with the new names (found, or created; a finished label is created when
    /// first needed); the old labels stay in Gmail as they are, and threads wearing only them stop counting as tracked.
    /// Migrate: each old label becomes the new one: renamed in Gmail when no label has the new name yet (every email
    /// keeps it at once), otherwise every thread with the old label moves to the existing new one.
    func changeTrackingLabels(_ names: [String], migrate: Bool, progress: @escaping (String) -> Void) async throws {
        guard var record = account, let api, let engine, names.count == 3 else { return }
        if devReadOnly { throw GmailError.readOnly }
        let labels = try await api.labels()
        func existing(_ name: String) -> String? { labels.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id }
        let old: [(name: String, id: String?)] = [(record.mossLabelName, record.mossLabelId), (record.doneName, record.doneLabelId),
                                                  (record.cancelledName, record.cancelledLabelId)]
        var ids: [String?] = old.map(\.id)
        for i in 0..<3 {
            let new = names[i].trimmingCharacters(in: .whitespaces)
            guard new != old[i].name || ids[i] == nil && i == 0 else { continue }
            let target = existing(new)
            if migrate, let from = old[i].id, from != target {
                if target == nil {
                    progress("renaming \(old[i].name) to \(new) in Gmail")
                    _ = try await api.renameLabel(id: from, name: new)
                    ids[i] = from
                } else if let to = target {
                    var threads: [String] = []
                    var token: String?
                    repeat {
                        let page = try await api.listThreads(query: nil, labelIds: [from], pageToken: token, maxResults: 500, priority: .user)
                        threads += (page.threads ?? []).map(\.id)
                        token = page.nextPageToken
                    } while token != nil
                    for (n, t) in threads.enumerated() {
                        progress("moving \(old[i].name) → \(new) · \(n + 1) of \(threads.count)")
                        if anyRow(t) != nil { try await engine.changeLabels(threadId: t, add: [to], remove: [from]) }
                        else { try await api.modifyThread(id: t, add: [to], remove: [from]) }
                    }
                    ids[i] = to
                }
            } else {
                // Apply as is (or nothing to move): the label with the new name; the tracking label is made now,
                // a finished one when a thread first finishes.
                ids[i] = target
                if ids[i] == nil, i == 0 { ids[i] = try await api.createLabel(name: new).id }
            }
        }
        record.mossLabelName = names[0].trimmingCharacters(in: .whitespaces)
        record.doneLabelName = names[1].trimmingCharacters(in: .whitespaces)
        record.cancelledLabelName = names[2].trimmingCharacters(in: .whitespaces)
        record.mossLabelId = ids[0]
        record.doneLabelId = ids[1]
        record.cancelledLabelId = ids[2]
        try MailStore(folder: dataFolder, accountId: record.id).saveAccount(record)
        account = record
        await engine.setAccount(record)
        reloadRows()
        onRelabelled?()
    }

    /// Gives tracked threads the label of their status: Done and Cancelled swap the tracking label for their own,
    /// any other status puts the tracking label back. Here first, then Gmail (a failure waits in the queue).
    func relabel(_ ids: [String], to status: TrackStatus?, done: (() -> Void)? = nil) {
        guard !devReadOnly, let engine, !ids.isEmpty else { done?(); return }
        Task {
            defer { done?() }
            do {
                guard let record = try await ensureFinishedLabels(), let want = record.label(for: status) else { return }
                var changed: [(id: String, add: [String], remove: [String])] = []
                for id in ids {
                    guard let row = anyRow(id), record.isTracked(row.labelIds) else { continue }
                    let add = row.labelIds.contains(want) ? [] : [want]
                    let remove = record.trackingLabelIds.filter { $0 != want && row.labelIds.contains($0) }
                    if add.isEmpty && remove.isEmpty { continue }
                    try await engine.changeLabelsLocally(threadId: id, add: add, remove: remove)
                    changed.append((id, add, remove))
                }
                guard !changed.isEmpty else { return }
                reloadRows()
                onRelabelled?()
                for c in changed { try? await engine.pushLabels(threadId: c.id, add: c.add, remove: c.remove) }
                pendingIds = await engine.pendingThreadIds
            } catch {
                failed("labels", "finished labels: \(error)")
            }
        }
    }

    // MARK: actions

    /// `e`: removes INBOX and `moss` (DESIGN.md §23.2), with the slide-out animation, undoable.
    /// The read-only development token cannot change Gmail; label keys say so instead of drifting from Gmail.
    private func refuseInDevMode() -> Bool {
        if devReadOnly { notice = "read-only dev mode · archive and label changes are off" }
        return devReadOnly
    }

    /// `keepMoss`: a tracked thread archived as Done or Cancelled keeps its label and status as history.
    func archive(_ id: String? = nil, keepMoss: Bool = false) {
        guard let row = id.flatMap(anyRow) ?? selectedRow else { return }
        archive([row.id], keepMoss: keepMoss)
    }

    /// Archives threads together: one undo entry brings them all back. `listed` are the rows the list shows for
    /// them (a parent topic's id), so the cursor moves past those.
    func archive(_ ids: [String], keepMoss: Bool = false, listed: [String] = []) {
        guard !refuseInDevMode() else { return }
        guard let engine else { return }
        let rows = ids.compactMap(anyRow)
        let work: [(row: ThreadRow, remove: [String])] = rows.compactMap { row in
            let remove = [Gmail.SystemLabel.inbox, keepMoss ? nil : account?.mossLabelId].compactMap { $0 }.filter(row.labelIds.contains)
            return remove.isEmpty ? nil : (row, remove)
        }
        guard !work.isEmpty else { notice = rows.count > 1 ? "already archived" : "already archived"; return }
        let gone = Set(work.map(\.row.id) + listed)
        let list = visibleRows
        if let cur = selectedId, gone.contains(cur), let i = list.firstIndex(where: { $0.id == cur }) {
            selectedId = list[(i + 1)...].first { !gone.contains($0.id) }?.id ?? list[..<i].last { !gone.contains($0.id) }?.id
        }
        withAnimation(.easeIn(duration: 0.18)) { leaving.formUnion(gone) }
        let subject = work.count == 1 ? work[0].row.subject : "\(work.count) threads"
        undoList.append(UndoEntry(kind: .archive, items: work.map { ($0.row.id, $0.remove) }, subject: subject))
        MailHintState.shared.noteUndoable(archived: work.count)
        Task {
            try? await Task.sleep(nanoseconds: 180_000_000)
            // The list closes up as soon as the rows have slid out, however many there are.
            withAnimation(.easeOut(duration: 0.2)) {
                hidden.formUnion(gone)
                leaving.subtract(gone)
            }
            for w in work {
                do { try await engine.changeLabelsLocally(threadId: w.row.id, add: [], remove: w.remove) }
                catch { failed("labels", "archive: \(error)") }
            }
            reloadRows()
            hidden.subtract(gone)
            // Then Gmail, several at a time; a failure that may pass waits in the pending queue.
            let failures = await withTaskGroup(of: Bool.self) { group -> Int in
                for (i, w) in work.enumerated() {
                    if i >= 6 { _ = await group.next() }
                    group.addTask { (try? await engine.pushLabels(threadId: w.row.id, add: [], remove: w.remove)) == nil }
                }
                var failed = 0
                for await f in group where f { failed += 1 }
                return failed
            }
            if failures > 0 { failed("labels", "archive: Gmail refused \(failures) of \(work.count) · they stay archived here") }
            pendingIds = await engine.pendingThreadIds
        }
    }

    /// `L`: toggles the `moss` label on the whole thread; removal is undoable.
    func toggleMoss(_ id: String? = nil) {
        guard !refuseInDevMode() else { return }
        guard let engine, let account, let moss = account.mossLabelId,
              let row = id.flatMap(anyRow) ?? selectedRow else { return }
        // Untracking takes whichever tracking labels it has (a finished thread's Done / Cancelled too).
        let present = account.trackingLabelIds.filter(row.labelIds.contains)
        let tracked = !present.isEmpty
        if tracked {
            undoList.append(UndoEntry(kind: .mossRemoved, threadId: row.id, subject: row.subject, restore: present))
            MailHintState.shared.noteUndoable(archived: nil)
        }
        Task {
            do {
                try await engine.changeLabels(threadId: row.id, add: tracked ? [] : [moss], remove: present)
                notice = tracked ? "no longer tracked · u undo" : "tracked"
            } catch { failed("labels", "label: \(error)") }
            pendingIds = await engine.pendingThreadIds
            reloadRows()
        }
    }

    /// For agents (`mossmail track` / `untrack`, DESIGN.md §37): tracks or untracks a thread; a thread not stored yet
    /// is downloaded first (tracking only).
    func setTracked(_ id: String, _ on: Bool) async throws -> String {
        guard let engine, let account, let moss = account.mossLabelId, let index else { throw AgentOpError("not signed in") }
        if !index.contains(account: account.id, threadId: id) {
            guard on else { return "not tracked (not in the local copy)" }
            let n = try await engine.download(id, origin: .search, priority: .user)
            guard n > 0 else { throw AgentOpError("thread \(id) was not found in Gmail") }
        }
        let labels = index.row(account: account.id, threadId: id)?.labelIds ?? []
        let present = account.trackingLabelIds.filter(labels.contains)
        if on {
            guard present.isEmpty else { return "already tracked" }
            try await engine.changeLabels(threadId: id, add: [moss], remove: [])
        } else {
            guard !present.isEmpty else { return "not tracked" }
            try await engine.changeLabels(threadId: id, add: [], remove: present)
        }
        pendingIds = await engine.pendingThreadIds
        reloadRows()
        return on ? "tracked" : "no longer tracked"
    }

    /// For agents (`mossmail fetch`): fetches now and waits until a fetch that started after the call has finished.
    func fetchNowAndWait(timeout: TimeInterval) async -> Bool {
        guard engine != nil, accountState == .ready else { return false }
        let start = Date()
        fetchSoon()
        let end = start.addingTimeInterval(timeout)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !fetching, let last = lastFetchAt, last >= start { return true }
        }
        return false
    }

    struct AgentOpError: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    /// `⇧U` / `⇧I`, and reading a thread.
    func setUnread(_ unread: Bool, _ id: String? = nil) {
        guard !refuseInDevMode() else { return }
        guard let engine, let row = id.flatMap(anyRow) ?? selectedRow else { return }
        guard row.unread != unread else { return }
        Task {
            try? await engine.changeLabels(threadId: row.id, add: unread ? [Gmail.SystemLabel.unread] : [],
                                           remove: unread ? [] : [Gmail.SystemLabel.unread])
            reloadRows()
        }
    }

    /// `u`: the newest undoable action (DESIGN.md §23.3).
    func undo() {
        MailHintState.shared.clearUndo()
        guard let engine, let entry = undoList.popLast() else { notice = "nothing to undo"; return }
        hidden.subtract(entry.items.map(\.threadId))
        Task {
            // Back in the list first; Gmail afterwards, several at a time.
            for item in entry.items { try? await engine.changeLabelsLocally(threadId: item.threadId, add: item.restore, remove: []) }
            notice = entry.kind == .archive ? "archive undone · \(entry.subject)" : "tracked again · \(entry.subject)"
            // A thread inside a linked topic is listed as its parent.
            let listed = sessions.topicOf?(entry.threadId) ?? entry.threadId
            let wasListed = visibleRows.contains { $0.id == listed }
            selectedId = listed
            showRestored(listed, slideIn: !wasListed) { self.reloadRows() }
            await withTaskGroup(of: Void.self) { group in
                for (i, item) in entry.items.enumerated() {
                    if i >= 6 { _ = await group.next() }
                    group.addTask { try? await engine.pushLabels(threadId: item.threadId, add: item.restore, remove: []) }
                }
            }
            pendingIds = await engine.pendingThreadIds
        }
    }

    /// The reverse of the archive animation: the row comes back at the archive's end position (left, faded),
    /// the rows below make room, then it slides in; then a short highlight marks it.
    func showRestored(_ id: String, slideIn: Bool, apply: @escaping () -> Void) {
        if slideIn {
            returning.insert(id)
            withAnimation(.easeOut(duration: 0.2)) { apply() }
            Task {
                try? await Task.sleep(nanoseconds: 30_000_000)
                withAnimation(.easeOut(duration: 0.24)) { _ = self.returning.remove(id) }
            }
        } else {
            apply()
        }
        restoreHighlightTask?.cancel()
        justRestored = id
        restoreHighlightTask = Task {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.6)) { self.justRestored = nil }
        }
    }

    // MARK: thread content

    /// The store to read threads from, for reading off the main thread; nil while the folder or account isn't ready.
    var readStore: MailStore? {
        guard let account, folder.state.isReady else { return nil }
        return MailStore(folder: dataFolder, accountId: account.id)
    }

    func thread(_ id: String) -> (StoredThread, [StoredMessage])? {
        guard let account, folder.state.isReady else { return nil }
        let store = MailStore(folder: dataFolder, accountId: account.id)
        guard let t = store.loadThread(id) else { return nil }
        return (t, store.loadMessages(of: t).filter { !$0.isDraft })
    }

    func attachmentFile(thread: String, message: StoredMessage, attachment: StoredAttachment) async throws -> String {
        guard let engine else { throw DataFolderUnavailable(path: folder.path, problem: .pathMissing) }
        return try await engine.attachmentFile(threadId: thread, message: message, attachment: attachment)
    }

    // MARK: drafts and send

    var drafts: DraftStore? {
        guard let account, folder.state.isReady else { return nil }
        return DraftStore(folder: dataFolder, accountId: account.id)
    }

    struct SendRefused: Error, CustomStringConvertible {
        let description: String
    }

    /// Sends a draft through Gmail, then fetches so the sent copy shows. Only the send controller calls this.
    func send(draftId: String, track: Bool? = nil) async throws -> Gmail.MessageRef {
        if devReadOnly { throw SendRefused(description: "read-only dev mode cannot send; sign in with the app's Google client") }
        guard let engine else { throw SendRefused(description: "not signed in") }
        let ref = try await engine.send(draftId: draftId, track: track)
        if track != nil { reloadRows() }
        fetchSoon()
        return ref
    }
}

/// macOS notifications (DESIGN.md §18). Asks once, on first use. Shown while the app is in front too, and a
/// click on one about a thread opens it.
///
/// `from`: the account it is about. With several accounts the title starts with its name.
@MainActor
enum Notifier {
    static func post(from account: String?, id: String = UUID().uuidString, title: String, subtitle: String = "", body: String,
                     threadId: String? = nil, sound: Bool = false) {
        var title = title
        if let hub = AccountHub.shared, hub.several, let name = hub.model(account)?.mail.account?.title { title = "\(name): \(title)" }
        #if DEBUG
        if let file = UserDefaults.standard.string(forKey: "testNotifications") { note(title, subtitle, body, file) }
        #endif
        guard !UserDefaults.standard.bool(forKey: "previewOnly") else { return }
        // Its id says what kind it is and which message it is about, never the text.
        let kind = UUID(uuidString: id) == nil ? id : "general"
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            AppLog.info("notification", granted ? kind : "\(kind): not shown, macOS doesn't allow notifications for MOSS Mail")
            guard granted else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.subtitle = subtitle
            content.body = body
            if sound { content.sound = .default }
            content.userInfo = ["threadId": threadId, "account": account].compactMapValues { $0 }
            center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
        }
    }

    #if DEBUG
    /// `-testNotifications <file>`: what would be shown, one line each.
    private static func note(_ title: String, _ subtitle: String, _ body: String, _ file: String) {
        let old = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
        try? (old + "\(title) | \(subtitle) | \(body)\n").write(toFile: file, atomically: true, encoding: .utf8)
    }
    #endif
}

/// The notification center's delegate: shows banners while MOSS Mail is the app in front (macOS hides them by
/// default then), and opens the thread a clicked notification is about.
final class NotificationRouter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationRouter()
    /// The account, and the thread when it is about one.
    var open: (@MainActor (_ account: String?, _ thread: String?) -> Void)?

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list, .sound])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let account = info["account"] as? String, thread = info["threadId"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated { self.open?(account, thread) }
            completionHandler()
        }
    }
}

enum Format {
    static func countdown(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    static func ago(_ date: Date, now: Date = Date()) -> String {
        let s = Int(now.timeIntervalSince(date))
        if s < 60 { return "\(max(0, s)) s ago" }
        if s < 3600 { return "\(s / 60) min ago" }
        if s < 86400 { return "\(s / 3600)h \((s % 3600) / 60)m ago" }
        return "\(s / 86400)d ago"
    }

    /// One formatter per pattern, made once: making a DateFormatter costs about 0.35 ms, and these run for every
    /// row on every redraw.
    private static let formatters = NSCache<NSString, DateFormatter>()
    private static func formatter(_ pattern: String, posix: Bool = true) -> DateFormatter {
        let key = (posix ? "p:" : "l:") + pattern as NSString
        if let f = formatters.object(forKey: key) { return f }
        let f = DateFormatter()
        if posix { f.locale = Locale(identifier: "en_US_POSIX") }
        f.dateFormat = pattern
        formatters.setObject(f, forKey: key)
        return f
    }

    /// The list's WHEN column: time today, weekday this week, else day and month.
    static func when(_ date: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDate(date, inSameDayAs: now) { return formatter("HH:mm").string(from: date) }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(date, inSameDayAs: y) { return "Yest" }
        if now.timeIntervalSince(date) < 6 * 86400 { return formatter("EEE").string(from: date) }
        let pattern = cal.component(.year, from: date) == cal.component(.year, from: now) ? "d MMM" : "MMM yyyy"
        return formatter(pattern).string(from: date)
    }

    static func full(_ date: Date) -> String {
        formatter(Calendar.current.isDateInToday(date) ? "'today' HH:mm" : "EEE d MMM HH:mm").string(from: date)
    }

    /// A length of time, short: "45 min", "6 h", "1 d 6 h".
    static func span(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 3600 { return "\(max(1, s / 60)) min" }
        if s < 86400 { return "\(s / 3600) h" }
        let h = (s % 86400) / 3600
        return h == 0 || s >= 7 * 86400 ? "\(s / 86400) d" : "\(s / 86400) d \(h) h"
    }

    static func clock(_ date: Date) -> String {
        formatter("HH:mm:ss", posix: false).string(from: date)
    }
}

/// `-previewOnly`: a token provider that never has a token, so nothing can reach Google.
struct PreviewTokens: AccessTokenProvider {
    struct NoGoogle: Error, CustomStringConvertible { var description: String { "preview: no Google access" } }
    func accessToken(forceRefresh: Bool) async throws -> String { throw NoGoogle() }
}

/// The text in the local search box (MailController.localQuery).
@MainActor
final class SearchText: ObservableObject {
    @Published var text = ""
}

/// The selected row of the list on screen (MailController.selectedId).
@MainActor
final class ListSelection: ObservableObject {
    @Published var id: String?
}
