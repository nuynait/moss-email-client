import AppKit
import Combine
import MossMailCore
import SwiftUI

/// Every account of the open library (DESIGN.md §46). Each has an `AppModel` of its own: all of them fetch, send and run
/// their agents, and one is on screen. What belongs to the Mac or the library is here once: the folder, the look, the
/// library's update, the agents' relay.
@MainActor
final class AccountHub: ObservableObject {
    private(set) static var shared: AccountHub!

    enum Stage: Equatable {
        /// The folder isn't there.
        case closed
        /// Not brought to this version yet, or that failed (`update` says which): no account is loaded.
        case updating
        case open
    }
    @Published private(set) var stage = Stage.closed
    /// In the person's order. Never empty: without an account there is one that is being set up.
    @Published private(set) var models: [AppModel] = []
    /// The account on screen. In All Accounts: the one of the row under the cursor, or of what is open.
    @Published var current: AppModel!
    /// All Accounts is on screen (AllAccounts.swift).
    @Published var inAll = false
    private(set) lazy var all = AllAccounts(hub: self)
    /// Taken out of the app, with mail that is still on this Mac.
    @Published private(set) var removed: [AccountRecord] = []
    /// Changes with what the switcher shows of the accounts that aren't on screen.
    @Published private(set) var others = 0
    /// The question before a removed account's mail is deleted, and what accounts take on the disk.
    @Published var removedAsk: RemovedMailAsk?
    @Published var sizes: [String: Int64] = [:]
    /// The switcher's menu is open, with this row under the cursor.
    @Published var switcher: Int?
    /// The Search tab of All Accounts.
    private(set) lazy var global = makeGlobal()
    var globalSink = Set<AnyCancellable>()

    let folder: DataFolderMonitor
    let look = LookPrefs()
    let update = LibraryUpdate()
    /// The library that opens after this quit (Library.swift).
    var nextLibrary: String?
    var openMainWindow: (() -> Void)?
    var isWindowInFront: () -> Bool = { false }

    static let previewOnly = UserDefaults.standard.bool(forKey: "previewOnly")
    /// Previews show a copied library as it is; a test copy (`-testLibrary YES`) does everything.
    static var changesLibrary: Bool { !previewOnly || LibraryKeeper.active }

    private var bag: Set<AnyCancellable> = []
    private var watching: [ObjectIdentifier: AnyCancellable] = [:]
    private var loadedPath: String?
    private var server: RelayServer?
    private var serverPath: String?

