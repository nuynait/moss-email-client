import AppKit
import MossMailCore
import SwiftUI

/// `⌘⇧F` with several accounts (DESIGN.md §46): one search in all of them. `↩` looks in the mail on this Mac, `⇧↩` asks
/// Gmail for each account. It takes the place of 8:search in every account until the person closes it, and is gone after
/// a restart. The results stay grouped by account, in the order they had when the search started.
@MainActor
final class GlobalSearch: ObservableObject {
    typealias Result = GmailSearchController.Result

    enum Place { case mac, gmail }

    /// A result, or with an empty id the line "Show 3 more in Work".
    struct Key: Hashable {
        let account: String
        let id: String
        var isMore: Bool { id.isEmpty }
    }

    /// What one account gave.
    struct Part {
        var results: [Result] = []
        var running = true
        var error: String?
        /// Google ended the sign-in, so only the mail on this Mac could be searched. It is listed on request.
        var signedOut = false
        var kept: [Result] = []
    }

    struct Search: Identifiable {
        let id = UUID()
        let query: String
        let place: Place
        let order: [String]
        var parts: [String: Part]
        var stopped = false

        var running: Bool { parts.values.contains(where: \.running) }
        var count: Int { parts.values.reduce(0) { $0 + $1.results.count } }
    }

    @Published var draft = ""
    @Published var focusTick = 0
    @Published var blurTick = 0
    @Published private(set) var history: [Search] = []
    @Published private(set) var position = 0
    @Published private(set) var selected: Key?
    /// Until the person moves the cursor it stays on the first row, also when an account above answers later.
    private var moved = false
    @Published var marked: Set<Key> = []
    /// Only this account's results.
    @Published private(set) var only: String?
    /// Accounts whose results are all listed, not only the first few.
    @Published private var unfolded: Set<String> = []
    /// `f`, as in one account: mail that Gmail filters keep off this Mac is listed too.
    @Published private(set) var showsFiltered = false

    private unowned let hub: AccountHub
    private var tasks: [Task<Void, Never>] = []
    private static let few = 5

    init(hub: AccountHub) { self.hub = hub }

    var current: Search? { history.indices.contains(position) ? history[position] : nil }

    // MARK: searching

