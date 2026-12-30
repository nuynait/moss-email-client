import CryptoKit
import Foundation
import Network
import Security

/// The app's own Google OAuth client (a "Desktop app" client in its own Cloud project, not marked agentic;
/// DESIGN.md §23.5). The JSON Google lets you download is read from a file on the Mac's own disk, never from git.
/// Which Google client an account signs in with. A Workspace organization's Internal client cannot sign in a
/// personal Gmail account and the other way round, so each kind has its own file (DESIGN.md §24).
public enum GoogleClientKind: String, Codable, CaseIterable, Sendable {
    case workspace
    case personal

    public var title: String { self == .workspace ? "Google Workspace account" : "personal Gmail account" }
    public var example: String { self == .workspace ? "name@company.com" : "name@gmail.com" }

    /// `<data folder>/clients/<kind>.json` (DataPaths).
    public var path: String { DataPaths.current.client(self) }

    /// A client built into the app for everyone in one organization (`Contents/Resources/google-oauth-client-<kind>.json`).
    public var bundledPath: String? { Bundle.main.path(forResource: "google-oauth-client-\(rawValue)", ofType: "json") }

    /// The person's own file in the data folder first, then the one built into the app. Files from the old
    /// place (`~/.config/mossmail`) are moved into the data folder when it is attached (DataPaths.moveOldClients).
    public var resolvedPath: String? {
        [path, bundledPath].compactMap { $0 }.first { FileManager.default.fileExists(atPath: $0) }
    }
}

public struct OAuthClientConfig: Sendable, Equatable {
    public var clientId: String
    public var clientSecret: String?
    public var authURI: URL
    public var tokenURI: URL
    /// The Cloud project the client belongs to, for links into the Cloud console.
    public var projectId: String?

    public static func load(kind: GoogleClientKind) throws -> OAuthClientConfig {
        try load(path: kind.resolvedPath ?? kind.path)
    }

    /// True when the file holds a Desktop app client (`installed`), the type the app's loopback sign-in needs.
    public static func isDesktopClient(path: String) -> Bool {
        guard let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        return obj["installed"] != nil
    }

    public static func load(path: String) throws -> OAuthClientConfig {
        guard let data = FileManager.default.contents(atPath: path) else { throw AuthError.noClient(path) }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let inner = (obj["installed"] ?? obj["web"]) as? [String: Any],
              let id = inner["client_id"] as? String else { throw AuthError.badClient(path) }
        return OAuthClientConfig(
            clientId: id, clientSecret: inner["client_secret"] as? String,
            authURI: URL(string: inner["auth_uri"] as? String ?? "https://accounts.google.com/o/oauth2/auth")!,
            tokenURI: URL(string: inner["token_uri"] as? String ?? "https://oauth2.googleapis.com/token")!,
            projectId: inner["project_id"] as? String)
    }
}

public enum AuthError: Error, Equatable, CustomStringConvertible {
    case noClient(String)
    case badClient(String)
    case cancelled
    case denied(String)
    case stateMismatch
    case token(String)
    case keychain(OSStatus)
    case notSignedIn

    public var description: String {
        switch self {
        case .noClient(let p): return "no Google OAuth client at \(p)"
        case .badClient(let p): return "\(p) is not a Google OAuth client file"
        case .cancelled: return "sign-in cancelled"
        case .denied(let s): return "Google refused: \(s)"
        case .stateMismatch: return "sign-in answer did not match the request"
        case .token(let s): return "token exchange failed: \(s)"
        case .keychain(let s): return "Keychain error \(s)"
        case .notSignedIn: return "not signed in"
        }
    }
}

public enum GoogleScopes {
    public static let modify = "https://www.googleapis.com/auth/gmail.modify"
    public static let send = "https://www.googleapis.com/auth/gmail.send"
    public static let all = [modify, send]
    /// The AI-agent sign-in for Google's Gmail MCP server: reading only. Agents change nothing in Gmail through
    /// it; drafts, labels and sending go through the app (DESIGN.md §37).
    public static let readonly = "https://www.googleapis.com/auth/gmail.readonly"
    public static let agent = [readonly]
}

/// Refresh tokens in the login Keychain, one item per account (DESIGN.md §3).
public enum TokenKeychain {
    /// Written by the first versions of the app, under its old bundle id; the name has to stay to find them.
    static let service = "com.bite.ai.mossmail.google-refresh-token"

