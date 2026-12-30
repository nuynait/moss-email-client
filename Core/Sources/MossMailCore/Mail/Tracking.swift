import Foundation

/// The status of a tracked thread (DESIGN.md §26). Untracked threads have none.
public enum TrackStatus: String, Codable, Sendable, CaseIterable {
    case waiting
    case followUp = "follow-up"
    case newResponse = "new-response"
    /// "Needs a reply": a response the person has read (or pinned with `p`). Ends when they send an email in the
    /// thread, or defer it.
    case replyOwed = "reply-owed"
    /// Finished (user rule 2026-12-10): set only by the person (`t`, or choosing on archive), never changed by the
    /// rules. The thread keeps its moss label and this status as history.
    case done
    case cancelled

    public var isFinished: Bool { self == .done || self == .cancelled }
    /// The statuses the rules move between (and `t` offers with 1–4).
    public static let active: [TrackStatus] = [.waiting, .followUp, .newResponse, .replyOwed]
    public static let finished: [TrackStatus] = [.done, .cancelled]

    /// Records written before 2026-12-10 had a separate "needs-reply"; it is this status now.
    public init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let s = TrackStatus(rawValue: raw == "needs-reply" ? "reply-owed" : raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "unknown status \(raw)"))
        }
        self = s
    }

    public var title: String {
        switch self {
        case .waiting: return "Waiting for a reply"
        case .followUp: return "No reply yet · needs follow-up"
        case .newResponse: return "New response"
        case .replyOwed: return "Needs a reply"
        case .done: return "Done"
        case .cancelled: return "Cancelled"
        }
    }

    public var tag: String {
        switch self {
        case .waiting: return "WAITING FOR A REPLY"
        case .followUp: return "NO REPLY · FOLLOW UP"
        case .newResponse: return "NEW RESPONSE"
        case .replyOwed: return "NEEDS A REPLY"
        case .done: return "DONE"
        case .cancelled: return "CANCELLED"
        }
    }
}

/// `threads/<id>/tracking.json`: what the person decided about a tracked thread. The status itself is worked out
/// from the messages each time (`TrackingRules`); this only holds a status set by hand and the last defer.
public struct TrackingRecord: Codable, Equatable, Sendable {
    public var version = 1
    public var threadId: String
    /// Set by hand with `t`; stays until Auto is picked or the thread is deferred.
    public var manual: TrackStatus?
    /// When the person deferred, and until when. Messages up to `deferredAt` need no answer.
    public var deferredAt: Date?
    public var deferredUntil: Date?
    /// `p`: Needs a reply, pinned at this time (on an unread response or a waiting thread). Covers the messages up
    /// to then; ends by itself when the person sends an email after it.
    public var replyOwedAt: Date?
    /// The last notification posted for this thread (status and the message or time it was about), so each is
    /// posted once.
    public var notified: String?
    /// The last message from someone else a notification was posted for (`incoming:<message id>`), apart from
    /// `notified` so a follow-up notice doesn't make an old reply notify again.
    public var notifiedIncoming: String?
    public var updatedAt: Date
    public var updatedBy: String

    public init(threadId: String, manual: TrackStatus? = nil, deferredAt: Date? = nil, deferredUntil: Date? = nil,
                notified: String? = nil, updatedAt: Date = Date(), updatedBy: String = "app") {
        self.threadId = threadId
        self.manual = manual
        self.deferredAt = deferredAt
        self.deferredUntil = deferredUntil
        self.notified = notified
        self.updatedAt = updatedAt
        self.updatedBy = updatedBy
    }
}

/// What the rules need from a thread's messages.
public struct TrackingFacts: Equatable, Sendable {
    /// The person's newest email in the thread.
    public var lastOutbound: Date?
    /// The newest message from someone else after `lastOutbound` (any, when the person never wrote).
    public var newestInbound: Date?
    public var newestInboundFrom: String?
    public var newestInboundId: String?
    /// The thread's newest message, whoever wrote it (what a summary has to cover).
    public var newestMessageId: String?
    /// Every message from someone else, oldest first (automatic message summaries pick the new ones).
    public var fromOthers: [MessageStamp] = []

    public struct MessageStamp: Equatable, Sendable {
        public var id: String
        public var date: Date
    }

    public init(lastOutbound: Date? = nil, newestInbound: Date? = nil, newestInboundFrom: String? = nil,
                newestInboundId: String? = nil) {
        self.lastOutbound = lastOutbound
        self.newestInbound = newestInbound
        self.newestInboundFrom = newestInboundFrom
        self.newestInboundId = newestInboundId
    }

