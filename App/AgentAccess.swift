import AppKit
import Combine
import MossMailCore
import SwiftUI

/// Agent access (DESIGN.md §37): the AI-agent sign-in for Google's Gmail MCP server, the local relay that
/// `mossmail gmail …` talks to, Google's approval questions shown in the app, and today's quota.
///
/// Agents never hold the token and never talk to Google themselves: they run `mossmail gmail …`, the CLI hands the
/// request to this relay over a Unix socket in the data folder, and the app makes the MCP call.
@MainActor
final class AgentAccess: ObservableObject {
    @Published private(set) var usage = AgentUsage(day: AgentUsage.day())
    @Published private(set) var hasClient = false
    @Published private(set) var signedIn = false
    @Published private(set) var scope: String?
    @Published private(set) var signingIn = false
    @Published private(set) var testing = false
    /// "connected · 30 tools" after a test, or the problem.
    @Published private(set) var testResult: String?
    @Published private(set) var testOK = false
    @Published var error: String?
    /// The approval on screen (the oldest waiting).
    @Published private(set) var approval: ApprovalRequest?
    /// Calls made through the relay since launch, newest first (Settings shows the last few).
    @Published private(set) var recent: [RecentCall] = []

    struct ApprovalRequest: Identifiable {
        let id: String
        let tool: String
        let by: String
        let approval: GmailMCPClient.Approval
        let at: Date
        let deadline: Date
    }

    struct RecentCall: Identifiable {
        let id = UUID()
        let at: Date
        let tool: String
        let by: String
        let outcome: String
        let cost: Int
    }

    private let mail: MailController
    private var queue: [ApprovalRequest] = []
    private var waiters: [String: CheckedContinuation<String?, Never>] = [:]
    private var signIn: GoogleSignIn?
    private var timer: Timer?
    private var bag: Set<AnyCancellable> = []
    /// Brings the window forward for an approval.
    var present: (() -> Void)?
    /// For `mossmail status` (Done / Cancelled / Auto).
    weak var tracking: TrackingCenter?

