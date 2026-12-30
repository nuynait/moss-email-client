import Foundation

/// The parts of the Gmail REST API's JSON the app reads (https://developers.google.com/workspace/gmail/api/reference/rest).
/// Only what is used is decoded; unknown fields are ignored.
public enum Gmail {
    public struct Profile: Codable, Sendable {
        public var emailAddress: String
        public var historyId: String
        public var messagesTotal: Int?
        public var threadsTotal: Int?
    }

    public struct Label: Codable, Sendable, Equatable {
        public var id: String
        public var name: String
        public var type: String?
    }

    public struct LabelList: Codable, Sendable { public var labels: [Label]? }

    /// A filter from the account's Gmail settings (`settings/filters`).
    public struct Filter: Codable, Sendable, Equatable {
        public struct Criteria: Codable, Sendable, Equatable {
            public var from: String?
            public var to: String?
            public var subject: String?
            public var query: String?
            public var negatedQuery: String?
            public var hasAttachment: Bool?
            public var size: Int?
            public var sizeComparison: String?
        }
        public struct Action: Codable, Sendable, Equatable {
            public var addLabelIds: [String]?
            public var removeLabelIds: [String]?
        }
        public var id: String
        public var criteria: Criteria?
        public var action: Action?
    }

    public struct FilterList: Codable, Sendable { public var filter: [Filter]? }

    public struct ThreadRef: Codable, Sendable, Equatable {
        public var id: String
        public var snippet: String?
        public var historyId: String?
    }

    public struct ThreadList: Codable, Sendable {
        public var threads: [ThreadRef]?
        public var nextPageToken: String?
        public var resultSizeEstimate: Int?
    }

    public struct MessageRef: Codable, Sendable, Equatable {
        public var id: String
        public var threadId: String
    }

    public struct MessageList: Codable, Sendable {
        public var messages: [MessageRef]?
        public var nextPageToken: String?
    }

    public struct Thread: Codable, Sendable {
        public var id: String
        public var historyId: String?
        public var messages: [Message]?
    }

    public struct Message: Codable, Sendable {
        public var id: String
        public var threadId: String
        public var labelIds: [String]?
        public var snippet: String?
        public var historyId: String?
        /// Milliseconds since 1970, as a string.
        public var internalDate: String?
        public var payload: Part?
        public var sizeEstimate: Int?
        /// Only with `format=raw`: the whole RFC 822 message, base64url.
        public var raw: String?

        public var date: Date {
            guard let ms = internalDate.flatMap(Double.init) else { return Date(timeIntervalSince1970: 0) }
            return Date(timeIntervalSince1970: ms / 1000)
        }
    }

    public struct Header: Codable, Sendable, Equatable {
        public var name: String
        public var value: String
    }

    public struct Body: Codable, Sendable {
        public var attachmentId: String?
        public var size: Int?
        /// base64url
        public var data: String?
    }

    public struct Part: Codable, Sendable {
        public var partId: String?
        public var mimeType: String?
        public var filename: String?
        public var headers: [Header]?
        public var body: Body?
        public var parts: [Part]?
    }

    public struct HistoryList: Codable, Sendable {
        public var history: [History]?
        public var nextPageToken: String?
        public var historyId: String?
    }

    public struct History: Codable, Sendable {
        public struct MessageChange: Codable, Sendable { public var message: Message }
        public struct LabelChange: Codable, Sendable {
            public var message: Message
            public var labelIds: [String]?
        }
        public var id: String
        public var messagesAdded: [MessageChange]?
        public var messagesDeleted: [MessageChange]?
        public var labelsAdded: [LabelChange]?
        public var labelsRemoved: [LabelChange]?
    }

    public struct Attachment: Codable, Sendable {
        public var size: Int?
        public var data: String?
    }

    /// Gmail's system label ids.
    public enum SystemLabel {
        public static let inbox = "INBOX"
        public static let sent = "SENT"
        public static let unread = "UNREAD"
        public static let draft = "DRAFT"
        public static let spam = "SPAM"
        public static let trash = "TRASH"
        public static let starred = "STARRED"
    }
}

extension Data {
    /// Decodes Gmail's base64url (no padding, `-` and `_`).
    public init?(base64URL: String) {
        var s = base64URL.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.count % 4 != 0 { s += "=" }
        self.init(base64Encoded: s, options: .ignoreUnknownCharacters)
    }

    public func base64URLEncodedString() -> String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
