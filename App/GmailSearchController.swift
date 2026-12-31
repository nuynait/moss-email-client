import Foundation
import MossMailCore

/// `⇧↩` all-Gmail keyword search and the `8:search` results tab (DESIGN.md §23.1, §23.10). The app runs Gmail's
/// own search with its normal sign-in; no agent is involved. Results keep a history of the last 10 searches.
@MainActor
final class GmailSearchController: ObservableObject {
    enum ResultState: Equatable {
        case onThisMac
        case notDownloaded
        case downloading
        case downloaded
        case notFound
        case failed(String)
    }

    struct Result: Identifiable, Equatable {
        var id: String          // Gmail thread id
        var subject: String
        var from: String
        var date: Date
        var messageCount: Int
        var snippet: String
        var labels: [String]
        var state: ResultState
        /// Mail that one of the person's Gmail filters keeps off this Mac (`f` shows it).
        var filtered = false

        var whereLabel: String {
            if labels.contains(Gmail.SystemLabel.inbox) { return "inbox" }
            if state == .onThisMac || state == .downloaded { return "all mail" }
            return "Gmail only"
        }
    }

    struct Search: Identifiable, Equatable {
        let id = UUID()
        var query: String
        var mode: String          // "keyword" (app) — the app agent's modes arrive with sessions
        var startedAt = Date()
        var finishedAt: Date?
        var results: [Result] = []
        var error: String?
        /// The filtered-out mail was asked for too.
        var includesFiltered = false
        /// Why it ended early: the person pressed `.`, or a newer search replaced it. Results so far stay.
        var stopped: StopReason?
    }

    enum StopReason: Equatable { case byUser, newSearch }

    /// The query in the `8:search` header field; `/` focuses it (`focusTick`).
    @Published var draft = ""
    @Published var focusTick = 0
    @Published var blurTick = 0
    private var task: Task<Void, Never>?

    var isRunning: Bool { task != nil }

    @Published private(set) var history: [Search] = []
    @Published var position = 0
    @Published var selectedId: String?
    @Published var marked: Set<String> = []
    /// `f`: results that the person's Gmail filters keep off this Mac are listed too (DESIGN.md §43.5). Off again at
    /// the next launch.
    @Published private(set) var showsFiltered = false

    private var engine: SyncEngine?
    private var api: GmailAPI?
    private var index: MailIndex?
    private var accountId = ""

    /// The data folder went away: let go of the sync engine and the index on it.
    func detach() {
        engine = nil
        api = nil
        index = nil
    }

    func attach(engine: SyncEngine, api: GmailAPI, index: MailIndex, accountId: String) {
        self.engine = engine
        self.api = api
        self.index = index
        self.accountId = accountId
    }

    var current: Search? { history.indices.contains(position) ? history[position] : nil }

    /// Whether ticked filters hide anything from the results.
    var hidesFiltered: Bool { !showsFiltered && engine?.filters.load().gmailQuery != nil }

    /// Runs a Gmail keyword search (30 results), checking each thread against what is stored. Mail that ticked filters
    /// keep off this Mac is left out, or listed after a second question when `f` is on.
    func run(_ query: String) {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty, api != nil else { return }
        // A new search stops the one still running at once.
        stop(.newSearch)
        draft = q
        history.insert(Search(query: q, mode: "keyword"), at: 0)
        if history.count > 10 { history.removeLast(history.count - 10) }
        position = 0
        selectedId = nil
        marked = []
        start(history[0].id, main: true)
    }

    /// `f`: with it on, the filtered-out results of the search on screen come in beside the ones listed; off, they go.
    func toggleFiltered() -> Bool {
        guard engine?.filters.load().gmailQuery != nil else { return false }
        showsFiltered.toggle()
        guard let s = current else { return true }
        if showsFiltered {
            if !s.includesFiltered, s.finishedAt != nil, s.stopped == nil { start(s.id, main: false) }
        } else {
            for i in history.indices {
                history[i].results.removeAll(where: \.filtered)
                history[i].includesFiltered = false
            }
            if let sel = selectedId, current?.results.contains(where: { $0.id == sel }) != true { selectedId = current?.results.first?.id }
        }
        return true
    }