    public static func save(refreshToken: String, for email: String) throws {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: email.lowercased()]
        SecItemDelete(query as CFDictionary)
        var add = query
        add[kSecValueData as String] = Data(refreshToken.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        add[kSecAttrLabel as String] = "MOSS Mail · Google sign-in (\(email.lowercased()))"
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else { throw AuthError.keychain(status) }
    }

    public static func load(for email: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: email.lowercased(), kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func delete(for email: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: email.lowercased()]
        SecItemDelete(query as CFDictionary)
    }
}

public struct TokenResponse: Decodable, Sendable {
    public var access_token: String
    public var expires_in: Int?
    public var refresh_token: String?
    public var scope: String?
    public var token_type: String?
}

/// Calls Google's token endpoint.
enum TokenEndpoint {
    static func post(_ uri: URL, _ form: [String: String]) async throws -> TokenResponse {
        var req = URLRequest(url: uri)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var comps = URLComponents()
        comps.queryItems = form.map { URLQueryItem(name: $0.key, value: $0.value) }
        req.httpBody = comps.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B").data(using: .utf8)
        let data: Data
        let response: URLResponse
        do { (data, response) = try await URLSession.shared.data(for: req) }
        catch { throw GmailError.network((error as NSError).localizedDescription) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let err = (obj?["error"] as? String) ?? "\(status)"
            let desc = obj?["error_description"] as? String
            if err == "invalid_grant" { throw GmailError.unauthorized(desc ?? err) }
            throw AuthError.token([err, desc].compactMap { $0 }.joined(separator: ": "))
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }
}

/// Keeps an access token fresh from a refresh token.
public actor RefreshingTokenProvider: AccessTokenProvider {
    let config: OAuthClientConfig
    let refreshToken: String
    private var accessToken: String?
    private var expiresAt = Date.distantPast
    private var inflight: Task<String, Error>?

    public init(config: OAuthClientConfig, refreshToken: String) {
        self.config = config
        self.refreshToken = refreshToken
    }

    public func accessToken(forceRefresh: Bool) async throws -> String {
        if !forceRefresh, let accessToken, expiresAt.timeIntervalSinceNow > 60 { return accessToken }
        if let inflight { return try await inflight.value }
        let task = Task { () throws -> String in
            var form = ["client_id": config.clientId, "refresh_token": refreshToken, "grant_type": "refresh_token"]
            if let s = config.clientSecret { form["client_secret"] = s }
            let r = try await TokenEndpoint.post(config.tokenURI, form)
            return "\(r.expires_in ?? 3600)|\(r.access_token)"
        }
        inflight = task
        defer { inflight = nil }
        let asked = Date()
        let combined: String
        do { combined = try await task.value } catch {
            AppLog.warn("sign-in", "no new access token: \(error)")
            throw error
        }
        AppLog.info("sign-in", "new access token · \(AppLog.took(since: asked))")
        let parts = combined.split(separator: "|", maxSplits: 1)
        let token = String(parts[1])
        accessToken = token
        expiresAt = Date().addingTimeInterval(TimeInterval(Int(parts[0]) ?? 3600))
        return token
    }

    /// For development before the app's own client exists: the gmail skill's token (`~/.gmail-mcp`). The app makes
    /// such a client read-only, so nothing in Gmail changes through another app's sign-in.
    public static func gmailMCP() throws -> RefreshingTokenProvider {
        let dir = NSHomeDirectory() + "/.gmail-mcp"
        let config = try OAuthClientConfig.load(path: dir + "/gcp-oauth.keys.json")
        guard let data = FileManager.default.contents(atPath: dir + "/credentials.json"),
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let refresh = obj["refresh_token"] as? String else { throw AuthError.notSignedIn }
        return RefreshingTokenProvider(config: config, refreshToken: refresh)
    }
}

/// The desktop sign-in (DESIGN.md §3, §5): system browser, loopback redirect on 127.0.0.1, PKCE.
public final class GoogleSignIn: @unchecked Sendable {
    public let config: OAuthClientConfig
    private var listener: NWListener?
    private var continuation: CheckedContinuation<String, Error>?
    private let queue = DispatchQueue(label: "com.bite.moss.email.signin")
    private var state = ""
    private var verifier = ""
    private var redirectURI = ""
    /// The URL to open (also for "copy sign-in link").
    public private(set) var authURL: URL?

