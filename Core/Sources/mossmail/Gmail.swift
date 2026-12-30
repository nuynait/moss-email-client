import Foundation
import MossMailCore

// `mossmail gmail …`: Google's Gmail MCP server for agents (DESIGN.md §37). Step 1 calls Google from the CLI
// directly; the app's relay takes these calls over in step 2.

let gmailUsage = """
  gmail search <query> [--max N] [--json]   search all of Gmail through Google's Gmail MCP (counts 10)
  gmail thread <thread-id> [--json]         read a thread from Google (costs 1) · read local ones with mossmail thread
  gmail tools [--json]                      the tools Google's Gmail MCP server offers (free)
  gmail call <tool> [--args '<json>']       run any read tool (cost: see gmail tools)
  gmail usage [--json]                      what agents on this Mac asked Google today, and whether the team's limit is reached
  launch                                    start MOSS Mail (ask the user first) and wait until it answers

    gmail commands go through the running app (exit 8 when it is not running). Google may ask the user to
    approve a read in the app; the command waits for the answer (--wait <seconds>, default 300).

"""

/// Runs async work from the synchronous CLI.
func blocking<T>(_ work: @escaping () async throws -> T) -> Result<T, Error> {
    let sem = DispatchSemaphore(value: 0)
    var out: Result<T, Error>?
    Task.detached {
        do { out = .success(try await work()) } catch { out = .failure(error) }
        sem.signal()
    }
    sem.wait()
    return out!
}

func usageLine(_ u: AgentUsage) -> String {
    let reset = DateFormatter.localizedString(from: AgentUsage.nextReset(), dateStyle: .none, timeStyle: .short)
    if u.limitReached { return "Gmail MCP: team limit reached · this Mac's agents used \(u.used) today · resets \(reset)" }
    return "Gmail MCP: this Mac's agents used \(u.used) today · resets \(reset)"
}

func usageJSON(_ u: AgentUsage) -> [String: Any] {
    ["day": u.day, "used": u.used, "teamLimit": AgentUsage.dailyLimit, "calls": u.calls,
     "byTool": u.byTool, "limitReached": u.limitReached,
     "resetsAt": ISO8601DateFormatter().string(from: AgentUsage.nextReset())]
}

func failGmail(_ error: Error) -> Never {
    switch error {
    case let p as AgentGmail.Problem:
        if case .dailyLimit = p { fail("mossmail: \(p)", .dailyLimit) }
        fail("mossmail: \(p)", .notFound)
    case let f as GmailMCPClient.Failure:
        if f.kind == .dailyLimit { fail("mossmail: \(f)", .dailyLimit) }
        fail("mossmail: \(f)", .google)
    default:
        fail("mossmail: \(error)", .google)
    }
}

/// Sends one request to the app's relay; exit 8 when the app is not running.
func relay(_ request: [String: Any], timeout: TimeInterval) -> [String: Any] {
    do { return try Relay.send(request, path: Relay.socketPath(DataPaths(root: folder.path)), timeout: timeout) }
    catch Relay.ClientError.notRunning {
        fail("mossmail: MOSS Mail is not running. Ask the user whether to start it, then run: mossmail launch", .appNotRunning)
    } catch {
        fail("mossmail: \(error)", .google)
    }
}

/// Prints a relay answer and exits with its code.
func finish(_ answer: [String: Any], tool: String, json: Bool, account: String) -> Never {
    let agent = AgentGmail(folder: folder, accountId: account)
    // Which found threads are already in the local copy: read those with `mossmail thread` (free).
    var answer = answer
    if tool == "search_threads", let result = answer["result"] as? [String: Any],
       let threads = (result["structuredContent"] as? [String: Any])?["threads"] as? [[String: Any]] {
        let index = openIndex()
        let ids = threads.compactMap { $0["id"] as? String }
        let local = ids.filter { index.contains(account: account, threadId: $0) }
        answer["localThreadIds"] = local
        if !json, !local.isEmpty {
            FileHandle.standardError.write(Data(("already in the local copy (read free with mossmail thread): " + local.joined(separator: " ") + "\n").utf8))
        }
    }
    if json {
        var out = answer
        out["usage"] = usageJSON(agent.usage)
        printJSON(out)
    } else if (answer["ok"] as? Bool) == true, let result = answer["result"] as? [String: Any] {
        print(GmailMCPClient.text(of: result))
    } else {
        FileHandle.standardError.write(Data(("mossmail: " + (answer["error"] as? String ?? "failed") + "\n").utf8))
    }
    if !json { FileHandle.standardError.write(Data((usageLine(agent.usage) + "\n").utf8)) }
    switch answer["outcome"] as? String {
    case "complete": exit((answer["isError"] as? Bool) == true ? Exit.google.rawValue : Exit.ok.rawValue)
    case "declined": exit(Exit.declined.rawValue)
    case "unanswered": exit(Exit.approvalNeeded.rawValue)
    case "dailyLimit": exit(Exit.dailyLimit.rawValue)
    case "notSignedIn": exit(Exit.notFound.rawValue)
    default: exit(Exit.google.rawValue)
    }
}