    private func start(_ searchId: UUID, main: Bool) {
        guard let api, let q = history.first(where: { $0.id == searchId })?.query else { return }
        let set = engine?.filters.load() ?? MailFilterSet()
        update(searchId) { $0.finishedAt = nil }
        let asked = Date()
        task = Task {
            defer { if self.history.first(where: { $0.id == searchId })?.stopped == nil { self.task = nil } }
            do {
                if main {
                    let kept = set.gmailExclusions
                    try await list(kept.isEmpty ? q : "(\(q)) \(kept)", filtered: false, api: api) { add($0, to: searchId) }
                }
                if showsFiltered, let filter = set.gmailQuery, !Task.isCancelled {
                    try await list("(\(q)) \(filter)", filtered: true, api: api) { add($0, to: searchId) }
                    update(searchId) { $0.includesFiltered = true }
                }
                guard !Task.isCancelled else { return }
                update(searchId) { $0.finishedAt = Date() }
                MailController.logSearch(q, history.first { $0.id == searchId }?.results.count ?? 0, since: asked, where: "all of Gmail")
            } catch {
                guard !Task.isCancelled else { return }
                AppLog.error("search", "all of Gmail: \(error)")
                update(searchId) {
                    $0.error = "\(error)"
                    $0.finishedAt = Date()
                }
            }
            if selectedId == nil { selectedId = current?.results.first?.id }
        }
    }

    /// Asks Gmail one question and adds each thread it finds, newest first among those of its kind.
    private func list(_ query: String, filtered: Bool, api: GmailAPI, add: (Result) -> Void) async throws {
        let list = try await api.listThreads(query: query, labelIds: [], pageToken: nil, maxResults: 30, priority: .user)
        for ref in list.threads ?? [] {
            guard !Task.isCancelled else { return }
            var r: Result
            if let row = index?.row(account: accountId, threadId: ref.id) {
                r = Result(id: ref.id, subject: row.subject, from: row.lastFrom, date: row.lastDate, messageCount: row.messageCount,
                           snippet: row.snippet, labels: row.labelIds, state: .onThisMac)
            } else {
                do {
                    let t = try await api.thread(id: ref.id, format: .metadata, priority: .user)
                    let msgs = (t.messages ?? []).map(MessageParser.parse).filter { !$0.isDraft }
                    let last = msgs.last
                    var labels: [String] = []
                    for m in msgs { for l in m.labelIds where !labels.contains(l) { labels.append(l) } }
                    let snippet = (ref.snippet ?? last?.snippet ?? "").replacingOccurrences(of: "</?b>", with: "", options: .regularExpression)
                    r = Result(id: ref.id, subject: msgs.first?.subject ?? "(no subject)", from: last?.from?.display ?? "",
                               date: last?.date ?? Date(), messageCount: msgs.count, snippet: MessageParser.decodeEntities(snippet),
                               labels: labels, state: .notDownloaded)
                } catch where Task.isCancelled {
                    return
                } catch GmailError.notFound {
                    r = Result(id: ref.id, subject: "(not found)", from: "", date: Date(), messageCount: 0, snippet: "", labels: [], state: .notFound)
                }
            }
            r.filtered = filtered && r.state != .onThisMac
            guard !Task.isCancelled else { return }
            add(r)
        }
    }

    private func add(_ r: Result, to searchId: UUID) {
        update(searchId) { s in
            guard !s.results.contains(where: { $0.id == r.id }) else { return }
            // The filtered ones go between the listed ones by date; the main results keep Gmail's order.
            let at = r.filtered ? s.results.firstIndex { $0.date < r.date } ?? s.results.count : s.results.count
            s.results.insert(r, at: at)
        }
    }

