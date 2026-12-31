import CryptoKit
import Foundation

public func sha256Hex(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

/// `draft.json` (DESIGN.md §10). The body lives next to it in `draft.md`.
public struct DraftRecord: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case new, reply, forward }
    public enum Status: String, Codable, Sendable {
        case draft
        /// An agent asked the app to send it (`mossmail send`); only the user's ↩ sends (§23.4).
        case sendRequested = "send-requested"
        /// Held for 10 s or being sent. Found at launch: the app crashed during a hold (§23.3).
        case sending
        case sendInterrupted = "send-interrupted"
    }

    public var version = 1
    public var draftId: String
    public var kind: Kind
    public var threadId: String?
    /// The Gmail id of the message answered or forwarded (quoted under the body when sent).
    public var quotedMessageId: String?
    public var inReplyTo: String?
    public var references: String?
    /// `reply`, `reply-all` or `forward` for answers.
    public var replyMode: String?
    public var from: String
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    /// Paths relative to the draft folder (`attachments/<name>`).
    public var attachments: [String]
    public var createdBy: String
    public var lastEditedBy: String
    public var rev: Int
    public var status: Status
    public var sendRequestedBy: String?
    /// How the user answered an agent's send request without sending: `no` (esc) or `edit` (taken back to change it).
    /// Cleared by the next send request. `mossmail send` keeps waiting after `edit` (DESIGN.md §23.4).
    public var declined: String?
    public var declinedAt: Date?
    public var createdAt: Date
    public var updatedAt: Date
    /// When the user last had it open in the app (opened, loaded from the draft list, or left). The most recent
    /// draft by this time (or by its last edit) is the one `r`, `⇧R` and `c` open (DESIGN.md §39).
    public var userOpenedAt: Date?

    public var id: String { draftId }

    /// Made by an agent (`mossmail draft create --by …`), not in the app.
    public var byAgent: Bool { createdBy != "user" }
    /// An agent's draft the user changed after the agent's last edit ("you edited"). An agent's next edit clears it.
    public var youEdited: Bool { byAgent && lastEditedBy == "user" }
    /// The user's own draft that an agent changed last.
    public var agentEdited: Bool { !byAgent && lastEditedBy != "user" }
    /// Opens by itself on `r` / `⇧R` / `F` / `c`: the user's own drafts, and an agent's draft once the user has
    /// opened it. An agent's draft the user never opened waits in the draft list.
    public var resumable: Bool { (!byAgent || userOpenedAt != nil) && (status == .draft || status == .sendInterrupted) }
    /// Newest first in every draft list: the later of the last edit and the last time the user had it open.
    public var recency: Date { max(updatedAt, userOpenedAt ?? .distantPast) }
    /// `reply`, `reply-all`, `forward` or `new`: the sort `r`, `⇧R`, `⇧F` and `c` each reopen (§39).
    public var mode: String {
        switch kind {
        case .new: return "new"
        case .forward: return "forward"
        case .reply: return replyMode == "reply" ? "reply" : "reply-all"
        }
    }

    public init(draftId: String = DraftRecord.newId(), kind: Kind, threadId: String? = nil, quotedMessageId: String? = nil,
                inReplyTo: String? = nil, references: String? = nil, replyMode: String? = nil, from: String,
                to: [String] = [], cc: [String] = [], bcc: [String] = [], subject: String = "", attachments: [String] = [],
                createdBy: String, now: Date = Date()) {
        self.draftId = draftId
        self.kind = kind
        self.threadId = threadId
        self.quotedMessageId = quotedMessageId
        self.inReplyTo = inReplyTo
        self.references = references
        self.replyMode = replyMode
        self.from = from
        self.to = to
        self.cc = cc
        self.bcc = bcc
        self.subject = subject
        self.attachments = attachments
        self.createdBy = createdBy
        self.lastEditedBy = createdBy
        self.rev = 1
        self.status = .draft
        self.createdAt = now
        self.updatedAt = now
    }

    /// `d-20261210-0912-7f3a`
    public static func newId(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmm"
        return "d-" + f.string(from: now) + "-" + String(UUID().uuidString.lowercased().prefix(4))
    }

    public var toAddresses: [EmailAddress] { to.flatMap { EmailAddress.parseList($0) } }
    public var ccAddresses: [EmailAddress] { cc.flatMap { EmailAddress.parseList($0) } }
    public var bccAddresses: [EmailAddress] { bcc.flatMap { EmailAddress.parseList($0) } }
    public var recipientCount: Int { toAddresses.count + ccAddresses.count + bccAddresses.count }

    public var modeLabel: String {
        switch kind {
        case .new: return "new email"
        case .forward: return "forward"
        case .reply: return replyMode == "reply-all" ? "reply all" : "reply"
        }
    }
}

