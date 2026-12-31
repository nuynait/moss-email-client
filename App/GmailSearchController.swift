import Foundation
import MossMailCore

/// Asks one account's Gmail (DESIGN.md §23.1, §23.10): the words of a search, and whole threads to download. It is Gmail's
/// own search with the app's normal sign-in; no agent is involved. What it finds is kept in `MailResults`.
@MainActor
final class GmailSearchController {
    enum ResultState: Equatable {
        case onThisMac
        case notDownloaded
        case downloading
        case downloaded
        case notFound
        case failed(String)

        var isFailure: Bool { if case .failed = self { return true }; return false }
    }

    struct Result: Identifiable, Equatable {
        /// The Gmail thread's id.
        var id: String
        var subject: String
        var from: String
        var fromEmail = ""
        var date: Date
        var messageCount: Int
        var snippet: String
        var labels: [String]
        var state: ResultState
        /// Mail that one of the person's Gmail filters keeps off this Mac (`f` shows it).
        var filtered = false
    }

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

    /// The newest 30 threads with the words, each as soon as it is known. Mail that ticked filters keep off this Mac is
    /// left out.
    func find(_ q: String, add: (Result) -> Void) async throws {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "testGmail") { await testFind(q, add); return }
        #endif
        let kept = engine?.filters.load().gmailExclusions ?? ""
        try await list(kept.isEmpty ? q : "(\(q)) \(kept)", filtered: false, add: add)
    }

    /// The same question about the mail those filters keep away (`f`).
    func findFiltered(_ q: String, add: (Result) -> Void) async throws {
        guard let filter = engine?.filters.load().gmailQuery else { return }
        try await list("(\(q)) \(filter)", filtered: true, add: add)
    }

    private func list(_ query: String, filtered: Bool, add: (Result) -> Void) async throws {
        guard let api else { throw MailController.AgentOpError("this account isn't signed in") }
        let list = try await api.listThreads(query: query, labelIds: [], pageToken: nil, maxResults: 30, priority: .user)
        for ref in list.threads ?? [] {
            guard !Task.isCancelled else { return }
            var r: Result
            if let row = index?.row(account: accountId, threadId: ref.id) {
                r = Result(stored: row)
            } else {
                do {
                    let t = try await api.thread(id: ref.id, format: .metadata, priority: .user)
                    let msgs = (t.messages ?? []).map(MessageParser.parse).filter { !$0.isDraft }
                    let last = msgs.last
                    var labels: [String] = []
                    for m in msgs { for l in m.labelIds where !labels.contains(l) { labels.append(l) } }
                    let snippet = (ref.snippet ?? last?.snippet ?? "").replacingOccurrences(of: "</?b>", with: "", options: .regularExpression)
                    r = Result(id: ref.id, subject: msgs.first?.subject ?? "(no subject)", from: last?.from?.display ?? "",
                               fromEmail: last?.from?.email ?? "", date: last?.date ?? Date(), messageCount: msgs.count,
                               snippet: MessageParser.decodeEntities(snippet), labels: labels, state: .notDownloaded)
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

    /// Downloads one whole thread and says how it went. It stays out of the inbox and isn't tracked.
    func fetch(_ id: String) async -> ResultState {
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "testGmail") {
            try? await Task.sleep(for: .seconds(2))
            return UserDefaults.standard.bool(forKey: "testGmailFails") ? .failed("no internet connection") : .downloaded
        }
        #endif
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
}
