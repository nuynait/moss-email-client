import Foundation

/// People in the local copy (DESIGN.md §37): everyone who wrote to the person or whom the person wrote to, from the
/// stored messages' From / To / Cc. For agents that are told "add Andrew to the Cc".
public struct Contact: Equatable, Sendable {
    public var email: String
    /// The most used display name (empty when none was ever given).
    public var name: String
    /// Emails the person sent with this address in To or Cc.
    public var sentTo = 0
    /// Emails from this address.
    public var received = 0
    public var lastDate: Date = .distantPast
    public var threads = 0

    /// Writing to someone counts most; recent mail breaks ties.
    public var score: Double {
        let days = max(0, Date().timeIntervalSince(lastDate) / 86400)
        return Double(sentTo) * 3 + Double(received) + max(0, 30 - days / 12)
    }
}

public enum ContactBook {
    /// Every address in the messages except the person's own.
    public static func build(messages: [(thread: String, message: StoredMessage)], me: String) -> [Contact] {
        let me = me.lowercased()
        var byEmail: [String: Contact] = [:]
        var names: [String: [String: Int]] = [:]
        var threadsOf: [String: Set<String>] = [:]
        func note(_ a: EmailAddress, sent: Bool, date: Date, thread: String) {
            let key = a.email.lowercased()
            guard !key.isEmpty, key != me, key.contains("@") else { return }
            var c = byEmail[key] ?? Contact(email: key, name: "")
            if sent { c.sentTo += 1 } else { c.received += 1 }
            if date > c.lastDate { c.lastDate = date }
            byEmail[key] = c
            if let n = a.name, !n.isEmpty { names[key, default: [:]][n, default: 0] += 1 }
            threadsOf[key, default: []].insert(thread)
        }
        for (thread, m) in messages where !m.isDraft {
            let mine = m.isSent || m.from?.email.lowercased() == me
            if mine {
                for a in m.to + m.cc { note(a, sent: true, date: m.date, thread: thread) }
            } else if let f = m.from {
                note(f, sent: false, date: m.date, thread: thread)
            }
        }
        return byEmail.values.map { c in
            var c = c
            c.name = names[c.email]?.max { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }?.key ?? ""
            c.threads = threadsOf[c.email]?.count ?? 0
            return c
        }
    }

    /// Contacts matching every word of the query: a word matches the start of a word of the name, or any part of
    /// the address. Best first.
    public static func search(_ contacts: [Contact], query: String) -> [Contact] {
        let words = query.lowercased().split(whereSeparator: { $0 == " " || $0 == "," }).map(String.init)
        guard !words.isEmpty else { return contacts.sorted { $0.score > $1.score } }
        return contacts.filter { c in
            let nameWords = c.name.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            return words.allSatisfy { w in nameWords.contains { $0.hasPrefix(w) } || c.email.contains(w) }
        }
        .sorted { $0.score > $1.score }
    }
}
