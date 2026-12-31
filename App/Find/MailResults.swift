import AppKit
import MossMailCore
import SwiftUI

/// A search of all mail and what it found (DESIGN.md §47): the Search tab of one account, or of all of them. `↩` looks in
/// the mail on this Mac, `⇧↩` asks Gmail. Results stay until the search is closed or another one is made; the last ten are
/// kept, each as the person left it.
@MainActor
final class MailResults: ObservableObject {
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
        /// `f`: Gmail was also asked for the mail its filters keep off this Mac.
        var filteredToo = false
    }

    /// Which of Gmail's results one account shows (`v`).
    enum Scope: Int, CaseIterable {
        case everywhere, mac, gmail
        var title: String { ["All", "Already on this Mac", "Only in Gmail"][rawValue] }
    }

    struct Search: Identifiable {
        let id = UUID()
        let query: String
        let place: Place
        /// The accounts, in the order they had when it started.
        let order: [String]
        var parts: [String: Part]
        var stopped = false
        /// Marks the words in the results.
        let finder: TextFinder?

        // The page as it was left.
        var selected: Key?
        /// Until the person moves the cursor it stays on the first row, also when an account above answers later.
        var moved = false
        var marked: Set<Key> = []
        /// Only this account's results.
        var only: String?
        var scope = Scope.everywhere
        /// Accounts whose results are all listed, not only the first few.
        var unfolded: Set<String> = []

        init(query: String, place: Place, order: [String], parts: [String: Part]) {
            self.query = query
            self.place = place
            self.order = order
            self.parts = parts
            finder = TextFinder(search: query)
        }

        var running: Bool { parts.values.contains(where: \.running) }
        var count: Int { parts.values.reduce(0) { $0 + $1.results.count } }
        var several: Bool { order.count > 1 }
    }

    @Published private(set) var history: [Search] = []
    @Published private(set) var position = 0
    /// What the words typed so far find on this Mac. It is on screen, but takes the place of the search that was there only
    /// with `↩` or by opening one of its results; `esc` brings that one back.
    @Published private(set) var trial: Search?
    /// `f`: mail that Gmail filters keep off this Mac is listed too. Off again at the next launch.
    @Published private(set) var showsFiltered = false

    /// The accounts to search, in their order.
    private let accounts: () -> [AppModel]
    /// Opens a result's thread; what to do when the search is closed.
    var onOpen: ((AppModel, Result) -> Void)?
    var onClose: (() -> Void)?
    private var tasks: [Task<Void, Never>] = []
    private var looking: Task<Void, Never>?
    private static let few = 5

    init(accounts: @escaping () -> [AppModel]) { self.accounts = accounts }

    /// Asks all accounts, not the one on screen.
    var searchesSeveral: Bool { accounts().count > 1 }

    var current: Search? { trial ?? kept }
    var kept: Search? { history.indices.contains(position) ? history[position] : nil }

    private func change(_ edit: (inout Search) -> Void) {
        if var t = trial { edit(&t); trial = t } else if history.indices.contains(position) { edit(&history[position]) }
    }

    // MARK: searching

    /// The words as they are typed: found on this Mac a moment after a key, shown when every account has answered, so the
    /// page changes once per word and never flickers.
    func type(_ words: String) {
        let q = words.trimmingCharacters(in: .whitespaces)
        looking?.cancel()
        guard !q.isEmpty, q != kept?.query else { if trial != nil { trial = nil }; return }
        guard q != trial?.query else { return }
        looking = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled, let found = await self?.lookHere(q), !Task.isCancelled else { return }
            self?.trial = found
        }
    }

    /// `↩` or `⇧↩`: this search counts now.
    func search(_ words: String, in place: Place) {
        let q = words.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return }
        looking?.cancel()
        stop()
        if place == .gmail { ask(q); return }
        if let t = trial, t.query == q { add(t); return }
        looking = Task { [weak self] in
            guard let found = await self?.lookHere(q), !Task.isCancelled else { return }
            self?.add(found)
        }
    }

    /// Opening a result makes its search count too.
    func keep() {
        looking?.cancel()
        if let t = trial { stop(); add(t) }
    }

    /// `esc` before `↩`: the search from before is back.
    func drop() {
        looking?.cancel()
        if trial != nil { trial = nil }
    }

    private func add(_ s: Search) {
        trial = nil
        // The same search again takes the old one's place.
        history.removeAll { $0.query == s.query && $0.place == s.place }
        history.insert(s, at: 0)
        if history.count > 10 { history.removeLast(history.count - 10) }
        position = 0
    }

    private func lookHere(_ q: String) async -> Search? {
        let ready = accounts().compactMap { m in m.accountId.map { (id: $0, mail: m.mail) } }
        let start = Date()
        var parts: [String: Part] = [:]
        await withTaskGroup(of: (String, [Result]).self) { group in
            for a in ready { group.addTask { (a.id, await a.mail.find(q)) } }
            for await (id, found) in group { parts[id] = Part(results: found, running: false) }
        }
        guard !Task.isCancelled else { return nil }
        var s = Search(query: q, place: .mac, order: ready.map(\.id), parts: parts)
        MailController.logSearch(q, s.count, since: start)
        s.selected = keys(of: s).first
        return s
    }

    private func ask(_ q: String) {
        let ready = accounts().filter { $0.accountId != nil }
        let s = Search(query: q, place: .gmail, order: ready.compactMap(\.accountId),
                       parts: Dictionary(uniqueKeysWithValues: ready.map { ($0.accountId!, Part()) }))
        add(s)
        for m in ready { if let id = m.accountId { tasks.append(Task { await ask(m, id, q, s.id) }) } }
    }

    private func ask(_ m: AppModel, _ account: String, _ q: String, _ search: UUID) async {
        let start = Date()
        if m.mail.signInEnded {
            let found = await m.mail.find(q)
            guard !Task.isCancelled else { return }
            update(search, account) { $0.kept = found; $0.signedOut = true; $0.running = false }
            return
        }
        do {
            try await m.mail.gmailSearch.find(q) { r in
                guard !Task.isCancelled else { return }
                self.update(search, account) { p in if !p.results.contains(where: { $0.id == r.id }) { p.results.append(r) } }
            }
            if showsFiltered, !Task.isCancelled { try await askFiltered(m, account, q, search) }
            guard !Task.isCancelled else { return }
            update(search, account) { $0.running = false }
            MailController.logSearch(q, history.first { $0.id == search }?.parts[account]?.results.count ?? 0, since: start, where: "all of Gmail")
        } catch {
            guard !Task.isCancelled else { return }
            AppLog.error("search", "all of Gmail: \(error)")
            update(search, account) { $0.error = "\(error)"; $0.running = false }
        }
    }

    /// The mail the person's filters keep off this Mac, between the others by date.
    private func askFiltered(_ m: AppModel, _ account: String, _ q: String, _ search: UUID) async throws {
        try await m.mail.gmailSearch.findFiltered(q) { r in
            guard !Task.isCancelled else { return }
            self.update(search, account) { p in
                guard !p.results.contains(where: { $0.id == r.id }) else { return }
                p.results.insert(r, at: p.results.firstIndex { $0.date < r.date } ?? p.results.count)
            }
        }
        guard !Task.isCancelled else { return }
        update(search, account) { $0.filteredToo = true }
    }

    private func update(_ search: UUID, _ account: String, _ edit: (inout Part) -> Void) {
        guard let i = history.firstIndex(where: { $0.id == search }), var p = history[i].parts[account] else { return }
        edit(&p)
        history[i].parts[account] = p
        if !history[i].moved || history[i].selected == nil { history[i].selected = keys(of: history[i]).first }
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

    /// `f`: with it on, the filtered-out results of Gmail's searches come in between the ones listed; off, they go.
    /// false: no account has a filter that keeps mail away.
    @discardableResult
    func toggleFiltered() -> Bool {
        guard accounts().contains(where: { $0.mail.filters.set.gmailQuery != nil }) else { return false }
        showsFiltered.toggle()
        if showsFiltered {
            guard let s = kept, s.place == .gmail, !s.stopped else { return true }
            for a in s.order where s.parts[a]?.filteredToo == false && s.parts[a]?.running == false && s.parts[a]?.signedOut == false {
                guard let m = model(a) else { continue }
                update(s.id, a) { $0.running = true }
                tasks.append(Task {
                    do { try await askFiltered(m, a, s.query, s.id) } catch {
                        if !Task.isCancelled { update(s.id, a) { $0.error = "\(error)" } }
                    }
                    if !Task.isCancelled { update(s.id, a) { $0.running = false } }
                })
            }
        } else {
            for i in history.indices {
                for a in history[i].order {
                    history[i].parts[a]?.results.removeAll(where: \.filtered)
                    history[i].parts[a]?.filteredToo = false
                }
                if let sel = history[i].selected, !keys(of: history[i]).contains(sel) { history[i].selected = keys(of: history[i]).first }
            }
        }
        return true
    }

    /// ✕ on the tab, `X` on the page.
    func close() {
        looking?.cancel()
        stop()
        trial = nil
        history = []
        position = 0
        onClose?()
    }

    /// An account was removed: its results go too.
    func forget(_ account: String) {
        trial = nil
        for i in history.indices {
            history[i].parts[account] = nil
            if history[i].only == account { history[i].only = nil }
            history[i].marked = history[i].marked.filter { $0.account != account }
            if history[i].selected?.account == account { history[i].selected = keys(of: history[i]).first }
        }
    }

    #if DEBUG
    /// UI pictures: a search with made-up answers.
    func showForPreview(_ s: Search) {
        var s = s
        s.selected = keys(of: s).first
        add(s)
    }
    #endif

    // MARK: the results on screen

    struct Section: Identifiable {
        let id: String
        /// "Already on this Mac" over a group of one account's results from Gmail.
        var title: String?
        let account: String
        let model: AppModel
        let part: Part
        let shown: [Result]
        /// Results behind "Show N more".
        var hidden = 0
    }

    func model(_ account: String) -> AppModel? { accounts().first { $0.accountId == account } }

    var sections: [Section] { current.map { sections(of: $0) } ?? [] }

    private func sections(of s: Search) -> [Section] {
        guard s.several else {
            guard let a = s.order.first, let p = s.parts[a], let m = model(a) else { return [] }
            guard s.place == .gmail else { return [Section(id: a, account: a, model: m, part: p, shown: p.results)] }
            // One account's answer from Gmail: what is here already, then the rest.
            let here = s.scope == .gmail ? [] : p.results.filter(\.wasOnMac), there = s.scope == .mac ? [] : p.results.filter { !$0.wasOnMac }
            return [("Already on this Mac", here), ("Only in Gmail", there)].filter { !$0.1.isEmpty }
                .map { Section(id: a + $0.0, title: $0.0, account: a, model: m, part: p, shown: $0.1) }
        }
        return s.order.compactMap { a in
            guard s.only == nil || s.only == a, let p = s.parts[a], let m = model(a) else { return nil }
            let all = s.only == a || s.unfolded.contains(a) || p.results.count <= Self.few + 1
            let shown = all ? p.results : Array(p.results.prefix(Self.few))
            return Section(id: a, account: a, model: m, part: p, shown: shown, hidden: p.results.count - shown.count)
        }
    }

    /// What `j` and `k` walk through.
    var keys: [Key] { current.map { keys(of: $0) } ?? [] }

    private func keys(of s: Search) -> [Key] {
        sections(of: s).flatMap { s in s.shown.map { Key(account: s.account, id: $0.id) } + (s.hidden > 0 ? [Key(account: s.account, id: "")] : []) }
    }

    var selected: Key? { current?.selected }
    var marked: Set<Key> { current?.marked ?? [] }

    func select(_ k: Key?) { change { $0.moved = true; $0.selected = k } }

    func result(_ k: Key) -> Result? { current?.parts[k.account]?.results.first { $0.id == k.id } }

    func move(_ by: Int) {
        let list = keys
        guard !list.isEmpty else { return }
        let i = selected.flatMap(list.firstIndex) ?? (by > 0 ? -1 : 0)
        select(list[max(0, min(list.count - 1, i + by))])
    }

    func selectEdge(last: Bool) { select(last ? keys.last : keys.first) }

    private func fixSelection() {
        let list = keys
        if selected.map({ !list.contains($0) }) ?? true { change { $0.selected = list.first } }
    }

    func show(only account: String?) {
        change { $0.only = account }
        fixSelection()
    }

    func show(scope: Scope) {
        change { $0.scope = scope }
        fixSelection()
    }

    /// `v`: one account after the other, then all again; with one account the parts of Gmail's answer.
    func nextView() {
        guard let s = current else { return }
        if s.several {
            let order: [String?] = [nil] + s.order.map { $0 }
            show(only: order[((order.firstIndex(of: s.only) ?? 0) + 1) % order.count])
        } else if s.place == .gmail {
            show(scope: Scope(rawValue: (s.scope.rawValue + 1) % Scope.allCases.count) ?? .everywhere)
        }
    }

    func unfold(_ account: String) {
        let first = sections.first { $0.account == account }?.shown.count ?? 0
        change { $0.unfolded.insert(account) }
        if let s = sections.first(where: { $0.account == account }), s.shown.indices.contains(first) {
            select(Key(account: account, id: s.shown[first].id))
        }
    }

    /// The account can't ask Gmail: its results on this Mac.
    func showKept(_ account: String) {
        change { s in
            guard var part = s.parts[account] else { return }
            part.results = part.kept
            part.kept = []
            s.parts[account] = part
        }
        if let first = keys.first(where: { $0.account == account }) { select(first) }
    }

    func go(to i: Int) {
        guard history.indices.contains(i) else { return }
        trial = nil
        position = i
    }

    func mark(_ k: Key) {
        guard !k.isMore else { return }
        change { if !$0.marked.insert(k).inserted { $0.marked.remove(k) } }
    }

    func clearMarks() { change { $0.marked = [] } }

    // MARK: opening

    func act(_ k: Key) {
        if k.isMore { unfold(k.account); return }
        select(k)
        guard let r = result(k), let m = model(k.account) else { return }
        switch r.state {
        case .onThisMac, .downloaded: keep(); onOpen?(m, r)
        case .notDownloaded, .failed: download([k])
        case .downloading, .notFound: break
        }
    }

    /// Downloads whole threads. They stay out of the inbox and aren't tracked.
    func download(_ list: [Key]) {
        for k in list {
            guard let r = result(k), r.state == .notDownloaded || r.state.isFailure, let m = model(k.account) else { continue }
            setState(k, .downloading)
            Task { setState(k, await m.mail.gmailSearch.fetch(k.id)) }
        }
        clearMarks()
    }

    /// It was downloaded from outside the results.
    func arrived(_ id: String) { for a in Set(history.flatMap(\.order)) { setState(Key(account: a, id: id), .downloaded) } }

    private func setState(_ k: Key, _ state: GmailSearchController.ResultState) {
        for i in history.indices {
            guard let j = history[i].parts[k.account]?.results.firstIndex(where: { $0.id == k.id }) else { continue }
            history[i].parts[k.account]?.results[j].state = state
        }
    }

    // MARK: keys

    /// The keys of the page. nil: not one of them.
    func handle(chars: String, keyCode: UInt16, isReturn: Bool) -> Bool? {
        if keyCode == 125 { move(1); return true }
        if keyCode == 126 { move(-1); return true }
        if isReturn { if let k = selected { act(k) }; return true }
        switch chars {
        case "j": move(1)
        case "k": move(-1)
        case "G": selectEdge(last: true)
        case "o": if let k = selected { act(k) }
        case "x": if let k = selected { mark(k) }
        case "D": download(marked.isEmpty ? selected.map { [$0] } ?? [] : Array(marked))
        case "[": go(to: position + 1)
        case "]": go(to: position - 1)
        case ".": stop()
        case "v": nextView()
        case "X": close()
        default: return nil
        }
        return true
    }
}

extension GmailSearchController.Result {
    /// On this Mac: the passage with the words, and who wrote it; without one the thread's newest text.
    init(stored r: ThreadRow, passage: MailIndex.Passage? = nil) {
        self.init(id: r.id, subject: r.subject, from: passage?.from ?? r.lastFrom, fromEmail: passage?.email ?? r.lastFromEmail,
                  date: r.lastDate, messageCount: r.messageCount, snippet: passage?.text ?? r.snippet, labels: r.labelIds, state: .onThisMac)
    }

    /// Stored before the search ran. A thread downloaded from the results stays in the Gmail group, so rows don't jump.
    var wasOnMac: Bool { state == .onThisMac }
}
