import Foundation

/// What the status bar shows about syncing.
public struct SyncProgress: Sendable, Equatable {
    public enum Phase: String, Sendable { case idle, priority, backfill, incremental, relist }
    public var phase: Phase = .idle
    public var done = 0
    public var total = 0
    public var lastSuccess: Date?
    public var lastError: String?
    public var firstSyncDone = false

    public init() {}
}

/// A label change waiting for Gmail (archive, `L`, read/unread) — applied locally at once, sent when Gmail allows.
public struct PendingLabelChange: Codable, Sendable, Equatable {
    public var threadId: String
    public var add: [String]
    public var remove: [String]
    public var at: Date
}

/// Downloads mail into the data folder and keeps it current (DESIGN.md §3, §23.7, §23.11, §43.5).
public actor SyncEngine {
    nonisolated public let api: GmailAPI
    nonisolated public let folder: DataFolder
    public private(set) var account: AccountRecord
    nonisolated public let accountId: String
    nonisolated public let store: MailStore
    nonisolated public let index: MailIndex
    nonisolated public let filters: MailFilterStore
    /// With another app's token (development), nothing in Gmail is changed.
    nonisolated public let readOnly: Bool
    private var progress = SyncProgress()
    private let onProgress: @Sendable (SyncProgress) -> Void
    private var pending: [PendingLabelChange] = []

    /// Days of mail the first sync downloads.
    public static let backfillDays = 90

    public init(api: GmailAPI, folder: DataFolder, account: AccountRecord, index: MailIndex, readOnly: Bool,
                onProgress: @escaping @Sendable (SyncProgress) -> Void = { _ in }) {
        self.api = api
        self.folder = folder
        self.account = account
        self.accountId = account.id
        self.store = MailStore(folder: folder, accountId: account.id)
        self.index = index
        self.filters = MailFilterStore(folder: folder, accountId: account.id)
        self.readOnly = readOnly
        self.onProgress = onProgress
        let sync = store.loadSync()
        progress.firstSyncDone = sync.firstSyncDone
        progress.lastSuccess = sync.lastSuccessAt
        pending = folder.readJSON([PendingLabelChange].self, at: store.root + "/pending-labels.json") ?? []
    }

    var mossLabel: String? { account.mossLabelId }
    /// Any of these marks a tracked thread (open or finished): downloaded in full, kept past 90 days.
    var trackLabels: [String] { account.trackingLabelIds }
    private func tracks(_ labels: [String]?) -> Bool { account.isTracked(labels ?? []) }

    /// The account after the app found or created a label.
    public func setAccount(_ a: AccountRecord) { account = a }

    private func report() { onProgress(progress) }

    public var currentProgress: SyncProgress { progress }

    // MARK: sign-in setup

    /// Finds or creates the label of tracked threads and puts it in the record (DESIGN.md §5). `isNew`: the account has
    /// no record on this Mac yet. Then the labels of the app's first version, `moss` with `moss-done`, still count, so
    /// tracked threads are found again.
    public static func ensureTrackingLabel(api: GmailAPI, for record: inout AccountRecord, isNew: Bool, readOnly: Bool) async throws {
        let labels = try await api.labels()
        func find(_ name: String) -> Gmail.Label? { labels.first { $0.name.caseInsensitiveCompare(name) == .orderedSame } }
        if isNew, find(record.mossLabelName) == nil, let old = find("moss"), let done = find("moss-done") {
            record.mossLabelName = old.name
            record.doneLabelId = done.id
            record.cancelledLabelId = find("moss-cancelled")?.id
        } else if isNew {
            record.doneLabelId = find(record.doneName)?.id
            record.cancelledLabelId = find(record.cancelledName)?.id
        }
        if let found = find(record.mossLabelName) { record.mossLabelId = found.id; return }
        record.mossLabelId = readOnly ? nil : try await api.createLabel(name: record.mossLabelName).id
    }

    // MARK: one fetch

    /// One fetch cycle: the first sync's priority part if not done, then changes since the last history id.
    /// The 90-day backfill runs separately (`backfill`), so new mail never waits for it.
    @discardableResult
    public func fetch() async throws -> Int {
        try folder.requireReady()
        try await flushPending()
        var sync = store.loadSync()
        if sync.historyId == nil {
            AppLog.info("fetch", "first download starts")
            let profile = try await api.profile()
            sync.historyId = profile.historyId
            sync.firstSyncStartedAt = Date()
            try store.saveSync(sync)
        }
        await refreshFilters()
        sync = store.loadSync()
        if !sync.priorityDone {
            try await syncPriority()
            sync = store.loadSync()
            sync.priorityDone = true
            try store.saveSync(sync)
        }
        let added = try await incremental()
        sync = store.loadSync()
        sync.lastSuccessAt = Date()
        try store.saveSync(sync)
        progress.phase = .idle
        progress.lastSuccess = sync.lastSuccessAt
        progress.lastError = nil
        progress.firstSyncDone = sync.firstSyncDone
        report()
        return added
    }

    public func noteFailure(_ error: Error) {
        progress.lastError = "\(error)"
        progress.phase = .idle
        report()
    }

    /// Inbox and `moss` threads, in full.
    func syncPriority() async throws {
        progress.phase = .priority
        progress.done = 0
        var ids: [String] = []
        for label in [Gmail.SystemLabel.inbox] + trackLabels {
            var token: String?
            repeat {
                let page = try await api.listThreads(query: nil, labelIds: [label], pageToken: token, maxResults: 500,
                                                     priority: .user)
                for t in page.threads ?? [] where !ids.contains(t.id) { ids.append(t.id) }
                token = page.nextPageToken
            } while token != nil
        }
        let missing = ids.filter { !index.contains(account: account.id, threadId: $0) }
        progress.total = missing.count
        report()
        let start = Date()
        AppLog.info("fetch", "inbox and tracked: \(ids.count) threads, \(missing.count) to download")
        try await downloadAll(missing, origin: .sync, priority: .user)
        AppLog.info("fetch", "inbox and tracked: done · \(AppLog.took(since: start))")
    }

    /// The rest of the last 90 days, without the mail of ticked filters (they become exclusions in the search, so it
    /// costs nothing; their mail in the inbox came with `syncPriority`). Resumable: the page token is saved after each page. Returns true when finished.
    @discardableResult
    public func backfill(pages: Int = 1) async throws -> Bool {
        try folder.requireReady()
        var sync = store.loadSync()
        guard sync.priorityDone, !sync.backfillDone else { return sync.backfillDone }
        let query = sync.backfillQuery ?? "newer_than:\(Self.backfillDays)d -in:chats " + filters.load().gmailExclusions
        sync.backfillQuery = query
        try store.saveSync(sync)
        progress.phase = .backfill
        report()
        for _ in 0..<pages {
            let start = Date()
            let page = try await api.listThreads(query: query, labelIds: [], pageToken: sync.backfillPageToken,
                                                 maxResults: 100, priority: .background)
            let missing = (page.threads ?? []).map(\.id).filter { !index.contains(account: account.id, threadId: $0) }
            progress.total += missing.count
            report()
            try await downloadAll(missing, origin: .sync, priority: .background)
            sync = store.loadSync()
            sync.backfillPageToken = page.nextPageToken
            if page.nextPageToken == nil { sync.backfillDone = true }
            try store.saveSync(sync)
            AppLog.info("fetch", "older mail: \(page.threads?.count ?? 0) threads, \(missing.count) downloaded · \(AppLog.took(since: start))"
                + (sync.backfillDone ? " · all older mail is here, \(index.threadCount(account: account.id)) threads" : ""))
            if sync.backfillDone { break }
        }
        progress.firstSyncDone = sync.firstSyncDone
        progress.phase = .idle
        report()
        return sync.backfillDone
    }

    // MARK: incremental

    /// A message that arrived in the inbox in the last fetch (not one you sent), stored in its thread.
    public struct Arrival: Sendable, Equatable {
        public var threadId: String
        public var messageId: String
    }
    private var arrivals: [Arrival] = []

    /// The messages that arrived since the last call (for notifications); emptied by the call.
    public func takeArrivals() -> [Arrival] {
        defer { arrivals = [] }
        return arrivals
    }

    /// Applies Gmail's history since the saved history id. Returns the number of new messages stored.
    func incremental() async throws -> Int {
        var sync = store.loadSync()
        guard let start = sync.historyId else { return 0 }
        let began = Date()
        progress.phase = .incremental
        var records: [Gmail.History] = []
        var latest = start
        var token: String?
        do {
            repeat {
                let page = try await api.history(startHistoryId: start, pageToken: token)
                records += page.history ?? []
                if let h = page.historyId { latest = h }
                token = page.nextPageToken
            } while token != nil
        } catch GmailError.notFound {
            // History too old (e.g. a long time unplugged): re-list recent threads instead of everything.
            let start = Date()
            AppLog.info("fetch", "away for too long for Gmail's list of changes: comparing the recent mail")
            let added = try await relist(since: sync.lastSuccessAt)
            AppLog.info("fetch", "compared · \(added) messages downloaded · \(AppLog.took(since: start))")
            let profile = try await api.profile()
            sync = store.loadSync()
            sync.historyId = profile.historyId
            sync.lastFullListAt = Date()
            try store.saveSync(sync)
            return added
        }

        var addedByThread: [String: [Gmail.Message]] = [:]
        var labelOnly: [String: Set<String>] = [:]          // threadId → message ids with label changes
        var deleted: [String: Set<String>] = [:]
        var mossAddedThreads: Set<String> = []
        for h in records {
            for a in h.messagesAdded ?? [] { addedByThread[a.message.threadId, default: []].append(a.message) }
            for d in h.messagesDeleted ?? [] { deleted[d.message.threadId, default: []].insert(d.message.id) }
            for c in (h.labelsAdded ?? []) + (h.labelsRemoved ?? []) {
                labelOnly[c.message.threadId, default: []].insert(c.message.id)
            }
            for c in h.labelsAdded ?? [] where tracks(c.labelIds) {
                mossAddedThreads.insert(c.message.threadId)
            }
        }
        // The latest label set of each changed message, from the history records themselves (no extra calls).
        var latestLabels: [String: [String]] = [:]
        for h in records {
            for c in (h.labelsAdded ?? []) + (h.labelsRemoved ?? []) { latestLabels[c.message.id] = c.message.labelIds }
            for a in h.messagesAdded ?? [] where latestLabels[a.message.id] == nil { latestLabels[a.message.id] = a.message.labelIds }
        }

        var newMessages = 0
        let filterSet = filters.load()
        let since = sync.firstSyncStartedAt ?? Date()
        var sentThreads: Set<String> = []
        // Emails this app sent carry the choice made on the send confirm; only mail sent elsewhere (Gmail web, the
        // phone) follows the account's "track sent emails".
        let sentHere = Set(DraftStore(folder: folder, accountId: account.id).sent(since: Date().addingTimeInterval(-30 * 86400)).map(\.gmailMessageId))

        // New messages.
        for (threadId, messages) in addedByThread {
            let real = messages.filter { m in
                let l = m.labelIds ?? []
                return !l.contains(Gmail.SystemLabel.draft) && !l.contains(Gmail.SystemLabel.spam) && !l.contains(Gmail.SystemLabel.trash)
            }
            for m in real where (m.labelIds ?? []).contains(Gmail.SystemLabel.sent) && m.date >= since && !sentHere.contains(m.id) {
                sentThreads.insert(threadId)
            }
            if let thread = store.loadThread(threadId) {
                var stored = store.loadMessages(of: thread)
                for m in messages where !stored.contains(where: { $0.id == m.id }) {
                    do {
                        let full = try await api.message(id: m.id, format: .full, priority: .background)
                        stored.append(MessageParser.parse(full))
                        if !real.isEmpty { newMessages += 1 }
                    } catch GmailError.notFound { continue }
                }
                // A thread the person downloaded by hand joins the inbox when something arrives there; until then it
                // stays "theirs", so cleaning up a filter leaves it alone.
                let arrived = real.contains { ($0.labelIds ?? []).contains(Gmail.SystemLabel.inbox) }
                try save(threadId: threadId, historyId: nil, messages: stored,
                         origin: thread.origin == .search && arrived ? .sync : thread.origin)
            } else if !real.isEmpty {
                newMessages += try await downloadUnlessFiltered(threadId, new: real, filters: filterSet,
                                                                tracked: mossAddedThreads.contains(threadId))
            }
            // Arrivals: inbox messages not sent by you, in a thread that is now stored (not one a filter keeps out).
            let inbound = real.filter { m in
                let l = m.labelIds ?? []
                return l.contains(Gmail.SystemLabel.inbox) && !l.contains(Gmail.SystemLabel.sent)
            }
            if !inbound.isEmpty, store.loadThread(threadId) != nil {
                arrivals += inbound.map { Arrival(threadId: threadId, messageId: $0.id) }
            }
        }

        // Threads that got the moss label in Gmail but were never downloaded.
        for threadId in mossAddedThreads where store.loadThread(threadId) == nil && addedByThread[threadId] == nil {
            newMessages += try await download(threadId, origin: .sync, priority: .background)
        }

        // Label changes and deletions on stored threads.
        for threadId in Set(labelOnly.keys).union(deleted.keys) where addedByThread[threadId] == nil {
            guard let thread = store.loadThread(threadId) else { continue }
            var messages = store.loadMessages(of: thread)
            for i in messages.indices { if let l = latestLabels[messages[i].id] { messages[i].labelIds = l } }
            if let gone = deleted[threadId] {
                for id in gone { try? store.removeMessage(threadId, id) }
                messages.removeAll { gone.contains($0.id) }
            }
            if messages.isEmpty {
                try store.removeThread(threadId)
                try index.remove(account: account.id, threadId: threadId)
            } else {
                try save(threadId: threadId, historyId: nil, messages: messages, origin: thread.origin)
            }
        }

        // Mail sent from Gmail web or the phone is tracked when the account says so (Settings → Account → Track sent
        // emails, DESIGN.md §23.2): add `moss` to the thread if it lacks it.
        if let moss = mossLabel, !readOnly, account.trackSent == true {
            for threadId in sentThreads {
                // A finished thread keeps its Done / Cancelled label (and status).
                guard let thread = store.loadThread(threadId), !account.isTracked(thread.labelIds) else { continue }
                try await changeLabels(threadId: threadId, add: [moss], remove: [])
            }
        }

        sync = store.loadSync()
        sync.historyId = latest
        try store.saveSync(sync)
        if !records.isEmpty {
            let added = addedByThread.values.reduce(0) { $0 + $1.count }, gone = deleted.values.reduce(0) { $0 + $1.count }
            AppLog.info("fetch", "changes in Gmail: \(added) new messages in \(addedByThread.count) threads, \(labelOnly.count) threads with other labels, "
                + "\(gone) deleted · \(newMessages) messages stored, \(arrivals.count) in the inbox · \(AppLog.took(since: began))")
        }
        return newMessages
    }

    /// After a long gap: compares recent threads' history ids with what is stored.
    func relist(since: Date?) async throws -> Int {
        progress.phase = .relist
        report()
        let days = max(1, min(Self.backfillDays, Int(ceil(Date().timeIntervalSince(since ?? .distantPast) / 86400)) + 1))
        // Everything the filters let through, then the inbox: a filter's mail can be there too (moved by hand).
        var added = 0
        for (query, labels) in [("newer_than:\(days)d -in:chats " + filters.load().gmailExclusions, [String]()),
                                ("newer_than:\(days)d", [Gmail.SystemLabel.inbox])] {
            var token: String?
            repeat {
                let page = try await api.listThreads(query: query, labelIds: labels, pageToken: token, maxResults: 100,
                                                     priority: .background)
                for ref in page.threads ?? [] {
                    let stored = store.loadThread(ref.id)
                    if let stored, stored.historyId == ref.historyId { continue }
                    added += try await download(ref.id, origin: stored?.origin ?? .sync, priority: .background)
                }
                token = page.nextPageToken
            } while token != nil
        }
        return added
    }

    // MARK: downloading

    /// New messages in a thread that isn't on this Mac: downloaded, unless ticked filters keep out every message in it.
    func downloadUnlessFiltered(_ threadId: String, new: [Gmail.Message], filters set: MailFilterSet, tracked: Bool) async throws -> Int {
        let wanted = tracked || set.active.isEmpty
            || new.contains { let l = $0.labelIds ?? []; return l.contains(Gmail.SystemLabel.inbox) || tracks(l) }
        if !wanted {
            // A new thread that came with a filter's own label: known without asking Google anything.
            if new.count == 1, new[0].id == threadId, set.byLabel(new[0].labelIds ?? []) != nil { return 0 }
            do {
                let meta = try await api.thread(id: threadId, format: .metadata, priority: .background)
                if try await isFilteredOut((meta.messages ?? []).map(MessageParser.parse), by: set) { return 0 }
            } catch GmailError.notFound { return 0 }
        }
        return try await download(threadId, origin: .sync, priority: .background)
    }

    /// Whether ticked filters keep a thread off this Mac: each of its messages must match one. A tracked thread, mail
    /// in the inbox and mail the person sent are always wanted.
    func isFilteredOut(_ messages: [StoredMessage], by set: MailFilterSet) async throws -> Bool {
        let real = messages.filter { !$0.isDraft }
        guard !set.active.isEmpty, !real.isEmpty, !real.contains(where: { tracks($0.labelIds) }) else { return false }
        // The newest first: most likely the one that doesn't match.
        for m in real.reversed() {
            switch set.judge(m) {
            case .matches: continue
            case .no: return false
            case .ask(let filters):
                guard let id = m.messageIdHeader?.trimmingCharacters(in: CharacterSet(charactersIn: "<> ")), !id.isEmpty,
                      let query = MailFilterSet(filters: filters).gmailQuery else { return false }
                let found = try await api.listMessages(query: "rfc822msgid:\(id) \(query)", pageToken: nil)
                if found.messages?.isEmpty ?? true { return false }
            }
        }
        return true
    }

    /// Downloads a whole thread.
    @discardableResult
    public func download(_ threadId: String, origin: ThreadOrigin, priority: RateBudget.Priority) async throws -> Int {
        let t: Gmail.Thread
        do { t = try await api.thread(id: threadId, format: .full, priority: priority) }
        catch GmailError.notFound { return 0 }
        let messages = (t.messages ?? []).map(MessageParser.parse)
        try save(threadId: threadId, historyId: t.historyId, messages: messages, origin: origin)
        return messages.filter { !$0.isDraft }.count
    }

    /// Downloads threads with up to 4 at a time (the budget keeps the real pace).
    func downloadAll(_ ids: [String], origin: ThreadOrigin, priority: RateBudget.Priority) async throws {
        var iterator = ids.makeIterator()
        try await withThrowingTaskGroup(of: Void.self) { group in
            func addNext() -> Bool {
                guard let id = iterator.next() else { return false }
                group.addTask { try await self.downloadCounted(id, origin: origin, priority: priority) }
                return true
            }
            for _ in 0..<4 { if !addNext() { break } }
            while try await group.next() != nil { _ = addNext() }
        }
    }

    private func downloadCounted(_ id: String, origin: ThreadOrigin, priority: RateBudget.Priority) async throws {
        try folder.requireReady()
        try await download(id, origin: origin, priority: priority)
        progress.done += 1
        report()
    }

    func save(threadId: String, historyId: String?, messages: [StoredMessage], origin: ThreadOrigin) throws {
        let old = store.loadThread(threadId)
        var thread = StoredThread.make(id: threadId, historyId: historyId ?? old?.historyId, messages: messages, origin: origin,
                                       account: account.id)
        if historyId == nil, let latest = messages.compactMap(\.historyId).max(by: { (Int($0) ?? 0) < (Int($1) ?? 0) }) {
            thread.historyId = latest
        }
        try store.save(thread: thread, messages: messages)
        try index.upsert(account: account.id, thread: thread, messages: messages)
    }

    // MARK: label changes (archive, L, read / unread)

    /// Applies a label change locally at once, then sends it to Gmail; if Gmail can't take it now it waits in
    /// `pending-labels.json` and goes out on the next fetch ("waiting for Gmail", DESIGN.md §23.11).
    // MARK: send (DESIGN.md §10, §11)

    /// Builds the email from a draft and sends it. After Gmail accepts it: the sent record, the `draft.sent` event,
    /// and the draft folder is removed. Returns Gmail's message id.
    /// `track`: the tracking label choice from the send confirm. true: the thread gets `moss` after sending (a thread
    /// already tracked, or finished, keeps its label); false: the thread is left untracked, and loses its tracking
    /// labels if it had them; nil: no change.
    public func send(draftId: String, track: Bool? = nil) async throws -> Gmail.MessageRef {
        try folder.requireReady()
        let drafts = DraftStore(folder: folder, accountId: account.id)
        guard let draft = drafts.load(draftId) else { throw DraftError.notFound(draftId) }
        guard draft.recipientCount > 0 else { throw DraftError.noRecipients }
        let body = drafts.body(draftId)
        let quoted = draft.quotedMessageId.flatMap { id in draft.threadId.flatMap { store.loadMessage($0, id) } }
        let files = try draft.attachments.map { rel in
            (filename: (rel as NSString).lastPathComponent, data: try drafts.attachmentData(draftId, rel))
        }
        let message = OutgoingMessage(from: EmailAddress(name: account.displayName, email: account.email),
                                      to: draft.toAddresses, cc: draft.ccAddresses, bcc: draft.bccAddresses,
                                      subject: draft.subject, body: body, inReplyTo: draft.inReplyTo,
                                      references: draft.references, quoted: quoted, forward: draft.kind == .forward,
                                      attachments: files)
        // Gmail keeps a reply in its thread when In-Reply-To/References and the subject match.
        let raw = MimeBuilder.build(message), start = Date()
        AppLog.info("send", "\(draft.kind.rawValue) \(draftId): \(draft.recipientCount) recipients, \(files.count) attachments, \(AppLog.size(raw.count))")
        let ref = try await api.send(raw: raw, threadId: draft.kind == .reply ? draft.threadId : nil)
        AppLog.info("send", "sent \(draftId) as \(ref.id) in thread \(ref.threadId) · \(AppLog.took(since: start))")
        try drafts.recordSent(draft, body: body, gmailMessageId: ref.id, threadId: ref.threadId, tracked: track)
        if let track, !readOnly {
            let labels = store.loadThread(ref.threadId)?.labelIds ?? []
            let present = account.trackingLabelIds.filter(labels.contains)
            // The email is sent either way: a label that Gmail refuses now waits in the pending queue.
            if track, present.isEmpty, let moss = mossLabel {
                try? await changeLabels(threadId: ref.threadId, add: [moss], remove: [])
            } else if !track, !present.isEmpty {
                try? await changeLabels(threadId: ref.threadId, add: [], remove: present)
            }
        }
        return ref
    }

    public func changeLabels(threadId: String, add: [String], remove: [String]) async throws {
        try applyLocally(threadId: threadId, add: add, remove: remove)
        try await pushLabels(threadId: threadId, add: add, remove: remove)
    }

    /// The local half of a label change (the list can show it at once); `pushLabels` tells Gmail.
    public func changeLabelsLocally(threadId: String, add: [String], remove: [String]) throws {
        try applyLocally(threadId: threadId, add: add, remove: remove)
    }

    /// Tells Gmail about a change already made locally; a transient failure waits in the pending queue.
    public func pushLabels(threadId: String, add: [String], remove: [String]) async throws {
        guard !readOnly else { return }
        do {
            try await api.modifyThread(id: threadId, add: add, remove: remove)
        } catch let e as GmailError where e.isTransient {
            pending.append(PendingLabelChange(threadId: threadId, add: add, remove: remove, at: Date()))
            try savePending()
            AppLog.warn("labels", "thread \(threadId) waits for Gmail, \(pending.count) in line: \(e)")
        }
    }

    public var pendingThreadIds: Set<String> { Set(pending.map(\.threadId)) }

    func applyLocally(threadId: String, add: [String], remove: [String]) throws {
        guard let thread = store.loadThread(threadId) else {
            AppLog.warn("labels", "thread \(threadId) isn't on this Mac")
            return
        }
        AppLog.info("labels", "thread \(threadId): " + (add.map { "+" + $0 } + remove.map { "-" + $0 }).joined(separator: " "))
        var messages = store.loadMessages(of: thread)
        for i in messages.indices {
            var l = messages[i].labelIds.filter { !remove.contains($0) }
            for a in add where !l.contains(a) { l.append(a) }
            messages[i].labelIds = l
        }
        try save(threadId: threadId, historyId: thread.historyId, messages: messages, origin: thread.origin)
    }

    func flushPending() async throws {
        guard !pending.isEmpty, !readOnly else { return }
        let waiting = pending.count
        defer { if pending.count < waiting { AppLog.info("labels", "\(waiting - pending.count) changes that waited are in Gmail now, \(pending.count) left") } }
        while let first = pending.first {
            do { try await api.modifyThread(id: first.threadId, add: first.add, remove: first.remove) }
            catch GmailError.notFound { }
            catch let e as GmailError where e.isTransient { throw e }
            pending.removeFirst()
            try savePending()
        }
    }

    private func savePending() throws {
        try folder.writeJSON(pending, to: store.root + "/pending-labels.json")
    }

    // MARK: attachments

    public func attachmentFile(threadId: String, message: StoredMessage, attachment: StoredAttachment) async throws -> String {
        let path = store.attachmentPath(threadId, message.id, attachment)
        if FileManager.default.fileExists(atPath: path) { return path }
        guard let aid = attachment.attachmentId else { throw GmailError.notFound }
        let data = try await api.attachment(messageId: message.id, attachmentId: aid)
        return try store.saveAttachment(data, threadId, message.id, attachment)
    }

    // MARK: mail filters (DESIGN.md §43.5)

    /// How often Gmail's filters are read again on their own.
    static let filterAge: TimeInterval = 15 * 60

    /// Reads the account's Gmail filters when they are old (or `now`). A failure changes nothing: the last ones stay.
    @discardableResult
    public func refreshFilters(now: Bool = false) async -> MailFilterSet {
        let set = filters.load()
        if !now, let at = set.readAt, Date().timeIntervalSince(at) < Self.filterAge { return set }
        let all: [Gmail.Filter]
        do { all = try await api.filters() } catch {
            AppLog.warn("filters", "not read: \(error)")
            return set
        }
        let labels = all.contains(where: { $0.action?.addLabelIds?.isEmpty == false }) ? (try? await api.labels()) ?? [] : []
        let read = all.compactMap { MailFilter($0, labels: labels) }
        let first = set.readAt == nil
        guard let new = try? filters.change(by: "gmail", { $0.update(read) }) else { return set }
        // The app's own fetch rules, which the filters replaced.
        if first { try? folder.remove(store.root + "/fetch-rules.json") }
        return new
    }

    /// The threads on this Mac that these filters would keep out now, for cleaning up. Left alone: tracked threads, the
    /// inbox, threads the person downloaded by hand, and threads in a topic or with a draft.
    public func storedMatches(of chosen: [MailFilter], progress: @Sendable (Int, Int) -> Void) async throws -> [String] {
        try folder.requireReady()
        var set = MailFilterSet(filters: chosen)
        set.on = true
        // What only Gmail can judge: the ids of all its mail, once.
        var known: Set<String> = []
        let remote = chosen.filter { $0.matches(Self.blank) == nil }
        if let query = MailFilterSet(filters: remote).gmailQuery {
            var token: String?
            repeat {
                let page = try await api.listMessages(query: query, pageToken: token)
                for m in page.messages ?? [] { known.insert(m.id) }
                token = page.nextPageToken
            } while token != nil
        }
        let keep = Set(DraftStore(folder: folder, accountId: account.id).list().compactMap(\.threadId))
            .union(store.loadGroups().flatMap(\.threadIds))
        let rows = try index.list(account: account.id, mailbox: .all, mossLabel: mossLabel, limit: .max)
            .filter { $0.origin == .sync && !$0.labelIds.contains(Gmail.SystemLabel.inbox) && !tracks($0.labelIds) && !keep.contains($0.id) }
        var found: [String] = []
        for (i, row) in rows.enumerated() {
            if i % 50 == 0 { progress(i, rows.count); await Task.yield(); try Task.checkCancellation() }
            guard let t = store.loadThread(row.id) else { continue }
            let messages = store.loadMessages(of: t).filter { !$0.isDraft }
            let out = !messages.isEmpty && messages.allSatisfy { m in
                switch set.judge(m) {
                case .matches: return true
                case .no: return false
                case .ask: return known.contains(m.id)
                }
            }
            if out { found.append(row.id) }
        }
        progress(rows.count, rows.count)
        AppLog.info("filters", "clean-up: \(found.count) of \(rows.count) threads match \(chosen.count) filters")
        return found
    }

    private static let blank = MessageParser.parse(Gmail.Message(id: "", threadId: ""))

    /// Takes threads off this Mac (they stay in Gmail). A thread that was tracked meanwhile stays.
    public func removeStored(_ ids: [String], progress: @Sendable (Int, Int) -> Void) async throws -> Int {
        var removed = 0
        for (i, id) in ids.enumerated() {
            if i % 20 == 0 { progress(i, ids.count); await Task.yield(); try Task.checkCancellation() }
            guard let t = store.loadThread(id), !tracks(t.labelIds) else { continue }
            try store.removeThread(id)
            try index.remove(account: account.id, threadId: id)
            removed += 1
        }
        progress(ids.count, ids.count)
        AppLog.info("filters", "clean-up: \(removed) threads taken off this Mac")
        return removed
    }
}