/// What the app keeps after a send: `sent/<yyyy-mm>/<draftId>.json`.
public struct SentRecord: Codable, Sendable, Identifiable {
    public var version = 1
    public var draftId: String
    public var threadId: String?
    public var gmailMessageId: String
    public var sentAt: Date
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    public var createdBy: String
    public var lastEditedBy: String
    public var rev: Int
    public var bodySHA256: String
    /// The first line of the body, for the Drafts tab.
    public var firstLine: String
    /// The tracking label choice made on the send confirm (`⇧L`): true tracked the thread after sending, false left
    /// it untracked (or untracked it). Missing in records from before the choice existed.
    public var tracked: Bool?
    public var id: String { draftId }
}

public enum DraftError: Error, CustomStringConvertible {
    case notFound(String)
    case noRecipients
    case sendInProgress
    case versionGone(Int)
    case sameAsNow(Int)
    case notEditable(String)
    case staysInAccount

    public var description: String {
        switch self {
        case .notFound(let id): return "draft not found: \(id)"
        case .noRecipients: return "add at least one recipient"
        case .sendInProgress: return "this draft is being sent"
        case .versionGone(let n): return "version v\(n) is not kept (only the newest are)"
        case .sameAsNow(let n): return "v\(n) is the same as the draft now"
        case .staysInAccount: return "a reply or a forward stays in its account"
        case .notEditable(let status): return "the draft is \(status); it can't change now"
        }
    }
}

/// Drafts shared with MOSS and sessions (DESIGN.md §10): `accounts/<acct>/drafts/<draftId>/`.
public struct DraftStore: Sendable {
    public let folder: DataFolder
    public let accountId: String

    public init(folder: DataFolder, accountId: String) {
        self.folder = folder
        self.accountId = accountId
    }

    public var root: String { folder.accountPath(accountId) + "/drafts" }
    public var sentRoot: String { folder.accountPath(accountId) + "/sent" }
    public func dir(_ id: String) -> String { root + "/" + id }
    private var events: EventLog { EventLog(folder: folder) }

    /// Every draft, newest first (`recency`).
    public func list() -> [DraftRecord] {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        return ids.filter { $0.hasPrefix("d-") }.compactMap(load).sorted { $0.recency > $1.recency }
    }

    public func load(_ id: String) -> DraftRecord? { folder.readJSON(DraftRecord.self, at: dir(id) + "/draft.json") }

    /// A draft of this account, or one it sent.
    public func has(_ id: String) -> Bool { id.hasPrefix("d-") && (load(id) != nil || sentRecord(id) != nil) }

    public func body(_ id: String) -> String {
        (try? String(contentsOfFile: dir(id) + "/draft.md", encoding: .utf8)) ?? ""
    }

    /// The newest draft on a thread (a thread can have several, §39).
    public func draft(forThread threadId: String) -> DraftRecord? { list().first { $0.threadId == threadId } }

    /// A topic's drafts (replies, reply-alls, forwards; the user's and agents'), newest first.
    public func drafts(forThread threadId: String) -> [DraftRecord] { list().filter { $0.threadId == threadId } }

    /// New emails (not on a thread), newest first.
    public func newEmailDrafts() -> [DraftRecord] { list().filter { $0.threadId == nil && $0.kind == .new } }

    /// The siblings a draft is listed with in the draft view's list (`⌘D`): its topic's drafts, or the new emails.
    public func siblings(of r: DraftRecord) -> [DraftRecord] {
        if let t = r.threadId { return drafts(forThread: t) }
        return newEmailDrafts()
    }

