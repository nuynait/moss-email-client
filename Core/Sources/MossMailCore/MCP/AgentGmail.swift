import Foundation

/// The AI-agent side of one account (DESIGN.md §37): the agent sign-in, Google's Gmail MCP client, the usage
/// count and the approvals waiting for an answer. The app's relay and `mossmail gmail` both go through this.
public struct AgentGmail: Sendable {
    public let folder: DataFolder
    public let accountId: String

    public init(folder: DataFolder, accountId: String) {
        self.folder = folder
        self.accountId = accountId
    }

    public var paths: DataPaths { DataPaths(root: folder.path) }
    /// The account's own agent client.
    public var ownClient: String { AccountClient(folder: folder, accountId: accountId).agentPath }
    /// Its own, else the one that came with a Workspace's client file: that works for everyone in the organization.
    public var clientPath: String? {
        if FileManager.default.fileExists(atPath: ownClient) { return ownClient }
        guard MailStore(folder: folder, accountId: accountId).loadAccount()?.googleClient != .personal,
              FileManager.default.fileExists(atPath: paths.agentClient) else { return nil }
        return paths.agentClient
    }
    public var hasClient: Bool { clientPath != nil }
    public var token: TokenFile.Stored? { TokenFile.load(folder: folder, accountId: accountId, kind: .agent) }
    public var isSignedIn: Bool { hasClient && token != nil }

    public enum Problem: Error, CustomStringConvertible {
        case noClient(String)
        case notSignedIn
        case dailyLimit(resetAt: Date)

        public var description: String {
            switch self {
            case .noClient(let p): return "no AI-agent Google client at \(p) · mossmail gmail signin --client <downloaded json>"
            case .notSignedIn: return "the AI-agent sign-in is missing · mossmail gmail signin"
            case .dailyLimit(let at): return "Gmail MCP daily limit reached · resets \(at)"
            }
        }
    }

    /// Copies a downloaded client file into the account's folder (0600). Only Desktop app clients work here.
    public func installClient(from path: String) throws {
        guard OAuthClientConfig.isDesktopClient(path: path) else { throw AuthError.badClient(path) }
        _ = try OAuthClientConfig.load(path: path)
        guard let data = FileManager.default.contents(atPath: path) else { throw AuthError.noClient(path) }
        try DataPaths.makePrivate(TokenFile.dir(folder: folder, accountId: accountId))
        try folder.write(data, to: ownClient)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: ownClient)
    }

    public func clientConfig() throws -> OAuthClientConfig {
        guard let path = clientPath else { throw Problem.noClient(ownClient) }
        return try OAuthClientConfig.load(path: path)
    }

    public func client(endpoint: GmailMCPClient.Endpoint = .v1) throws -> GmailMCPClient {
        let config = try clientConfig()
        guard let t = token else { throw Problem.notSignedIn }
        return GmailMCPClient(tokens: RefreshingTokenProvider(config: config, refreshToken: t.refreshToken), endpoint: endpoint)
    }

    public var usage: AgentUsage { AgentUsage.load(folder: folder, accountId: accountId) }

    // MARK: Calls

    /// One tool call, counted. Refuses before calling when today's limit is already reached (a call Google
    /// would refuse anyway).
    public func call(_ tool: String, arguments: [String: Any], requestState: String? = nil, choice: String? = nil,
                     endpoint: GmailMCPClient.Endpoint = .v1) async throws -> GmailMCPClient.Outcome {
        if usage.limitReached { throw Problem.dailyLimit(resetAt: AgentUsage.nextReset()) }
        let mcp = try client(endpoint: endpoint)
        // Google counts every tools/call that reaches it toward the daily limit, failed ones too, so everything
        // but a network failure or the daily-limit refusal itself is counted.
        do {
            let outcome = try await mcp.callTool(tool, arguments: arguments, requestState: requestState, choice: choice)
            AgentUsage.record(tool: tool, folder: folder, accountId: accountId)
            return outcome
        } catch let f as GmailMCPClient.Failure {
            switch f.kind {
            case .dailyLimit:
                AgentUsage.markLimitReached(folder: folder, accountId: accountId)
                throw Problem.dailyLimit(resetAt: AgentUsage.nextReset())
            case .network: break
            default: AgentUsage.record(tool: tool, folder: folder, accountId: accountId)
            }
            throw f
        }
    }

    // MARK: Approvals waiting for an answer

    /// A call Google wants approved, kept until it is answered (Google keeps it 7 days).
    public struct Pending: Codable, Sendable {
        public var id: String
        public var tool: String
        public var argumentsJSON: String
        public var approval: GmailMCPClient.Approval
        public var requestedBy: String
        public var createdAt: Date

        public var arguments: [String: Any] {
            (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8)) as? [String: Any]) ?? [:]
        }
    }

    var pendingDir: String { folder.accountPath(accountId) + "/mcp-pending" }

    public func savePending(tool: String, arguments: [String: Any], approval: GmailMCPClient.Approval,
                            requestedBy: String) throws -> Pending {
        let args = String(decoding: try JSONSerialization.data(withJSONObject: arguments, options: [.sortedKeys]), as: UTF8.self)
        let id = "p-" + String(UUID().uuidString.prefix(8)).lowercased()
        let p = Pending(id: id, tool: tool, argumentsJSON: args, approval: approval, requestedBy: requestedBy, createdAt: Date())
        try folder.writeJSON(p, to: pendingDir + "/\(id).json")
        return p
    }

    public func pending(_ id: String) -> Pending? { folder.readJSON(Pending.self, at: pendingDir + "/\(id).json") }

    public func allPending() -> [Pending] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: pendingDir)) ?? []
        return names.filter { $0.hasSuffix(".json") }.compactMap { folder.readJSON(Pending.self, at: pendingDir + "/" + $0) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    public func removePending(_ id: String) { try? folder.remove(pendingDir + "/\(id).json") }
}
