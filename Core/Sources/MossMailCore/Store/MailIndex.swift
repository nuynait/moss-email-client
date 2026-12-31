import Foundation
import SQLite3

/// One row of the thread list, read from the index.
public struct ThreadRow: Sendable, Equatable, Identifiable {
    public var id: String
    public var subject: String
    public var snippet: String
    public var lastDate: Date
    public var lastFrom: String
    public var lastFromEmail: String
    public var participants: String
    public var labelIds: [String]
    public var unread: Bool
    public var messageCount: Int
    public var hasAttachment: Bool
    public var origin: ThreadOrigin

    public func has(label: String?) -> Bool { label.map(labelIds.contains) ?? false }

    public init(id: String, subject: String, snippet: String, lastDate: Date, lastFrom: String, lastFromEmail: String,
                participants: String, labelIds: [String], unread: Bool, messageCount: Int, hasAttachment: Bool,
                origin: ThreadOrigin) {
        self.id = id
        self.subject = subject
        self.snippet = snippet
        self.lastDate = lastDate
        self.lastFrom = lastFrom
        self.lastFromEmail = lastFromEmail
        self.participants = participants
        self.labelIds = labelIds
        self.unread = unread
        self.messageCount = messageCount
        self.hasAttachment = hasAttachment
        self.origin = origin
    }
}

/// Which list to show (the tabs, DESIGN.md §6.1 / §23.2).
public enum Mailbox: Sendable, Equatable {
    /// Gmail's inbox (tracked threads have their own tab).
    case inbox
    case moss
    case sent
    case all
}

/// The SQLite index (`index.sqlite`): list rows and full-text search. It can always be rebuilt from the files.
public final class MailIndex: @unchecked Sendable {
    public static let fileName = "index.sqlite"
    private var db: OpaquePointer?
    private let lock = NSLock()
    public let path: String

    public init(path: String) throws {
        self.path = path
        let rc = sqlite3_open_v2(path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard rc == SQLITE_OK else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            let code = db.map { sqlite3_extended_errcode($0) } ?? rc
            sqlite3_close(db)
            db = nil
            throw IndexError.sqlite(msg, code: code)
        }
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA busy_timeout=3000;")
        try exec("""
        CREATE TABLE IF NOT EXISTS threads(
          account TEXT NOT NULL, id TEXT NOT NULL, subject TEXT, snippet TEXT, last_date REAL,
          last_from TEXT, last_from_email TEXT, participants TEXT, labels TEXT, unread INTEGER,
          msg_count INTEGER, has_attachment INTEGER, origin TEXT, PRIMARY KEY(account, id));
        CREATE INDEX IF NOT EXISTS threads_date ON threads(account, last_date DESC);
        CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(
          subject, sender, recipients, body, account UNINDEXED, thread_id UNINDEXED, message_id UNINDEXED,
          date UNINDEXED, tokenize='unicode61 remove_diacritics 2');
        DROP TABLE IF EXISTS skipped;
        """)
    }

    deinit { if db != nil { sqlite3_close_v2(db) } }

    /// Closes the file now, whoever still holds this object. Needed when the data folder goes away: SQLite shares
    /// one lock and shared-memory record per file within a process, so a connection left open on a disk that was
    /// unplugged breaks every new connection to the same file after it comes back ("disk I/O error", or a crash)
    /// until the app quits. Calls after this throw `closed`.
    public func close() {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil else { return }
        sqlite3_close_v2(db)
        db = nil
    }

    public enum IndexError: Error, CustomStringConvertible {
        /// The message and SQLite's extended result code.
        case sqlite(String, code: Int32)
        case closed
        public var description: String {
            switch self {
            case .sqlite(let s, _): return "index: \(s)"
            case .closed: return "index: closed (the data folder went away)"
            }
        }
        /// The file could not be read or written (the disk is gone, came back unusable, or is read-only), as
        /// opposed to a problem inside the file.
        public var isAccessProblem: Bool {
            switch self {
            case .closed: return true
            case .sqlite(_, let code): return [SQLITE_IOERR, SQLITE_CANTOPEN, SQLITE_READONLY, SQLITE_PERM].contains(code & 0xff)
            }
        }
    }

    // MARK: writing