    let scopes: [String]
    let loginHint: String?

    public init(config: OAuthClientConfig, scopes: [String] = GoogleScopes.all, loginHint: String? = nil) {
        self.config = config
        self.scopes = scopes
        self.loginHint = loginHint
    }

    /// Starts the loopback listener and returns the browser URL. Then call `waitForCode()`.
    public func prepare() async throws -> URL {
        verifier = Self.randomString(64)
        state = Self.randomString(24)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URLEncodedString()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: params)
        self.listener = listener
        let port: UInt16 = try await withCheckedThrowingContinuation { cont in
            var resumed = false
            listener.stateUpdateHandler = { st in
                switch st {
                case .ready:
                    if !resumed, let p = listener.port?.rawValue { resumed = true; cont.resume(returning: p) }
                case .failed(let e):
                    if !resumed { resumed = true; cont.resume(throwing: e) }
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
            listener.start(queue: queue)
        }
        redirectURI = "http://127.0.0.1:\(port)"
        var comps = URLComponents(url: config.authURI, resolvingAgainstBaseURL: false)!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: config.clientId),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes.joined(separator: " ")),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent"),
        ]
        if let loginHint { comps.queryItems?.append(URLQueryItem(name: "login_hint", value: loginHint)) }
        authURL = comps.url
        return comps.url!
    }

    /// Waits for the browser to come back, then exchanges the code for tokens.
    public func waitForTokens() async throws -> TokenResponse {
        let code: String = try await withCheckedThrowingContinuation { cont in
            queue.async { self.continuation = cont }
        }
        stop()
        var form = ["code": code, "client_id": config.clientId, "redirect_uri": redirectURI,
                    "grant_type": "authorization_code", "code_verifier": verifier]
        if let s = config.clientSecret { form["client_secret"] = s }
        let tokens = try await TokenEndpoint.post(config.tokenURI, form)
        guard tokens.refresh_token != nil else { throw AuthError.token("Google returned no refresh token") }
        return tokens
    }

    public func cancel() {
        queue.async {
            self.continuation?.resume(throwing: AuthError.cancelled)
            self.continuation = nil
        }
        stop()
    }

    private func stop() {
        listener?.cancel()
        listener = nil
    }

    private func handle(_ conn: NWConnection) {
        conn.start(queue: queue)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16384) { [weak self] data, _, _, _ in
            guard let self, let data, let request = String(data: data, encoding: .utf8),
                  let line = request.split(separator: "\r\n").first else { conn.cancel(); return }
            let parts = line.split(separator: " ")
            guard parts.count >= 2, let url = URLComponents(string: "http://127.0.0.1" + parts[1]) else { conn.cancel(); return }
            let items = Dictionary((url.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            var result: Result<String, Error>?
            var page = Self.page("Signed in", "You can close this tab and return to MOSS Mail.")
            if let error = items["error"] {
                result = .failure(AuthError.denied(error))
                page = Self.page("Sign-in refused", "Google said: \(error). Return to MOSS Mail to try again.")
            } else if let code = items["code"] {
                result = items["state"] == self.state ? .success(code) : .failure(AuthError.stateMismatch)
            } else {
                page = Self.page("MOSS Mail", "Waiting for Google.")
            }
            let body = Data(page.utf8)
            let head = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            conn.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in conn.cancel() })
            if let result, let cont = self.continuation {
                self.continuation = nil
                switch result {
                case .success(let code): cont.resume(returning: code)
                case .failure(let e): cont.resume(throwing: e)
                }
            }
        }
    }

    static func page(_ title: String, _ text: String) -> String {
        """
        <!doctype html><meta charset="utf-8"><title>\(title)</title>
        <body style="background:#0A0B09;color:#D8D4C4;font:15px ui-monospace,Menlo,monospace;padding:48px">
        <div style="color:#FFB547;font-weight:600;letter-spacing:.06em">› MOSS MAIL</div>
        <h1 style="font-size:20px;color:#F2EEDC;font-weight:600">\(title)</h1><p>\(text)</p></body>
        """
    }

    static func randomString(_ n: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &bytes)
        return Data(bytes).base64URLEncodedString()
    }
}