    init() {
        folder = DataFolderMonitor(path: AppSettings.load().dataFolderPath)
        Self.shared = self
        update.hub = self
        if folder.state.isReady { openLibrary() }
        if models.isEmpty { set([make(nil)]) }
        // Only a real change matters: the folder becoming usable or not, or another folder. Its 30 s check publishes the
        // state with new free space each time. (Compared before the first one is dropped, or the first check would count.)
        folder.$state.removeDuplicates { a, b in a.isReady == b.isReady && a.folderPath == b.folderPath }.dropFirst().sink { [weak self] state in
            DispatchQueue.main.async { self?.folderChanged(state) }
        }.store(in: &bag)
        LibraryKeeper.shared.onLoaded = { [weak self] in
            self?.models.forEach { $0.settingsLoaded() }
            self?.look.reload()
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in AppLog.info("mac", "goes to sleep") }
        ws.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in AppLog.info("mac", "awake") }
    }

    var dataFolder: DataFolder { DataFolder(path: folder.path) }

    // MARK: opening the library

    private func folderChanged(_ state: DataFolderState) {
        if state.isReady { openLibrary(); return }
        stage = .closed
        update.clear()
        server?.stop()
        server = nil
        models.forEach { $0.mail.close() }
    }

    /// Steps that are missing come first, off the main thread; then the accounts.
    func openLibrary() {
        guard case .ready(let info) = folder.state else { return }
        let df = dataFolder
        guard Self.changesLibrary, LibraryUpdater.needsRun(df, format: info.marker.format) else { loadAccounts(); return }
        stage = .updating
        update.run(df)
    }

    /// The library is at this version's format (a page may still wait for answers: the mail goes on under it).
    func loadAccounts() {
        let df = dataFolder
        if loadedPath != df.path { models.forEach { $0.mail.close() }; models = [] }
        loadedPath = df.path
        let list = LibraryAccounts(df, order: order, signedInOnly: !Self.previewOnly)
        removed = list.removed
        var next = list.active.map { a in models.first { $0.accountId == a.id } ?? make(a.id) }
        if next.isEmpty { next = [models.first { $0.accountId == nil } ?? make(nil)] }
        set(next)
        stage = .open
        startRelay()
        if startsInAll, next.count > 1 {
            next.forEach { $0.mail.loadAccount() }
            if all.isPossible { enterAll(); return }
        }
        startsInAll = false
        if current.mail.accountState == .unknown { current.mail.loadAccount() }
        // The others a moment later, one after the other: the window comes first.
        for (i, m) in models.filter({ $0 !== current }).enumerated() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1 + Double(i) * 0.5) { [weak self] in
                if self?.stage == .open, m.mail.accountState == .unknown { m.mail.loadAccount() }
            }
        }
    }

    /// The update is through, or waits on a page that the mail can be loaded behind.
    func updateDone() {
        if stage == .open { models.forEach { $0.mail.readAccountAgain() } } else { loadAccounts() }
    }

    private func make(_ id: String?) -> AppModel {
        // `first`: takes the test arguments. While the library is updated an empty model stands in; the ones after it count.
        let first = current == nil || (stage == .updating && current.accountId == nil)
        let m = AppModel(hub: self, accountId: id, first: first)
        m.openMainWindow = { [weak self] in self?.openMainWindow?() }
        m.isWindowInFront = { [weak self, weak m] in m != nil && (self?.inAll == true ? m?.placeIsAll == true : self?.current === m) && self?.isWindowInFront() ?? false }
        return m
    }

    private func set(_ next: [AppModel]) {
        models = next
        let last = UserDefaults.standard.string(forKey: Keys.last)
        if current == nil || !next.contains(where: { $0 === current }) {
            put(next.first { $0.accountId == last } ?? next[0])
        }
        // A session without an account (a setup from before there were several) belongs to the first.
        for (i, m) in next.enumerated() { m.mail.sessions.own(m.accountId, others: i == 0) }
        for m in next where watching[ObjectIdentifier(m)] == nil {
            var shown = ""
            watching[ObjectIdentifier(m)] = m.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self, weak m] _ in
                guard let self, let m, m !== self.current else { return }
                // Its counts, sign-in and holds: what others see of it. Everything else would only redraw the window.
                let now = "\(m.mail.accountState)|\(m.attention)|\(m.mail.account?.title ?? "")|\(m.mail.account?.color?.rawValue ?? "")|\(m.mail.signInEnded)|\(m.mail.isStalled)|\(m.send.hold?.draftId ?? "")|\(m.send.hold?.leaving ?? false)|\(m.confirm?.record.draftId ?? "")\(m.confirm?.picking ?? -1)|\(m.agentAccess.approval?.id ?? "")"
                if now != shown { shown = now; self.others += 1 }
            }
        }
        let alive = Set(next.map(ObjectIdentifier.init))
        for k in watching.keys where !alive.contains(k) { watching[k] = nil }
        all.watch(next)
        if inAll { all.changed() }
    }

    // MARK: which one is on screen

    enum Keys {
        static let order = "accountOrder", last = "accountLast", addInSwitcher = "addAccountInSwitcher"
        /// What `last` says when the app was left in All Accounts.
        static let allAccounts = "all"
    }

    var several: Bool { models.count > 1 }

    /// Everything stays as it was left there: the tab, the open email, the draft. Text typed to an agent and not sent is
    /// asked about, as when its pane is left in any other way.
    func show(_ m: AppModel, then: (() -> Void)? = nil) {
        guard m !== current || inAll else { switcher = nil; then?(); return }
        current.leavingPane { [weak self] in
            self?.leaveAll()
            self?.put(m)
            then?()
        }
    }

    func show(number n: Int) { if models.indices.contains(n - 1) { show(models[n - 1]) } }

    func step(_ by: Int) {
        guard several, let i = models.firstIndex(where: { $0 === current }) else { return }
        // All Accounts comes before the first account.
        let first = all.isPossible ? -1 : 0, count = models.count - first
        let next = ((inAll ? -1 : i) - first + by + count) % count + first
        if next < 0 { showAll() } else { show(models[next]) }
    }

    /// The account somebody came from; a setup goes back to it.
    weak var last: AppModel?
    /// The app was left in All Accounts: it starts there.
    private lazy var startsInAll = UserDefaults.standard.string(forKey: Keys.last) == Keys.allAccounts
    /// The setup of another account was begun in All Accounts.
    private var setupFromAll = false

    func before(_ m: AppModel) -> AppModel? {
        let ready = models.filter { $0 !== m && !$0.setupUnfinished }
        return ready.first { $0 === last } ?? ready.first
    }

    func leaveSetup(_ m: AppModel) {
        guard m === current, !inAll, let back = before(m) else { return }
        if setupFromAll, all.isPossible { showAll() } else { show(back) }
        setupFromAll = false
    }

    private func put(_ m: AppModel) {
        switcher = nil
        // The Terminal look's Settings are a screen: they stay open, about the next account.
        let settings: AppModel.SettingsTab? = current.flatMap { $0 !== m && $0.isSettingsScreen ? $0.settingsTab : nil }
        if settings != nil { current.closeSettings() }
        if let old = current { old.leftScreen(); if old !== m { last = old } }
        current = m
        m.changePlace(toAll: false)
        if stage == .open, let id = m.accountId { saveLast(id) }
        guard stage == .open else { m.isOnScreen = true; return }
        if m.mail.accountState == .unknown { m.mail.loadAccount() }
        m.cameOnScreen()
        if let settings, m.mail.account != nil { m.openSettings(); m.settingsTab = settings; m.accountsRow = models.firstIndex { $0 === m } ?? 0 }
        MailSettingsWindow.follow(m)
        AppLog.info("account", "\(m.accountId ?? "a new one") on screen")
    }

    func saveLast(_ id: String) { if UserDefaults.standard.string(forKey: Keys.last) != id { UserDefaults.standard.set(id, forKey: Keys.last) } }

    /// The accounts' order in the library's settings.
    var order: [String] { UserDefaults.standard.stringArray(forKey: Keys.order) ?? [] }

    func move(_ id: String, to index: Int) {
        guard let from = models.firstIndex(where: { $0.accountId == id }) else { return }
        var next = models
        let m = next.remove(at: from)
        next.insert(m, at: max(0, min(next.count, index)))
        guard next.map(\.accountId) != models.map(\.accountId) else { return }
        models = next
        saveOrder()
    }

    private func saveOrder() { UserDefaults.standard.set(models.compactMap(\.accountId), forKey: Keys.order) }

    func model(_ id: String?) -> AppModel? { id.flatMap { id in models.first { $0.accountId == id } } }

    /// Its colour; before it has one, a free one.
    func color(of m: AppModel) -> AccountColor {
        m.mail.account?.color ?? AccountColor.free(models.compactMap { $0.mail.account?.color })
    }

    // MARK: adding and removing

    /// The setup of another account, over the window; the others go on. One that was begun and not finished continues.
    func add() {
        guard stage == .open else { return }
        setupFromAll = inAll
        if let begun = models.first(where: { $0.accountId == nil }) { show(begun); openMainWindow?(); return }
        let m = make(nil)
        set(models + [m])
        MailSetupFlow.shared.startAgain()
        m.mail.loadAccount()
        show(m)
        openMainWindow?()
    }

    /// Leaving a setup before its sign-in: nothing of it is kept.
    func dropSetup(_ m: AppModel) {
        guard m.accountId == nil, several else { return }
        m.mail.cancelSignIn()
        for s in m.mail.sessions.sessions where s.kind == .googleSetup { m.mail.sessions.delete(s) }
        leave(m)
    }

    private func leave(_ m: AppModel) {
        guard let i = models.firstIndex(where: { $0 === m }) else { return }
        m.mail.close()
        var next = models
        next.remove(at: i)
        if next.isEmpty { next = [make(nil)] }
        models = next
        if m === current { leaveAll(); put(next[min(i, next.count - 1)]) }
        if MailSettingsWindow.shown === m { MailSettingsWindow.follow(current) }
        set(next)
        if current.mail.accountState == .unknown { current.mail.loadAccount() }
    }

    /// A setup's sign-in worked. False: the account is here already; its own model takes the fresh sign-in.
    func signedIn(_ m: AppModel, as id: String) -> Bool {
        removed.removeAll { $0.id == id }
        if let known = model(id), known !== m {
            for s in m.mail.sessions.sessions where s.kind == .googleSetup { m.mail.sessions.delete(s) }
            leave(m)
            leaveAll()
            put(known)
            known.mail.loadAccount()
            known.mail.notice = "this account is here already · its sign-in is fresh now"
            return false
        }
        m.mail.sessions.own(id, others: models.first === m)
        saveOrder()
        objectWillChange.send()
        return true
    }

    /// Remove Account did its part: the next account comes on screen.
    func wasRemoved(_ m: AppModel) {
        leave(m)
        if let id = m.accountId { global.forget(id) }
        saveOrder()
        reloadRemoved()
    }

    func reloadRemoved() {
        guard folder.state.isReady else { return }
        removed = LibraryAccounts(dataFolder, order: order, signedInOnly: !Self.previewOnly).removed
    }

    // MARK: keys

    /// Another account's question comes over the one on screen, and its keys go there: an agent asks to send, or Google
    /// asks about an agent's call.
    var asking: AppModel? {
        let a = current.agentAccess.approval != nil || current.confirm?.full == true
        return a ? nil : models.first { $0 !== current && ($0.agentAccess.approval != nil || $0.confirm?.full == true) }
    }

    func handle(_ e: NSEvent, inText: Bool, inEditor: Bool) -> Bool {
        if update.covers { return update.handle(e, inText: inText, inEditor: inEditor) }
        if switcher != nil, !e.modifierFlags.contains(.command) { return switcherKey(e) }
        if removedAsk != nil, !e.modifierFlags.contains(.command) {
            handleRemovedAsk(isEscape: e.keyCode == 53, isReturn: e.keyCode == 36 || e.keyCode == 76)
            return true
        }
        if let r = accountKeys(e, inText: inText, inEditor: inEditor) { return r }
        if let m = asking { return m.handle(e, inText: inText, inEditor: inEditor) }
        // Another account's row is under the cursor: any key but a further move is for that one.
        if inAll, all.pending != nil, !AllAccounts.moves(e) { all.settle() }
        return current.handle(e, inText: inText, inEditor: inEditor)
    }

    private func accountKeys(_ e: NSEvent, inText: Bool, inEditor: Bool) -> Bool? {
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = (e.charactersIgnoringModifiers ?? "").lowercased()
        // Vim on a draft keeps every key.
        guard stage == .open, !current.vimEditing else { return nil }
        if flags == [.command], let n = Int(chars), (1...9).contains(n) {
            show(number: n)
            return true
        }
        // An open picture has it for its real size.
        if flags == [.command], chars == "0", current.imagePreview == nil { showAll(); return true }
        if flags == [.command, .shift] {
            switch chars {
            case "[", "{": step(-1); return true
            case "]", "}": step(1); return true
            case "f": openGlobalSearch(); return true
            default: break
            }
        }
        // An email of another account in its 10 seconds: called back, or sent now, from here.
        if !current.send.canUndo, let other = models.first(where: { $0 !== current && $0.send.canUndo }), current.takesUndo {
            let isReturn = e.keyCode == 36 || e.keyCode == 76
            if chars == "u", flags.isEmpty, !inText, !inEditor { other.send.cancel(); return true }
            if isReturn, flags == [.command, .shift] { other.send.sendNow(); return true }
        }
        return nil
    }

    // MARK: agents

    /// `mossmail …` (DESIGN.md §37): one socket for the library, whatever the account.
    private func startRelay() {
        let path = Relay.socketPath(DataPaths(root: folder.path))
        guard server == nil || serverPath != path else { return }
        server?.stop()
        let s = RelayServer(path: path) { [weak self] data in
            guard let self else { return Data(#"{"ok":false,"outcome":"error","error":"app closing"}"#.utf8) }
            return await self.answer(data)
        }
        do {
            try s.start()
            server = s
            serverPath = path
        } catch {
            current.agentAccess.error = "the agent relay did not start: \(error)"
        }
    }

    private func answer(_ data: Data) async -> Data {
        func no(_ why: String) -> Data { AgentAccess.encode(["ok": false, "outcome": "error", "error": why]) }
        let req = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard stage == .open else { return no("the library is being updated in MOSS Mail") }
        let signedIn = models.filter { $0.accountId != nil }
        if let id = req?["account"] as? String {
            guard let m = model(id) else { return no("MOSS Mail has no account \(id)") }
            return await m.agentAccess.handle(data)
        }
        if signedIn.count > 1, let id = req?["threadId"] as? String,
           let m = signedIn.first(where: { m in m.accountId.map { m.mail.index?.contains(account: $0, threadId: id) ?? false } ?? false }) {
            return await m.agentAccess.handle(data)
        }
        if signedIn.count > 1, req?["op"] as? String != "ping" { return no("several accounts: pass --account <name>") }
        return await (signedIn.first ?? current).agentAccess.handle(data)
    }

    // MARK: the end

    var sessionsWorking: Int { models.reduce(0) { $0 + $1.mail.sessions.workingCount } }
    var isHolding: Bool { models.contains { $0.send.isHolding } }
}