    /// From the messages, oldest first. A message is the person's when Gmail marks it sent or it is from `me`.
    public init(messages: [StoredMessage], me: String) {
        let me = me.lowercased()
        func mine(_ m: StoredMessage) -> Bool { m.isSent || m.from?.email.lowercased() == me }
        let real = messages.filter { !$0.isDraft }.sorted { $0.date < $1.date }
        newestMessageId = real.last?.id
        fromOthers = real.filter { !mine($0) }.map { MessageStamp(id: $0.id, date: $0.date) }
        let lastOut = real.last(where: mine)
        self.lastOutbound = lastOut?.date
        let inbound = real.filter { !mine($0) && (lastOut == nil || $0.date > lastOut!.date) }
        if let n = inbound.last {
            newestInbound = n.date
            newestInboundFrom = n.from?.display
            newestInboundId = n.id
        }
    }
}

/// A tracked thread's status now, with what the list and thread view say about it.
public struct TrackingState: Equatable, Sendable {
    public var status: TrackStatus
    /// What the rules say (shown in the picker as Auto, and used again once Auto is picked).
    public var auto: TrackStatus
    public var setByHand: Bool
    /// Reply owed (`p`): since when; the status ends when the person sends an email.
    public var replyOwedSince: Date?
    /// When a waiting thread needs a follow-up (or since when it has needed one).
    public var followUpAt: Date?
    public var lastOutbound: Date?
    /// The response the status is about (new response / needs a reply).
    public var responseAt: Date?
    public var responseFrom: String?
    public var responseId: String?
    /// The defer time while it decides the follow-up time.
    public var deferredUntil: Date?
    /// When the person last changed the record (when a finished status was set).
    public var setAt: Date?
}

public enum TrackingRules {
    public static func state(facts: TrackingFacts, unread: Bool, record: TrackingRecord?,
                             window: AppSettings.ReplyWindow, now: Date = Date(),
                             calendar: Calendar = .current) -> TrackingState {
        var s = TrackingState(status: .waiting, auto: .waiting, setByHand: false, replyOwedSince: nil,
                              lastOutbound: facts.lastOutbound)
        let deferredAt = record?.deferredAt
        if let inbound = facts.newestInbound, !(deferredAt.map { $0 >= inbound } ?? false) {
            s.auto = unread ? .newResponse : .replyOwed
            s.responseAt = inbound
            s.responseFrom = facts.newestInboundFrom
            s.responseId = facts.newestInboundId
        } else {
            // A defer made after the person's last email decides the follow-up time; otherwise the reply window.
            if let at = deferredAt, let until = record?.deferredUntil, at >= (facts.lastOutbound ?? .distantPast) {
                s.followUpAt = until
                s.deferredUntil = until
            } else if let out = facts.lastOutbound {
                s.followUpAt = followUpTime(after: out, window: window, calendar: calendar)
            }
            s.auto = (s.followUpAt.map { now >= $0 } ?? false) ? .followUp : .waiting
        }
        s.status = s.auto
        // A `p` pin holds until the person's next email; a response newer than the pin is still a new response.
        if let owed = record?.replyOwedAt, !(facts.lastOutbound.map { $0 > owed } ?? false),
           !(s.auto == .newResponse && (s.responseAt.map { $0 > owed } ?? false)) {
            s.status = .replyOwed
            s.replyOwedSince = owed
        }
        if let manual = record?.manual {
            s.status = manual
            s.setByHand = true
            s.setAt = record?.updatedAt
        }
        return s
    }

    /// Last email + the reply window; the next business day keeps the time of day and skips Saturday and Sunday.
    public static func followUpTime(after sent: Date, window: AppSettings.ReplyWindow, calendar: Calendar = .current) -> Date {
        switch window {
        case .hours(let h):
            return sent.addingTimeInterval(TimeInterval(h) * 3600)
        case .nextBusinessDay:
            var d = calendar.date(byAdding: .day, value: 1, to: sent) ?? sent
            while calendar.isDateInWeekend(d) { d = calendar.date(byAdding: .day, value: 1, to: d) ?? d }
            return d
        }
    }
}