    /// What `r` (`reply`), `⇧R` (`reply-all`), `⇧F` (`forward`) or `c` (new email, `thread` nil) open: the newest
    /// resumable draft of exactly that sort, or nil to start a new one. A reply draft never opens for `⇧R`.
    public func resume(thread: String?, mode: String = "reply") -> DraftRecord? {
        guard let thread else { return newEmailDrafts().first(where: \.resumable) }
        return drafts(forThread: thread).first { $0.resumable && $0.mode == mode }
    }

    /// The user opened (or left) the draft in the app: not an edit, so no new revision.
    public func markOpened(_ id: String, now: Date = Date()) {
        guard var r = load(id) else { return }
        r.userOpenedAt = now
        try? folder.writeJSON(r, to: dir(id) + "/draft.json")
    }

    public func create(_ record: DraftRecord, body: String) throws {
        try folder.write(Data(body.utf8), to: dir(record.draftId) + "/draft.md")
        try folder.writeJSON(record, to: dir(record.draftId) + "/draft.json")
        try events.append(Event(type: "draft.created", account: accountId, by: record.createdBy,
                                fields: ["draftId": record.draftId, "threadId": record.threadId ?? ""]))
    }

    /// Saves a new revision: bumps `rev`, sets `lastEditedBy`. The body is written first so a reader that sees the
    /// new `rev` also sees the new text.
    @discardableResult
    public func save(_ record: DraftRecord, body: String?, by: String, now: Date = Date()) throws -> DraftRecord {
        var r = record
        if let current = load(record.draftId) { r.rev = max(current.rev, record.rev) + 1 } else { r.rev += 1 }
        r.lastEditedBy = by
        r.updatedAt = now
        if let body { try folder.write(Data(body.utf8), to: dir(r.draftId) + "/draft.md") }
        try folder.writeJSON(r, to: dir(r.draftId) + "/draft.json")
        try events.append(Event(type: "draft.updated", account: accountId, by: by, fields: ["draftId": r.draftId, "rev": "\(r.rev)"]))
        return r
    }

    /// A status change that is not an edit (no new revision).
    /// `declined` (`no` or `edit`) records how the user turned down an agent's send request; a new request clears it.
    public func setStatus(_ id: String, _ status: DraftRecord.Status, requestedBy: String? = nil, declined: String? = nil,
                          now: Date = Date()) throws {
        guard var r = load(id) else { throw DraftError.notFound(id) }
        r.status = status
        r.sendRequestedBy = status == .sendRequested ? requestedBy : (status == .draft ? nil : r.sendRequestedBy)
        if status == .sendRequested { r.declined = nil; r.declinedAt = nil }
        if status == .draft, let declined { r.declined = declined; r.declinedAt = now }
        try folder.writeJSON(r, to: dir(id) + "/draft.json")
    }

    public func delete(_ id: String, by: String) throws {
        try folder.remove(dir(id))
        try events.append(Event(type: "draft.deleted", account: accountId, by: by, fields: ["draftId": id]))
    }

    /// A new email goes out from another account (DESIGN.md §46): the whole draft moves there, with its versions and
    /// files. One that ends with a signature of this account gets the other's default instead.
    @discardableResult
    public func move(_ id: String, to other: DraftStore, email: String, now: Date = Date()) throws -> DraftRecord {
        guard var r = load(id) else { throw DraftError.notFound(id) }
        guard r.kind == .new, r.threadId == nil else { throw DraftError.staysInAccount }
        guard r.status != .sending else { throw DraftError.sendInProgress }
        let text = body(id)
        let mine = MailStore(folder: folder, accountId: accountId).loadSignatures()
        let theirs = MailStore(folder: folder, accountId: other.accountId).loadSignatures()
        // One rename: at no moment is it in both accounts or in neither.
        try FileManager.default.createDirectory(atPath: other.root, withIntermediateDirectories: true)
        try FileManager.default.moveItem(atPath: dir(id), toPath: other.dir(id))
        r.from = email
        try other.folder.writeJSON(r, to: other.dir(id) + "/draft.json")
        try other.events.append(Event(type: "draft.moved", account: other.accountId, by: "user", fields: ["draftId": id, "from": accountId]))
        guard mine.current(in: text) != nil else { return r }
        return try other.save(r, body: mine.swap(in: text, to: theirs.defaultSignature), by: "user", now: now)
    }

