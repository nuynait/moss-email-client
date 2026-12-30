import Foundation

public protocol AccessTokenProvider: Sendable {
    /// A valid access token; `forceRefresh` after a 401.
    func accessToken(forceRefresh: Bool) async throws -> String
}

public enum GmailError: Error, Equatable, CustomStringConvertible {
    case unauthorized(String)
    case notFound
    case rateLimited(String)
    case dailySendLimit
    /// The client's Cloud project has the Gmail API switched off.
    case apiDisabled
    case http(Int, String)
    case network(String)
    /// The client was made read-only (development with another app's token): writes are refused.
    case readOnly

    public var description: String {
        switch self {
        case .unauthorized(let s): return "Google sign-in expired or was revoked (\(s))"
        case .notFound: return "not found in Gmail"
        case .rateLimited(let s): return "Gmail rate limited (\(s))"
        case .dailySendLimit: return "Gmail sending limit reached"
        case .apiDisabled: return "The Gmail API is off in your Google Cloud project. Turn it on, wait a minute, then try again."
        case .http(let code, let s): return "Gmail error \(code): \(s)"
        case .network(let s): return "no network (\(s))"
        case .readOnly: return "read-only Gmail client"
        }
    }

    /// Worth retrying later without the user doing anything.
    public var isTransient: Bool {
        switch self {
        case .rateLimited, .network: return true
        case .http(let code, _): return code >= 500
        default: return false
        }
    }
}

public enum GmailFormat: String, Sendable { case full, metadata, minimal, raw }

/// Everything the app asks Gmail for. A protocol so the sync engine can be tested against a fake.
public protocol GmailAPI: Sendable {
    func profile() async throws -> Gmail.Profile
    func labels() async throws -> [Gmail.Label]
    /// The account's Gmail filters (read only; the app never changes them).
    func filters() async throws -> [Gmail.Filter]
    func createLabel(name: String) async throws -> Gmail.Label
    /// Renames a label; every message keeps it (same id).
    func renameLabel(id: String, name: String) async throws -> Gmail.Label
    func listThreads(query: String?, labelIds: [String], pageToken: String?, maxResults: Int,
                     priority: RateBudget.Priority) async throws -> Gmail.ThreadList
    /// Ids of the messages a search finds, up to 500 a page.
    func listMessages(query: String, pageToken: String?) async throws -> Gmail.MessageList
    func thread(id: String, format: GmailFormat, priority: RateBudget.Priority) async throws -> Gmail.Thread
    func message(id: String, format: GmailFormat, priority: RateBudget.Priority) async throws -> Gmail.Message
    func history(startHistoryId: String, pageToken: String?) async throws -> Gmail.HistoryList
    func modifyThread(id: String, add: [String], remove: [String]) async throws
    func attachment(messageId: String, attachmentId: String) async throws -> Data
    func send(raw: Data, threadId: String?) async throws -> Gmail.MessageRef
}

/// The Gmail REST API over URLSession, through the rate budget.
public final class LiveGmailClient: GmailAPI, @unchecked Sendable {
    let tokens: AccessTokenProvider
    public let budget: RateBudget
    public let requests = RequestLog()
    let readOnly: Bool
    let session: URLSession
    static let base = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/")!

    public init(tokens: AccessTokenProvider, budget: RateBudget, readOnly: Bool = false) {
        self.tokens = tokens
        self.budget = budget
        self.readOnly = readOnly
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 120
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 4
        self.session = URLSession(configuration: config)
    }

    public func profile() async throws -> Gmail.Profile {
        try await get("profile", cost: RateBudget.Cost.profile, priority: .user)
    }

    public func labels() async throws -> [Gmail.Label] {
        let list: Gmail.LabelList = try await get("labels", cost: RateBudget.Cost.labelsList, priority: .user)
        return list.labels ?? []
    }

    public func filters() async throws -> [Gmail.Filter] {
        let list: Gmail.FilterList = try await get("settings/filters", cost: RateBudget.Cost.labelsList, priority: .background)
        return list.filter ?? []
    }

    public func createLabel(name: String) async throws -> Gmail.Label {
        guard !readOnly else { throw GmailError.readOnly }
        let body = ["name": name, "labelListVisibility": "labelShow", "messageListVisibility": "show"]
        return try await send("labels", method: "POST", json: body, cost: RateBudget.Cost.labelsCreate, priority: .user)
    }