    init(mail: MailController) {
        self.mail = mail
        mail.$accountState.sink { [weak self] _ in DispatchQueue.main.async { self?.reload() } }.store(in: &bag)
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refreshUsage() }
        }
        timer?.tolerance = 5
    }

    var agent: AgentGmail? {
        guard mail.folder.state.isReady, let id = mail.account?.id else { return nil }
        return AgentGmail(folder: mail.dataFolder, accountId: id)
    }

    /// Re-reads the sign-in state.
    func reload() {
        guard let agent else {
            hasClient = false; signedIn = false
            return
        }
        AgentSkillInstall.sync(mail.dataFolder)
        if !mail.previewOnly || UserDefaults.standard.bool(forKey: "testTools") { AgentSkillInstall.follow(mail.dataFolder) }
        hasClient = agent.hasClient
        let t = agent.token
        signedIn = hasClient && t != nil
        scope = t?.scope
        refreshUsage()
    }

    func refreshUsage() {
        guard let agent else { return }
        let u = agent.usage
        if u != usage { usage = u }
    }

    // MARK: Relay requests

    /// From the hub's relay: a request that is for this account.
    func handle(_ data: Data) async -> Data {
        guard let req = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let op = req["op"] as? String else {
            return Self.encode(["ok": false, "outcome": "error", "error": "bad request"])
        }
        let by = (req["by"] as? String).map { String($0.prefix(40)) } ?? "agent"
        switch op {
        case "ping":
            return Self.encode(["ok": true, "outcome": "complete"])
        case "fetch":
            let wait = min(600, max(5, req["wait"] as? Double ?? 90))
            guard mail.accountState == .ready else { return Self.encode(["ok": false, "outcome": "error", "error": "MOSS Mail is not signed in"]) }
            let ok = await mail.fetchNowAndWait(timeout: wait)
            note("fetch", by: by, outcome: ok ? "ok" : "timeout", counted: false)
            let at = mail.lastFetchAt.map { ISO8601DateFormatter().string(from: $0) } ?? ""
            return ok ? Self.encode(["ok": true, "outcome": "complete", "message": "fetched \(at)", "fetchedAt": at])
                : Self.encode(["ok": false, "outcome": "error", "error": "the fetch did not finish within \(Int(wait)) s (last fetch \(at))"])
        case "attachments":
            guard let id = req["threadId"] as? String, let (_, messages) = mail.thread(id) else {
                return Self.encode(["ok": false, "outcome": "notFound", "error": "thread not in the local copy"])
            }
            var files: [[String: String]] = []
            do {
                for m in messages where req["messageId"] == nil || m.id == req["messageId"] as? String {
                    for a in m.attachments {
                        let path = try await mail.attachmentFile(thread: id, message: m, attachment: a)
                        files.append(["messageId": m.id, "filename": a.filename, "path": path])
                    }
                }
            } catch {
                return Self.encode(["ok": false, "outcome": "error", "error": "\(error)"])
            }
            note("attachments", by: by, outcome: "\(files.count) files", counted: false)
            return Self.encode(["ok": true, "outcome": "complete", "files": files])
        case "track", "untrack":
            guard let id = req["threadId"] as? String else { return Self.encode(["ok": false, "outcome": "error", "error": "no thread id"]) }
            do {
                let msg = try await mail.setTracked(id, op == "track")
                note(op, by: by, outcome: msg, counted: false)
                tracking?.refresh()
                return Self.encode(["ok": true, "outcome": "complete", "message": msg])
            } catch {
                return Self.encode(["ok": false, "outcome": "notFound", "error": "\(error)"])
            }
        case "status":
            guard let id = req["threadId"] as? String, let word = req["status"] as? String, let tracking else {
                return Self.encode(["ok": false, "outcome": "error", "error": "bad request"])
            }
            guard let account = mail.account, let row = mail.anyRow(id), account.isTracked(row.labelIds) else {
                return Self.encode(["ok": false, "outcome": "notFound", "error": "thread \(id) is not tracked (mossmail track first)"])
            }
            let status: TrackStatus? = word == "done" ? .done : (word == "cancelled" ? .cancelled : nil)
            tracking.setStatus(id, status)
            note("status \(word)", by: by, outcome: "ok", counted: false)
            return Self.encode(["ok": true, "outcome": "complete", "message": status.map { "status \($0.rawValue)" } ?? "status auto (reopened)"])
        case "tools":
            guard let agent, signedIn else { return Self.notSignedIn }
            do {
                let tools = try await agent.client().listTools()
                return Self.encode(["ok": true, "outcome": "complete", "tools": tools])
            } catch {
                return Self.encode(["ok": false, "outcome": "error", "error": "\(error)"])
            }
        case "call":
            guard let agent, signedIn else { return Self.notSignedIn }
            guard let tool = req["tool"] as? String else { return Self.encode(["ok": false, "outcome": "error", "error": "no tool"]) }
            let args = req["args"] as? [String: Any] ?? [:]
            let wait = min(3600, max(10, req["wait"] as? Double ?? 300))
            return await call(agent: agent, tool: tool, args: args, by: by, wait: wait)
        default:
            return Self.encode(["ok": false, "outcome": "error", "error": "unknown op \(op)"])
        }
    }

    private func call(agent: AgentGmail, tool: String, args: [String: Any], by: String, wait: TimeInterval) async -> Data {
        var state: String?
        var choice: String?
        // At most one approval round: Google asks, the person answers, the same call goes again with the answer.
        for _ in 0..<2 {
            do {
                let outcome = try await agent.call(tool, arguments: args, requestState: state, choice: choice)
                refreshUsage()
                switch outcome {
                case .complete(let result, let isError):
                    note(tool, by: by, outcome: isError ? "error" : "ok")
                    return Self.encode(["ok": !isError, "outcome": "complete", "isError": isError, "result": result,
                                        "error": isError ? GmailMCPClient.text(of: result) : NSNull()])
                case .approvalNeeded(let approval):
                    if state != nil {
                        note(tool, by: by, outcome: "asked again")
                        return Self.encode(["ok": false, "outcome": "error", "error": "Google asked again after the answer"])
                    }
                    guard let answer = await ask(tool: tool, by: by, approval: approval, wait: wait) else {
                        note(tool, by: by, outcome: "unanswered")
                        return Self.encode(["ok": false, "outcome": "unanswered",
                                            "error": "the user did not answer Google's approval in MOSS Mail within \(Int(wait)) s"])
                    }
                    if answer == "DENY_ONCE" {
                        note(tool, by: by, outcome: "declined")
                        return Self.encode(["ok": false, "outcome": "declined",
                                            "error": "the user declined this in MOSS Mail. Stop; do not retry or try another way unless the user asks."])
                    }
                    state = approval.requestState
                    choice = answer
                }
            } catch let p as AgentGmail.Problem {
                refreshUsage()
                note(tool, by: by, outcome: "limit")
                AppLog.shared.write(.warn, "agents", "Gmail MCP refused: \(p)")
                if case .dailyLimit(let at) = p {
                    return Self.encode(["ok": false, "outcome": "dailyLimit",
                                        "error": "Gmail MCP daily limit reached · resets \(Format.clock(at)) · use the local copy (mossmail search)"])
                }
                return Self.encode(["ok": false, "outcome": "notSignedIn", "error": "\(p)"])
            } catch {
                refreshUsage()
                note(tool, by: by, outcome: "error")
                AppLog.shared.write(.error, "agents", "Gmail MCP \(tool) failed: \(error)")
                return Self.encode(["ok": false, "outcome": "error", "error": "\(error)"])
            }
        }
        return Self.encode(["ok": false, "outcome": "error", "error": "no result"])
    }

    private func note(_ tool: String, by: String, outcome: String, counted: Bool = true) {
        recent.insert(RecentCall(at: Date(), tool: tool, by: by, outcome: outcome, cost: counted ? AgentUsage.cost(of: tool) : 0), at: 0)
        if recent.count > 30 { recent.removeLast(recent.count - 30) }
        try? EventLog(folder: mail.dataFolder).append(Event(type: counted ? "gmail.mcp" : "agent.op", account: mail.account?.id, by: by,
                                                            fields: ["tool": tool, "outcome": outcome]))
    }

    private static var notSignedIn: Data {
        encode(["ok": false, "outcome": "notSignedIn",
                "error": "agent access is not set up · MOSS Mail → Settings → Accounts → Agents (ask the user)"])
    }

    static func encode(_ o: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes])) ?? Data("{}".utf8)
    }

    // MARK: Approvals

    private func ask(tool: String, by: String, approval: GmailMCPClient.Approval, wait: TimeInterval) async -> String? {
        let id = UUID().uuidString
        let req = ApprovalRequest(id: id, tool: tool, by: by, approval: approval, at: Date(), deadline: Date().addingTimeInterval(wait))
        return await withCheckedContinuation { (c: CheckedContinuation<String?, Never>) in
            waiters[id] = c
            queue.append(req)
            if self.approval == nil { self.approval = queue.first; present?() }
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                self?.resolve(id, nil)
            }
        }
    }

    /// The person's answer to the approval on screen (`nil`: closed without answering, counts as don't allow).
    func answer(_ choice: String?) {
        guard let a = approval else { return }
        resolve(a.id, choice ?? "DENY_ONCE")
    }

    private func resolve(_ id: String, _ choice: String?) {
        guard let c = waiters.removeValue(forKey: id) else { return }
        if let a = queue.first(where: { $0.id == id }) { AppLog.info("agents", "Google's question about \(a.tool): \(choice ?? "no answer")") }
        queue.removeAll { $0.id == id }
        if approval?.id == id {
            approval = queue.first
            if approval != nil { present?() }
        }
        c.resume(returning: choice)
    }

    var waitingCount: Int { queue.count }

    // MARK: Sign-in and test

    /// `i`: a downloaded client JSON (a Desktop app client made with "for an AI-powered agent").
    func importClient() {
        guard let agent else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.json]
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.prompt = "Import"
        panel.message = "Choose the AI-agent client JSON (Desktop app, “Use this client for an AI-powered agent”)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try agent.installClient(from: url.path)
            error = nil
            reload()
        } catch {
            self.error = "not imported: \(error) · it must be a Desktop app client"
        }
    }

    /// The setup browser's downloads: a new Desktop client there that is not the app's own becomes the agent client.
    func adoptDownloadedClient() {
        guard let agent, !agent.hasClient else { return }
        let fm = FileManager.default
        let dir = DataPaths(root: mail.dataFolder.path).downloads
        guard let names = try? fm.contentsOfDirectory(atPath: dir) else { return }
        var own = Set(GoogleClientKind.allCases.compactMap { k in k.resolvedPath.flatMap { try? OAuthClientConfig.load(path: $0).clientId } })
        if let mine = try? appClient().clientId { own.insert(mine) }
        let files = names.filter { $0.hasSuffix(".json") }.map { dir + "/" + $0 }
        for f in files where OAuthClientConfig.isDesktopClient(path: f) {
            guard let id = try? OAuthClientConfig.load(path: f).clientId, !own.contains(id) else { continue }
            do {
                try agent.installClient(from: f)
                try? fm.removeItem(atPath: f)
                reload()
            } catch {
                self.error = "could not save the downloaded agent client: \(error)"
            }
            return
        }
    }

    /// `↩`: the read-only agent sign-in in the browser, then a test call.
    func beginSignIn() {
        guard let agent, let email = mail.account?.email else { return }
        let config: OAuthClientConfig
        do { config = try agent.clientConfig() } catch { self.error = "\(error)"; return }
        let s = GoogleSignIn(config: config, scopes: GoogleScopes.agent, loginHint: email)
        signIn = s
        signingIn = true
        error = nil
        Task {
            do {
                let url = try await s.prepare()
                NSWorkspace.shared.open(url)
                let tokens = try await s.waitForTokens()
                guard let refresh = tokens.refresh_token else { throw AuthError.token("no refresh token") }
                try TokenFile.save(refresh, email: email, scope: tokens.scope, folder: mail.dataFolder, accountId: agent.accountId, kind: .agent)
                signingIn = false
                reload()
                test()
            } catch AuthError.cancelled {
                signingIn = false
            } catch {
                signingIn = false
                self.error = "agent sign-in failed: \(error)"
                AppLog.shared.write(.error, "agents", "sign-in failed: \(error)")
            }
            signIn = nil
        }
    }

    func cancelSignIn() {
        signIn?.cancel()
        signIn = nil
        signingIn = false
    }

    /// Lists Google's tools (free): proves the client, the sign-in and the Gmail MCP API all work.
    func test() {
        guard let agent, signedIn else { return }
        testing = true
        testResult = nil
        Task {
            do {
                let tools = try await agent.client().listTools()
                testOK = true
                testResult = "connected · Google's Gmail MCP offers \(tools.count) tools"
            } catch {
                testOK = false
                testResult = "\(error)"
            }
            testing = false
        }
    }

    /// Removes the agent sign-in (the client file stays, so signing in again is one step).
    func signOut() {
        guard let agent else { return }
        TokenFile.delete(folder: mail.dataFolder, accountId: agent.accountId, kind: .agent)
        testResult = nil
        reload()
    }

    // MARK: Setup agent

    func startSetupAgent(sessions: AgentSessions, choice: AgentChoice) {
        do {
            try DataPaths.makePrivate(DataPaths(root: mail.dataFolder.path).clients)
            try sessions.start(kind: .googleSetup, choice: choice, title: "Agent access setup",
                               prompt: Self.setupPrompt(AgentGmail(folder: mail.dataFolder, accountId: mail.account?.id ?? "").ownClient, kind: clientKind))
            error = nil
        } catch {
            self.error = "the setup agent did not start: \(error)"
        }
    }

    static func setupPrompt(_ path: String, kind: GoogleClientKind) -> String {
        """
        Use the mossmail-google-setup skill (skills/mossmail-google-setup/SKILL.md), part **B. Agent access**: \
        set up MOSS Mail's AI-agent Google client for Google's Gmail MCP server in the same project as MOSS Mail's \
        own client. This is a **\(kind.rawValue)** account (\(kind.title)). Drive the browser with `./agent-browser` (skills/agent-browser/SKILL.md). The client file \
        ends up at \(path) (MOSS Mail moves the download there). Stop and ask me whenever Google wants me to sign \
        in, verify, or accept terms. Start by telling me in two lines what you are going to do.
        """
    }

    /// Which account's Google client the steps are for.
    var clientKind: GoogleClientKind { mail.account?.clientKind ?? mail.clientSetup.kind }

    /// Where the steps start: the Gmail MCP API's page, or Google's "Personal" form with the agent box ticked (§24).
    var consoleURL: URL {
        switch clientKind {
        case .personal:
            return URL(string: "https://console.cloud.google.com/auth/overview/personal?apis=ws,wsmcp&clientType=desktop&isAgent=true")!
        case .workspace:
            var c = URLComponents(string: "https://console.cloud.google.com/apis/library/gmailmcp.googleapis.com")!
            if let id = (try? appClient())?.projectId { c.queryItems = [URLQueryItem(name: "project", value: id)] }
            return c.url!
        }
    }

    /// The client the account itself signs in with.
    private func appClient() throws -> OAuthClientConfig {
        guard let a = mail.account else { return try OAuthClientConfig.load(kind: clientKind) }
        return try AccountClient(folder: mail.dataFolder, accountId: a.id).load(a.googleClient)
    }

    func openConsole() { NSWorkspace.shared.open(consoleURL) }

    static func steps(_ kind: GoogleClientKind) -> [(String, String)] {
        switch kind {
        case .workspace:
            return [
                ("Use MOSS Mail's project", "the Google Cloud project MOSS Mail already signs in with (no new project, no billing)"),
                ("Enable the Gmail MCP API", "APIs & Services → Library → Gmail MCP → Enable · this accepts Google's API terms and the Workspace AI Tools Addendum"),
                ("Add the read-only scope", "Google Auth Platform → Data access → add …/auth/gmail.readonly → Save"),
                ("Create the agent client", "Clients → Create client → Desktop app “MOSS Mail Agent” · check “Use this client for an AI-powered agent” (can’t be changed later)"),
                ("Save the JSON", "Download JSON, then press i here and pick it (or the setup agent's browser hands it over by itself)"),
            ]
        case .personal:
            return [
                ("Open Google’s page again", "with the same Gmail account · under Select Project pick the one MOSS Mail already uses (personal-mode-app)"),
                ("Agree and continue", "keep “Use this client for an AI-powered agent” ticked, tick Google’s data policy, press Continue"),
                ("Download the JSON", "Google shows this window only once · then press i here and pick the file"),
            ]
        }
    }
}

