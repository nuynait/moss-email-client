import Combine
import Foundation
import MossMailCore

/// Settings → Sessions: the agent that writes automatic summaries, and whether they are written (DESIGN.md §26).
/// Stored in the app's preferences like the picker's last choices.
enum SummarySettings {
    static var choice: AgentChoice {
        get {
            let d = UserDefaults.standard
            if let a = d.string(forKey: "summaryAgent").flatMap(AgentSessionRecord.Agent.init),
               let m = d.string(forKey: "summaryModel"),
               let model = AgentCatalog.models(for: a).first(where: { $0.id == m }) {
                let e = d.string(forKey: "summaryEffort")
                return AgentChoice(agent: a, model: model.id, effort: e.flatMap { model.efforts.contains($0) ? $0 : nil } ?? model.defaultEffort)
            }
            // A summary is a short reading job: a fast model at low effort.
            return AgentChoice(agent: .claude, model: "sonnet", effort: "low")
        }
        set {
            let d = UserDefaults.standard
            d.set(newValue.agent.rawValue, forKey: "summaryAgent")
            d.set(newValue.model, forKey: "summaryModel")
            d.set(newValue.effort, forKey: "summaryEffort")
        }
    }

    static var auto: Bool {
        get { UserDefaults.standard.object(forKey: "autoSummary") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoSummary") }
    }

    /// New messages from others in tracked topics are summarized one by one (DESIGN.md §34).
    static var autoMessages: Bool {
        get { UserDefaults.standard.object(forKey: "autoMessageSummaries") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "autoMessageSummaries") }
    }

    /// Messages before this aren't summarized automatically ("new messages only"): set the first time it's read.
    static var messagesSince: Date {
        let d = UserDefaults.standard
        if let t = d.object(forKey: "messageSummariesSince") as? Date { return t }
        let now = Date()
        d.set(now, forKey: "messageSummariesSince")
        return now
    }

    static func label(_ c: AgentChoice) -> String {
        let model = AgentCatalog.models(for: c.agent).first { $0.id == c.model }?.label ?? c.model
        return [c.agent.title, model, c.effort].compactMap { $0 }.joined(separator: " · ")
    }
}

/// The status of every tracked thread (DESIGN.md §26), worked out from the stored messages after every change to
/// the list and every minute. Posts a notification when a thread needs a follow-up or gets a new response.
@MainActor
final class TrackingCenter: ObservableObject {
    @Published private(set) var states: [String: TrackingState] = [:]
    /// Parent topics' statuses, from their tracked threads (DESIGN.md §31).
    @Published private(set) var groupStates: [String: TrackingState] = [:]
    /// For a tracked reply's notification that waits for its message summary.
    weak var summaries: SummaryCenter?
    weak var groups: GroupCenter?
    /// Every tracked thread, newest first (for the Waiting tab and the counts).
    @Published private(set) var trackedRows: [ThreadRow] = []
    /// Called after each refresh (automatic summaries).
    var onRefresh: (() -> Void)?

    private unowned let mail: MailController
    private var facts: [String: (key: String, value: TrackingFacts)] = [:]
    private var records: [String: TrackingRecord] = [:]
    private var loadedRecords: Set<String> = []
    private var cancellables: Set<AnyCancellable> = []
    private var timer: Timer?