    /// Copies a file into the draft's `attachments/` folder; returns the relative path.
    public func attach(_ id: String, file: URL) throws -> String {
        let name = file.lastPathComponent
        var rel = "attachments/" + name
        var n = 2
        while FileManager.default.fileExists(atPath: dir(id) + "/" + rel) {
            rel = "attachments/" + (name as NSString).deletingPathExtension + " \(n)." + (name as NSString).pathExtension
            n += 1
        }
        try folder.write(try Data(contentsOf: file), to: dir(id) + "/" + rel)
        return rel
    }

    public func attachmentData(_ id: String, _ rel: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: dir(id) + "/" + rel))
    }

    // MARK: versions (DESIGN.md §39)

    public func versionsDir(_ id: String) -> String { dir(id) + "/versions" }

    private func versionNumbers(_ id: String) -> [Int] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: versionsDir(id))) ?? []
        return files.compactMap { f in f.hasPrefix("v") && f.hasSuffix(".json") ? Int(f.dropFirst().dropLast(5)) : nil }.sorted(by: >)
    }

    /// The kept versions, newest first.
    public func versions(_ id: String) -> [DraftVersion] {
        versionNumbers(id).compactMap { version(id, $0) }
    }

    public func version(_ id: String, _ n: Int) -> DraftVersion? {
        folder.readJSON(DraftVersion.self, at: versionsDir(id) + "/v\(n).json")
    }

    public func latestVersion(_ id: String) -> DraftVersion? { versionNumbers(id).first.flatMap { version(id, $0) } }

    /// Settles the draft as it is now as the next version, unless it is the same as the latest one. The app
    /// settles when the user leaves a draft or presses ⌘S; `mossmail draft create` / `update` settle each edit.
    /// Beyond `keep` versions the oldest go.
    @discardableResult
    public func settle(_ id: String, keep: Int, now: Date = Date()) throws -> DraftVersion? {
        guard let r = load(id) else { throw DraftError.notFound(id) }
        let text = body(id)
        let latest = latestVersion(id)
        if let latest, latest.matches(r, body: text) { return nil }
        let v = DraftVersion(n: (versionNumbers(id).first ?? 0) + 1, kind: .edit, rollbackOf: nil, by: r.lastEditedBy, at: now,
                             record: r, body: text)
        try writeVersion(id, v, keep: keep)
        return v
    }

    /// Back to version `n`: the draft now is settled first (kept), then the draft takes v`n`'s text, recipients,
    /// subject and attachments (those still in the folder), settled as a rollback version that points at v`n`.
    @discardableResult
    public func rollback(_ id: String, to n: Int, by: String, keep: Int, now: Date = Date()) throws -> (DraftRecord, DraftVersion) {
        guard let r = load(id) else { throw DraftError.notFound(id) }
        guard r.status == .draft || r.status == .sendInterrupted else { throw DraftError.notEditable(r.status.rawValue) }
        guard let old = version(id, n) else { throw DraftError.versionGone(n) }
        if old.matches(r, body: body(id)) { throw DraftError.sameAsNow(n) }
        try settle(id, keep: keep, now: now)
        var next = r
        next.to = old.to
        next.cc = old.cc
        next.bcc = old.bcc
        next.subject = old.subject
        next.attachments = old.attachments.filter { FileManager.default.fileExists(atPath: dir(id) + "/" + $0) }
        let saved = try save(next, body: old.body, by: by, now: now)
        let v = DraftVersion(n: (versionNumbers(id).first ?? 0) + 1, kind: .rollback, rollbackOf: n, by: by, at: now,
                             record: saved, body: old.body)
        try writeVersion(id, v, keep: keep)
        try events.append(Event(type: "draft.rollback", account: accountId, by: by,
                                fields: ["draftId": id, "to": "v\(n)", "version": "v\(v.n)"]))
        return (saved, v)
    }

    private func writeVersion(_ id: String, _ v: DraftVersion, keep: Int) throws {
        try folder.writeJSON(v, to: versionsDir(id) + "/v\(v.n).json")
        for old in versionNumbers(id) where old <= v.n - max(1, keep) {
            try? FileManager.default.removeItem(atPath: versionsDir(id) + "/v\(old).json")
        }
    }

    /// After Gmail accepted the email: the sent record, the `draft.sent` event, then the draft folder goes.
    public func recordSent(_ record: DraftRecord, body: String, gmailMessageId: String, threadId: String?, tracked: Bool? = nil,
                           now: Date = Date()) throws {
        let month = DateFormatter()
        month.locale = Locale(identifier: "en_US_POSIX")
        month.dateFormat = "yyyy-MM"
        let sent = SentRecord(draftId: record.draftId, threadId: threadId ?? record.threadId, gmailMessageId: gmailMessageId,
                              sentAt: now, to: record.to, cc: record.cc, bcc: record.bcc, subject: record.subject,
                              createdBy: record.createdBy, lastEditedBy: record.lastEditedBy, rev: record.rev,
                              bodySHA256: sha256Hex(Data(body.utf8)),
                              firstLine: body.split(separator: "\n").first.map(String.init) ?? "", tracked: tracked)
        try folder.writeJSON(sent, to: sentRoot + "/" + month.string(from: now) + "/" + record.draftId + ".json")
        try events.append(Event(type: "draft.sent", account: accountId, by: "user",
                                fields: ["draftId": record.draftId, "threadId": threadId ?? record.threadId ?? "",
                                         "gmailMessageId": gmailMessageId]))
        try folder.remove(dir(record.draftId))
    }

    /// The sent record for a draft id, if the app sent it.
    public func sentRecord(_ draftId: String) -> SentRecord? {
        let months = ((try? FileManager.default.contentsOfDirectory(atPath: sentRoot)) ?? []).sorted(by: >)
        for m in months {
            if let r = folder.readJSON(SentRecord.self, at: sentRoot + "/" + m + "/" + draftId + ".json") { return r }
        }
        return nil
    }

    /// Emails sent from this app since a date, newest first.
    public func sent(since: Date) -> [SentRecord] {
        let months = ((try? FileManager.default.contentsOfDirectory(atPath: sentRoot)) ?? []).sorted(by: >).prefix(2)
        var out: [SentRecord] = []
        for m in months {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: sentRoot + "/" + m)) ?? []
            out += files.filter { $0.hasSuffix(".json") }.compactMap { folder.readJSON(SentRecord.self, at: sentRoot + "/" + m + "/" + $0) }
        }
        return out.filter { $0.sentAt >= since }.sorted { $0.sentAt > $1.sentAt }
    }

    /// At launch: a draft left in `sending` was being held or sent when the app stopped (§23.3).
    public func markInterruptedSends() -> [String] {
        var ids: [String] = []
        for r in list() where r.status == .sending {
            try? setStatus(r.draftId, .sendInterrupted)
            ids.append(r.draftId)
        }
        return ids
    }
}