    public func renameLabel(id: String, name: String) async throws -> Gmail.Label {
        guard !readOnly else { throw GmailError.readOnly }
        return try await send("labels/\(id)", method: "PATCH", json: ["name": name], cost: RateBudget.Cost.labelsCreate, priority: .user)
    }

    public func listThreads(query: String?, labelIds: [String], pageToken: String?, maxResults: Int,
                            priority: RateBudget.Priority) async throws -> Gmail.ThreadList {
        var items = [URLQueryItem(name: "maxResults", value: String(maxResults))]
        if let query, !query.isEmpty { items.append(URLQueryItem(name: "q", value: query)) }
        for l in labelIds { items.append(URLQueryItem(name: "labelIds", value: l)) }
        if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        return try await get("threads", query: items, cost: RateBudget.Cost.threadsList, priority: priority)
    }

    public func listMessages(query: String, pageToken: String?) async throws -> Gmail.MessageList {
        var items = [URLQueryItem(name: "maxResults", value: "500"), URLQueryItem(name: "q", value: query)]
        if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        return try await get("messages", query: items, cost: RateBudget.Cost.messagesList, priority: .background)
    }

    public func thread(id: String, format: GmailFormat, priority: RateBudget.Priority) async throws -> Gmail.Thread {
        var items = [URLQueryItem(name: "format", value: format.rawValue)]
        if format == .metadata { items += Self.metadataHeaders }
        let cost = format == .full ? RateBudget.Cost.threadFull : RateBudget.Cost.threadMetadata
        return try await get("threads/\(id)", query: items, cost: cost, priority: priority)
    }

    public func message(id: String, format: GmailFormat, priority: RateBudget.Priority) async throws -> Gmail.Message {
        var items = [URLQueryItem(name: "format", value: format.rawValue)]
        if format == .metadata { items += Self.metadataHeaders }
        let cost = format == .metadata || format == .minimal ? RateBudget.Cost.messageMetadata : RateBudget.Cost.messageFull
        return try await get("messages/\(id)", query: items, cost: cost, priority: priority)
    }

    static let metadataHeaders = ["From", "To", "Cc", "Subject", "Date", "Message-ID"].map { URLQueryItem(name: "metadataHeaders", value: $0) }

    public func history(startHistoryId: String, pageToken: String?) async throws -> Gmail.HistoryList {
        var items = [URLQueryItem(name: "startHistoryId", value: startHistoryId),
                     URLQueryItem(name: "maxResults", value: "500")]
        for t in ["messageAdded", "messageDeleted", "labelAdded", "labelRemoved"] {
            items.append(URLQueryItem(name: "historyTypes", value: t))
        }
        if let pageToken { items.append(URLQueryItem(name: "pageToken", value: pageToken)) }
        return try await get("history", query: items, cost: RateBudget.Cost.historyList, priority: .background)
    }

    public func modifyThread(id: String, add: [String], remove: [String]) async throws {
        guard !readOnly else { throw GmailError.readOnly }
        let _: Gmail.ThreadRef = try await send("threads/\(id)/modify", method: "POST",
                                                json: ["addLabelIds": add, "removeLabelIds": remove],
                                                cost: RateBudget.Cost.threadsModify, priority: .user)
    }

    public func attachment(messageId: String, attachmentId: String) async throws -> Data {
        let a: Gmail.Attachment = try await get("messages/\(messageId)/attachments/\(attachmentId)",
                                                cost: RateBudget.Cost.attachment, priority: .user)
        guard let data = a.data.flatMap(Data.init(base64URL:)) else { throw GmailError.http(200, "empty attachment") }
        return data
    }

    public func send(raw: Data, threadId: String?) async throws -> Gmail.MessageRef {
        guard !readOnly else { throw GmailError.readOnly }
        var body: [String: Any] = ["raw": raw.base64URLEncodedString()]
        if let threadId { body["threadId"] = threadId }
        return try await send("messages/send", method: "POST", json: body, cost: RateBudget.Cost.send, priority: .user)
    }

    // MARK: transport