    init(mail: MailController) {
        self.mail = mail
        // `rows` publishes before it changes; refresh once the new rows are in.
        mail.$rows.sink { [weak self] _ in DispatchQueue.main.async { self?.refresh() } }.store(in: &cancellables)
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    private var store: MailStore? {
        guard let a = mail.account, mail.folder.state.isReady else { return nil }
        return MailStore(folder: mail.dataFolder, accountId: a.id)
    }

    func state(_ id: String) -> TrackingState? { ThreadGroup.isGroupId(id) ? groupStates[id] : states[id] }

    /// What the counts and the menu bar see: threads outside any group, and each group once.
    var topStates: [(id: String, state: TrackingState)] {
        let of = groups?.groupOf ?? [:]
        return states.filter { of[$0.key] == nil }.map { ($0.key, $0.value) } + groupStates.map { ($0.key, $0.value) }
    }

    /// The tracked threads a parent-level action (`t`, `d`, `p`) changes: the group's tracked threads, or the thread.
    func targets(_ id: String) -> [String] {
        guard ThreadGroup.isGroupId(id) else { return [id] }
        // Finished threads keep their Done or Cancelled.
        return (groups?.group(id)?.threadIds ?? []).filter { states[$0].map { !$0.status.isFinished } ?? false }
    }

    /// A group's status: the strongest of its tracked threads; the line under it is that thread's.
    private func groupState(_ g: ThreadGroup, _ states: [String: TrackingState]) -> TrackingState? {
        let kids = g.threadIds.compactMap { states[$0] }
        guard let status = ThreadGroups.combined(kids.map(\.status)) else { return nil }
        func when(_ s: TrackingState) -> Date { s.responseAt ?? s.followUpAt ?? s.lastOutbound ?? .distantPast }
        let same = kids.filter { $0.status == status }
        // The most recent response; for waiting and follow-up, the one due first.
        var rep = (status == .waiting || status == .followUp ? same.min { when($0) < when($1) } : same.max { when($0) < when($1) })!
        rep.status = status
        rep.auto = ThreadGroups.combined(kids.map(\.auto)) ?? status
        rep.setByHand = kids.allSatisfy(\.setByHand)
        return rep
    }
    func facts(_ id: String) -> TrackingFacts? { facts[id]?.value }

    func refresh(now: Date = Date()) {
        guard mail.accountState == .ready, let index = mail.index, let account = mail.account,
              let moss = account.mossLabelId, let store else {
            if !states.isEmpty { states = [:] }
            if !trackedRows.isEmpty { trackedRows = [] }
            return
        }
        let rows = (try? index.list(account: account.id, mailbox: .moss, mossLabel: moss,
                                    finishedLabels: account.finishedLabelIds, limit: 5000)) ?? []
        var relabelTo: [TrackStatus?: [String]] = [:]
        let window = AppSettings.load().replyWindow
        var next: [String: TrackingState] = [:]
        var due: [Due] = []
        let wanted = account.notify
        let notifyTracked = wanted.trackedReplies
        let afterSummary = wanted.afterSummary && SummarySettings.autoMessages
        for row in rows {
            let key = "\(row.lastDate.timeIntervalSince1970)-\(row.messageCount)"
            if facts[row.id]?.key != key, let t = store.loadThread(row.id) {
                facts[row.id] = (key, TrackingFacts(messages: store.loadMessages(of: t), me: account.email))
            }
            if !loadedRecords.contains(row.id) {
                loadedRecords.insert(row.id)
                if let r = store.loadTracking(row.id) { records[row.id] = r }
            }
            if !relabelling.contains(row.id) {
                // Done / Cancelled set in Gmail (another device, a session): adopted as the status.
                let labelled = account.finishedStatus(row.labelIds)
                let manual = records[row.id]?.manual
                if let labelled, manual != labelled {
                    var r = records[row.id] ?? TrackingRecord(threadId: row.id)
                    r.manual = labelled
                    r.replyOwedAt = nil
                    r.updatedAt = now
                    r.updatedBy = "gmail"
                    save(r)
                } else if labelled == nil, let manual, manual.isFinished, !relabelTried.contains(row.id) {
                    // Finished here but still under the tracking label (finished before these labels existed).
                    relabelTried.insert(row.id)
                    relabelTo[manual, default: []].append(row.id)
                }
            }
            let f = facts[row.id]?.value ?? TrackingFacts()
            let s = TrackingRules.state(facts: f, unread: row.unread, record: records[row.id], window: window, now: now)
            next[row.id] = s
            // One notification per email that went unanswered (the rules' status only).
            if !s.setByHand, s.auto == .followUp, let at = s.followUpAt {
                let note = "follow-up:\(Int(at.timeIntervalSince1970))"
                if records[row.id]?.notified != note { due.append(Due(row: row, kind: .followUp, note: note)) }
            }
            // One per message from someone else, whatever the status (one set with `t` too), finished threads
            // aside; only messages of the last day, so a first run doesn't announce old mail.
            if notifyTracked, s.status != .done, s.status != .cancelled, let id = f.newestInboundId, let at = f.newestInbound,
               now.timeIntervalSince(at) < 86_400 {
                let note = "incoming:" + id
                let record = records[row.id]
                let previous = record?.notifiedIncoming
                    ?? record?.notified.flatMap { $0.hasPrefix("response:") ? "incoming:" + $0.dropFirst(9) : nil }
                if previous != note, let body = incomingBody(thread: row.id, message: id, at: at, now: now, afterSummary: afterSummary) {
                    due.append(Due(row: row, kind: .incoming(from: f.newestInboundFrom ?? row.lastFrom, body: body), note: note))
                }
            }
        }
        if next != states { logChanges(next); states = next }
        var nextGroups: [String: TrackingState] = [:]
        let all: [ThreadGroup] = groups.map { Array($0.groups.values) } ?? []
        for g in all { if let s = groupState(g, next) { nextGroups[g.id] = s } }
        if nextGroups != groupStates { groupStates = nextGroups }
        if rows != trackedRows { trackedRows = rows }
        for (status, ids) in relabelTo { relabel(ids, status) }
        notify(due)
        onRefresh?()
    }

    /// Which threads got another status, for the log; on the first look only how many have which.
    private func logChanges(_ next: [String: TrackingState]) {
        if states.isEmpty {
            let counts = Dictionary(grouping: next.values, by: \.status).map { "\($0.value.count) \($0.key.rawValue)" }.sorted()
            AppLog.info("tracking", "\(next.count) tracked: \(counts.joined(separator: ", "))")
            return
        }
        for (id, s) in next where states[id]?.status != s.status {
            AppLog.info("tracking", "thread \(id): \(states[id]?.status.rawValue ?? "not tracked") → \(s.status.rawValue)\(s.setByHand ? ", by hand" : "")")
        }
        for id in states.keys where next[id] == nil { AppLog.info("tracking", "thread \(id): no longer tracked") }
    }

    /// New inbox messages from a fetch, for the other two notification options (Settings → Notifications): a reply
    /// in any thread, any new email. One notification per message: a reply in a tracked thread is left to
    /// `refresh` when that option is on; otherwise it counts as a reply like any other.
    func notifyArrivals(_ arrivals: [SyncEngine.Arrival]) {
        guard let notify = mail.account?.notify, notify.threadReplies || notify.allMail else { return }
        var posts: [(id: String, title: String, subject: String, body: String, thread: String)] = []
        for a in arrivals {
            guard let (thread, messages) = mail.thread(a.threadId), let m = messages.first(where: { $0.id == a.messageId }) else { continue }
            let status = states[a.threadId]?.status ?? records[a.threadId]?.manual
            let tracked = mail.isTracked(labels: thread.labelIds)
            if notify.trackedReplies, tracked, status != .done, status != .cancelled { continue }
            let reply = messages.contains { $0.id != m.id && !$0.isDraft && $0.date <= m.date }
            let from = m.from?.name ?? m.from?.email ?? "someone"
            if reply, notify.threadReplies || notify.allMail {
                posts.append(("mail:" + m.id, "Reply · \(from)", m.subject, m.snippet, a.threadId))
            } else if !reply, notify.allMail {
                posts.append(("mail:" + m.id, "New email · \(from)", m.subject, m.snippet, a.threadId))
            }
        }
        if posts.count > 3 {
            Notifier.post(from: mail.accountId, title: "\(posts.count) new emails", body: posts.prefix(3).map(\.subject).joined(separator: " · "), sound: true)
            return
        }
        for p in posts {
            Notifier.post(from: mail.accountId, id: p.id, title: p.title, subtitle: p.subject.isEmpty ? "(no subject)" : p.subject,
                          body: MessageParser.decodeEntities(p.body), threadId: p.thread, sound: true)
        }
    }

    /// The tracked reply's notification text, or nil to wait. Waiting for its summary: while it is queued or being
    /// written, and for 2 minutes when none was asked for yet (the automatic one is requested after this refresh);
    /// a failed summary notifies at once; after 20 minutes it notifies whatever happened. An empty text means the
    /// row's snippet.
    private func incomingBody(thread: String, message: String, at: Date, now: Date, afterSummary: Bool) -> String? {
        guard afterSummary, let summaries else { return "" }
        if let s = summaries.messageSummary(thread: thread, message: message) { return "✦ " + s.headline }
        let age = now.timeIntervalSince(at)
        if age > 20 * 60 { return "" }
        switch summaries.messagePhase(message) {
        case .queued?, .writing?: return nil
        case .failed?: return ""
        case nil: return age < 120 ? nil : ""
        }
    }

    struct Due {
        enum Kind { case followUp, incoming(from: String, body: String) }
        let row: ThreadRow
        let kind: Kind
        let note: String
        var isIncoming: Bool { if case .incoming = kind { return true } else { return false } }
    }

    /// Posts what `refresh` found: one notification each (a click opens the thread), or one count when more than
    /// three arrive together.
    private func notify(_ due: [Due]) {
        guard !due.isEmpty else { return }
        for d in due {
            var r = records[d.row.id] ?? TrackingRecord(threadId: d.row.id)
            if d.isIncoming { r.notifiedIncoming = d.note } else { r.notified = d.note }
            save(r)
        }
        if due.count > 3 {
            let fresh = due.filter(\.isIncoming).count
            let follow = due.count - fresh
            let parts = [fresh > 0 ? "\(fresh) new repl\(fresh == 1 ? "y" : "ies")" : nil, follow > 0 ? "\(follow) need a follow-up" : nil]
            Notifier.post(from: mail.accountId, title: "Tracked threads", body: parts.compactMap { $0 }.joined(separator: " · "), sound: fresh > 0)
            return
        }
        for d in due {
            let subject = d.row.subject.isEmpty ? "(no subject)" : d.row.subject
            switch d.kind {
            case .followUp:
                Notifier.post(from: mail.accountId, id: d.note, title: "No reply yet · needs follow-up", body: subject, threadId: d.row.id)
            case .incoming(let from, let summary):
                // The summary's headline when there is one; else the row's snippet, which is the newest message's
                // (this reply when it is the newest).
                let body = !summary.isEmpty ? summary : (d.row.lastFrom == from ? MessageParser.decodeEntities(d.row.snippet) : "")
                Notifier.post(from: mail.accountId, id: d.note, title: "New reply · \(from)", subtitle: subject, body: body,
                              threadId: d.row.id, sound: true)
            }
        }
    }

    /// Threads whose labels are being changed to match their status (their labels aren't read as a status meanwhile).
    private var relabelling: Set<String> = []
    /// Threads already sent to `relabel` by `refresh` this run (once each, so a refused change doesn't repeat).
    private var relabelTried: Set<String> = []

    private func relabel(_ ids: [String], _ status: TrackStatus?) {
        let ids = ids.filter { !relabelling.contains($0) }
        guard !ids.isEmpty else { return }
        relabelling.formUnion(ids)
        mail.relabel(ids, to: status) { [weak self] in
            self?.relabelling.subtract(ids)
            self?.refresh()
        }
    }

    private func save(_ r: TrackingRecord) {
        records[r.threadId] = r
        loadedRecords.insert(r.threadId)
        do { try store?.saveTracking(r) } catch { mail.failed("tracking", "tracking: \(error)") }
    }

    /// `t`: a status by hand, or nil for Auto. Needs a reply picked here is a pin (it ends when the person replies);
    /// any other choice ends a pin. On a parent topic: every tracked thread of it.
    func setStatus(_ id: String, _ status: TrackStatus?) {
        for t in targets(id) {
            var r = records[t] ?? TrackingRecord(threadId: t)
            r.manual = status == .replyOwed ? nil : status
            r.replyOwedAt = status == .replyOwed ? Date() : nil
            r.updatedAt = Date()
            r.updatedBy = "user"
            save(r)
        }
        relabel(targets(id), status)
        refresh()
    }

    /// `d`: keep waiting until `until`. Messages so far need no answer; a status set by hand ends.
    /// On a parent topic every tracked thread gets the same date.
    func deferThread(_ id: String, until: Date) {
        for t in targets(id) {
            var r = records[t] ?? TrackingRecord(threadId: t)
            r.manual = nil
            r.replyOwedAt = nil
            r.deferredAt = Date()
            r.deferredUntil = until
            r.updatedAt = Date()
            r.updatedBy = "user"
            save(r)
        }
        relabel(targets(id), nil)
        refresh()
    }

    /// Whether every tracked thread under `id` (or the thread) has Needs a reply picked with `t` (until a reply).
    func isPinned(_ id: String) -> Bool {
        let ids = targets(id)
        return !ids.isEmpty && ids.allSatisfy { states[$0]?.replyOwedSince != nil }
    }

    /// The tracking label came off: the thread is finished and its status goes with it.
    func forget(_ id: String) {
        records[id] = nil
        loadedRecords.remove(id)
        store?.removeTracking(id)
    }

    /// The Waiting tab: needs a follow-up (longest overdue first), then waiting (soonest follow-up first).
    func waitingRows(_ rows: [ThreadRow]) -> [ThreadRow] {
        rows.filter { waitingRank($0).0 < 9 }.sorted { waitingRank($0) < waitingRank($1) }
    }

    /// 2:tracked by status: the order the groups stand in, so that `j` and `k` go down the list as it is shown.
    func byStatus(_ rows: [ThreadRow]) -> [ThreadRow] {
        var groups = Array(repeating: [ThreadRow](), count: MailStatus.order.count + 1)
        for r in rows { groups[statusRank(r)].append(r) }
        return groups.flatMap { $0 }
    }

    func statusRank(_ r: ThreadRow) -> Int {
        state(r.id).flatMap { MailStatus.order.firstIndex(of: $0.status) } ?? MailStatus.order.count
    }

    func waitingRank(_ r: ThreadRow) -> (Int, Date) {
        guard let s = state(r.id) else { return (9, .distantFuture) }
        switch s.status {
        case .followUp: return (0, s.followUpAt ?? .distantPast)
        case .waiting: return (1, s.followUpAt ?? .distantFuture)
        default: return (9, .distantFuture)
        }
    }

    var followUpCount: Int { count(.followUp) }

    /// Tracked threads whose status is New response, newest first (the amber menu bar icon and its menu).
    var newResponses: [ThreadRow] { rows(.newResponse) }
    /// Tracked threads that need a reply (the orange menu bar icon).
    var repliesOwed: [ThreadRow] { rows(.replyOwed) }

    func rows(_ status: TrackStatus) -> [ThreadRow] {
        let of = groups?.groupOf ?? [:]
        let threads = trackedRows.filter { of[$0.id] == nil && states[$0.id]?.status == status }
        let parents = groupStates.filter { $0.value.status == status }.keys.compactMap { groups?.parentRow($0) }
        return (threads + parents).sorted { $0.lastDate > $1.lastDate }
    }
    func count(_ status: TrackStatus) -> Int { topStates.filter { $0.state.status == status }.count }
    /// Tracked topics still open (the 2:tracked tab count).
    var openCount: Int { topStates.filter { !$0.state.status.isFinished }.count }
    func isFinished(_ id: String) -> Bool { state(id)?.status.isFinished ?? false }
}

/// Agent-written summaries (DESIGN.md §14, §26, §34): topic summaries and message summaries, run in the topic's
/// own session. Each session takes one job at a time; the rest wait in its queue, oldest request first.
@MainActor
final class SummaryCenter: ObservableObject {
    enum Phase: Equatable {
        case queued, writing
        case failed(String)
    }