    func run(_ query: String, in place: Place) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        stop()
        draft = q
        let now = hub.current!
        let ready = ([now] + hub.models.filter { $0 !== now }).filter { $0.mail.accountState == .ready }
        let s = Search(query: q, place: place, order: ready.compactMap(\.accountId),
                       parts: Dictionary(uniqueKeysWithValues: ready.compactMap { m in m.accountId.map { ($0, Part()) } }))
        history.insert(s, at: 0)
        if history.count > 10 { history.removeLast(history.count - 10) }
        position = 0
        selected = nil
        moved = false
        marked = []
        only = nil
        unfolded = []
        for m in ready { if let id = m.accountId { tasks.append(Task { await ask(m, id, q, place, s.id) }) } }
    }

    private func ask(_ m: AppModel, _ account: String, _ q: String, _ place: Place, _ search: UUID) async {
        let start = Date()
        if place == .mac || m.mail.signInEnded {
            let found = await m.mail.find(q).map(Result.init(stored:))
            guard !Task.isCancelled else { return }
            update(search, account) {
                if place == .mac { $0.results = found } else { $0.kept = found; $0.signedOut = true }
                $0.running = false
            }
            MailController.logSearch(q, found.count, since: start, where: "this Mac, all accounts")
            return
        }
        do {
            try await m.mail.gmailSearch.find(q, filteredToo: showsFiltered) { r in
                guard !Task.isCancelled else { return }
                self.update(search, account) { p in if !p.results.contains(where: { $0.id == r.id }) { p.results.append(r) } }
            }
            guard !Task.isCancelled else { return }
            update(search, account) { $0.running = false }
            MailController.logSearch(q, history.first { $0.id == search }?.parts[account]?.results.count ?? 0, since: start, where: "Gmail, all accounts")
        } catch {
            guard !Task.isCancelled else { return }
            AppLog.error("search", "Gmail, all accounts: \(error)")
            update(search, account) { $0.error = "\(error)"; $0.running = false }
        }
    }

    private func update(_ search: UUID, _ account: String, _ change: (inout Part) -> Void) {
        guard let i = history.firstIndex(where: { $0.id == search }), var p = history[i].parts[account] else { return }
        change(&p)
        history[i].parts[account] = p
        if position == i, !moved || selected == nil { selected = keys.first }
    }

    /// `.`: what was found so far stays.
    func stop() {
        tasks.forEach { $0.cancel() }
        tasks = []
        for i in history.indices where history[i].running {
            history[i].stopped = true
            for a in history[i].order { history[i].parts[a]?.running = false }
        }
    }

    func toggleFiltered() {
        showsFiltered.toggle()
        if let s = current, s.place == .gmail { run(s.query, in: .gmail) }
    }

    /// The x on its tab: the search page is the account's own again.
    func close() {
        stop()
        history = []
        position = 0
        draft = ""
        selected = nil
        marked = []
        only = nil
        hub.globalOpen = false
        for m in hub.models {
            m.foundFrom = nil
            if m.screen == .tab(8) { m.goTab(m.lastListTab) }
        }
    }

    /// An account was removed: its results go too.
    func forget(_ account: String) {
        guard hub.several else { close(); return }
        for i in history.indices { history[i].parts[account] = nil }
        if only == account { only = nil }
        marked = marked.filter { $0.account != account }
        if selected?.account == account { selected = keys.first }
    }

    // MARK: the results on screen

    struct Section: Identifiable {
        let account: String
        let model: AppModel
        let part: Part
        let shown: [Result]
        var id: String { account }
        var hidden: Int { part.results.count - shown.count }
    }

    var sections: [Section] {
        guard let s = current else { return [] }
        return s.order.compactMap { a in
            guard only == nil || only == a, let p = s.parts[a], let m = hub.model(a) else { return nil }
            let all = only == a || unfolded.contains(a) || p.results.count <= Self.few + 1
            return Section(account: a, model: m, part: p, shown: all ? p.results : Array(p.results.prefix(Self.few)))
        }
    }

    /// What `j` and `k` walk through.
    var keys: [Key] {
        sections.flatMap { s in s.shown.map { Key(account: s.account, id: $0.id) } + (s.hidden > 0 ? [Key(account: s.account, id: "")] : []) }
    }

    func select(_ k: Key?) {
        moved = true
        selected = k
    }

    func result(_ k: Key) -> Result? { current?.parts[k.account]?.results.first { $0.id == k.id } }

    func show(only account: String?) {
        only = account
        if let sel = selected, !keys.contains(sel) { selected = keys.first } else if selected == nil { selected = keys.first }
    }

    func unfold(_ account: String) {
        let first = sections.first { $0.account == account }?.shown.count ?? 0
        unfolded.insert(account)
        if let s = sections.first(where: { $0.account == account }), s.shown.indices.contains(first) {
            selected = Key(account: account, id: s.shown[first].id)
        }
    }

    /// The account can't ask Gmail: its results on this Mac.
    func showKept(_ account: String) {
        guard history.indices.contains(position) else { return }
        history[position].parts[account]?.results = history[position].parts[account]?.kept ?? []
        history[position].parts[account]?.kept = []
        if let first = result(in: account) { selected = first }
    }

    private func result(in account: String) -> Key? { keys.first { $0.account == account } }

    func go(to i: Int) {
        guard history.indices.contains(i) else { return }
        position = i
        marked = []
        only = nil
        unfolded = []
        draft = history[i].query
        selected = keys.first
    }

    func toggleMark(_ k: Key) {
        guard !k.isMore else { return }
        if marked.contains(k) { marked.remove(k) } else { marked.insert(k) }
    }

    // MARK: opening

    func act(_ k: Key) {
        select(k)
        if k.isMore { unfold(k.account); return }
        guard let r = result(k), let m = hub.model(k.account) else { return }
        switch r.state {
        case .onThisMac, .downloaded:
            let from = hub.current!
            hub.show(m) { m.openFound(k.id, inInbox: r.labels.contains(Gmail.SystemLabel.inbox), from: from) }
        case .notDownloaded, .failed: download([k])
        case .downloading, .notFound: break
        }
    }

    func download(_ list: [Key]) {
        for k in list {
            guard let r = result(k), r.state == .notDownloaded || r.state.isFailure, let m = hub.model(k.account) else { continue }
            setState(k, .downloading)
            Task { setState(k, await m.mail.gmailSearch.fetch(k.id)) }
        }
        marked = []
    }

    private func setState(_ k: Key, _ state: GmailSearchController.ResultState) {
        for i in history.indices {
            guard let j = history[i].parts[k.account]?.results.firstIndex(where: { $0.id == k.id }) else { continue }
            history[i].parts[k.account]?.results[j].state = state
        }
    }

    // MARK: keys

    /// The keys of the page. nil: not one of them.
    func handle(chars: String, keyCode: UInt16, isReturn: Bool, pending: Bool) -> Bool? {
        let list = keys
        func move(_ d: Int) {
            guard !list.isEmpty else { return }
            let i = selected.flatMap(list.firstIndex) ?? (d > 0 ? -1 : 0)
            select(list[max(0, min(list.count - 1, i + d))])
        }
        if pending { return nil }
        if keyCode == 125 { move(1); return true }
        if keyCode == 126 { move(-1); return true }
        if isReturn { if let k = selected { act(k) }; return true }
        switch chars {
        case "j": move(1)
        case "k": move(-1)
        case "G": select(list.last)
        case "x": if let k = selected { toggleMark(k) }
        case "D": download(marked.isEmpty ? selected.map { [$0] } ?? [] : Array(marked))
        case "[": go(to: position + 1)
        case "]": go(to: position - 1)
        case "/": focusTick += 1
        case ".": stop()
        case "f": toggleFiltered()
        case "v":
            let order: [String?] = [nil] + (current?.order.map { $0 } ?? [])
            show(only: order[((order.firstIndex(of: only) ?? 0) + 1) % order.count])
        case "X": close()
        default: return nil
        }
        return true
    }
}

