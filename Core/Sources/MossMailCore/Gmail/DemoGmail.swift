#if DEBUG
import Foundation

/// A made-up Gmail for previews and hands-on tests: it answers from `demo-gmail.json` in a data folder made by
/// `demo-mailbox`, and never touches the network. Not in release builds.
public final class DemoGmail: GmailAPI, @unchecked Sendable {
    public struct File: Codable, Sendable {
        public var filters: [Gmail.Filter]
        public var labels: [Gmail.Label]
        public var messages: [Gmail.Message]
        public init(filters: [Gmail.Filter], labels: [Gmail.Label], messages: [Gmail.Message]) {
            self.filters = filters
            self.labels = labels
            self.messages = messages
        }
    }

    public static let fileName = "demo-gmail.json"
    let file: File
    let index: MailIndex
    let account: AccountRecord
    /// Seconds each answer takes, about what Gmail needs.
    public var delay: TimeInterval = 0.12
    /// Archiving and labels work, on this copy only (`-testChanges YES`). Sending never does.
    public var takesChanges = false

    public init?(folder: DataFolder, account: AccountRecord, index: MailIndex) {
        guard let data = FileManager.default.contents(atPath: folder.path + "/" + Self.fileName),
              let file = try? JSONDecoder().decode(File.self, from: data) else { return nil }
        self.file = file
        self.index = index
        self.account = account
    }

    private func pause() async throws { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }

    /// Enough of Gmail's search for the app's own questions: the filters, dates, the inbox, plain words and `from:`.
    private func found(_ m: Gmail.Message, by query: String) -> Bool {
        let s = MessageParser.parse(m)
        var rest = query
        var wanted: [Bool] = []
        for f in file.filters.compactMap({ MailFilter($0, labels: file.labels) }) {
            let hit = f.matches(s) ?? false
            if rest.contains("-" + f.gmailQuery) {
                if hit { return false }
                rest = rest.replacingOccurrences(of: "-" + f.gmailQuery, with: "")
            } else if rest.contains(f.gmailQuery) {
                wanted.append(hit)
                rest = rest.replacingOccurrences(of: f.gmailQuery, with: "")
            }
        }
        if !wanted.isEmpty, !wanted.contains(true) { return false }
        for word in rest.split(whereSeparator: { " (){}".contains($0) }).map({ $0.lowercased() }) {
            if word.hasPrefix("after:") { if s.date.timeIntervalSince1970 < Double(word.dropFirst(6)) ?? 0 { return false } }
            else if word.hasPrefix("before:") { if s.date.timeIntervalSince1970 >= Double(word.dropFirst(7)) ?? .infinity { return false } }
            else if word == "-in:inbox" { if s.labelIds.contains(Gmail.SystemLabel.inbox) { return false } }
            else if word.hasPrefix("from:") { if !(s.from?.email.contains(word.dropFirst(5)) ?? false) { return false } }
            else if word.hasPrefix("-") || word.contains(":") { continue }
            else if !(s.subject + " " + s.snippet + " " + (s.from?.display ?? "")).lowercased().contains(word) { return false }
        }
        return true
    }

    public func profile() async throws -> Gmail.Profile { throw GmailError.network("made-up Gmail") }
    public func labels() async throws -> [Gmail.Label] { file.labels }
    public func filters() async throws -> [Gmail.Filter] { try await pause(); return file.filters }
    public func createLabel(name: String) async throws -> Gmail.Label {
        guard takesChanges else { throw GmailError.readOnly }
        return try JSONDecoder().decode(Gmail.Label.self, from: JSONEncoder().encode(["id": "Label_test_" + name, "name": name]))
    }
    public func renameLabel(id: String, name: String) async throws -> Gmail.Label { throw GmailError.readOnly }

    public func listThreads(query: String?, labelIds: [String], pageToken: String?, maxResults: Int,
                            priority: RateBudget.Priority) async throws -> Gmail.ThreadList {
        try await pause()
        let q = query ?? ""
        var ids: [(id: String, date: Date, snippet: String?)] = []
        // A search in all of Gmail also finds what is on this Mac.
        if !q.contains("after:"), let rows = try? index.search(account: account.id, query: q.components(separatedBy: " -(")[0]
            .trimmingCharacters(in: CharacterSet(charactersIn: "()")), labelIds: [:]) {
            ids = rows.map { ($0.id, $0.lastDate, $0.snippet) }
        }
        for m in file.messages where found(m, by: q) && !ids.contains(where: { $0.id == m.threadId }) { ids.append((m.threadId, m.date, m.snippet)) }
        ids.sort { $0.date > $1.date }
        return Gmail.ThreadList(threads: ids.prefix(maxResults).map { Gmail.ThreadRef(id: $0.id, snippet: $0.snippet, historyId: nil) },
                                nextPageToken: ids.count > maxResults ? "more" : nil, resultSizeEstimate: ids.count)
    }

    public func listMessages(query: String, pageToken: String?) async throws -> Gmail.MessageList {
        try await pause()
        return Gmail.MessageList(messages: file.messages.filter { found($0, by: query) }.map { Gmail.MessageRef(id: $0.id, threadId: $0.threadId) },
                                 nextPageToken: nil)
    }

    public func thread(id: String, format: GmailFormat, priority: RateBudget.Priority) async throws -> Gmail.Thread {
        try await pause()
        let messages = file.messages.filter { $0.threadId == id }
        guard !messages.isEmpty else { throw GmailError.notFound }
        return Gmail.Thread(id: id, historyId: "1", messages: messages)
    }

    public func message(id: String, format: GmailFormat, priority: RateBudget.Priority) async throws -> Gmail.Message {
        guard let m = file.messages.first(where: { $0.id == id }) else { throw GmailError.notFound }
        return m
    }

    public func history(startHistoryId: String, pageToken: String?) async throws -> Gmail.HistoryList { throw GmailError.network("made-up Gmail") }
    public func modifyThread(id: String, add: [String], remove: [String]) async throws {
        guard takesChanges else { throw GmailError.readOnly }
        try await pause()
    }
    public func attachment(messageId: String, attachmentId: String) async throws -> Data { throw GmailError.notFound }
    public func send(raw: Data, threadId: String?) async throws -> Gmail.MessageRef { throw GmailError.readOnly }
}
#endif