    public func upsert(account: String, thread t: StoredThread, messages: [StoredMessage]) throws {
        try locked {
            try exec("BEGIN")
            do {
                try run("""
                INSERT OR REPLACE INTO threads(account,id,subject,snippet,last_date,last_from,last_from_email,participants,
                  labels,unread,msg_count,has_attachment,origin) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, [account, t.id, t.subject, t.snippet, t.lastDate.timeIntervalSince1970, t.lastFrom?.display ?? "",
                      t.lastFrom?.email ?? "", t.participants.map(\.display).joined(separator: ", "),
                      " " + t.labelIds.joined(separator: " ") + " ", t.unread ? 1 : 0, t.messageCount,
                      t.hasAttachment ? 1 : 0, t.origin.rawValue])
                try run("DELETE FROM messages_fts WHERE account=? AND thread_id=?", [account, t.id])
                for m in messages where !m.isDraft {
                    let sender = [m.from?.name, m.from?.email].compactMap { $0 }.joined(separator: " ")
                    let recipients = (m.to + m.cc).map { [$0.name, $0.email].compactMap { $0 }.joined(separator: " ") }
                        .joined(separator: " ")
                    try run("INSERT INTO messages_fts(subject,sender,recipients,body,account,thread_id,message_id,date) VALUES(?,?,?,?,?,?,?,?)",
                            [m.subject, sender, recipients, String(m.plainBody.prefix(200_000)), account, t.id, m.id,
                             m.date.timeIntervalSince1970])
                }
                try exec("COMMIT")
            } catch {
                try? exec("ROLLBACK")
                throw error
            }
        }
    }

    /// Changes only the labels (and unread) of a thread, after a label change from Gmail or the user.
    public func updateLabels(account: String, threadId: String, labelIds: [String], unread: Bool) throws {
        try locked {
            try run("UPDATE threads SET labels=?, unread=? WHERE account=? AND id=?",
                    [" " + labelIds.joined(separator: " ") + " ", unread ? 1 : 0, account, threadId])
        }
    }

    public func remove(account: String, threadId: String) throws {
        try locked {
            try run("DELETE FROM threads WHERE account=? AND id=?", [account, threadId])
            try run("DELETE FROM messages_fts WHERE account=? AND thread_id=?", [account, threadId])
        }
    }

    /// Every row and searchable word of an account, gone from the file too (signing out with "delete").
    public func removeAccount(_ account: String) throws {
        try locked {
            try run("DELETE FROM threads WHERE account=?", [account])
            try run("DELETE FROM messages_fts WHERE account=?", [account])
            try exec("VACUUM; PRAGMA wal_checkpoint(TRUNCATE);")
        }
    }

    // MARK: reading

    public func contains(account: String, threadId: String) -> Bool {
        (try? locked { try scalarInt("SELECT COUNT(*) FROM threads WHERE account=? AND id=?", [account, threadId]) }) ?? 0 > 0
    }

    public func threadCount(account: String) -> Int {
        (try? locked { try scalarInt("SELECT COUNT(*) FROM threads WHERE account=?", [account]) }) ?? 0
    }

    /// `finishedLabels`: the `.moss` mailbox also lists threads with these (finished tracked threads).
    public func list(account: String, mailbox: Mailbox, mossLabel: String?, finishedLabels: [String] = [],
                     limit: Int = 500) throws -> [ThreadRow] {
        var sql = "SELECT \(Self.rowColumns) FROM threads WHERE account=?"
        var args: [Any] = [account]
        let moss = mossLabel ?? "\u{0}none"
        switch mailbox {
        case .inbox:
            sql += " AND origin='sync' AND labels LIKE '% INBOX %'"
        case .moss:
            let all = [moss] + finishedLabels
            sql += " AND (" + all.map { _ in "labels LIKE ?" }.joined(separator: " OR ") + ")"
            args += all.map { "% \($0) %" }
        case .sent:
            sql += " AND labels LIKE '% SENT %'"
        case .all:
            break
        }
        sql += " AND labels NOT LIKE '% TRASH %' AND labels NOT LIKE '% SPAM %' ORDER BY last_date DESC LIMIT ?"
        args.append(limit)
        return try locked { try rows(sql, args) }
    }

    public func row(account: String, threadId: String) -> ThreadRow? {
        try? locked { try rows("SELECT \(Self.rowColumns) FROM threads WHERE account=? AND id=?", [account, threadId]).first }
    }

    /// Local search (`/`, DESIGN.md §23.1): free text plus `from:` `to:` `subject:` `has:attachment` `label:`
    /// `before:` `after:` `is:unread`. Label names resolve through `labelIds`.
    public func search(account: String, query: String, labelIds: [String: String], limit: Int = 200) throws -> [ThreadRow] {
        let q = SearchQuery.parse(query)
        var sql = "SELECT \(Self.rowColumns) FROM threads t WHERE t.account=?"
        var args: [Any] = [account]
        let fts = q.ftsExpression
        if !fts.isEmpty {
            sql += " AND t.id IN (SELECT thread_id FROM messages_fts WHERE messages_fts MATCH ? AND account=?"
            args += [fts, account]
            if let before = q.before { sql += " AND date < ?"; args.append(before.timeIntervalSince1970) }
            if let after = q.after { sql += " AND date >= ?"; args.append(after.timeIntervalSince1970) }
            sql += ")"
        } else {
            if let before = q.before { sql += " AND t.last_date < ?"; args.append(before.timeIntervalSince1970) }
            if let after = q.after { sql += " AND t.last_date >= ?"; args.append(after.timeIntervalSince1970) }
        }
        if q.hasAttachment { sql += " AND t.has_attachment=1" }
        if q.unread { sql += " AND t.unread=1" }
        for name in q.labels {
            let id = labelIds[name.lowercased()] ?? name.uppercased()
            sql += " AND t.labels LIKE ?"
            args.append("% \(id) %")
        }
        if fts.isEmpty && q.labels.isEmpty && !q.hasAttachment && !q.unread && q.before == nil && q.after == nil { return [] }
        sql += " ORDER BY t.last_date DESC LIMIT ?"
        args.append(limit)
        return try locked { try rows(sql, args) }
    }

    // MARK: finding (DESIGN.md §47)

    /// How many times the text is inside the emails of each thread (their own words, not the quoted repeats): the find on
    /// a list looks inside the emails. Reads every email of the account, so call it off the main thread; `stop` is
    /// asked between threads. For a few thousand emails a word takes some hundredths of a second, a single letter some
    /// tenths.
    public func inside(account: String, finder: TextFinder, stop: () -> Bool = { false }) throws -> [String: Int] {
        var out: [String: Int] = [:]
        // A thread's emails are written together, so they are next to each other; only those with a match are kept.
        var thread = "", bodies: [[UInt8]] = []
        func finish() {
            if !bodies.isEmpty { out[thread, default: 0] += ThreadMatches.count(finder, bodies: bodies) }
            bodies = []
        }
        var stopped = false
        try reading("SELECT thread_id, body FROM messages_fts WHERE account=? ORDER BY rowid", [account]) { st in
            if let id = sqlite3_column_text(st, 0), strcmp(UnsafeRawPointer(id).assumingMemoryBound(to: CChar.self), thread) != 0 {
                finish()
                if stop() { stopped = true; return false }
                thread = String(cString: id)
            }
            let bytes = Self.bytes(st, 1)
            if finder.matches(bytes) { bodies.append(Array(bytes)) }
            return true
        }
        guard !stopped else { return [:] }
        finish()
        return out.filter { $0.value > 0 }
    }

    /// The passage of the newest email of each thread that has the words, and who wrote it: what a search result shows. A
    /// thread found by its subject, its people or its quoted text has none.
    public func passages(account: String, query: String, stop: () -> Bool = { false }) throws -> [String: Passage] {
        let q = SearchQuery.parse(query)
        guard let finder = TextFinder(any: q.terms.filter { !$0.hasPrefix("-") }, wordStart: true), !q.ftsExpression.isEmpty else { return [:] }
        var out: [String: Passage] = [:]
        try reading("SELECT thread_id, sender, body FROM messages_fts WHERE messages_fts MATCH ? AND account=? ORDER BY rowid",
                    [q.ftsExpression, account]) { st in
            let all = Self.bytes(st, 2)
            let body = UnsafeBufferPointer(rebasing: all[..<(QuoteSplitter.cut(in: all) ?? all.count)])
            if let first = finder.first(in: body)?.lowerBound {
                let sender = Self.text(st, 1)
                out[Self.text(st, 0)] = Passage(text: Passage.around(first, in: body), from: Passage.name(sender),
                                                email: sender.split(separator: " ").last.map(String.init) ?? "")
            }
            return !stop()
        }
        return out
    }

    public struct Passage: Equatable, Sendable {
        public let text: String
        /// The writer's name, or the address when there is none.
        public let from: String
        public let email: String

        /// The words around a place, on one line: from the beginning of its sentence when that is near.
        static func around(_ at: Int, in b: UnsafeBufferPointer<UInt8>) -> String {
            var from = at, near: Int?
            while from > 0, at - from < 70 {
                let c = b[from - 1]
                // The sentence or paragraph begins here.
                if c == 0x0A && from > 1 && b[from - 2] == 0x0A { near = from; break }
                if [0x2E, 0x21, 0x3F].contains(c), from < b.count, b[from] == 0x20 || b[from] == 0x0A { near = from; break }
                from -= 1
            }
            if from == 0 { near = 0 }
            if near == nil {
                // On to the next word, so none is cut.
                while from < at, b[from] != 0x20, b[from] != 0x0A { from += 1 }
            }
            var to = min(b.count, at + 260)
            while to < b.count, b[to] & 0xC0 == 0x80 { to += 1 }
            while from > 0, b[from] & 0xC0 == 0x80 { from -= 1 }
            let words = String(decoding: b[from..<to], as: UTF8.self).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return (near == nil ? "… " : "") + words
        }

        /// `Priya Raman priya@harborfreight.example` as the index keeps it.
        static func name(_ sender: String) -> String {
            let parts = sender.split(separator: " ")
            guard parts.count > 1, parts.last?.contains("@") == true else { return sender }
            return parts.dropLast().joined(separator: " ")
        }
    }

    /// Reads with a connection of its own, so the lists on screen never wait for it. `each` returns false to end early.
    private func reading(_ sql: String, _ args: [String], _ each: (OpaquePointer?) -> Bool) throws {
        var reader: OpaquePointer?
        defer { sqlite3_close_v2(reader) }
        guard sqlite3_open_v2(path, &reader, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            throw IndexError.sqlite("open failed", code: reader.map { sqlite3_extended_errcode($0) } ?? SQLITE_CANTOPEN)
        }
        sqlite3_busy_timeout(reader, 1000)
        func failure() -> IndexError { .sqlite(String(cString: sqlite3_errmsg(reader)), code: sqlite3_extended_errcode(reader)) }
        var st: OpaquePointer?
        defer { sqlite3_finalize(st) }
        guard sqlite3_prepare_v2(reader, sql, -1, &st, nil) == SQLITE_OK else { throw failure() }
        for (i, a) in args.enumerated() { sqlite3_bind_text(st, Int32(i + 1), a, -1, Self.transient) }
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_DONE { return }
            guard rc == SQLITE_ROW else { throw failure() }
            if !each(st) { return }
        }
    }

    private static func bytes(_ st: OpaquePointer?, _ i: Int32) -> UnsafeBufferPointer<UInt8> {
        guard let text = sqlite3_column_text(st, i) else { return UnsafeBufferPointer(start: nil, count: 0) }
        return UnsafeBufferPointer(start: text, count: Int(sqlite3_column_bytes(st, i)))
    }

    static let rowColumns = "id,subject,snippet,last_date,last_from,last_from_email,participants,labels,unread,msg_count,has_attachment,origin"

    private func rows(_ sql: String, _ args: [Any]) throws -> [ThreadRow] {
        var out: [ThreadRow] = []
        try query(sql, args) { st in
            out.append(ThreadRow(
                id: Self.text(st, 0), subject: Self.text(st, 1), snippet: Self.text(st, 2),
                lastDate: Date(timeIntervalSince1970: sqlite3_column_double(st, 3)),
                lastFrom: Self.text(st, 4), lastFromEmail: Self.text(st, 5), participants: Self.text(st, 6),
                labelIds: Self.text(st, 7).split(separator: " ").map(String.init),
                unread: sqlite3_column_int(st, 8) != 0, messageCount: Int(sqlite3_column_int(st, 9)),
                hasAttachment: sqlite3_column_int(st, 10) != 0,
                origin: ThreadOrigin(rawValue: Self.text(st, 11)) ?? .sync))
        }
        return out
    }

    // MARK: SQLite plumbing

    private func locked<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil else { throw IndexError.closed }
        return try body()
    }

    private func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw IndexError.sqlite(msg, code: sqlite3_extended_errcode(db))
        }
    }

    private func failure() -> IndexError {
        .sqlite(String(cString: sqlite3_errmsg(db)), code: sqlite3_extended_errcode(db))
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func prepare(_ sql: String, _ args: [Any]) throws -> OpaquePointer? {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else {
            throw failure()
        }
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            switch a {
            case let s as String: sqlite3_bind_text(st, idx, s, -1, Self.transient)
            case let n as Int: sqlite3_bind_int64(st, idx, Int64(n))
            case let d as Double: sqlite3_bind_double(st, idx, d)
            default: sqlite3_bind_null(st, idx)
            }
        }
        return st
    }

    private func run(_ sql: String, _ args: [Any]) throws {
        let st = try prepare(sql, args)
        defer { sqlite3_finalize(st) }
        guard sqlite3_step(st) == SQLITE_DONE else { throw failure() }
    }

    private func query(_ sql: String, _ args: [Any], _ each: (OpaquePointer?) -> Void) throws {
        let st = try prepare(sql, args)
        defer { sqlite3_finalize(st) }
        while true {
            let rc = sqlite3_step(st)
            if rc == SQLITE_ROW { each(st); continue }
            if rc == SQLITE_DONE { break }
            throw failure()
        }
    }

    private func scalarInt(_ sql: String, _ args: [Any]) throws -> Int {
        var n = 0
        try query(sql, args) { n = Int(sqlite3_column_int64($0, 0)) }
        return n
    }

    private static func text(_ st: OpaquePointer?, _ i: Int32) -> String {
        sqlite3_column_text(st, i).map { String(cString: $0) } ?? ""
    }
}

/// A parsed local search (DESIGN.md §23.1).
public struct SearchQuery: Equatable, Sendable {
    public var terms: [String] = []
    public var from: [String] = []
    public var to: [String] = []
    public var subject: [String] = []
    public var labels: [String] = []
    public var hasAttachment = false
    public var unread = false
    public var before: Date?
    public var after: Date?

    public static func parse(_ text: String) -> SearchQuery {
        var q = SearchQuery()
        for token in tokenize(text) {
            let lower = token.lowercased()
            func value(_ prefix: String) -> String? {
                lower.hasPrefix(prefix) ? String(token.dropFirst(prefix.count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"")) : nil
            }
            if let v = value("from:"), !v.isEmpty { q.from.append(v) }
            else if let v = value("to:"), !v.isEmpty { q.to.append(v) }
            else if let v = value("subject:"), !v.isEmpty { q.subject.append(v) }
            else if let v = value("label:"), !v.isEmpty { q.labels.append(v) }
            else if lower == "has:attachment" { q.hasAttachment = true }
            else if lower == "is:unread" { q.unread = true }
            else if let v = value("before:"), let d = parseDate(v) { q.before = d }
            else if let v = value("after:"), let d = parseDate(v) { q.after = d }
            else { q.terms.append(token.trimmingCharacters(in: CharacterSet(charactersIn: "\""))) }
        }
        return q
    }

    /// What the results mark: the free words, and those asked for in the subject, sender or recipients.
    var marked: [String] {
        (terms.filter { !$0.hasPrefix("-") } + from + to + subject)
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"()")) }.filter { !$0.isEmpty }
    }

    /// Splits on spaces, keeping `"quoted phrases"` (also after an operator: `subject:"a b"`) together.
    static func tokenize(_ text: String) -> [String] {
        var out: [String] = []
        var cur = ""
        var quoted = false
        for ch in text {
            if ch == "\"" { quoted.toggle(); cur.append(ch); continue }
            if ch == " " && !quoted { if !cur.isEmpty { out.append(cur) }; cur = ""; continue }
            cur.append(ch)
        }
        if !cur.isEmpty { out.append(cur) }
        return out
    }

    /// `2026/12/10`, `2026-12-10`.
    static func parseDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["yyyy/MM/dd", "yyyy-MM-dd", "yyyy/M/d"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }

    /// The FTS5 expression: every term must match (prefix match on the last characters typed).
    public var ftsExpression: String {
        func phrase(_ s: String) -> String {
            let words = s.split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "@" && $0 != "." && $0 != "_" && $0 != "-" })
                .map { $0.replacingOccurrences(of: "\"", with: "") }
                .filter { !$0.isEmpty }
            return words.map { "\"\($0)\"*" }.joined(separator: " ")
        }
        var parts: [String] = []
        for t in terms { let p = phrase(t); if !p.isEmpty { parts.append(p) } }
        for f in from { let p = phrase(f); if !p.isEmpty { parts.append("sender : (\(p))") } }
        for t in to { let p = phrase(t); if !p.isEmpty { parts.append("recipients : (\(p))") } }
        for s in subject { let p = phrase(s); if !p.isEmpty { parts.append("subject : (\(p))") } }
        return parts.joined(separator: " AND ")
    }
}