    struct Job {
        /// The thread (or a group's id) whose topic summary this is, or the thread that holds the message.
        var threadId: String
        var phase: Phase
        var choice: AgentChoice?
        var sessionId: String?
        var startedAt: Date
        /// A message summary: the message.
        var messageId: String?
        /// Whose session runs it: the group's id for a thread in a topic, else the thread's.
        var owner: String
        var requestedAt: Date
        var automatic = false
    }

    /// Topic summaries by thread or group id; message summaries by `m:` + message id.
    @Published private(set) var jobs: [String: Job] = [:] { didSet { watchJobs() } }
    private var cache: [String: ThreadSummary?] = [:]
    private var messageCache: [String: [String: MessageSummary]] = [:]
    /// "thread:message" pairs already summarized automatically (or tried), so a failure isn't retried forever.
    private var autoTried: Set<String> = []
    private unowned let mail: MailController
    weak var groups: GroupCenter?
    private var timer: Timer?
    private var lastLiveCheck = Date.distantPast

    static let maxWriting = 3
    static let timeout: TimeInterval = 900

    init(mail: MailController) {
        self.mail = mail
        mail.sessions.hasJob = { [weak self] id in self?.jobs.values.contains { $0.sessionId == id && $0.phase == .writing } ?? false }
    }