/// One settled state of a draft (DESIGN.md §39): `drafts/<id>/versions/v<n>.json`. Only drafts have versions;
/// sending or deleting the draft removes them with its folder.
public struct DraftVersion: Codable, Sendable, Equatable, Identifiable {
    public enum Kind: String, Codable, Sendable { case edit, rollback }
    public var n: Int
    public var kind: Kind
    /// For a rollback: the version it went back to.
    public var rollbackOf: Int?
    /// Who made the changes it settles (`user`, or the agent's name).
    public var by: String
    public var at: Date
    public var to: [String]
    public var cc: [String]
    public var bcc: [String]
    public var subject: String
    public var attachments: [String]
    public var body: String
    public var id: Int { n }

    public init(n: Int, kind: Kind, rollbackOf: Int?, by: String, at: Date, record r: DraftRecord, body: String) {
        self.n = n
        self.kind = kind
        self.rollbackOf = rollbackOf
        self.by = by
        self.at = at
        to = r.to
        cc = r.cc
        bcc = r.bcc
        subject = r.subject
        attachments = r.attachments
        self.body = body
    }

    public func matches(_ r: DraftRecord, body: String) -> Bool {
        to == r.to && cc == r.cc && bcc == r.bcc && subject == r.subject && attachments == r.attachments && self.body == body
    }

