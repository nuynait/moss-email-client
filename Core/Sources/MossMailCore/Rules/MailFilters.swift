import Foundation

/// One of the account's own Gmail filters that keeps mail out of the inbox (DESIGN.md §43.5). The app follows them:
/// mail a ticked filter matches is not downloaded.
public struct MailFilter: Codable, Sendable, Equatable, Identifiable {
    /// Gmail's id. Editing a filter in Gmail gives it a new one.
    public var id: String
    public var from: String?
    public var to: String?
    public var subject: String?
    /// "Has the words" and "Doesn't have", in Gmail's search language.
    public var query: String?
    public var negatedQuery: String?
    public var hasAttachment: Bool?
    /// "Size greater / smaller than", in bytes.
    public var size: Int?
    public var sizeIsLarger: Bool?
    /// The person's own labels it adds, by id and name.
    public var labelIds: [String]
    public var labelNames: [String]

    public init(id: String, from: String? = nil, to: String? = nil, subject: String? = nil, query: String? = nil,
                negatedQuery: String? = nil, hasAttachment: Bool? = nil, size: Int? = nil, sizeIsLarger: Bool? = nil,
                labelIds: [String] = [], labelNames: [String] = []) {
        self.id = id
        self.from = from
        self.to = to
        self.subject = subject
        self.query = query
        self.negatedQuery = negatedQuery
        self.hasAttachment = hasAttachment
        self.size = size
        self.sizeIsLarger = sizeIsLarger
        self.labelIds = labelIds
        self.labelNames = labelNames
    }

