import Foundation

/// Raised by every write (and every read of mail) when the data folder is not usable. Nothing is written anywhere
/// else instead (DESIGN.md §4).
public struct DataFolderUnavailable: Error, CustomStringConvertible {
    public let path: String
    public let problem: DataFolderProblem
    public var description: String { "data folder not found: \(path) (\(problem.summary))" }

    public init(path: String, problem: DataFolderProblem) {
        self.path = path
        self.problem = problem
    }
}

extension DataFolder {
    /// Throws unless the folder passes every check. Called before each write and each batch of reads.
    public func requireReady() throws {
        if case .unavailable(let path, let problem) = check() { throw DataFolderUnavailable(path: path, problem: problem) }
    }

    public func accountPath(_ accountId: String) -> String { path + "/accounts/" + accountId }

    /// Atomic write (temp file + rename) after the guard passes. Creates parent folders, only inside the data folder.
    public func write(_ data: Data, to file: String) throws {
        try requireReady()
        guard file.hasPrefix(path + "/") else { throw DataFolderUnavailable(path: file, problem: .notWritable) }
        let dir = (file as NSString).deletingLastPathComponent
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        try data.write(to: URL(fileURLWithPath: file), options: .atomic)
    }

    public func writeJSON<T: Encodable>(_ value: T, to file: String) throws {
        try write(try JSONCoding.encoder.encode(value), to: file)
    }

    public func readJSON<T: Decodable>(_ type: T.Type, at file: String) -> T? {
        guard let data = FileManager.default.contents(atPath: file) else { return nil }
        return try? JSONCoding.decoder.decode(type, from: data)
    }

    public func remove(_ item: String) throws {
        try requireReady()
        guard item.hasPrefix(path + "/") else { return }
        if FileManager.default.fileExists(atPath: item) { try FileManager.default.removeItem(atPath: item) }
    }
}

/// One line of `events.jsonl`.
public struct Event: Sendable, Equatable {
    public var at: Date
    public var type: String
    public var account: String?
    public var by: String?
    public var fields: [String: String]

    public init(at: Date = Date(), type: String, account: String? = nil, by: String? = nil, fields: [String: String] = [:]) {
        self.at = at
        self.type = type
        self.account = account
        self.by = by
        self.fields = fields
    }

    var json: [String: Any] {
        var d: [String: Any] = fields
        d["at"] = ISO8601DateFormatter().string(from: at)
        d["type"] = type
        if let account { d["account"] = account }
        if let by { d["by"] = by }
        return d
    }

    init?(json: [String: Any]) {
        guard let type = json["type"] as? String, let atString = json["at"] as? String,
              let at = ISO8601DateFormatter().date(from: atString) else { return nil }
        self.at = at
        self.type = type
        self.account = json["account"] as? String
        self.by = json["by"] as? String
        var f: [String: String] = [:]
        for (k, v) in json where !["at", "type", "account", "by"].contains(k) { f[k] = "\(v)" }
        self.fields = f
    }
}

/// The append-only event log (DESIGN.md §10). Appends are one `write` of a whole line with O_APPEND, so lines
/// from the app and the CLI don't interleave.
public struct EventLog: Sendable {
    public let folder: DataFolder
    public init(folder: DataFolder) { self.folder = folder }

    var path: String { folder.path + "/" + DataLayout.eventsFile }

    public func append(_ event: Event) throws {
        try folder.requireReady()
        var data = try JSONSerialization.data(withJSONObject: event.json, options: [.sortedKeys, .withoutEscapingSlashes])
        data.append(0x0A)
        let fd = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o644)
        guard fd >= 0 else { throw DataFolderUnavailable(path: path, problem: .notWritable) }
        defer { close(fd) }
        let written = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, $0.count) }
        guard written == data.count else { throw DataFolderUnavailable(path: path, problem: .notWritable) }
        Self.log(event)
    }

    /// The same step in the app's own log, by ids and counts only.
    private static func log(_ e: Event) {
        let known = ["draftId", "threadId", "sessionId", "rev", "version", "kind", "agent", "tool", "outcome", "on", "filters", "ticked"]
        let details = known.compactMap { k in e.fields[k].flatMap { $0.isEmpty ? nil : "\(k) \($0)" } }
        AppLog.info("event", ([e.type + (e.by.map { " by \($0)" } ?? "")] + details).joined(separator: " · "))
    }

    public func read(since: Date? = nil) -> [Event] {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap { line in
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  let e = Event(json: obj) else { return nil }
            if let since, e.at < since { return nil }
            return e
        }
    }
}

/// The mail files of one account (DESIGN.md §4 Layout). Every write goes through the data-folder guard.
public struct MailStore: Sendable {
    public let folder: DataFolder
    public let accountId: String

    public init(folder: DataFolder, accountId: String) {
        self.folder = folder
        self.accountId = accountId
    }

    public var root: String { folder.accountPath(accountId) }
    func threadDir(_ id: String) -> String { root + "/threads/" + id }

    // Account and sync state

    public func loadAccount() -> AccountRecord? { folder.readJSON(AccountRecord.self, at: root + "/account.json") }
    public func saveAccount(_ a: AccountRecord) throws { try folder.writeJSON(a, to: root + "/account.json") }
    public func loadSync() -> SyncRecord { folder.readJSON(SyncRecord.self, at: root + "/sync.json") ?? SyncRecord() }
    public func saveSync(_ s: SyncRecord) throws { try folder.writeJSON(s, to: root + "/sync.json") }

    // Threads and messages

    public func loadThread(_ id: String) -> StoredThread? { folder.readJSON(StoredThread.self, at: threadDir(id) + "/thread.json") }

    public func loadMessage(_ threadId: String, _ messageId: String) -> StoredMessage? {
        folder.readJSON(StoredMessage.self, at: threadDir(threadId) + "/messages/\(messageId).json")
    }

    public func loadMessages(of thread: StoredThread) -> [StoredMessage] {
        thread.messageIds.compactMap { loadMessage(thread.id, $0) }
    }

    /// Writes the messages, then the thread record (last, so a half-written thread is never listed).
    public func save(thread: StoredThread, messages: [StoredMessage]) throws {
        for m in messages { try folder.writeJSON(m, to: threadDir(thread.id) + "/messages/\(m.id).json") }
        try folder.writeJSON(thread, to: threadDir(thread.id) + "/thread.json")
    }

    public func saveThreadRecord(_ thread: StoredThread) throws {
        try folder.writeJSON(thread, to: threadDir(thread.id) + "/thread.json")
    }

    public func removeMessage(_ threadId: String, _ messageId: String) throws {
        try folder.remove(threadDir(threadId) + "/messages/\(messageId).json")
        try folder.remove(threadDir(threadId) + "/attachments/\(messageId)")
    }

    public func removeThread(_ id: String) throws { try folder.remove(threadDir(id)) }

    /// Every stored thread id (for rebuilding the index).
    public func allThreadIds() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: root + "/threads")) ?? []
    }

    // Attachments

    public func attachmentPath(_ threadId: String, _ messageId: String, _ attachment: StoredAttachment) -> String {
        let safe = attachment.filename.replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: ":", with: "_")
        return threadDir(threadId) + "/attachments/\(messageId)/\(attachment.partId)-\(safe)"
    }

    public func saveAttachment(_ data: Data, _ threadId: String, _ messageId: String, _ attachment: StoredAttachment) throws -> String {
        let p = attachmentPath(threadId, messageId, attachment)
        try folder.write(data, to: p)
        return p
    }
}