func runGmail(_ words: [String]) {
    requireFolder()
    let (pos, opts, flags) = parseOptions(words)
    let account = resolveAccount(opts)
    let agent = AgentGmail(folder: folder, accountId: account)
    let json = flags.contains("json")
    let by = opts["by"] ?? ProcessInfo.processInfo.environment["MOSSMAIL_BY"] ?? "agent"
    let wait = Double(opts["wait"] ?? "") ?? 300

    func call(_ tool: String, _ args: [String: Any]) -> Never {
        let answer = relay(["op": "call", "tool": tool, "args": args, "by": by, "wait": wait, "account": account],
                           timeout: wait + 120)
        finish(answer, tool: tool, json: json, account: account)
    }

    switch pos.first {
    case "search":
        let query = pos.dropFirst().joined(separator: " ")
        guard !query.isEmpty else { fail("usage: mossmail gmail search <query> [--max N]", .usage) }
        call("search_threads", ["query": query, "pageSize": min(50, max(1, Int(opts["max"] ?? "") ?? 20))])

    case "thread":
        guard pos.count >= 2 else { fail("usage: mossmail gmail thread <thread-id>", .usage) }
        call("get_thread", ["threadId": pos[1], "messageFormat": opts["format"] ?? "FULL_CONTENT"])

    case "call":
        guard pos.count >= 2 else { fail("usage: mossmail gmail call <tool> [--args '<json>']", .usage) }
        var arguments: [String: Any] = [:]
        if let a = opts["args"] {
            guard let o = try? JSONSerialization.jsonObject(with: Data(a.utf8)) as? [String: Any] else {
                fail("mossmail: --args must be a JSON object", .usage)
            }
            arguments = o
        }
        call(pos[1], arguments)

    case "tools":
        let answer = relay(["op": "tools", "by": by, "account": account], timeout: 60)
        guard (answer["ok"] as? Bool) == true, let tools = answer["tools"] as? [[String: Any]] else {
            fail("mossmail: " + (answer["error"] as? String ?? "failed"), .google)
        }
        if json { printJSON(["tools": tools]); break }
        for t in tools.sorted(by: { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }) {
            let name = t["name"] as? String ?? "?"
            let desc = (t["description"] as? String ?? "").split(separator: "\n").first.map(String.init) ?? ""
            let props = ((t["inputSchema"] as? [String: Any])?["properties"] as? [String: Any])?.keys.sorted() ?? []
            print("\(name)  [cost \(AgentUsage.cost(of: name))]  (\(props.joined(separator: ", ")))")
            if !desc.isEmpty { print("    \(desc.prefix(160))") }
        }

    case "usage":
        let u = agent.usage
        if json { printJSON(usageJSON(u)) } else { print(usageLine(u)) }

    case "signin":
        // Normally done on MOSS Mail's sign-in page (Settings → Account → Agent access). Kept for setup by hand.
        if let src = opts["client"] {
            do { try agent.installClient(from: (src as NSString).expandingTildeInPath) }
            catch { fail("mossmail: \(error) (download the Desktop app client's JSON from Google Cloud)", .usage) }
            print("client saved to \(agent.paths.agentClient)")
        }
        guard let record = MailStore(folder: folder, accountId: account).loadAccount() else {
            fail("mossmail: the account has not signed in yet", .notFound)
        }
        let config: OAuthClientConfig
        do { config = try agent.clientConfig() } catch { failGmail(error) }
        let signIn = GoogleSignIn(config: config, scopes: GoogleScopes.agent, loginHint: record.email)
        let result = blocking { () async throws -> TokenResponse in
            let url = try await signIn.prepare()
            print("opening the browser for the AI-agent sign-in (\(record.email), read-only)…")
            let open = Process()
            open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            open.arguments = [url.absoluteString]
            try open.run()
            return try await signIn.waitForTokens()
        }
        switch result {
        case .failure(let e): fail("mossmail: sign-in failed: \(e)", .google)
        case .success(let tokens):
            guard let refresh = tokens.refresh_token else { fail("mossmail: Google returned no refresh token", .google) }
            do {
                try TokenFile.save(refresh, email: record.email, scope: tokens.scope, folder: folder, accountId: account, kind: .agent)
            } catch { fail("mossmail: could not save the sign-in: \(error)", .google) }
            print("signed in · token saved to \(TokenFile.path(folder: folder, accountId: account, kind: .agent))")
        }

    default:
        fail("usage:\n" + gmailUsage, .usage)
    }
}

/// `mossmail launch`: starts the app and waits (up to 30 s) until its relay answers.
func runLaunch() {
    requireFolder()
    let path = Relay.socketPath(DataPaths(root: folder.path))
    if (try? Relay.send(["op": "ping"], path: path, timeout: 5)) != nil { print("MOSS Mail is running"); return }
    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    open.arguments = ["-g", "-b", AppSignal.bundleId]
    try? open.run()
    open.waitUntilExit()
    for _ in 0..<60 {
        if (try? Relay.send(["op": "ping"], path: path, timeout: 5)) != nil { print("MOSS Mail is running"); return }
        Thread.sleep(forTimeInterval: 0.5)
    }
    fail("mossmail: MOSS Mail did not start answering within 30 s", .appNotRunning)
}
