import Foundation

/// A client for Google's Gmail MCP server (DESIGN.md §37). Google's Workspace MCP servers are stateless
/// Streamable HTTP: every request is one POST carrying a JSON-RPC message, the capabilities go in `params._meta`
/// on each call, there is no `initialize` session, and the answer is either plain JSON or Server-Sent Events.
///
/// Approvals are Google's "form elicitation": a `tools/call` may come back as `resultType: "input_required"`
/// with a question, choices and an opaque `requestState`. The same call is then sent again, unchanged, with
/// `requestState` and the chosen answer (`inputResponses`).
public final class GmailMCPClient: @unchecked Sendable {
    public static let host = "https://gmailmcp.googleapis.com"
    public static let protocolVersion = "2026-07-28"

    public enum Endpoint: String, Sendable { case v1 = "/mcp/v1", v1self = "/mcp/v1self" }

    let url: URL
    let tokens: AccessTokenProvider
    let clientName: String
    let clientVersion: String
    private let lock = NSLock()
    private var nextId = 1

    public init(tokens: AccessTokenProvider, endpoint: Endpoint = .v1, clientName: String = "MOSS Mail",
                clientVersion: String = "1") {
        url = URL(string: Self.host + endpoint.rawValue)!
        self.tokens = tokens
        self.clientName = clientName
        self.clientVersion = clientVersion
    }

    // MARK: Results

    /// A question Google asks before running a call (form elicitation).
    public struct Approval: Sendable, Codable, Equatable {
        public var message: String
        public var question: String
        public var choices: [Choice]
        public var requestState: String

        public struct Choice: Sendable, Codable, Equatable {
            public var id: String
            public var label: String
        }
    }

    public enum Outcome: @unchecked Sendable {
        /// The tool ran (or Google refused it as a tool error: `isError`). `result` is the JSON-RPC result.
        case complete(result: [String: Any], isError: Bool)
        case approvalNeeded(Approval)
    }

    public struct Failure: Error, CustomStringConvertible, Sendable {
        public enum Kind: String, Sendable { case http, rpc, rateLimited, dailyLimit, unauthorized, network, badReply }
        public var kind: Kind
        public var status: Int
        public var message: String
        public var description: String { "Gmail MCP \(kind.rawValue)\(status > 0 ? " \(status)" : ""): \(message)" }
    }

    // MARK: Calls

    public func discover() async throws -> [String: Any] {
        try await rpc("server/discover", params: [:])
    }

    public func listTools() async throws -> [[String: Any]] {
        var params: [String: Any] = ["_meta": meta]
        var tools: [[String: Any]] = []
        for _ in 0..<20 {
            let r = try await rpc("tools/list", params: params)
            tools += (r["tools"] as? [[String: Any]]) ?? []
            guard let cursor = r["nextCursor"] as? String, !cursor.isEmpty else { break }
            params["cursor"] = cursor
        }
        return tools
    }

    /// Calls a tool. Pass `requestState` and `choice` to answer an earlier `approvalNeeded` (with the same
    /// `name` and `arguments`).
    public func callTool(_ name: String, arguments: [String: Any], requestState: String? = nil,
                         choice: String? = nil) async throws -> Outcome {
        var params: [String: Any] = ["name": name, "arguments": arguments, "_meta": meta]
        if let requestState, let choice {
            params["requestState"] = requestState
            params["inputResponses"] = ["approval_choice": ["action": "accept", "content": ["approval_choice": choice]]]
        }
        let r = try await rpc("tools/call", params: params)
        if (r["resultType"] as? String) == "input_required" {
            guard let state = r["requestState"] as? String,
                  let req = (r["inputRequests"] as? [String: Any])?["approval_choice"] as? [String: Any],
                  let p = req["params"] as? [String: Any] else {
                throw Failure(kind: .badReply, status: 0, message: "approval request without requestState")
            }
            let prop = ((p["requestedSchema"] as? [String: Any])?["properties"] as? [String: Any])?["approval_choice"] as? [String: Any] ?? [:]
            let ids = prop["enum"] as? [String] ?? []
            let names = prop["enumNames"] as? [String] ?? []
            let choices = ids.enumerated().map { i, id in Approval.Choice(id: id, label: i < names.count ? names[i] : id) }
            return .approvalNeeded(Approval(message: p["message"] as? String ?? "", question: prop["title"] as? String ?? "Allow?",
                                            choices: choices, requestState: state))
        }
        return .complete(result: r, isError: (r["isError"] as? Bool) ?? false)
    }