// MARK: - Views

/// Google's approval question for an agent's call, shown over everything with the app in front.
struct ApprovalOverlay: View {
    @EnvironmentObject private var model: AppModel
    let request: AgentAccess.ApprovalRequest
    let waiting: Int

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 10) {
                    Text("GOOGLE ASKS").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber).kerning(1)
                    Text("FROM \(request.by.uppercased())").font(Theme.mono(11.5, .semibold))
                        .foregroundStyle(Color(hex: 0x1A1408)).padding(.horizontal, 6).padding(.vertical, 2).background(Theme.amber)
                    if model.hub.several {
                        Text(model.accountTitle).font(Theme.mono(12.5, .semibold)).foregroundStyle(model.hub.color(of: model).terminal)
                    }
                    Text("gmail · \(request.tool)").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
                    Spacer()
                    TimelineView(.periodic(from: .now, by: 1)) { ctx in
                        Text("answer within \(Format.countdown(max(0, request.deadline.timeIntervalSince(ctx.date))))")
                            .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
                    }
                }
                Text(request.approval.question).font(Theme.mono(15, .medium)).foregroundStyle(Theme.bright)
                    .fixedSize(horizontal: false, vertical: true)
                if !request.approval.message.isEmpty {
                    Text(Self.markdown(request.approval.message))
                        .font(Theme.mono(13.5)).foregroundStyle(Theme.text).lineSpacing(4)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Theme.panel).overlay(Rectangle().stroke(Theme.border, lineWidth: 1))
                }
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(request.approval.choices.enumerated()), id: \.offset) { i, c in
                        let deny = c.id == "DENY_ONCE"
                        let primary = c.id == "ALLOW_ONCE"
                        HStack(spacing: 10) {
                            KeyCap(Self.key(for: c.id, index: i))
                            Text(c.label).font(Theme.mono(14, primary ? .semibold : .regular))
                            Spacer()
                            Text(Self.detail(c.id)).font(Theme.mono(12)).foregroundStyle(primary ? Theme.background.opacity(0.7) : Theme.faint)
                        }
                        .foregroundStyle(primary ? Theme.background : (deny ? Theme.redSoft : Theme.text))
                        .padding(.horizontal, 12).padding(.vertical, 7)
                        .background(primary ? Theme.amber : Color.clear)
                        .overlay(Rectangle().stroke(primary ? Color.clear : Theme.border, lineWidth: 1))
                    }
                }
                HStack(spacing: 6) {
                    Text("Google checks every read of mail from outside your organization. Nothing changes in Gmail; the agent only reads.")
                        .font(Theme.mono(12)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if waiting > 1 { Text("\(waiting - 1) more waiting").font(Theme.mono(12)).foregroundStyle(Theme.amberLight) }
                }
            }
            .padding(24)
            .frame(width: 680)
            .background(Color(hex: 0x11120D))
            .overlay(Rectangle().stroke(Theme.amber, lineWidth: 1))
        }
    }

    static func key(for id: String, index: Int) -> String {
        switch id {
        case "ALLOW_ONCE": return "↩"
        case "DENY_ONCE": return "esc"
        case "ALLOW_TOOL_ALWAYS": return "a"
        default: return "\(index + 1)"
        }
    }

    static func detail(_ id: String) -> String {
        switch id {
        case "ALLOW_ONCE": return "this call only"
        case "DENY_ONCE": return "the agent is told to stop"
        case "ALLOW_TOOL_ALWAYS": return "Google stops asking for this tool"
        case "ALLOW_OWNER_ALWAYS": return "Google stops asking for these senders"
        default: return ""
        }
    }

    static func markdown(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// The top bar's meter: what this Mac's agents asked Google today, and whether the team's limit is reached.
struct AgentUsageMeter: View {
    @ObservedObject var access: AgentAccess

    var body: some View {
        if access.signedIn {
            let u = access.usage
            HStack(spacing: 6) {
                Text("│").foregroundStyle(Theme.separator)
                Text("agents").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.dim)
                if u.limitReached {
                    Text("team limit · this Mac's mail until \(Format.clock(AgentUsage.nextReset()))").foregroundStyle(Theme.red)
                } else {
                    Text(u.used.formatted()).foregroundStyle(Theme.bright)
                }
                if access.waitingCount > 0 {
                    Text("● asks you").foregroundStyle(Theme.amber)
                }
            }
            .fixedSize()
            .help(tooltip(u))
        }
    }

    /// Only this Mac's use is known: the limit belongs to the Google client, which a team can share.
    static func line(_ u: AgentUsage) -> String {
        u.limitReached ? "Team limit reached · agents use the mail on this Mac until \(Format.clock(AgentUsage.nextReset()))"
            : "Your agent calls today: \(u.used.formatted())"
    }

    private func tooltip(_ u: AgentUsage) -> String {
        var lines = [Self.line(u), "a search counts 10, reading a thread 1 · Google allows 5,000 a day for everyone on the same client",
                     "resets \(Format.clock(AgentUsage.nextReset())) (midnight Pacific)"]
        let tools = u.byTool.sorted { $0.value > $1.value }.prefix(5).map { "\($0.key) \($0.value)" }
        if !tools.isEmpty { lines.append(tools.joined(separator: " · ")) }
        return lines.joined(separator: "\n")
    }
}