/// The defer picker's presets and typed dates (DESIGN.md §26): `3d`, `2w`, `5h`, `tomorrow`, `fri`, `dec 18`,
/// `18 dec`, `12/18`, each optionally followed by a time (`15:00`, `3pm`). Dates without a time mean 9:00.
public enum DeferDates {
    public struct Preset: Equatable, Sendable {
        public var label: String
        public var date: Date
    }

    public static func presets(now: Date = Date(), calendar: Calendar = .current) -> [Preset] {
        func at9(_ days: Int) -> Date { nine(calendar.date(byAdding: .day, value: days, to: now) ?? now, calendar) }
        var monday = calendar.date(byAdding: .day, value: 1, to: now) ?? now
        while calendar.component(.weekday, from: monday) != 2 { monday = calendar.date(byAdding: .day, value: 1, to: monday) ?? monday }
        return [Preset(label: "Tomorrow", date: at9(1)),
                Preset(label: "In 2 days", date: at9(2)),
                Preset(label: "Next Monday", date: nine(monday, calendar)),
                Preset(label: "In a week", date: at9(7))]
    }

    static func nine(_ d: Date, _ calendar: Calendar) -> Date {
        calendar.date(bySettingHour: 9, minute: 0, second: 0, of: d) ?? d
    }

    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let weekdays = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    /// A future date for the typed text, or nil.
    public static func parse(_ text: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        var words = text.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard !words.isEmpty else { return nil }
        var time: (Int, Int)?
        if let last = words.last, words.count > 1 || last.contains(":") || last.hasSuffix("am") || last.hasSuffix("pm"),
           let t = parseTime(last) {
            time = t
            words.removeLast()
        }
        guard !words.isEmpty else {
            // A time alone: today if still ahead, else tomorrow.
            guard let t = time, var d = calendar.date(bySettingHour: t.0, minute: t.1, second: 0, of: now) else { return nil }
            if d <= now { d = calendar.date(byAdding: .day, value: 1, to: d) ?? d }
            return d
        }
        let w = words.joined(separator: " ")
        var day: Date?
        // 3d, 2w, 5h
        if let unit = w.last, let n = Int(w.dropLast()), n > 0, words.count == 1 {
            switch unit {
            case "h": return now.addingTimeInterval(TimeInterval(n) * 3600)
            case "d": day = calendar.date(byAdding: .day, value: n, to: now)
            case "w": day = calendar.date(byAdding: .day, value: 7 * n, to: now)
            default: break
            }
        }
        if day == nil, w == "tomorrow" || w == "tmr" { day = calendar.date(byAdding: .day, value: 1, to: now) }
        if day == nil, words.count == 1, let i = weekdays.firstIndex(where: { w.hasPrefix($0) }) {
            var d = calendar.date(byAdding: .day, value: 1, to: now) ?? now
            while calendar.component(.weekday, from: d) != i + 1 { d = calendar.date(byAdding: .day, value: 1, to: d) ?? d }
            day = d
        }
        if day == nil { day = monthDay(words, now: now, calendar: calendar) }
        guard let found = day else { return nil }
        let t = time ?? (9, 0)
        guard let result = calendar.date(bySettingHour: t.0, minute: t.1, second: 0, of: found), result > now else { return nil }
        return result
    }

    private static func parseTime(_ s: String) -> (Int, Int)? {
        var t = s
        var add = 0
        if t.hasSuffix("am") { t.removeLast(2) } else if t.hasSuffix("pm") { t.removeLast(2); add = 12 }
        let parts = t.split(separator: ":").map { Int($0) }
        guard let h = parts.first ?? nil, parts.count <= 2, parts.allSatisfy({ $0 != nil }) else { return nil }
        let m = parts.count == 2 ? parts[1]! : 0
        guard s.contains(":") || add > 0 || s.hasSuffix("am") else { return nil }
        let hour = (h == 12 && add == 12) ? 12 : (h == 12 && s.hasSuffix("am") ? 0 : h + add)
        guard (0..<24).contains(hour), (0..<60).contains(m) else { return nil }
        return (hour, m)
    }