    /// The jobs are looked after each second, and only while there are any.
    private func watchJobs() {
        guard jobs.contains(where: { $0.value.phase == .queued || $0.value.phase == .writing }) else {
            timer?.invalidate()
            timer = nil
            return
        }
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.poll() }
        }
        timer?.tolerance = 0.2
    }

    private var store: MailStore? {
        guard let a = mail.account, mail.folder.state.isReady else { return nil }
        return MailStore(folder: mail.dataFolder, accountId: a.id)
    }

    func summary(_ id: String) -> ThreadSummary? {
        if ThreadGroup.isGroupId(id) {
            // A parent's description lives in its group record.
            guard let g = groups?.group(id), let h = g.headline, let f = g.full else { return nil }
            return ThreadSummary(threadId: id, headline: h, full: f, coversMessageId: g.coversMessageIds?.joined(separator: ",") ?? "",
                                 coversDate: g.coversDate, sessionId: g.sessionId, agent: g.agent, model: g.model,
                                 createdAt: g.summarizedAt ?? g.updatedAt)
        }
        if let c = cache[id] { return c }
        let s = store?.loadSummary(id)
        cache[id] = s
        return s
    }

    func phase(_ id: String) -> Phase? { jobs[id]?.phase }

    static func messageKey(_ messageId: String) -> String { "m:" + messageId }

    func messageSummary(thread: String, message: String) -> MessageSummary? {
        if let all = messageCache[thread] { return all[message] }
        let all = store?.loadMessageSummaries(thread) ?? [:]
        messageCache[thread] = all
        return all[message]
    }

    func messagePhase(_ messageId: String) -> Phase? { jobs[Self.messageKey(messageId)]?.phase }

    /// Jobs waiting before this one in the same session's queue (the one being written counts).
    func ahead(_ key: String) -> Int {
        guard let job = jobs[key] else { return 0 }
        return jobs.values.filter { $0.owner == job.owner && $0.requestedAt < job.requestedAt && ($0.phase == .queued || $0.phase == .writing) }.count
    }

    /// The session that runs a thread's jobs: its topic's, when it has one.
    func owner(of thread: String) -> String {
        ThreadGroup.isGroupId(thread) ? thread : (groups?.group(of: thread)?.id ?? thread)
    }

    /// Why `⇧S` on a message does nothing now, or nil when it can start.
    func messageRefusal(thread: String, message: String) -> String? {
        let key = Self.messageKey(message)
        if jobs[key]?.phase == .writing { return "this message is being summarized" }
        if jobs[key]?.phase == .queued {
            let n = ahead(key)
            return "already queued · \(n) ahead in the topic's session"
        }
        if messageSummary(thread: thread, message: message) != nil { return "this message is already summarized" }
        return nil
    }

    /// Queues a message summary in its topic's session.
    func requestMessage(thread: String, message: String, choice: AgentChoice?, automatic: Bool) {
        let key = Self.messageKey(message)
        if let p = jobs[key]?.phase, p == .queued || p == .writing { return }
        jobs[key] = Job(threadId: thread, phase: .queued, choice: choice, sessionId: nil, startedAt: Date(),
                        messageId: message, owner: owner(of: thread), requestedAt: Date(), automatic: automatic)
        pump()
    }
    var writingCount: Int { jobs.values.filter { $0.phase == .writing }.count }

    func isBusy(_ id: String) -> Bool {
        guard let p = jobs[id]?.phase else { return false }
        return p == .queued || p == .writing
    }

    /// Why `⇧S` does nothing now, or nil when it can start.
    func refusal(_ id: String, newestId: String?) -> String? {
        if jobs[id]?.phase == .writing { return "a summary is being written" }
        if jobs[id]?.phase == .queued { return "a summary is queued" }
        if ThreadGroup.isGroupId(id) {
            guard let g = groups?.group(id) else { return "the group is gone" }
            if g.title != nil, g.coversMessageIds == groups?.newestMessageIds(id) { return "already summarized · it covers every thread's newest message" }
            return nil
        }
        if let s = summary(id), let newestId, s.coversMessageId == newestId { return "already summarized · it covers the newest message" }
        return nil
    }

    /// Queues a summary. `choice` is the agent for a new session (nil: the summary agent from Settings).
    func request(_ id: String, choice: AgentChoice?) {
        guard !isBusy(id) else { return }
        jobs[id] = Job(threadId: id, phase: .queued, choice: choice, sessionId: nil, startedAt: Date(),
                       messageId: nil, owner: owner(of: id), requestedAt: Date())
        pump()
    }

    /// Tracked threads that turned *New response* get a summary of the newest message, once.
    func autoSummarize(_ tracking: TrackingCenter) {
        guard !UserDefaults.standard.bool(forKey: "previewOnly") else { return }
        // New messages from others in tracked topics, one summary each (queued before the topic's own summary).
        if SummarySettings.autoMessages {
            let since = SummarySettings.messagesSince
            for (thread, s) in tracking.states where !s.status.isFinished {
                for m in tracking.facts(thread)?.fromOthers ?? [] where m.date > since {
                    let key = Self.messageKey(m.id)
                    guard jobs[key] == nil, !autoTried.contains(key), messageSummary(thread: thread, message: m.id) == nil else { continue }
                    autoTried.insert(key)
                    requestMessage(thread: thread, message: m.id, choice: nil, automatic: true)
                }
            }
        }
        guard SummarySettings.auto else { return }
        for (thread, s) in tracking.states where s.auto == .newResponse && !s.status.isFinished {
            guard let newest = tracking.facts(thread)?.newestMessageId else { continue }
            // A thread in a group: the group's session rewrites the parent's title and description.
            if let g = groups?.group(of: thread) {
                guard !isBusy(g.id), !autoTried.contains(g.id + ":" + newest), g.coversMessageIds?.contains(newest) != true else { continue }
                autoTried.insert(g.id + ":" + newest)
                if case .failed = jobs[g.id]?.phase { continue }
                request(g.id, choice: nil)
                continue
            }
            let id = thread
            guard !isBusy(id), !autoTried.contains(id + ":" + newest), summary(id)?.coversMessageId != newest else { continue }
            autoTried.insert(id + ":" + newest)
            if case .failed = jobs[id]?.phase { continue }
            request(id, choice: nil)
        }
    }

    /// Starts waiting jobs: at most `maxWriting` at once over all accounts, one per session, oldest request first.
    private func pump() {
        var writing = AccountHub.shared.models.reduce(0) { $0 + $1.summaries.writingCount }
        var busyOwners = Set(jobs.values.filter { $0.phase == .writing }.map(\.owner))
        let queued = jobs.filter { $0.value.phase == .queued }.sorted { $0.value.requestedAt < $1.value.requestedAt }
        for (key, job) in queued {
            guard writing < Self.maxWriting else { return }
            guard !busyOwners.contains(job.owner) else { continue }
            busyOwners.insert(job.owner)
            writing += 1
            AppLog.info("summary", "\(key) starts\(job.automatic ? ", automatic" : "") · waited \(AppLog.took(since: job.requestedAt))")
            if job.messageId != nil { beginMessage(key, job) } else { begin(job) }
        }
    }

    private func fail(_ id: String, _ why: String) {
        AppLog.shared.write(.error, "summary", "\(id): \(why)")
        jobs[id]?.phase = .failed(why)
        if jobs[id]?.messageId != nil { onMessageSettled?() }
    }

    /// A message summary was saved or failed (a tracked reply's notification may be waiting for it).
    var onMessageSettled: (() -> Void)?

    /// Linking deletes these sessions: their jobs (topic and message summaries) stop without a "failed" mark.
    func cancel(_ ids: [String]) {
        let set = Set(ids)
        for (key, job) in jobs where set.contains(key) || set.contains(job.owner) || set.contains(job.threadId) { jobs[key] = nil }
    }

    /// The topic as context for a message summary: `thread.md`, or `threads.md` for a group.
    private func contextFile(owner: String) -> (name: String, text: String)? {
        let me = mail.account?.email ?? ""
        if ThreadGroup.isGroupId(owner) {
            guard let groups else { return nil }
            let threads = groups.children(owner).compactMap { mail.thread($0.id) }
            return threads.isEmpty ? nil : ("threads.md", GroupText.make(threads, me: me))
        }
        guard let (t, msgs) = mail.thread(owner) else { return nil }
        return ("thread.md", ThreadText.make(thread: t, messages: msgs, me: me))
    }

    private func beginMessage(_ key: String, _ job: Job) {
        guard let messageId = job.messageId, let (thread, messages) = mail.thread(job.threadId),
              let index = messages.firstIndex(where: { $0.id == messageId }) else {
            fail(key, "the message is not on this Mac"); return
        }
        let me = mail.account?.email ?? ""
        let message = MessageText.make(thread: thread, message: messages[index], index: index, count: messages.count, me: me)
        let context = contextFile(owner: job.owner)
        let sessions = mail.sessions
        sessions.reload()
        do {
            if let s = sessions.session(thread: job.owner) {
                SessionContext.refreshSkills(of: s)
                try message.write(toFile: s.workdir + "/message.md", atomically: true, encoding: .utf8)
                if let context { try context.text.write(toFile: s.workdir + "/" + context.name, atomically: true, encoding: .utf8) }
                try? FileManager.default.removeItem(atPath: s.workdir + "/.mossmail/message-summary.json")
                sessions.refreshLive()
                try sessions.ask(s, again: Self.messageAgainPrompt(context: context?.name), fresh: Self.messagePrompt(context: context?.name))
                jobs[key]?.sessionId = s.id
            } else {
                var files = ["message.md": message]
                if let context { files[context.name] = context.text }
                let title = ThreadGroup.isGroupId(job.owner)
                    ? (groups?.group(job.owner)?.title ?? "topic")
                    : (thread.subject.isEmpty ? "(no subject)" : thread.subject)
                let s = try sessions.start(kind: .thread, choice: job.choice ?? SummarySettings.choice, title: title,
                                           prompt: Self.messagePrompt(context: context?.name), accountId: mail.account?.id,
                                           threadId: job.owner, files: files, remember: job.choice != nil)
                jobs[key]?.sessionId = s.id
            }
            jobs[key]?.phase = .writing
            jobs[key]?.startedAt = Date()
        } catch {
            fail(key, "\(error)")
        }
    }

    static func messagePrompt(context: String?) -> String {
        """
        Summarize one email for MOSS Mail: read skills/mossmail-message-summary/SKILL.md and follow it. The email is \
        in message.md in this folder\(context.map { "; the whole topic is in \($0) for context" } ?? ""). Write \
        .mossmail/message-summary.json, answer "summary written", and end your turn. MOSS Mail may later ask about \
        other messages or the whole topic; the files are rewritten each time.
        """
    }

    static func messageAgainPrompt(context: String?) -> String {
        "MOSS Mail asks for a summary of one email: message.md was rewritten (\(Format.full(Date())))"
            + (context.map { "; \($0) holds the topic for context" } ?? "")
            + ". Follow skills/mossmail-message-summary/SKILL.md, write .mossmail/message-summary.json, answer \"summary written\", and end your turn."
    }

    private func finishMessage(_ key: String, job: Job, session: AgentSessionRecord, parsed: (headline: String, full: String)) {
        guard let messageId = job.messageId else { return }
        let summary = MessageSummary(threadId: job.threadId, messageId: messageId, headline: parsed.headline, full: parsed.full,
                                     automatic: job.automatic, sessionId: session.id, agent: session.agent.rawValue, model: session.model)
        do { try store?.saveMessageSummary(summary) } catch { fail(key, "saving: \(error)"); return }
        messageCache[job.threadId, default: [:]][messageId] = summary
        AppLog.info("summary", "\(key) written by \(session.agent.rawValue) · \(AppLog.took(since: job.startedAt))")
        jobs[key] = nil
        onMessageSettled?()
    }

    private func beginGroup(_ job: Job) {
        let id = job.threadId
        guard let groups, let g = groups.group(id) else { fail(id, "the group is gone"); return }
        let threads = groups.children(id).compactMap { mail.thread($0.id) }
        guard threads.count >= 2 else { fail(id, "the group's threads are not on this Mac"); return }
        let text = GroupText.make(threads, me: mail.account?.email ?? "")
        let sessions = mail.sessions
        sessions.reload()
        do {
            if let s = sessions.session(thread: id) {
                SessionContext.refreshSkills(of: s)
                try text.write(toFile: s.workdir + "/threads.md", atomically: true, encoding: .utf8)
                try? FileManager.default.removeItem(atPath: s.workdir + "/.mossmail/summary.json")
                sessions.refreshLive()
                try sessions.ask(s, again: Self.groupAgainPrompt(), fresh: Self.groupPrompt())
                jobs[id]?.sessionId = s.id
            } else {
                let s = try sessions.start(kind: .thread, choice: job.choice ?? SummarySettings.choice,
                                           title: g.title ?? "group · \(threads.count) threads", prompt: Self.groupPrompt(),
                                           accountId: mail.account?.id, threadId: id,
                                           files: ["threads.md": text], remember: job.choice != nil)
                jobs[id]?.sessionId = s.id
            }
            jobs[id]?.phase = .writing
            jobs[id]?.startedAt = Date()
        } catch {
            fail(id, "\(error)")
        }
    }

    static func groupPrompt() -> String {
        """
        Give this group of related email threads a title and a description for MOSS Mail: read \
        skills/mossmail-group-summary/SKILL.md and follow it. The threads are in threads.md in this folder. Write \
        .mossmail/summary.json, answer "summary written", and end your turn. Later MOSS Mail may ask again after new \
        messages arrive or threads are added; threads.md is rewritten each time.
        """
    }

    static func groupAgainPrompt() -> String {
        "MOSS Mail asks for a new group title and description: threads.md was rewritten (\(Format.full(Date()))). Read it "
            + "again, follow skills/mossmail-group-summary/SKILL.md, write .mossmail/summary.json, answer \"summary written\", and end your turn."
    }

    private func begin(_ job: Job) {
        if ThreadGroup.isGroupId(job.threadId) { beginGroup(job); return }
        let id = job.threadId
        guard let (thread, messages) = mail.thread(id), !messages.isEmpty else { fail(id, "the thread is not on this Mac"); return }
        let me = mail.account?.email ?? ""
        let text = ThreadText.make(thread: thread, messages: messages, me: me)
        let sessions = mail.sessions
        sessions.reload()
        do {
            if let s = sessions.session(thread: id) {
                SessionContext.refreshSkills(of: s)
                try text.write(toFile: s.workdir + "/thread.md", atomically: true, encoding: .utf8)
                try? FileManager.default.removeItem(atPath: s.workdir + "/.mossmail/summary.json")
                sessions.refreshLive()
                try sessions.ask(s, again: Self.againPrompt(), fresh: Self.prompt(thread))
                jobs[id]?.sessionId = s.id
            } else {
                let s = try sessions.start(kind: .thread, choice: job.choice ?? SummarySettings.choice,
                                           title: thread.subject.isEmpty ? "(no subject)" : thread.subject,
                                           prompt: Self.prompt(thread), accountId: mail.account?.id, threadId: id,
                                           files: ["thread.md": text], remember: job.choice != nil)
                jobs[id]?.sessionId = s.id
            }
            jobs[id]?.phase = .writing
            jobs[id]?.startedAt = Date()
        } catch {
            fail(id, "\(error)")
        }
    }

    static func prompt(_ thread: StoredThread) -> String {
        """
        Summarize this email thread for MOSS Mail: read skills/mossmail-summary/SKILL.md and follow it. The thread \
        is in thread.md in this folder. Write .mossmail/summary.json, answer "summary written", and end your turn. \
        Later MOSS Mail may ask again after new messages arrive; thread.md is rewritten each time.
        """
    }

    /// Typed into a live session (one line, so Enter sends it), or the resumed conversation's next message.
    static func againPrompt() -> String {
        "MOSS Mail asks for a new summary: thread.md was rewritten (\(Format.full(Date()))). Read it again, follow "
            + "skills/mossmail-summary/SKILL.md, write .mossmail/summary.json, answer \"summary written\", and end your turn."
    }

    private func poll() {
        // Queued ones may wait for another account's.
        guard jobs.values.contains(where: { $0.phase == .writing }) else { pump(); return }
        let sessions = mail.sessions
        let now = Date()
        let checkLive = now.timeIntervalSince(lastLiveCheck) > 3
        if checkLive { sessions.refreshLive(); lastLiveCheck = now }
        for (id, job) in jobs where job.phase == .writing {
            guard let sid = job.sessionId, let s = sessions.sessions.first(where: { $0.id == sid }) else {
                fail(id, "the session was deleted"); continue
            }
            if job.messageId != nil {
                let path = s.workdir + "/.mossmail/message-summary.json"
                if let mod = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                   mod >= job.startedAt.addingTimeInterval(-2),
                   let data = FileManager.default.contents(atPath: path),
                   let parsed = ThreadSummary.parseAgentFile(data) {
                    finishMessage(id, job: job, session: s, parsed: parsed)
                    try? FileManager.default.removeItem(atPath: path)
                    continue
                }
                if now.timeIntervalSince(job.startedAt) > Self.timeout { fail(id, "no summary after 15 min"); continue }
                if checkLive, now.timeIntervalSince(job.startedAt) > 8, !sessions.isLive(s) { fail(id, "the agent ended") }
                continue
            }
            let path = s.workdir + "/.mossmail/summary.json"
            if ThreadGroup.isGroupId(id),
               let mod = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
               mod >= job.startedAt.addingTimeInterval(-2),
               let data = FileManager.default.contents(atPath: path),
               let parsed = ThreadGroup.parseAgentFile(data) {
                finishGroup(id, job: job, session: s, parsed: parsed)
                try? FileManager.default.removeItem(atPath: path)
                continue
            }
            if !ThreadGroup.isGroupId(id),
               let mod = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
               mod >= job.startedAt.addingTimeInterval(-2),
               let data = FileManager.default.contents(atPath: path),
               let parsed = ThreadSummary.parseAgentFile(data) {
                finish(id, job: job, session: s, parsed: parsed)
                try? FileManager.default.removeItem(atPath: path)
                continue
            }
            if now.timeIntervalSince(job.startedAt) > Self.timeout { fail(id, "no summary after 15 min"); continue }
            if checkLive, now.timeIntervalSince(job.startedAt) > 8, !sessions.isLive(s) { fail(id, "the agent ended") }
        }
        pump()
    }

    private func finishGroup(_ id: String, job: Job, session: AgentSessionRecord,
                             parsed: (title: String, headline: String, full: String)) {
        guard let groups else { return }
        AppLog.info("summary", "\(id) written by \(session.agent.rawValue) · \(AppLog.took(since: job.startedAt))")
        let ids = groups.group(id)?.threadIds ?? []
        let newest = ids.compactMap { mail.thread($0)?.1.filter { !$0.isDraft && $0.date <= job.startedAt }.last }
        groups.saveSummary(id, title: parsed.title, headline: parsed.headline, full: parsed.full,
                           covers: newest.map(\.id).sorted(), coversDate: newest.map(\.date).max(), session: session)
        jobs[id] = nil
    }

    private func finish(_ id: String, job: Job, session: AgentSessionRecord, parsed: (headline: String, full: String)) {
        // The summary covers the newest message when the request was made.
        let newest = mail.thread(id)?.1.filter { $0.date <= job.startedAt }.last ?? mail.thread(id)?.1.last
        let summary = ThreadSummary(threadId: id, headline: parsed.headline, full: parsed.full,
                                    coversMessageId: newest?.id ?? "", coversDate: newest?.date, sessionId: session.id,
                                    agent: session.agent.rawValue, model: session.model)
        do { try store?.saveSummary(summary) } catch { fail(id, "saving: \(error)"); return }
        cache[id] = summary
        AppLog.info("summary", "\(id) written by \(session.agent.rawValue) · \(AppLog.took(since: job.startedAt))")
        jobs[id] = nil
    }
}

