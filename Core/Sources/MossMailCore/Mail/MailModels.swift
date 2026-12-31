import CryptoKit
import Foundation

/// One address in a header, e.g. `Dave Smith <dave@example.com>`.
public struct EmailAddress: Codable, Hashable, Sendable {
    public var name: String?
    public var email: String

    public init(name: String?, email: String) {
        // A "name" that only repeats the address is no name.
        let trimmed = name?.trimmingCharacters(in: .whitespaces)
        self.name = trimmed?.isEmpty == true || trimmed?.lowercased() == email.lowercased() ? nil : trimmed
        self.email = email
    }

    /// The name if there is one, else the part of the address before `@`.
    /// The name when it is more than the address itself.
    var realName: String? {
        guard let name, !name.isEmpty, name.lowercased() != email.lowercased() else { return nil }
        return name
    }

    public var display: String {
        if let name = realName { return name }
        return String(email.split(separator: "@").first ?? Substring(email))
    }

    /// For headers: `"Name" <email>` or `email`.
    public var headerValue: String {
        guard let name = realName else { return email }
        let needsQuotes = name.contains(where: { ",;:<>@\"()[]\\".contains($0) })
        return needsQuotes ? "\"\(name.replacingOccurrences(of: "\"", with: "\\\""))\" <\(email)>" : "\(name) <\(email)>"
    }

    /// Parses an address list header (`To`, `Cc`, `From`). Commas inside quotes or angle brackets don't split.
    public static func parseList(_ header: String?) -> [EmailAddress] {
        guard let header, !header.isEmpty else { return [] }
        var items: [String] = []
        var current = ""
        var inQuotes = false
        var inAngle = false
        var escaped = false
        for ch in header {
            if escaped { current.append(ch); escaped = false; continue }
            switch ch {
            case "\\" where inQuotes: escaped = true; current.append(ch)
            case "\"": inQuotes.toggle(); current.append(ch)
            case "<" where !inQuotes: inAngle = true; current.append(ch)
            case ">" where !inQuotes: inAngle = false; current.append(ch)
            case ",", ";":
                if inQuotes || inAngle { current.append(ch) } else { items.append(current); current = "" }
            default: current.append(ch)
            }
        }
        items.append(current)
        return items.compactMap { parseOne($0) }
    }

    public static func parseOne(_ raw: String) -> EmailAddress? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let lt = s.lastIndex(of: "<"), let gt = s.lastIndex(of: ">"), lt < gt {
            let email = s[s.index(after: lt)..<gt].trimmingCharacters(in: .whitespaces)
            var name = s[..<lt].trimmingCharacters(in: .whitespaces)
            if name.hasPrefix("\"") && name.hasSuffix("\"") && name.count >= 2 {
                name = String(name.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"")
            }
            guard email.contains("@") else { return nil }
            return EmailAddress(name: name, email: email.lowercased())
        }
        // `email (Name)` or a bare address.
        let parts = s.split(separator: " ", maxSplits: 1)
        guard let first = parts.first, first.contains("@") else { return nil }
        var name: String?
        if parts.count == 2 {
            name = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "() "))
        }
        return EmailAddress(name: name, email: String(first).lowercased())
    }
}

/// An attachment of a stored message. The bytes are fetched when first opened or saved.
public struct StoredAttachment: Codable, Hashable, Sendable {
    public var partId: String
    public var attachmentId: String?
    public var filename: String
    public var mimeType: String
    public var size: Int
    /// Inline image referenced by `cid:` in the HTML body.
    public var contentId: String?
}

/// `messages/<id>.json`: one message, parsed from Gmail's `full` format.
public struct StoredMessage: Codable, Sendable, Identifiable {
    public var version = 1
    public var id: String
    public var threadId: String
    public var labelIds: [String]
    public var date: Date
    public var historyId: String?
    public var snippet: String
    public var from: EmailAddress?
    public var to: [EmailAddress]
    public var cc: [EmailAddress]
    public var bcc: [EmailAddress]
    public var replyTo: [EmailAddress]
    public var subject: String
    /// RFC 822 `Message-ID` (with angle brackets), for replies and for finding a sent copy.
    public var messageIdHeader: String?
    public var inReplyTo: String?
    public var references: String?
    public var listUnsubscribe: String?
    public var textBody: String?
    public var htmlBody: String?
    public var attachments: [StoredAttachment]
    public var sizeEstimate: Int?