    public var words: Int { body.split { $0.isWhitespace }.count }
    public var firstLine: String { MarkdownLite.gist(body) }
}

/// New drafts for replies and forwards (DESIGN.md §7: `r`, `⇧R`, `F`).
public enum ReplyBuilder {
    public static func reply(to m: StoredMessage, all: Bool, me: String, createdBy: String = "user") -> DraftRecord {
        let mine = m.from?.email.lowercased() == me.lowercased()
        var to: [EmailAddress]
        if mine {
            // Answering your own message goes to the people you wrote to.
            to = m.to
        } else {
            to = m.replyTo.isEmpty ? [m.from].compactMap { $0 } : m.replyTo
        }
        var cc: [EmailAddress] = []
        if all {
            let extra = (mine ? [] : m.to) + m.cc
            for a in extra where a.email.lowercased() != me.lowercased()
                && !to.contains(where: { $0.email.lowercased() == a.email.lowercased() })
                && !cc.contains(where: { $0.email.lowercased() == a.email.lowercased() }) {
                cc.append(a)
            }
        }
        to = to.filter { $0.email.lowercased() != me.lowercased() || mine }
        let refs = [m.references, m.messageIdHeader].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " ")
        return DraftRecord(kind: .reply, threadId: m.threadId, quotedMessageId: m.id, inReplyTo: m.messageIdHeader,
                           references: refs.isEmpty ? nil : refs, replyMode: all ? "reply-all" : "reply", from: me,
                           to: to.map(\.headerValue), cc: cc.map(\.headerValue), subject: prefixed("Re: ", m.subject),
                           createdBy: createdBy)
    }

    /// ⌘⇧R: a reply's recipients as a reply all (the message's other To and Cc added to what is there, new ones
    /// on Cc unless the reply all puts them on To) or back as a reply (the ones a reply all adds are removed;
    /// anyone typed by hand stays).
    public static func switchAll(to: [String], cc: [String], message m: StoredMessage, me: String, toAll: Bool)
        -> (to: [String], cc: [String], changed: Int) {
        let one = reply(to: m, all: false, me: me)
        let all = reply(to: m, all: true, me: me)
        func key(_ s: String) -> String { EmailAddress.parseList(s).first?.email.lowercased() ?? s.lowercased() }
        var to = to, cc = cc
        if toAll {
            var have = Set((to + cc).map(key))
            var n = 0
            for a in all.to where !have.contains(key(a)) { to.append(a); have.insert(key(a)); n += 1 }
            for a in all.cc where !have.contains(key(a)) { cc.append(a); have.insert(key(a)); n += 1 }
            return (to, cc, n)
        }
        let extra = Set((all.to + all.cc).map(key)).subtracting(one.to.map(key))
        let before = to.count + cc.count
        to.removeAll { extra.contains(key($0)) }
        cc.removeAll { extra.contains(key($0)) }
        return (to, cc, before - to.count - cc.count)
    }

    public static func forward(_ m: StoredMessage, me: String, createdBy: String = "user") -> DraftRecord {
        DraftRecord(kind: .forward, threadId: m.threadId, quotedMessageId: m.id, replyMode: "forward", from: me,
                    subject: prefixed("Fwd: ", m.subject), createdBy: createdBy)
    }

    static func prefixed(_ prefix: String, _ subject: String) -> String {
        let p = prefix.trimmingCharacters(in: .whitespaces).lowercased()
        let s = subject.trimmingCharacters(in: .whitespaces)
        if s.lowercased().hasPrefix(p) || (p == "fwd:" && s.lowercased().hasPrefix("fw:")) { return s }
        return prefix + s
    }
}