    /// Nil for a filter that leaves mail in the inbox: MOSS Mail downloads that mail as usual.
    public init?(_ g: Gmail.Filter, labels: [Gmail.Label]) {
        guard g.action?.removeLabelIds?.contains(Gmail.SystemLabel.inbox) == true, let c = g.criteria else { return nil }
        func text(_ s: String?) -> String? { s.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 } }
        let own = (g.action?.addLabelIds ?? []).compactMap { id in labels.first { $0.id == id && $0.type != "system" } }
        self.init(id: g.id, from: text(c.from), to: text(c.to), subject: text(c.subject), query: text(c.query),
                  negatedQuery: text(c.negatedQuery), hasAttachment: c.hasAttachment == true ? true : nil,
                  size: c.size.flatMap { $0 > 0 ? $0 : nil }, sizeIsLarger: c.sizeComparison.map { $0 == "larger" },
                  labelIds: own.map(\.id), labelNames: own.map(\.name))
        // Nothing we can read: never treat it as "matches everything".
        if searchTerms.isEmpty { return nil }
    }

    /// The same conditions, whatever its id and labels.
    func sameConditions(as o: MailFilter) -> Bool {
        from == o.from && to == o.to && subject == o.subject && query == o.query && negatedQuery == o.negatedQuery
            && hasAttachment == o.hasAttachment && size == o.size && sizeIsLarger == o.sizeIsLarger
    }

    // MARK: Gmail's search language

    private var searchTerms: [String] {
        var t: [String] = []
        if let from { t.append("from:(\(from))") }
        if let to { t.append("to:(\(to))") }
        if let subject { t.append("subject:(\(subject))") }
        if let query { t.append("(\(query))") }
        if let negatedQuery { t.append("-(\(negatedQuery))") }
        if hasAttachment == true { t.append("has:attachment") }
        if let size, let sizeIsLarger { t.append("\(sizeIsLarger ? "larger" : "smaller"):\(size)") }
        return t
    }

    /// The Gmail search that finds this filter's mail.
    public var gmailQuery: String { "(" + searchTerms.joined(separator: " ") + ")" }

    // MARK: words for people

    /// "from errors@example.com", "subject “Report for”": what the filter looks for.
    public var title: String {
        var parts: [String] = []
        if let from { parts.append("from \(from)") }
        if let to { parts.append("to \(to)") }
        if let subject { parts.append("subject “\(subject)”") }
        if let query { parts.append("with \(query)") }
        if let negatedQuery { parts.append("without \(negatedQuery)") }
        if hasAttachment == true { parts.append("with an attachment") }
        if let size, let sizeIsLarger {
            parts.append("\(sizeIsLarger ? "larger" : "smaller") than \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: matching a message here

    /// Whether a message matches, without asking Google. Nil when the conditions use something only Gmail can judge
    /// (words in the body, an operator, a size).
    public func matches(_ m: StoredMessage) -> Bool? {
        guard query == nil, negatedQuery == nil, size == nil else { return nil }
        // Gmail counts inline pictures its own way.
        if hasAttachment == true { return nil }
        func people(_ a: [EmailAddress]) -> [[String]] { a.map { Self.words(($0.name ?? "") + " " + $0.email) } }
        if let from {
            guard let e = FilterExpression.parse(from) else { return nil }
            if !e.matches(people([m.from].compactMap { $0 })) { return false }
        }
        if let to {
            guard let e = FilterExpression.parse(to) else { return nil }
            if !e.matches(people(m.to + m.cc + m.bcc)) { return false }
        }
        if let subject {
            guard let e = FilterExpression.parse(subject) else { return nil }
            if !e.matches([Self.words(m.subject)]) { return false }
        }
        return true
    }

    /// Lower-case words, split where Gmail splits them: at everything that is not a letter or a digit.
    static func words(_ s: String) -> [String] {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }
}

/// The part of Gmail's search language that people put in a filter's From, To and Subject fields: words, "phrases",
/// OR, minus, (groups) and {either of these}. Anything else can't be read here (`parse` returns nil).
indirect enum FilterExpression: Equatable {
    case phrase([String])
    case all([FilterExpression])
    case any([FilterExpression])
    case not(FilterExpression)

    /// `fields`: the words of each field that counts (each address, or the subject). A phrase must be inside one.
    func matches(_ fields: [[String]]) -> Bool {
        switch self {
        case .phrase(let p):
            guard !p.isEmpty else { return true }
            return fields.contains { f in
                guard f.count >= p.count else { return false }
                return (0...(f.count - p.count)).contains { Array(f[$0..<($0 + p.count)]) == p }
            }
        case .all(let e): return e.allSatisfy { $0.matches(fields) }
        case .any(let e): return e.contains { $0.matches(fields) }
        case .not(let e): return !e.matches(fields)
        }
    }

    static func parse(_ text: String) -> FilterExpression? {
        var p = Parser(rest: Array(text)[...])
        guard let e = p.list(until: nil), p.rest.isEmpty else { return nil }
        return e
    }

    private struct Parser {
        var rest: ArraySlice<Character>

        /// Terms up to `close`. OR binds tighter than the space between terms, as in Gmail.
        mutating func list(until close: Character?) -> FilterExpression? {
            var groups: [[FilterExpression]] = []
            var joinNext = false
            while true {
                while rest.first?.isWhitespace == true { rest.removeFirst() }
                guard let c = rest.first else { break }
                if c == ")" || c == "}" { break }
                if c == "|" { rest.removeFirst(); joinNext = true; continue }
                guard let t = term() else { return nil }
                if case .phrase(["\u{0}or"]) = t { joinNext = true; continue }
                if joinNext, !groups.isEmpty { groups[groups.count - 1].append(t) } else { groups.append([t]) }
                joinNext = false
            }
            if let close {
                guard rest.first == close else { return nil }
                rest.removeFirst()
                if close == "}" { return groups.isEmpty ? nil : .any(groups.flatMap { $0 }) }
            }
            guard !groups.isEmpty else { return nil }
            let e = groups.map { $0.count == 1 ? $0[0] : .any($0) }
            return e.count == 1 ? e[0] : .all(e)
        }

        mutating func term() -> FilterExpression? {
            guard let c = rest.first else { return nil }
            switch c {
            case "-":
                rest.removeFirst()
                guard let first = rest.first, !first.isWhitespace else { return term() }
                return term().map(FilterExpression.not)
            case "(": rest.removeFirst(); return list(until: ")")
            case "{": rest.removeFirst(); return list(until: "}")
            case "\"":
                rest.removeFirst()
                guard let end = rest.firstIndex(of: "\"") else { return nil }
                let p = MailFilter.words(String(rest[..<end]))
                rest = rest[(end + 1)...]
                return .phrase(p)
            default:
                var word = ""
                while let c = rest.first, !c.isWhitespace, !"(){}\"|".contains(c) { word.append(c); rest.removeFirst() }
                if word == "OR" { return .phrase(["\u{0}or"]) }
                if word == "AND" { return .phrase([]) }
                // An operator (`list:`), or a wildcard in the middle of a word.
                if word.contains(":") || word.dropFirst().contains("*") { return nil }
                return .phrase(MailFilter.words(word))
            }
        }
    }
}

/// `accounts/<id>/mail-filters.json`: Gmail's filters as last read, and the person's ticks.
public struct MailFilterSet: Codable, Sendable, Equatable {
    public var version = 1
    /// The one switch for all of them. Off: everything downloads; the ticks are kept.
    public var on = true
    public var filters: [MailFilter] = []
    /// The ones the person took the tick off. A filter is known again by its conditions after it was edited or made
    /// again in Gmail.
    public var unticked: [MailFilter] = []
    public var readAt: Date?

    public init(filters: [MailFilter] = []) { self.filters = filters }

    public func isTicked(_ f: MailFilter) -> Bool { !unticked.contains { $0.id == f.id || $0.sameConditions(as: f) } }

    /// The filters whose mail is left out now.
    public var active: [MailFilter] { on ? filters.filter(isTicked) : [] }

    public mutating func tick(_ id: String, _ ticked: Bool) {
        guard let f = filters.first(where: { $0.id == id }) else { return }
        unticked.removeAll { $0.id == f.id || $0.sameConditions(as: f) }
        if !ticked { unticked.append(f) }
    }

    /// What Gmail has now. Returns the new ones (they start ticked).
    @discardableResult
    public mutating func update(_ now: [MailFilter], at date: Date = Date()) -> [MailFilter] {
        let new = now.filter { f in !filters.contains { $0.id == f.id || $0.sameConditions(as: f) } }
        filters = now
        // A tick taken off a filter that is gone from Gmail is forgotten.
        unticked = unticked.compactMap { u in now.first { $0.id == u.id || $0.sameConditions(as: u) } }
        readAt = date
        return new
    }

    /// ` -(…) -(…)`: leaves the ticked filters' mail out of a Gmail search.
    public var gmailExclusions: String { active.map { "-" + $0.gmailQuery }.joined(separator: " ") }

    /// Finds exactly the mail that is left out: `{(…) (…)}` is "either of these".
    public var gmailQuery: String? {
        let a = active
        guard let first = a.first else { return nil }
        return a.count == 1 ? first.gmailQuery : "{" + a.map(\.gmailQuery).joined(separator: " ") + "}"
    }

    public enum Verdict: Equatable, Sendable {
        case matches(MailFilter)
        case no
        /// Only Gmail can say, for these filters.
        case ask([MailFilter])
    }

    /// Whether a ticked filter keeps this message out. Mail in the inbox, and mail the person sent, is always wanted.
    public func judge(_ m: StoredMessage) -> Verdict {
        let a = active
        guard !a.isEmpty, !m.labelIds.contains(Gmail.SystemLabel.inbox), !m.isSent else { return .no }
        if let f = byLabel(m.labelIds) { return .matches(f) }
        var unsure: [MailFilter] = []
        for f in a {
            switch f.matches(m) {
            case true?: return .matches(f)
            case nil: unsure.append(f)
            default: continue
            }
        }
        return unsure.isEmpty ? .no : .ask(unsure)
    }

    /// Mail that arrived outside the inbox with a filter's own label came through that filter. Only when no filter
    /// without a tick adds the same label.
    public func byLabel(_ labelIds: [String]) -> MailFilter? {
        guard !labelIds.contains(Gmail.SystemLabel.inbox), !labelIds.contains(Gmail.SystemLabel.sent) else { return nil }
        let a = active
        return a.first { f in
            !f.labelIds.isEmpty && f.labelIds.allSatisfy(labelIds.contains)
                && !filters.contains { o in !a.contains(o) && !o.labelIds.isEmpty && o.labelIds.contains(where: f.labelIds.contains) }
        }
    }
}

/// Reads and writes the filters file; changes are logged to `events.jsonl`.
public struct MailFilterStore: Sendable {
    public let folder: DataFolder
    public let accountId: String

    public init(folder: DataFolder, accountId: String) {
        self.folder = folder
        self.accountId = accountId
    }

    var path: String { folder.accountPath(accountId) + "/mail-filters.json" }

    public func load() -> MailFilterSet { folder.readJSON(MailFilterSet.self, at: path) ?? MailFilterSet() }

    @discardableResult
    public func change(by who: String, _ body: (inout MailFilterSet) -> Void) throws -> MailFilterSet {
        try folder.requireReady()
        var set = load()
        let before = set
        body(&set)
        guard set != before else { return set }
        try folder.writeJSON(set, to: path)
        if set.filters != before.filters || set.unticked != before.unticked || set.on != before.on {
            try EventLog(folder: folder).append(Event(type: "filters.changed", account: accountId, by: who,
                                                      fields: ["on": set.on ? "true" : "false", "filters": String(set.filters.count),
                                                               "ticked": String(set.active.count)]))
        }
        return set
    }
}
