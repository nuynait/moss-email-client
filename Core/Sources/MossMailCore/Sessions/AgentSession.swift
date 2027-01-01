import Foundation

/// An agent session the app starts and owns (DESIGN.md §13, §25): a Claude, Codex or Antigravity CLI the app runs in
/// its own tmux server and shows in the in-app agent pane. Stored as `sessions/<id>/session.json`.
public struct AgentSessionRecord: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        /// Sets up the Google OAuth client from the Login screen (§24).
        case googleSetup = "google-setup"
        /// One per thread: follow-ups, summaries, help with a reply (§13).
        case thread
        /// The app agent: search by description, help writing a new email (§23.1).
        case app
        /// Repairs the library after a step of its update failed (§45).
        case repair

        /// Kinds whose work drives a browser (agent-browser): they need a local socket and Chrome, which Codex's
        /// sandbox blocks.
        public var usesBrowser: Bool { self == .googleSetup }
    }

    public enum Agent: String, Codable, Sendable, CaseIterable {
        case claude, codex, antigravity

        public var title: String {
            switch self {
            case .claude: return "Claude Code"
            case .codex: return "Codex"
            case .antigravity: return "Antigravity"
            }
        }

        /// The command the app runs (found on the user's login-shell PATH).
        public var binary: String {
            switch self {
            case .claude: return "claude"
            case .codex: return "codex"
            case .antigravity: return "agy"
            }
        }
    }

    public var version = 1
    public var id: String
    public var kind: Kind
    public var agent: Agent
    /// Chosen when the session started; passed as launch flags so the agent's own saved defaults don't decide.
    public var model: String?
    public var effort: String?
    public var title: String
    public var accountId: String?
    /// `accountId` of a session that was started for all accounts. No account has this id.
    public static let everyAccount = "all"
    public var threadId: String?
    public var createdAt: Date
    /// The session's working folder (`sessions/<id>/work`); its `.claude/skills` holds the app's skills.
    public var workdir: String
    /// The tmux session name on the app's own tmux server.
    public var tmuxSession: String
    /// The agent's own id for the conversation, so a stopped session opens where it was left (DESIGN.md §43.3).
    public var conversationId: String?

    public init(id: String = AgentSessionRecord.newId(), kind: Kind, agent: Agent = .claude, model: String? = nil,
                effort: String? = nil, title: String, accountId: String? = nil, threadId: String? = nil,
                createdAt: Date = Date(), workdir: String) {
        self.id = id
        self.kind = kind
        self.agent = agent
        self.model = model
        self.effort = effort
        self.title = title
        self.accountId = accountId
        self.threadId = threadId
        self.createdAt = createdAt
        self.workdir = workdir
        self.tmuxSession = "mm-" + id
        // Claude takes the id from us; the other two make their own (AgentConversation finds it).
        self.conversationId = agent == .claude ? UUID().uuidString.lowercased() : nil
    }

    /// `s-yyyyMMdd-HHmm-xxxx`, readable and sortable like draft ids.
    public static func newId(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmm"
        let suffix = String(UUID().uuidString.lowercased().filter(\.isHexDigit).prefix(4))
        return "s-\(f.string(from: now))-\(suffix)"
    }

    /// The shell command that starts the agent in its working folder: model and effort as flags, the first prompt
    /// read from `prompt.md` (never interpolated), passed after `--` where a flag takes a list.
    /// - `resume`: goes on with this conversation instead of starting one.
    /// - `prompt` false: opens the agent without a first message (the person opened the pane).
    public func launchCommand(allowedTools: [String] = [], resume: String? = nil, prompt: Bool = true) -> String {
        func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
        let resume = resume.flatMap { AgentConversation.isId($0) ? $0 : nil }
        let message = "\"$(cat prompt.md)\""
        var parts = ["exec", agent.binary]
        switch agent {
        case .claude:
            if let resume { parts += ["--resume", q(resume)] } else if let conversationId { parts += ["--session-id", q(conversationId)] }
            if let model { parts += ["--model", q(model)] }
            if let effort { parts += ["--effort", q(effort)] }
            // Thread sessions write only in their own folder (thread.md in, .mossmail/summary.json out).
            if kind == .thread { parts += ["--permission-mode", "acceptEdits"] }
            if !allowedTools.isEmpty { parts += ["--allowedTools"] + allowedTools.map(q) }
            if prompt { parts += ["--", message] }
        case .codex:
            if resume != nil { parts.append("resume") }
            // No update banner in an app pane.
            parts += ["-c", q("check_for_update_on_startup=false")]
            if kind.usesBrowser {
                // The browser needs a local socket, network and Chrome's profile. Codex keeps its sandbox
                // (workspace-write) with network on and only the folders the browser work needs made writable.
                let roots = browserWritableRoots.map { "\"\($0)\"" }.joined(separator: ",")
                parts += ["--sandbox", "workspace-write",
                          "-c", q("sandbox_workspace_write.network_access=true"),
                          "-c", q("sandbox_workspace_write.writable_roots=[\(roots)]")]
            } else if kind == .thread {
                parts += ["--sandbox", "workspace-write"]
            }
            if let model { parts += ["-m", q(model)] }
            if let effort { parts += ["-c", q("model_reasoning_effort=" + effort)] }
            if resume != nil || prompt { parts.append("--") }
            if let resume { parts.append(q(resume)) }
            if prompt { parts.append(message) }
        case .antigravity:
            // Antigravity sessions always skip permission prompts (a decision, DESIGN.md §25); the first prompt goes through --prompt-interactive.
            parts.append("--dangerously-skip-permissions")
            if let model { parts += ["--model", q(model)] }
            if let effort { parts += ["--effort", q(effort)] }
            if let resume { parts += ["--conversation", q(resume)] }
            if prompt { parts += ["--prompt-interactive", message] }
        }
        return parts.joined(separator: " ")
    }

    /// Folders a browser session may write besides its working folder: agent-browser's sockets (the app's folder,
    /// and ~/.agent-browser where Codex's shell puts them). The browser, its profile and downloads are the app's;
    /// the agent only connects to it over CDP and never writes the client file.
    public var browserWritableRoots: [String] {
        [DataPaths(sessionWorkdir: workdir).browserSockets, NSHomeDirectory() + "/.agent-browser"]
    }

    /// Claude Code keeps a session's transcript under `~/.claude/projects/<slug of the working folder>/`. Each app
    /// session has its own working folder, so that project folder holds only this session's history.
    /// The agents note the folder's real path: a data folder reached through a link has another name there.
    /// Resolved as far as it exists: the library may have been moved away.
    var realWorkdir: String {
        var dir = workdir, rest = ""
        while dir != "/", !dir.isEmpty {
            if let p = realpath(dir, nil) { defer { free(p) }; return String(cString: p) + rest }
            rest = "/" + (dir as NSString).lastPathComponent + rest
            dir = (dir as NSString).deletingLastPathComponent
        }
        return workdir
    }

    public var claudeProjectFolder: String { claudeProjectFolder(home: NSHomeDirectory()) }

    /// Claude turns everything but letters and digits into "-" (a data folder can have spaces in its path).
    func claudeProjectFolder(home: String) -> String {
        home + "/.claude/projects/" + String(realWorkdir.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }
}