extension GmailSearchController.Result {
    init(stored r: ThreadRow) {
        self.init(id: r.id, subject: r.subject, from: r.lastFrom, date: r.lastDate, messageCount: r.messageCount, snippet: r.snippet,
                  labels: r.labelIds, state: .onThisMac)
    }

    /// In a search of Gmail: where it already is.
    var mailPlace: String {
        switch state {
        case .notFound: return ""
        case .onThisMac, .downloaded: return "on this Mac"
        default: return "only in Gmail"
        }
    }
}

extension AccountHub {
    /// `⌘⇧F`. With one account it is the normal search page.
    func openGlobalSearch() {
        guard stage == .open, let m = current, m.mail.accountState == .ready, !m.agentStep, !m.nameStep else { return }
        if m.isSettingsScreen { m.closeSettings() }
        openMainWindow?()
        guard several else { m.goTab(8); m.mail.gmailSearch.focusTick += 1; return }
        globalOpen = true
        m.goTab(8)
        // The page is on screen first, then its field gets the cursor.
        DispatchQueue.main.async { self.global.focusTick += 1 }
    }
}

extension AppModel {
    /// A thread opened from the global search: `esc` goes back there, in the account the person came from.
    struct FoundFrom {
        let thread: String
        weak var model: AppModel?
        let lastListTab: Int
    }

    /// The open thread came from the global search, and that is still open.
    func cameFromGlobal(_ thread: String) -> Bool { hub.globalOpen && foundFrom?.thread == thread }

    func openFound(_ id: String, inInbox: Bool, from: AppModel) {
        leavingPane {
            let back = FoundFrom(thread: id, model: from, lastListTab: self.lastListTab), before = self.screen
            self.goTab(inInbox ? 1 : 6)
            self.mail.selectedId = id
            self.openThread(id)
            guard case .thread = self.screen else { self.screen = before; return }
            self.foundFrom = back
            if from !== self { self.mail.notice = "You are in \(self.accountTitle) now. Esc goes back to the global search." }
        }
    }

    /// Closing such a thread. false: it is a normal one.
    func backToGlobal(_ thread: String, tab: Int) -> Bool {
        guard cameFromGlobal(thread), let back = foundFrom else { return false }
        foundFrom = nil
        lastListTab = back.lastListTab
        mail.notice = nil
        let from = back.model.flatMap { m in hub.models.first { $0 === m } } ?? self
        if from === self { screen = .tab(8); return true }
        screen = .tab(tab)
        from.goTab(8)
        hub.show(from)
        return true
    }
}