    public var isUnread: Bool { labelIds.contains(Gmail.SystemLabel.unread) }
    public var isSent: Bool { labelIds.contains(Gmail.SystemLabel.sent) }
    public var isDraft: Bool { labelIds.contains(Gmail.SystemLabel.draft) }
}

/// Where a stored thread came from: the normal sync, or a download the user asked for from search results
/// (those stay out of the main list and are not re-synced unless something new arrives, DESIGN.md §23.1).
/// `filtered`: a row shown live from Gmail that a mail filter keeps off this Mac; never stored (§43.5).
public enum ThreadOrigin: String, Codable, Sendable { case sync, search, filtered }

/// `thread.json`: the thread's summary record. Messages are stored next to it.
public struct StoredThread: Codable, Sendable, Identifiable, Equatable {
    public var version = 1
    public var id: String
    public var historyId: String?
    public var subject: String
    public var snippet: String
    /// Message ids, oldest first.
    public var messageIds: [String]
    /// Union of the labels on all messages.
    public var labelIds: [String]
    public var participants: [EmailAddress]
    public var lastDate: Date
    public var lastFrom: EmailAddress?
    public var unread: Bool
    public var hasAttachment: Bool
    public var origin: ThreadOrigin
    public var updatedAt: Date

    public var messageCount: Int { messageIds.count }
    public var inInbox: Bool { labelIds.contains(Gmail.SystemLabel.inbox) }
    public func has(label id: String?) -> Bool { id.map(labelIds.contains) ?? false }
}

/// The account's colour, beside its name in the switcher, the send window and the results of a global search.
public enum AccountColor: String, Codable, CaseIterable, Sendable {
    case teal, purple, bronze, sky, olive, slate

    /// The first one that none of `used` has; all taken: the one used least.
    public static func free(_ used: [AccountColor]) -> AccountColor {
        allCases.first { !used.contains($0) } ?? allCases.min { a, b in used.filter { $0 == a }.count < used.filter { $0 == b }.count }!
    }
}

/// Mac notifications for an account's arriving mail (DESIGN.md §18). Each message notifies once, under the narrowest
/// option that is on: a reply in a tracked thread, a reply in any thread, any new email.
public struct AccountNotifications: Codable, Sendable, Equatable {
    public var trackedReplies = true
    /// A tracked reply's notification waits for its message summary (shown in it) or for the summary to fail; at most
    /// 20 minutes. Only while automatic message summaries are on.
    public var afterSummary = true
    public var threadReplies = false
    public var allMail = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        trackedReplies = try c.decodeIfPresent(Bool.self, forKey: .trackedReplies) ?? true
        afterSummary = try c.decodeIfPresent(Bool.self, forKey: .afterSummary) ?? true
        threadReplies = try c.decodeIfPresent(Bool.self, forKey: .threadReplies) ?? false
        allMail = try c.decodeIfPresent(Bool.self, forKey: .allMail) ?? false
    }
}


/// `account.json`.
public struct AccountRecord: Codable, Sendable, Equatable {
    public var version = 1
    public var id: String
    public var email: String
    public var displayName: String?
    /// Gmail's id of the label that marks tracked threads (found or created at sign-in). An app feature; the field
    /// names keep their first spelling so existing account.json files still load. Default `tracked` (with
    /// `tracked-done` / `tracked-cancelled`); renamed in Settings → Account.
    public var mossLabelId: String?
    public var mossLabelName: String
    /// The labels a finished tracked thread wears instead (DESIGN.md §23.2): Done and Cancelled swap the tracking
    /// label for these, so Gmail's own view (and the inbox tab) only has open threads under the tracking label.
    /// Created the first time a thread finishes. Missing names: the tracking label's name plus `-done` /
    /// `-cancelled`.
    public var doneLabelId: String?
    public var doneLabelName: String?
    public var cancelledLabelId: String?
    public var cancelledLabelName: String?
    /// Settings → Account → "Track sent emails": the send confirm starts with the tracking label attached, and
    /// mail sent from Gmail web or the phone is tracked when sync sees it. Missing (older files) means off.
    public var trackSent: Bool?
    /// The Google client this account signed in with; missing in older files, which were all workspace.
    public var clientKind: GoogleClientKind?
    public var createdAt: Date
    /// What the person calls it ("Work") and what it is for, so they and their agents tell accounts apart (DESIGN.md §5).
    /// Both are required; missing only until the setup, or the page after an update, has asked.
    public var name: String?
    public var description: String?
    public var color: AccountColor?
    public var notifications: AccountNotifications?
    /// Taken out of the app while its mail stayed on this Mac: not in the switcher, not for agents, not fetched.
    public var removedAt: Date?

