import Combine
import Foundation
import MossMailCore

/// Parent topics (DESIGN.md §31): related threads linked with `l`. The list shows one parent row per group where
/// its threads would be; the parent's title and description come from the group's own agent session, its status
/// from its tracked threads.
@MainActor
final class GroupCenter: ObservableObject {
    @Published private(set) var groups: [String: ThreadGroup] = [:] { didSet { foldMemo.removeAll() } }
    private(set) var groupOf: [String: String] = [:]
    private unowned let mail: MailController
    private var rowCache: [String: ThreadRow] = [:] { didSet { if rowCache.isEmpty { foldMemo.removeAll() } } }
    /// The last folds (the list's rows, the inbox's for its count). The list, each move and the tab count ask for
    /// the same fold many times per change; the same rows fold the same way until the groups or the cached rows
    /// change (both clear it). An unchanged array compares at once (same storage).
    private var foldMemo: [(input: [ThreadRow], output: [ThreadRow])] = []
    private var cancellables: Set<AnyCancellable> = []
    private var loadedFor: String?

    init(mail: MailController) {
        self.mail = mail
        mail.$rows.sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.rowCache = [:]
                self?.loadIfNeeded()
            }
        }.store(in: &cancellables)
    }

    private var store: MailStore? {
        guard let a = mail.account, mail.folder.state.isReady else { return nil }
        return MailStore(folder: mail.dataFolder, accountId: a.id)
    }

    private func loadIfNeeded() {
        guard let a = mail.account, mail.folder.state.isReady, loadedFor != a.id else { return }
        loadedFor = a.id
        reload()
    }

    func reload() {
        let list = store?.loadGroups() ?? []
        groups = Dictionary(uniqueKeysWithValues: list.map { ($0.id, $0) })
        var of: [String: String] = [:]
        for g in list { for t in g.threadIds { of[t] = g.id } }
        groupOf = of
        rowCache = [:]
        // The tab counts fold groups (MailController.inboxTopics): redraw them.
        mail.objectWillChange.send()
    }

    func group(_ id: String) -> ThreadGroup? { groups[id] }
    func group(of threadId: String) -> ThreadGroup? { groupOf[threadId].flatMap { groups[$0] } }

    /// A thread's list row, wherever it is (children are not in the folded list).
    func row(_ threadId: String) -> ThreadRow? {
        if let r = rowCache[threadId] { return r }
        if let r = mail.rows.first(where: { $0.id == threadId }) { rowCache[threadId] = r; return r }
        guard let index = mail.index, let a = mail.account,
              let r = index.row(account: a.id, threadId: threadId) else { return nil }
        rowCache[threadId] = r
        return r
    }

    /// A group's threads, most recent activity first (the subtopic list).
    func children(_ gid: String) -> [ThreadRow] {
        (groups[gid]?.threadIds ?? []).compactMap(row).sorted { $0.lastDate > $1.lastDate }
    }

    /// The parent row: the agent's title and headline, the newest thread's sender and time, every thread's labels.
    func parentRow(_ gid: String) -> ThreadRow? {
        guard let g = groups[gid] else { return nil }
        let kids = children(gid)
        guard let newest = kids.first else { return nil }
        var labels: [String] = []
        for k in kids { for l in k.labelIds where !labels.contains(l) { labels.append(l) } }
        return ThreadRow(id: gid, subject: g.title ?? newest.subject, snippet: g.headline ?? "",
                         lastDate: newest.lastDate, lastFrom: newest.lastFrom, lastFromEmail: newest.lastFromEmail,
                         participants: newest.participants, labelIds: labels, unread: kids.contains(where: \.unread),
                         messageCount: kids.reduce(0) { $0 + $1.messageCount },
                         hasAttachment: kids.contains(where: \.hasAttachment), origin: newest.origin)
    }

    /// The list with each group's threads replaced by its parent row, newest activity first. A group shows in a
    /// tab when any of its threads is in it.
    func fold(_ rows: [ThreadRow]) -> [ThreadRow] {
        guard !groups.isEmpty else { return rows }
        if let hit = foldMemo.first(where: { $0.input == rows }) { return hit.output }
        let out = folded(rows)
        foldMemo.append((rows, out))
        if foldMemo.count > 2 { foldMemo.removeFirst() }
        return out
    }

    private func folded(_ rows: [ThreadRow]) -> [ThreadRow] {
        var out: [ThreadRow] = []
        var placed = Set<String>()
        for r in rows {
            guard let gid = groupOf[r.id] else { out.append(r); continue }
            if placed.insert(gid).inserted, let p = parentRow(gid) { out.append(p) }
        }
        if placed.isEmpty { return out }
        return out.enumerated().sorted { a, b in
            a.element.lastDate != b.element.lastDate ? a.element.lastDate > b.element.lastDate : a.offset < b.offset
        }.map(\.element)
    }

    /// Writes the result of `↩` in link mode. Returns the group that was made (nil when it dissolved).
    @discardableResult
    func apply(_ result: ThreadGroups.LinkResult) -> ThreadGroup? {
        guard let store else { return nil }
        for id in result.delete { store.deleteGroup(id) }
        do { for g in result.save { try store.saveGroup(g) } } catch { mail.failed("tracking", "saving the group: \(error)") }
        reload()
        return result.group
    }

    /// The group agent's title and description.
    func saveSummary(_ gid: String, title: String, headline: String, full: String, covers: [String], coversDate: Date?,
                     session: AgentSessionRecord) {
        guard var g = groups[gid], let store else { return }
        g.title = title
        g.headline = headline
        g.full = full
        g.coversMessageIds = covers
        g.coversDate = coversDate
        g.summarizedAt = Date()
        g.sessionId = session.id
        g.agent = session.agent.rawValue
        g.model = session.model
        do { try store.saveGroup(g) } catch { mail.failed("tracking", "saving the group: \(error)") }
        groups[gid] = g
    }

    /// The newest message of each thread, which a summary has to cover.
    func newestMessageIds(_ gid: String) -> [String] {
        (groups[gid]?.threadIds ?? []).compactMap { mail.thread($0)?.1.filter { !$0.isDraft }.last?.id }.sorted()
    }
}

/// `threads.md`: every thread of a group for its agent, each as `thread.md` would show it.
enum GroupText {
    static func make(_ threads: [(StoredThread, [StoredMessage])], me: String) -> String {
        var out = "# A group of \(threads.count) related email threads\n\n"
        out += "The person linked these threads because they are about one matter. Newest activity first.\n"
        for (i, (t, msgs)) in threads.enumerated() {
            var text = ThreadText.make(thread: t, messages: msgs, me: me)
            let budget = 160_000 / max(1, threads.count)
            if text.count > budget { text = String(text.prefix(budget)) + "\n[… the rest of this thread is left out]\n" }
            // Each thread's own heading goes one level down under "# Thread N".
            text = text.replacingOccurrences(of: "\n## ", with: "\n### ")
            if text.hasPrefix("# ") { text = "## Subject: " + text.dropFirst(2) }
            out += "\n\n# Thread \(i + 1) of \(threads.count)\n\n" + text
        }
        return out
    }
}