    /// `dec 18`, `18 dec`, `december 18`, `12/18`; this year, or next year once the date has passed.
    private static func monthDay(_ words: [String], now: Date, calendar: Calendar) -> Date? {
        var month: Int?, dayNum: Int?
        if words.count == 1, words[0].contains("/") {
            let p = words[0].split(separator: "/").compactMap { Int($0) }
            guard p.count == 2 else { return nil }
            month = p[0]; dayNum = p[1]
        } else if words.count == 2 {
            for w in words {
                if let n = Int(w) { dayNum = n } else if let i = months.firstIndex(where: { w.hasPrefix($0) }) { month = i + 1 }
            }
        }
        guard let mo = month, let dn = dayNum, (1...12).contains(mo), (1...31).contains(dn) else { return nil }
        let year = calendar.component(.year, from: now)
        for y in [year, year + 1] {
            if let d = calendar.date(from: DateComponents(year: y, month: mo, day: dn, hour: 23, minute: 59)),
               calendar.component(.day, from: d) == dn, d > now {
                return d
            }
        }
        return nil
    }
}

/// `threads/<id>/summary.json`: an agent-written summary of the thread (DESIGN.md §14, §26).
public struct ThreadSummary: Codable, Equatable, Sendable {
    public var version = 1
    public var threadId: String
    /// At most ~90 characters, written short by the agent.
    public var headline: String
    public var full: String
    /// The newest message the summary covers.
    public var coversMessageId: String
    /// That message's date: a thread with newer mail shows the summary as "before the latest message".
    public var coversDate: Date?
    public var sessionId: String?
    public var agent: String?
    public var model: String?
    public var createdAt: Date

    public init(threadId: String, headline: String, full: String, coversMessageId: String, coversDate: Date? = nil,
                sessionId: String? = nil,
                agent: String? = nil, model: String? = nil, createdAt: Date = Date()) {
        self.threadId = threadId
        self.headline = headline
        self.full = full
        self.coversMessageId = coversMessageId
        self.coversDate = coversDate
        self.sessionId = sessionId
        self.agent = agent
        self.model = model
        self.createdAt = createdAt
    }

    /// The agent's file: `{"headline": "...", "full": "..."}`. Nil when it isn't valid (yet).
    public static func parseAgentFile(_ data: Data) -> (headline: String, full: String)? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let h = (obj["headline"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty,
              let f = (obj["full"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !f.isEmpty else { return nil }
        let headline = h.count > 120 ? String(h.prefix(119)) + "…" : h
        return (headline.replacingOccurrences(of: "\n", with: " "), f)
    }
}

extension MailStore {
    public func loadTracking(_ threadId: String) -> TrackingRecord? {
        folder.readJSON(TrackingRecord.self, at: threadDir(threadId) + "/tracking.json")
    }

    public func saveTracking(_ record: TrackingRecord) throws {
        try folder.writeJSON(record, to: threadDir(record.threadId) + "/tracking.json")
    }

    public func removeTracking(_ threadId: String) {
        try? FileManager.default.removeItem(atPath: threadDir(threadId) + "/tracking.json")
    }

    public func loadSummary(_ threadId: String) -> ThreadSummary? {
        folder.readJSON(ThreadSummary.self, at: threadDir(threadId) + "/summary.json")
    }

    public func saveSummary(_ summary: ThreadSummary) throws {
        try folder.writeJSON(summary, to: threadDir(summary.threadId) + "/summary.json")
    }

    /// One thread's message summaries, by message id (DESIGN.md §34).
    public func loadMessageSummaries(_ threadId: String) -> [String: MessageSummary] {
        folder.readJSON([String: MessageSummary].self, at: threadDir(threadId) + "/message-summaries.json") ?? [:]
    }

    public func saveMessageSummary(_ summary: MessageSummary) throws {
        var all = loadMessageSummaries(summary.threadId)
        all[summary.messageId] = summary
        try folder.writeJSON(all, to: threadDir(summary.threadId) + "/message-summaries.json")
    }
}

/// An agent-written summary of one message (DESIGN.md §34): what that email says, by the topic's own session.
public struct MessageSummary: Codable, Equatable, Sendable {
    public var version = 1
    public var threadId: String
    public var messageId: String
    /// One line for the message's row in the thread view.
    public var headline: String
    /// A short paragraph shown when the row is selected and on top of the open message.
    public var full: String
    /// Written without being asked (a new message in a tracked topic).
    public var automatic: Bool
    public var sessionId: String?
    public var agent: String?
    public var model: String?
    public var createdAt: Date

    public init(threadId: String, messageId: String, headline: String, full: String, automatic: Bool,
                sessionId: String?, agent: String?, model: String?, createdAt: Date = Date()) {
        self.threadId = threadId
        self.messageId = messageId
        self.headline = headline
        self.full = full
        self.automatic = automatic
        self.sessionId = sessionId
        self.agent = agent
        self.model = model
        self.createdAt = createdAt
    }
}