    /// The text of a complete result: `structuredContent` as JSON when present, else the text items joined.
    public static func text(of result: [String: Any]) -> String {
        if let s = result["structuredContent"], JSONSerialization.isValidJSONObject(s),
           let d = try? JSONSerialization.data(withJSONObject: s, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) {
            return String(decoding: d, as: UTF8.self)
        }
        let items = (result["content"] as? [[String: Any]]) ?? []
        return items.compactMap { $0["text"] as? String }.joined(separator: "\n")
    }

    // MARK: Transport

    var meta: [String: Any] {
        ["io.modelcontextprotocol/protocolVersion": Self.protocolVersion,
         "io.modelcontextprotocol/clientInfo": ["name": clientName, "version": clientVersion],
         "io.modelcontextprotocol/clientCapabilities": ["elicitation": ["form": [String: Any]()]]]
    }

    func rpc(_ method: String, params: [String: Any]) async throws -> [String: Any] {
        let id: Int = lock.withLock { defer { nextId += 1 }; return nextId }
        let body = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        var refreshed = false
        while true {
            var req = URLRequest(url: url, timeoutInterval: 120)
            req.httpMethod = "POST"
            req.httpBody = body
            req.setValue("Bearer \(try await tokens.accessToken(forceRefresh: refreshed))", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
            req.setValue(Self.protocolVersion, forHTTPHeaderField: "MCP-Protocol-Version")
            req.setValue("en-US", forHTTPHeaderField: "Accept-Language")
            // The 2026-07-28 transport repeats the method (and a tool call's tool name) as headers; Google refuses
            // a request without them ("Header mismatch", -32020).
            req.setValue(method, forHTTPHeaderField: "Mcp-Method")
            if method == "tools/call", let name = params["name"] as? String { req.setValue(name, forHTTPHeaderField: "Mcp-Name") }
            let data: Data
            let response: URLResponse
            do { (data, response) = try await URLSession.shared.data(for: req) }
            catch { throw Failure(kind: .network, status: 0, message: (error as NSError).localizedDescription) }
            let http = response as? HTTPURLResponse
            let status = http?.statusCode ?? 0
            if status == 401, !refreshed { refreshed = true; continue }
            let text = String(decoding: data, as: UTF8.self)
            guard (200..<300).contains(status) else { throw Self.httpFailure(status, text) }
            let type = http?.value(forHTTPHeaderField: "Content-Type") ?? ""
            guard let message = Self.message(in: text, sse: type.contains("event-stream"), id: id) else {
                throw Failure(kind: .badReply, status: status, message: String(text.prefix(300)))
            }
            if let err = message["error"] as? [String: Any] {
                let code = err["code"] as? Int ?? 0
                throw Failure(kind: .rpc, status: code, message: err["message"] as? String ?? "\(err)")
            }
            return message["result"] as? [String: Any] ?? [:]
        }
    }

    static func httpFailure(_ status: Int, _ text: String) -> Failure {
        var message = String(text.prefix(400))
        if let d = text.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
           let e = o["error"] as? [String: Any], let m = e["message"] as? String { message = m }
        switch status {
        case 401: return Failure(kind: .unauthorized, status: status, message: message)
        case 429:
            let lower = message.lowercased()
            let daily = lower.contains("per day") || lower.contains("daily") || lower.contains("per-day")
            return Failure(kind: daily ? .dailyLimit : .rateLimited, status: status, message: message)
        default: return Failure(kind: .http, status: status, message: message)
        }
    }

    /// The JSON-RPC message answering `id`: the body itself, or the matching `data:` event of an SSE stream.
    static func message(in text: String, sse: Bool, id: Int) -> [String: Any]? {
        func parse(_ s: String) -> [String: Any]? {
            guard let d = s.data(using: .utf8) else { return nil }
            return try? JSONSerialization.jsonObject(with: d) as? [String: Any]
        }
        if !sse, let o = parse(text) { return o }
        var events: [String] = []
        var current: [String] = []
        // "\r\n" is one Character in Swift, so normalize line ends before splitting.
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        for line in normalized.split(separator: "\n", omittingEmptySubsequences: false) {
            let l = String(line)
            if l.isEmpty { if !current.isEmpty { events.append(current.joined(separator: "\n")); current = [] }; continue }
            if l.hasPrefix("data:") { current.append(String(l.dropFirst(5)).trimmingCharacters(in: .whitespaces)) }
        }
        if !current.isEmpty { events.append(current.joined(separator: "\n")) }
        let messages = events.compactMap(parse)
        return messages.first { ($0["id"] as? Int) == id } ?? messages.last { $0["result"] != nil || $0["error"] != nil }
    }
}