    private func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], cost: Int,
                                   priority: RateBudget.Priority) async throws -> T {
        var comps = URLComponents(url: Self.base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { comps.queryItems = query }
        var req = URLRequest(url: comps.url!)
        req.httpMethod = "GET"
        return try await perform(req, cost: cost, priority: priority)
    }

    private func send<T: Decodable>(_ path: String, method: String, json: [String: Any], cost: Int,
                                    priority: RateBudget.Priority) async throws -> T {
        var req = URLRequest(url: Self.base.appendingPathComponent(path))
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: json)
        return try await perform(req, cost: cost, priority: priority)
    }

    private func perform<T: Decodable>(_ request: URLRequest, cost: Int, priority: RateBudget.Priority) async throws -> T {
        var call = RequestLog.Call(request, units: cost, byPerson: priority == .user)
        await budget.acquire(cost: cost, priority: priority)
        call.sent = Date()
        var outcome = RateBudget.Outcome.failed
        defer { let o = outcome; Task { await budget.finish(o) } }
        var req = request
        for attempt in 0..<2 {
            let token: String
            do { token = try await tokens.accessToken(forceRefresh: attempt > 0) }
            catch let e as GmailError { requests.note(call, status: 0, bytes: 0, error: "\(e)"); throw e }
            catch { requests.note(call, status: 0, bytes: 0, error: "\(error)"); throw GmailError.unauthorized("\(error)") }
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let data: Data
            let response: URLResponse
            do { (data, response) = try await session.data(for: req) }
            catch {
                // A request the app cancelled itself is not a network problem.
                if error is CancellationError || (error as? URLError)?.code == .cancelled || Task.isCancelled {
                    throw CancellationError()
                }
                let e = error as NSError
                requests.note(call, status: 0, bytes: 0, error: "\(e.localizedDescription) (\(e.code))")
                throw GmailError.network(e.localizedDescription)
            }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status != 401 || attempt > 0 {
                requests.note(call, status: status, bytes: data.count, error: (200..<300).contains(status) ? nil : Self.reason(data) ?? "")
            }
            switch status {
            case 200..<300:
                outcome = .ok
                if T.self == Empty.self { return Empty() as! T }
                do { return try JSONDecoder().decode(T.self, from: data) }
                catch {
                    AppLog.error("gmail", "\(call.method) \(call.path) · an answer that can't be read: \(error)")
                    throw GmailError.http(status, "unexpected response: \(error)")
                }
            case 401 where attempt == 0:
                AppLog.info("gmail", "the access token was refused, getting a new one")
                continue
            case 401:
                throw GmailError.unauthorized(Self.reason(data) ?? "401")
            case 404:
                outcome = .ok
                throw GmailError.notFound
            case 429, 403:
                let reason = Self.reason(data) ?? "\(status)"
                if Self.isAPIDisabled(reason) { throw GmailError.apiDisabled }
                if status == 429 || reason.lowercased().contains("ratelimit") || reason.lowercased().contains("quota") {
                    let retry = (http?.value(forHTTPHeaderField: "Retry-After")).flatMap(TimeInterval.init)
                    outcome = .rateLimited(retryAfter: retry, reason: reason)
                    throw GmailError.rateLimited(reason)
                }
                if reason.lowercased().contains("sending limit") || reason.lowercased().contains("dailylimit") {
                    throw GmailError.dailySendLimit
                }
                throw GmailError.http(status, reason)
            default:
                throw GmailError.http(status, Self.reason(data) ?? HTTPURLResponse.localizedString(forStatusCode: status))
            }
        }
        throw GmailError.unauthorized("401")
    }

    /// Google's error JSON: `{"error":{"message":…,"errors":[{"reason":…}]}}`.
    static func reason(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let err = obj["error"] as? [String: Any] else { return nil }
        let reason = ((err["errors"] as? [[String: Any]])?.first?["reason"] as? String)
        let message = err["message"] as? String
        return [reason, message].compactMap { $0 }.joined(separator: ": ")
    }

    /// Google's 403 for a project whose Gmail API was never turned on (or was turned off).
    static func isAPIDisabled(_ reason: String) -> Bool {
        let r = reason.lowercased()
        return r.contains("accessnotconfigured") || r.contains("has not been used in project")
    }

    struct Empty: Decodable {}
}