    public var isRemoved: Bool { removedAt != nil }
    /// It has both the name and the description.
    public var isNamed: Bool {
        ![name, description].contains { ($0 ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
    /// For the window and for agents: the name, or the address while there is none.
    public var title: String { (name ?? "").isEmpty ? email : name! }
    public var notify: AccountNotifications { notifications ?? AccountNotifications() }

    public var googleClient: GoogleClientKind { clientKind ?? .workspace }

    public init(email: String, displayName: String? = nil, mossLabelId: String? = nil, mossLabelName: String = "tracked",
                createdAt: Date = Date()) {
        self.id = AccountRecord.id(for: email)
        self.email = email.lowercased()
        self.displayName = displayName
        self.mossLabelId = mossLabelId
        self.mossLabelName = mossLabelName
        self.createdAt = createdAt
    }

    public var doneName: String { doneLabelName ?? mossLabelName + "-done" }
    public var cancelledName: String { cancelledLabelName ?? mossLabelName + "-cancelled" }

    /// The tracking label and the two finished labels: a thread with any of them is tracked.
    public var trackingLabelIds: [String] { [mossLabelId, doneLabelId, cancelledLabelId].compactMap { $0 } }
    public var finishedLabelIds: [String] { [doneLabelId, cancelledLabelId].compactMap { $0 } }
    public func isTracked(_ labels: [String]) -> Bool { trackingLabelIds.contains(where: labels.contains) }
    /// The label a status wears: Done and Cancelled their own, every other status the tracking label.
    public func label(for status: TrackStatus?) -> String? {
        switch status {
        case .done?: return doneLabelId
        case .cancelled?: return cancelledLabelId
        default: return mossLabelId
        }
    }
    /// The finished status a label set says, when it has a finished label and not the tracking label.
    public func finishedStatus(_ labels: [String]) -> TrackStatus? {
        if let m = mossLabelId, labels.contains(m) { return nil }
        if let d = doneLabelId, labels.contains(d) { return .done }
        if let c = cancelledLabelId, labels.contains(c) { return .cancelled }
        return nil
    }

    /// Stable id: `a-` and the first 10 hex digits of SHA-256 of the lower-cased address (DESIGN.md §4).
    public static func id(for email: String) -> String {
        let digest = SHA256.hash(data: Data(email.lowercased().utf8))
        return "a-" + digest.prefix(5).map { String(format: "%02x", $0) }.joined()
    }
}

/// `sync.json`: where the sync engine is.
public struct SyncRecord: Codable, Sendable, Equatable {
    public var version = 1
    /// Gmail history id to continue from. Set when the first sync starts, so nothing during it is missed.
    public var historyId: String?
    public var firstSyncStartedAt: Date?
    /// Inbox and `moss` threads downloaded in full.
    public var priorityDone = false
    /// The 90-day backfill is complete.
    public var backfillDone = false
    /// Next page of the backfill listing, to resume after a restart.
    public var backfillPageToken: String?
    /// The backfill's search. It stays the same until the backfill is done: a page token belongs to one search.
    public var backfillQuery: String?
    public var lastSuccessAt: Date?
    public var lastFullListAt: Date?

    public init() {}

    public var firstSyncDone: Bool { priorityDone && backfillDone }
}