/// `thread.md`: the whole thread as text for the summary agent. The first message keeps everything (a forward
/// carries its history there); later ones drop the quoted copies of earlier messages.
enum ThreadText {
    static func make(thread: StoredThread, messages: [StoredMessage], me: String) -> String {
        let me = me.lowercased()
        var out = "# \(thread.subject.isEmpty ? "(no subject)" : thread.subject)\n\n"
        out += "\(messages.count) message\(messages.count == 1 ? "" : "s"), oldest first. (YOU) marks the person's own emails.\n"
        var budget = 160_000
        for (i, m) in messages.enumerated() {
            let mine = m.isSent || m.from?.email.lowercased() == me
            let from = m.from.map { $0.headerValue } ?? "(unknown sender)"
            out += "\n---\n\n## \(i + 1) of \(messages.count) · \(from)\(mine ? " (YOU)" : "") · \(Format.full(m.date))\n"
            let to = m.to.map(\.headerValue).joined(separator: ", ")
            if !to.isEmpty { out += "To: \(to)\n" }
            let cc = m.cc.map(\.headerValue).joined(separator: ", ")
            if !cc.isEmpty { out += "Cc: \(cc)\n" }
            if !m.attachments.isEmpty { out += "Attachments: \(m.attachments.map(\.filename).joined(separator: ", "))\n" }
            var body = i == 0 ? OpenMessage.fullBody(m) : QuoteSplitter.split(m.plainBody).visible
            if body.count > 12_000 { body = String(body.prefix(12_000)) + "\n[… cut]" }
            budget -= body.count
            out += "\n" + (budget > 0 ? body : "[left out: the thread is very long]") + "\n"
        }
        return out
    }
}