    /// The same question for the global search, which keeps its own results.
    func find(_ q: String, filteredToo: Bool, add: (Result) -> Void) async throws {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "testGmail") { await testFind(q, add); return }
        #endif
        guard let api else { throw MailController.AgentOpError("this account isn't signed in") }
        let set = engine?.filters.load() ?? MailFilterSet(), kept = set.gmailExclusions
        try await list(kept.isEmpty ? q : "(\(q)) \(kept)", filtered: false, api: api, add: add)
        if filteredToo, let filter = set.gmailQuery, !Task.isCancelled { try await list("(\(q)) \(filter)", filtered: true, api: api, add: add) }
    }

    /// Downloads one whole thread and says how it went.
    func fetch(_ id: String) async -> ResultState {
        guard let engine else { return .failed("this account isn't signed in") }
        do { return try await engine.download(id, origin: .search, priority: .user) > 0 ? .downloaded : .notFound } catch {
            AppLog.error("fetch", "thread \(id) not downloaded: \(error)")
            return .failed("\(error)")
        }
    }

    #if DEBUG
    /// `-testGmail YES`: Gmail's answer made from the mail here, every second thread as if it were only in Gmail.
    private func testFind(_ q: String, _ add: (Result) -> Void) async {
        for (i, r) in ((try? index?.search(account: accountId, query: q, labelIds: [:])) ?? []).enumerated() {
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            var x = Result(stored: r)
            if i % 2 == 1 { x.state = .notDownloaded }
            add(x)
        }
        try? await Task.sleep(nanoseconds: 800_000_000)
    }
    #endif

    /// `.` (or a new search): ends the running search now; what it found so far stays listed.
    func stop(_ reason: StopReason = .byUser) {
        guard let running = task else { return }
        running.cancel()
        task = nil
        if let i = history.firstIndex(where: { $0.finishedAt == nil }) {
            history[i].finishedAt = Date()
            history[i].stopped = reason
        }
    }

    private func update(_ id: UUID, _ change: (inout Search) -> Void) {
        guard let i = history.firstIndex(where: { $0.id == id }) else { return }
        change(&history[i])
        if position == i, selectedId == nil { selectedId = history[i].results.first?.id }
    }

    /// `-previewOnly` screenshots (Mail look): a finished search shown as the newest, without asking Google.
    func showForPreview(_ search: Search) {
        guard UserDefaults.standard.bool(forKey: "previewOnly") else { return }
        history.insert(search, at: 0)
        position = 0
        draft = search.query
        selectedId = search.results.first?.id
    }

    private func setState(_ threadId: String, _ state: ResultState) {
        for i in history.indices {
            for j in history[i].results.indices where history[i].results[j].id == threadId { history[i].results[j].state = state }
        }
    }

    func step(_ delta: Int) {
        guard !history.isEmpty else { return }
        position = max(0, min(history.count - 1, position + delta))
        selectedId = current?.results.first?.id
        marked = []
    }

    func move(_ delta: Int) {
        guard let results = current?.results, !results.isEmpty else { return }
        let i = results.firstIndex { $0.id == selectedId } ?? 0
        selectedId = results[max(0, min(results.count - 1, i + delta))].id
    }

    func selectEdge(last: Bool) {
        guard let results = current?.results else { return }
        selectedId = last ? results.last?.id : results.first?.id
    }

    var selected: Result? { current?.results.first { $0.id == selectedId } }

    func toggleMark() {
        guard let id = selectedId else { return }
        if marked.contains(id) { marked.remove(id) } else { marked.insert(id) }
    }

    /// Downloads whole threads (`↩` on one not downloaded, `D` for the selected ones). They stay out of the main
    /// list (origin `search`) and are not tracked unless `L`.
    func download(_ ids: [String], then open: ((String) -> Void)? = nil) {
        guard engine != nil else { return }
        for id in ids {
            guard let r = current?.results.first(where: { $0.id == id }), r.state == .notDownloaded || r.state.isFailure else { continue }
            setState(id, .downloading)
            Task { setState(id, await fetch(id)) }
        }
        marked = []
        _ = open
    }
}

extension GmailSearchController.ResultState {
    var isFailure: Bool { if case .failed = self { return true }; return false }
}