/// Reads and writes session records in the data folder; every change is logged to `events.jsonl`.
public struct AgentSessionStore: Sendable {
    public let folder: DataFolder

    public init(folder: DataFolder) { self.folder = folder }

    var root: String { folder.path + "/sessions" }
    public func directory(_ id: String) -> String { root + "/" + id }
    public func workdir(_ id: String) -> String { directory(id) + "/work" }

    public func list() -> [AgentSessionRecord] {
        let ids = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        return ids.filter { $0.hasPrefix("s-") }.compactMap(load).sorted { $0.createdAt < $1.createdAt }
    }

    public func load(_ id: String) -> AgentSessionRecord? {
        folder.readJSON(AgentSessionRecord.self, at: directory(id) + "/session.json")
    }

    /// Creates the record and its working folder (the folder is filled by the caller: skills, prompt).
    public func create(_ record: AgentSessionRecord, by who: String = "app") throws {
        try folder.writeJSON(record, to: directory(record.id) + "/session.json")
        try FileManager.default.createDirectory(atPath: record.workdir, withIntermediateDirectories: true)
        try EventLog(folder: folder).append(Event(type: "session.created", account: record.accountId, by: who,
                                                  fields: ["sessionId": record.id, "kind": record.kind.rawValue,
                                                           "agent": record.agent.rawValue]))
    }

    /// Saves a changed record (its conversation id). Not logged: nothing about the session itself changed.
    public func update(_ record: AgentSessionRecord) throws {
        guard load(record.id) != nil else { return }
        try folder.writeJSON(record, to: directory(record.id) + "/session.json")
    }

    /// The library was moved, or it is a copy of another one (§44): its sessions work in their folders here. Claude
    /// keeps a conversation under the folder's path, so it gets a copy under the new one; the other two agents start a
    /// new conversation.
    public func followMove(home: String = NSHomeDirectory()) {
        let fm = FileManager.default
        for old in list() where old.workdir != workdir(old.id) && fm.fileExists(atPath: workdir(old.id)) {
            var r = old
            r.workdir = workdir(old.id)
            if old.agent == .claude {
                let from = old.claudeProjectFolder(home: home), to = r.claudeProjectFolder(home: home)
                if from != to, fm.fileExists(atPath: from), !fm.fileExists(atPath: to) { try? fm.copyItem(atPath: from, toPath: to) }
            } else {
                r.conversationId = nil
            }
            try? update(r)
        }
    }

    /// Archive = delete forever (§13): the session folder and the agent's transcript. The caller stops the process.
    public func delete(_ record: AgentSessionRecord, by who: String = "app") throws {
        try folder.remove(directory(record.id))
        if record.agent == .claude {
            let project = record.claudeProjectFolder
            // Only the folder named after this session's own working folder; nothing else under ~/.claude.
            if project.hasSuffix("-sessions-" + record.id + "-work"),
               FileManager.default.fileExists(atPath: project) {
                try? FileManager.default.removeItem(atPath: project)
            }
        }
        try EventLog(folder: folder).append(Event(type: "session.deleted", account: record.accountId, by: who,
                                                  fields: ["sessionId": record.id, "kind": record.kind.rawValue]))
    }
}