/// `message.md`: one email for a message summary, with what the agent needs to place it in the topic.
enum MessageText {
    static func make(thread: StoredThread, message m: StoredMessage, index: Int, count: Int, me: String) -> String {
        let mine = m.isSent || m.from?.email.lowercased() == me.lowercased()
        var out = "# \(thread.subject.isEmpty ? "(no subject)" : thread.subject)\n\n"
        out += "Message \(index + 1) of \(count) in this thread.\(mine ? " The person wrote it (YOU)." : "")\n\n"
        out += "From: \(m.from.map { $0.headerValue } ?? "(unknown sender)")\(mine ? " (YOU)" : "")\n"
        out += "Date: \(Format.full(m.date))\n"
        let to = m.to.map(\.headerValue).joined(separator: ", ")
        if !to.isEmpty { out += "To: \(to)\n" }
        let cc = m.cc.map(\.headerValue).joined(separator: ", ")
        if !cc.isEmpty { out += "Cc: \(cc)\n" }
        if !m.attachments.isEmpty { out += "Attachments: \(m.attachments.map(\.filename).joined(separator: ", "))\n" }
        // The message's own words; a first message keeps its forwarded history.
        var body = index == 0 ? OpenMessage.fullBody(m) : QuoteSplitter.split(m.plainBody).visible
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { body = OpenMessage.fullBody(m) }
        if body.count > 30_000 { body = String(body.prefix(30_000)) + "\n[… cut]" }
        return out + "\n" + body + "\n"
    }
}
