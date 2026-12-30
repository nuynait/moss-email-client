import Foundation

/// Live previews of the mail that filters keep off this Mac (DESIGN.md §43.5): asked for the part of the list on
/// screen, newest first, and never stored.
extension SyncEngine {
    public struct FilteredPage: Sendable {
        public var rows: [ThreadRow]
        /// How far back this page reaches: everything between it and the start is known now.
        public var reaches: Date

        public init(rows: [ThreadRow], reaches: Date) {
            self.rows = rows
            self.reaches = reaches
        }
    }

    /// Filtered-out threads with mail between two dates (`until` nil: up to now), at most `size`.
    public func filteredPage(since: Date, until: Date?, size: Int = 25) async throws -> FilteredPage {
        guard let filter = filters.load().gmailQuery else { return FilteredPage(rows: [], reaches: since) }
        // Gmail's `after:` and `before:` take seconds; one second of overlap on each side loses nothing.
        var query = "\(filter) -in:inbox -in:chats after:\(Int(since.timeIntervalSince1970) - 1)"
        if let until { query += " before:\(Int(until.timeIntervalSince1970) + 1)" }
        let page = try await api.listThreads(query: query, labelIds: [], pageToken: nil, maxResults: size, priority: .user)
        let refs = page.threads ?? []
        let api = api, index = index, account = account.id
        /// The row, unless the thread is on this Mac already, and the date it was found by.
        typealias Found = (row: ThreadRow?, date: Date)
        let found = try await withThrowingTaskGroup(of: Found?.self) { group in
            var next = refs.makeIterator(), out: [Found] = []
            func add() {
                guard let ref = next.next() else { return }
                group.addTask {
                    if let stored = index.row(account: account, threadId: ref.id) { return (nil, stored.lastDate) }
                    do {
                        let t = try await api.thread(id: ref.id, format: .metadata, priority: .user)
                        guard let row = Self.row(ref, t) else { return nil }
                        let dates = (t.messages ?? []).map(\.date)
                        return (row, dates.filter { d in until.map { d <= $0 } ?? true }.max() ?? row.lastDate)
                    } catch GmailError.notFound { return nil }
                }
            }
            for _ in 0..<4 { add() }
            while let f = try await group.next() {
                if let f { out.append(f) }
                add()
            }
            return out
        }
        let rows = found.compactMap(\.row).sorted { $0.lastDate > $1.lastDate }
        guard page.nextPageToken != nil, let oldest = found.map(\.date).min() else { return FilteredPage(rows: rows, reaches: since) }
        // Always a step back, so asking again can't return the same page for ever.
        return FilteredPage(rows: rows, reaches: max(since, min(oldest, (until ?? Date()).addingTimeInterval(-1))))
    }

    /// A list row for a thread that isn't stored, from its headers.
    public static func row(_ ref: Gmail.ThreadRef, _ t: Gmail.Thread) -> ThreadRow? {
        let messages = (t.messages ?? []).map(MessageParser.parse).filter { !$0.isDraft }
        guard !messages.isEmpty else { return nil }
        let s = StoredThread.make(id: ref.id, historyId: nil, messages: messages, origin: .filtered, account: "")
        let snippet = ref.snippet.map { MessageParser.decodeEntities($0) } ?? s.snippet
        return ThreadRow(id: ref.id, subject: s.subject, snippet: snippet, lastDate: s.lastDate, lastFrom: s.lastFrom?.display ?? "",
                         lastFromEmail: s.lastFrom?.email ?? "", participants: s.participants.map(\.display).joined(separator: ", "),
                         labelIds: s.labelIds, unread: s.unread, messageCount: s.messageCount, hasAttachment: s.hasAttachment, origin: .filtered)
    }
}

/// Which stretches of time have been asked for, so the list asks for each only once.
public struct AskedDates: Sendable, Equatable {
    /// Newest first, not overlapping. `.distantFuture` as an upper end: up to the newest mail.
    private(set) var spans: [(from: Date, to: Date)] = []

    public init() {}

    public static func == (a: AskedDates, b: AskedDates) -> Bool {
        a.spans.count == b.spans.count && zip(a.spans, b.spans).allSatisfy { $0.from == $1.from && $0.to == $1.to }
    }

    public mutating func add(from: Date, to: Date) {
        guard from <= to else { return }
        var new = (from: from, to: to)
        spans.removeAll { s in
            guard s.from <= new.to, new.from <= s.to else { return false }
            new = (min(s.from, new.from), max(s.to, new.to))
            return true
        }
        spans.append(new)
        spans.sort { $0.to > $1.to }
    }

    /// The newest stretch between two dates that hasn't been asked for.
    public func gap(from: Date, to: Date) -> (from: Date, to: Date)? {
        var top = to
        for s in spans where s.from < top && s.to > from {
            if s.to < top { return (max(from, s.to), top) }
            top = s.from
            if top <= from { return nil }
        }
        return top > from ? (from, top) : nil
    }
}