/// The agent-access block: on the sign-in step after Google sign-in, and in Settings → Account.
struct AgentAccessPanel: View {
    @ObservedObject var access: AgentAccess
    @ObservedObject private var chrome = ChromeCheck.shared
    var showSetupKeys = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("AGENT ACCESS · GOOGLE'S GMAIL MCP").font(Theme.mono(12, .semibold)).foregroundStyle(Theme.amber)
                Text("read-only · free").font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
            }
            Text("Agents on this Mac (Claude Code, Codex, Antigravity) read your Gmail through MOSS Mail: they run mossmail, MOSS Mail asks Google, and Google's approval questions appear here. Google requires a separate sign-in for agents, through a client marked for AI agents.")
                .font(Theme.mono(13)).foregroundStyle(Theme.dim).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 0) {
                row(done: access.hasClient, active: !access.hasClient, "agent client", access.hasClient ? "clients/agent.json" : "needed · see below")
                row(done: access.signedIn, active: access.hasClient && !access.signedIn,
                    "read-only sign-in", access.signingIn ? "waiting for Google in your browser…" : (access.signedIn ? (access.scope?.replacingOccurrences(of: "https://www.googleapis.com/auth/", with: "") ?? "signed in") : "↩ sign in"))
                row(done: access.testOK, active: access.signedIn && !access.testOK,
                    "test connection", access.testing ? "asking Google…" : (access.testResult ?? (access.signedIn ? "t test" : "after sign-in")))
            }
            .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
            if !access.hasClient && showSetupKeys {
                HStack(spacing: 10) {
                    Text(chrome.installed ? "a  Let an agent set it up" : "a  Get Google Chrome").font(Theme.mono(13.5, .semibold)).foregroundStyle(Theme.background)
                        .padding(.horizontal, 12).padding(.vertical, 6).background(Theme.amber)
                    Text(chrome.installed ? "about 3 minutes in MOSS Mail's project · it stops when Google needs you"
                         : "an agent can do it, but it needs Chrome, which isn't on this Mac")
                        .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer)
                }
                Text("OR DO IT YOURSELF").font(Theme.mono(11.5)).foregroundStyle(Theme.faint).padding(.top, 4)
                VStack(alignment: .leading, spacing: 7) {
                    ForEach(Array(AgentAccess.steps(access.clientKind).enumerated()), id: \.offset) { i, step in
                        HStack(alignment: .top, spacing: 0) {
                            Text("\(i + 1)").foregroundStyle(Theme.amber).frame(width: 24, alignment: .leading)
                            Text(step.0).foregroundStyle(Theme.bright).frame(width: 220, alignment: .leading)
                            Text(step.1).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .font(Theme.mono(13))
            }
            if access.signedIn {
                Text(AgentUsageMeter.line(access.usage)).font(Theme.mono(12.5))
                    .foregroundStyle(access.usage.limitReached ? Theme.red : Theme.dim)
            }
            if let e = access.error { Text(e).font(Theme.mono(13)).foregroundStyle(Theme.red).textSelection(.enabled) }
        }
    }

    private func row(done: Bool, active: Bool, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 0) {
            Group {
                if done { Text("✓").foregroundStyle(Theme.green) }
                else if active { Text("›").foregroundStyle(Theme.amber) }
                else { Text("·").foregroundStyle(Theme.faint) }
            }
            .frame(width: 32, alignment: .leading)
            Text(title).foregroundStyle(active ? Theme.bright : (done ? Theme.text : Theme.dim)).frame(width: 220, alignment: .leading)
            Text(detail).foregroundStyle(active ? Theme.amber : Theme.dimmer).lineLimit(1).truncationMode(.middle)
            Spacer()
        }
        .font(Theme.mono(13.5))
        .padding(.vertical, 9)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

/// The sign-in step after Google sign-in (and `g` in Settings → Account): set up agent access, or skip.
struct AgentAccessStepView: View {
    @EnvironmentObject private var mail: MailController
    @ObservedObject var access: AgentAccess
    @ObservedObject var sessions: AgentSessions

    var body: some View {
        Group {
            if let agent = sessions.session(kind: .googleSetup) {
                HStack(spacing: 0) {
                    ScrollView { VStack(alignment: .leading, spacing: 14) { content }.padding(28) }
                        .frame(width: 640)
                    Rectangle().fill(Theme.border).frame(width: 1)
                    SetupAgentPane(session: agent, sessions: sessions)
                }
                .clipped()
            } else {
                CenteredPanel(width: 860) { content }
            }
        }
        .onReceive(Timer.publish(every: 2, tolerance: 0.5, on: .main, in: .common).autoconnect()) { _ in
            access.adoptDownloadedClient()
            if !access.hasClient { access.reload() }
        }
    }

    @ViewBuilder private var content: some View {
        Text("› MOSS MAIL").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber).kerning(1)
        Text("Let your agents read Gmail through MOSS Mail.").font(Theme.mono(19, .medium)).foregroundStyle(Theme.bright)
        Text("without this step they can already read the mail stored on this Mac, in every account").font(Theme.mono(13)).foregroundStyle(Theme.dim)
        AgentAccessPanel(access: access)
        HStack(spacing: 16) {
            if access.signedIn {
                Text("↩  Continue").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.background)
                    .padding(.horizontal, 16).padding(.vertical, 8).background(Theme.amber)
            } else if access.hasClient {
                Text("↩  Sign in for agents").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.background)
                    .padding(.horizontal, 16).padding(.vertical, 8).background(Theme.amber)
            }
            if !access.hasClient { KeyHint("i", label: "import client JSON"); KeyHint("o", label: "Cloud Console") }
            KeyHint("s", label: access.signedIn ? "done" : "skip for now · Settings → Accounts later")
            KeyHint("h", label: "guide")
        }
        .padding(.top, 6)
    }
}
