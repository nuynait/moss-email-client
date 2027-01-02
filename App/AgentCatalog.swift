import Foundation
import MossMailCore

/// What a new session runs: the agent, its model and its effort (DESIGN.md §25).
struct AgentChoice: Equatable {
    var agent: AgentSessionRecord.Agent
    var model: String
    var effort: String?
}

/// The agents, models and efforts the new-session picker offers. Claude's and Antigravity's lists are kept by
/// hand; Codex's come from Codex's own model cache, so they stay
/// current without an app update.
enum AgentCatalog {
    struct Model: Equatable, Identifiable {
        var id: String
        var label: String
        var efforts: [String]
        var defaultEffort: String?
    }

    static func models(for agent: AgentSessionRecord.Agent) -> [Model] {
        switch agent {
        case .claude:
            let efforts = ["low", "medium", "high", "xhigh", "max"]
            return [("opus", "Opus 5.6"), ("fable", "Fable 5.2"), ("sonnet", "Sonnet 5.6"), ("haiku", "Haiku 5.5")]
                .map { Model(id: $0.0, label: $0.1, efforts: efforts, defaultEffort: "high") }
        case .codex:
            return codexModels()
        case .antigravity:
            return [("gemini-4-neon", "Gemini 4 Neon", ["low", "medium", "high", "xhigh"]),
                    ("gemini-4-carbon", "Gemini 4 Carbon", ["low", "medium", "high"]),
                    ("gemini-4-hydrogen", "Gemini 4 Hydrogen", ["low", "medium", "high", "xhigh"]),
                    ("claude-opus-5-5", "Claude Opus 5.5", ["low", "medium", "high"]),
                    ("claude-sonnet-5-5", "Claude Sonnet 5.5", ["low", "medium", "high"]),
                    ("gemini-pro-orchestrator-neon", "Orchestrator (Neon)", []),
                    ("gemini-pro-orchestrator", "Orchestrator (Carbon)", []),
                    ("gemini-pro-orchestrator-argon", "Orchestrator (Argon)", [])]
                .map { Model(id: $0.0, label: $0.1, efforts: $0.2, defaultEffort: $0.2.contains("medium") ? "medium" : $0.2.first) }
        }
    }

    /// Codex's list, read again only when its file changed (looked at no more than every 5 s): views draw model
    /// names on every redraw, and a file read and JSON parse each time made moving through the list slow.
    private static let codexLock = NSLock()
    nonisolated(unsafe) private static var codexCache: (models: [Model], modified: Date?, checked: Date)?

    private static func codexModels() -> [Model] {
        codexLock.lock()
        defer { codexLock.unlock() }
        let now = Date()
        if let c = codexCache, now.timeIntervalSince(c.checked) < 5 { return c.models }
        let path = NSHomeDirectory() + "/.codex/models_cache.json"
        let modified = (try? FileManager.default.attributesOfItem(atPath: path))?[.modificationDate] as? Date
        if let c = codexCache, c.modified == modified {
            codexCache?.checked = now
            return c.models
        }
        let models = readCodexModels(path)
        codexCache = (models, modified, now)
        return models
    }

    /// `~/.codex/models_cache.json`: the models Codex lists in its own picker, with their reasoning levels.
    private static func readCodexModels(_ path: String) -> [Model] {
        guard let data = FileManager.default.contents(atPath: path),
              let obj = try? JSONSerialization.jsonObject(with: data) else { return fallbackCodex }
        let list = (obj as? [String: Any])?["models"] as? [[String: Any]] ?? (obj as? [[String: Any]]) ?? []
        let models: [Model] = list.compactMap { m in
            guard let slug = m["slug"] as? String, (m["visibility"] as? String ?? "list") == "list" else { return nil }
            let levels = (m["supported_reasoning_levels"] as? [Any] ?? []).compactMap { e -> String? in
                (e as? [String: Any])?["effort"] as? String ?? e as? String
            }
            return Model(id: slug, label: m["display_name"] as? String ?? slug, efforts: levels,
                         defaultEffort: m["default_reasoning_level"] as? String)
        }
        return models.isEmpty ? fallbackCodex : models
    }

    private static let fallbackCodex = [Model(id: "gpt-6.2-astra", label: "GPT-6.2-Astra",
                                              efforts: ["low", "medium", "high", "xhigh", "max"], defaultEffort: "medium")]

    /// Filled in the background at launch (`refreshInstalled`), so opening the picker doesn't wait for a shell.
    @MainActor static var installedCache: Set<AgentSessionRecord.Agent>?

    @MainActor static func refreshInstalled() {
        Task.detached {
            let found = installed()
            await MainActor.run { installedCache = found }
        }
    }

    /// Which agents are installed, by `command -v` in a login shell with `pathSetup`. An agent that isn't found there
    /// can still be on the PATH of the person's own terminal (nvm and other installers write to `.zshrc`, which only an
    /// interactive shell reads): that PATH is read once, and the agent's folder remembered.
    nonisolated static func installed() -> Set<AgentSessionRecord.Agent> {
        let all = AgentSessionRecord.Agent.allCases
        let names = all.map(\.binary).joined(separator: " ")
        let r = try? AgentSessions.run("/bin/zsh", ["-l", "-c", pathSetup + "\nfor c in \(names); do command -v $c >/dev/null && echo $c; done"])
        var found = Set((r?.stdout ?? "").split(separator: "\n").map(String.init))
        let missing = all.map(\.binary).filter { !found.contains($0) }
        if !missing.isEmpty {
            let dirs = terminalPath()
            var extra: [String] = []
            for name in missing {
                guard let dir = dirs.first(where: { FileManager.default.isExecutableFile(atPath: $0 + "/" + name) }) else { continue }
                found.insert(name)
                if !extra.contains(dir) { extra.append(dir) }
            }
            if !extra.isEmpty {
                let known = UserDefaults.standard.stringArray(forKey: "agentFolders") ?? []
                UserDefaults.standard.set(extra + known.filter { !extra.contains($0) }, forKey: "agentFolders")
            }
        }
        return Set(all.filter { found.contains($0.binary) })
    }

    /// A shell line that adds the usual places of agent CLIs after the person's own PATH.
    nonisolated static var pathSetup: String {
        let known = (UserDefaults.standard.stringArray(forKey: "agentFolders") ?? []).filter { !$0.contains("\"") && !$0.contains("$") && !$0.contains("`") }
        let dirs = ["$HOME/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "$HOME/.bun/bin", "$HOME/.npm-global/bin"] + known
        return "export PATH=\"$PATH:\(dirs.joined(separator: ":"))\""
    }

    /// The PATH of the person's terminal: their login shell, started as a terminal starts it. A shell that hangs is
    /// stopped after 6 s.
    nonisolated static func terminalPath() -> [String] {
        let shell = getpwuid(getuid()).flatMap { $0.pointee.pw_shell }.map { String(cString: $0) } ?? "/bin/zsh"
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-l", "-i", "-c", "/usr/bin/printenv PATH"]
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let stop = DispatchWorkItem { if p.isRunning { kill(p.processIdentifier, SIGKILL) } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: stop)
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        stop.cancel()
        // The shell's own greeting can come before it.
        guard let line = text.split(separator: "\n").last(where: { $0.contains("/usr/bin") && $0.contains(":") }) else { return [] }
        return line.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") }
    }

    // MARK: defaults

    /// The last choice for each agent, else the agent's own configured default, else the first model.
    static func defaultChoice(for agent: AgentSessionRecord.Agent) -> AgentChoice {
        let models = models(for: agent)
        let d = UserDefaults.standard
        if let m = d.string(forKey: "agentModel-\(agent.rawValue)"), let model = models.first(where: { $0.id == m }) {
            let e = d.string(forKey: "agentEffort-\(agent.rawValue)")
            return AgentChoice(agent: agent, model: model.id,
                               effort: e.flatMap { model.efforts.contains($0) ? $0 : nil } ?? model.defaultEffort)
        }
        var preferred: (String?, String?) = (nil, nil)
        switch agent {
        case .claude: preferred = ("opus", "high")
        case .codex: preferred = codexConfigured()
        case .antigravity: preferred = ("gemini-4-neon", "medium")
        }
        let model = models.first { $0.id == preferred.0 } ?? models.first
        let effort = preferred.1.flatMap { model?.efforts.contains($0) == true ? $0 : nil } ?? model?.defaultEffort
        return AgentChoice(agent: agent, model: model?.id ?? "", effort: effort)
    }

    static var lastAgent: AgentSessionRecord.Agent {
        UserDefaults.standard.string(forKey: "agentLast").flatMap(AgentSessionRecord.Agent.init) ?? .claude
    }

    static func remember(_ c: AgentChoice) {
        let d = UserDefaults.standard
        d.set(c.agent.rawValue, forKey: "agentLast")
        d.set(c.model, forKey: "agentModel-\(c.agent.rawValue)")
        d.set(c.effort, forKey: "agentEffort-\(c.agent.rawValue)")
    }

    /// `model` and `model_reasoning_effort` at the top of `~/.codex/config.toml`.
    private static func codexConfigured() -> (String?, String?) {
        guard let text = try? String(contentsOfFile: NSHomeDirectory() + "/.codex/config.toml", encoding: .utf8) else { return (nil, nil) }
        var model: String?, effort: String?
        for line in text.split(separator: "\n") {
            if line.hasPrefix("[") { break }
            let parts = line.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            let value = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if parts[0] == "model" { model = value }
            if parts[0] == "model_reasoning_effort" { effort = value }
        }
        return (model, effort)
    }
}

/// What the app puts in a session's working folder so any agent gets the same skills and rules: `skills/` (every
/// agent), `.claude/skills/` (Claude's own skill loader), and `AGENTS.md` / `CLAUDE.md` / `GEMINI.md`, the context
/// file each agent reads at start, all with the same text.
enum SessionContext {
    /// The data folder paths a browser session needs (everything the app stores is in the data folder).
    static func dataPaths(_ record: AgentSessionRecord) -> DataPaths { DataPaths(sessionWorkdir: record.workdir) }

    static func dataPathsText(_ record: AgentSessionRecord) -> String {
        let p = dataPaths(record)
        return """
        ## MOSS Mail's data folder

        Everything MOSS Mail stores is in its data folder, `\(p.root)`.
        - Google client files: `\(p.client(.workspace))` and `\(p.client(.personal))`.
        - The browser's downloads land in `\(p.downloads)`; MOSS Mail moves a downloaded client JSON from there to
          the client file within a few seconds. Do not move, open or `cat` those files yourself.

        """
    }

    /// `./wake-me [--browser] "message"` (skill mossmail-wake-up): writes a note in this folder that MOSS Mail turns
    /// into a popup (WakeCenter). Only a file write inside the working folder, so every agent's sandbox allows it.
    static let wakeScript = """
    #!/bin/bash
    # Written by MOSS Mail. Wakes the person with a MOSS Mail popup. Usage: ./wake-me [--browser] "message"
    open=app
    if [ "$1" = "--browser" ]; then open=browser; shift; fi
    msg="$*"
    if [ -z "$msg" ]; then echo 'usage: ./wake-me [--browser] "message"' >&2; exit 2; fi
    dir="$(cd "$(dirname "$0")" && pwd)/.mossmail/wake"
    mkdir -p "$dir" || exit 1
    f="$dir/$(date +%s)-$$"
    printf 'open=%s\n%s\n' "$open" "$msg" > "$f.tmp" && mv "$f.tmp" "$f.txt" || exit 1
    echo "MOSS Mail is waking the person. End your turn now; their reply arrives as the next message."

    """

    static let browserRules = """
    ## The browser

    MOSS Mail has opened a Google Chrome window for this session (its own profile, never the person's everyday
    Chrome). `./agent-browser` in this folder is the agent-browser that comes with MOSS Mail, connected to that window:
    `./agent-browser open <url>`, `./agent-browser snapshot -i`, `click`, `fill`.
    - Where the skill `agent-browser` writes `agent-browser …` or `npx agent-browser …`, run `./agent-browser …`. Never
      install agent-browser or a browser, and never use another copy on this Mac.
    - Never pass `--headed`, `--profile`, `--session`, `--cdp` or `--auto-connect`, and never start another
      browser or Chrome yourself.
    - Never run `./agent-browser close`: the window is the person's too; they sign in there.
    - If it cannot connect, the person closed the window: ask them to press `b` in MOSS Mail to open it again, then
      retry.
    - `./google-client workspace`, `personal` or `agent` checks that client file: it waits for it, then prints its type,
      client id and project id, never the secret. This Mac may have no Python, Node or Homebrew: don't use them.

    """

    static func write(for record: AgentSessionRecord, prompt: String) throws {
        let fm = FileManager.default
        let work = URL(fileURLWithPath: record.workdir)
        var skillNames: [String] = []
        if let skills = Bundle.main.resourceURL?.appendingPathComponent("Skills"), fm.fileExists(atPath: skills.path) {
            try fm.copyItem(at: skills, to: work.appendingPathComponent("skills"))
            if record.agent == .claude {
                try fm.createDirectory(at: work.appendingPathComponent(".claude"), withIntermediateDirectories: true)
                try fm.copyItem(at: skills, to: work.appendingPathComponent(".claude/skills"))
            }
            skillNames = ((try? fm.contentsOfDirectory(atPath: skills.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
        let list = skillNames.map { "- `\($0)`: read `skills/\($0)/SKILL.md`" }.joined(separator: "\n")
        let context = """
        # MOSS Mail agent session

        You are running inside MOSS Mail, a native Mac mail app, as one of its app-managed agent sessions
        (\(record.kind.rawValue): \(record.title)). The person sees you in a pane inside the app and answers you there.

        ## Skills from the app

        Use these skills; they come with the app. Read a skill's SKILL.md before doing its task, and follow it.

        \(list)

        ## Rules

        - When you need the person (sign in, verify, accept terms, a decision, or the task is done), wake them with
          `./wake-me` (skill `mossmail-wake-up`), then end your turn and wait for their reply.
        - Never send email. Only the app sends, after the person confirms.
        - Never print, paste or log secrets (client secrets, tokens, passwords, codes).
        - Stop and ask the person whenever a website wants them to sign in, verify or accept terms.
        - Everything happens here, inside MOSS Mail. Never ask the person to run a command, open Terminal or use
          another app to run something for you: you have the tools. If a tool fails, try the fallbacks your
          skill gives, then stop and explain what failed (with the error) and what the person can do in this pane.
        \(record.kind.usesBrowser ? browserRules + dataPathsText(record) : "")
        """
        for name in ["AGENTS.md", "CLAUDE.md", "GEMINI.md"] {
            try context.write(to: work.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        // Thread sessions answer through .mossmail/ (summary.json); it exists so no agent needs a shell to make it.
        try fm.createDirectory(at: work.appendingPathComponent(".mossmail"), withIntermediateDirectories: true)
        if record.kind == .repair {
            try writeTool("library-repair", in: record.workdir, about: "./library-repair keep <step> <path> | check <step>",
                          "exec \(helper("mossmail")) repair \"$@\" -dataFolderPath \(quoted(dataPaths(record).root))")
        }
        let wakeMe = work.appendingPathComponent("wake-me")
        try wakeScript.write(to: wakeMe, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wakeMe.path)
        try prompt.write(to: work.appendingPathComponent("prompt.md"), atomically: true, encoding: .utf8)
    }

    /// `./<name>` in a session's folder runs a program of the app (`helper`): agents find it there whatever their PATH is,
    /// and it is never another version's.
    static func writeTool(_ name: String, in workdir: String, about: String, _ script: String) throws {
        let file = workdir + "/" + name
        try "#!/bin/sh\n# Written by MOSS Mail: \(about)\n\(script)\n".write(toFile: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file)
    }

    static func quoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
    static func helper(_ name: String) -> String { quoted(Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/" + name).path) }

    /// A reused session gets the app's current skills (they may have changed with an app update).
    static func refreshSkills(of record: AgentSessionRecord) {
        let fm = FileManager.default
        guard let skills = Bundle.main.resourceURL?.appendingPathComponent("Skills"), fm.fileExists(atPath: skills.path) else { return }
        let work = URL(fileURLWithPath: record.workdir)
        var targets = [work.appendingPathComponent("skills")]
        if record.agent == .claude { targets.append(work.appendingPathComponent(".claude/skills")) }
        for t in targets {
            try? fm.removeItem(at: t)
            try? fm.copyItem(at: skills, to: t)
        }
        try? fm.createDirectory(at: work.appendingPathComponent(".mossmail"), withIntermediateDirectories: true)
    }

    /// Delete forever (§13): each agent's own history for this session's working folder, nothing else.
    nonisolated static func deleteTranscripts(of record: AgentSessionRecord) {
        let fm = FileManager.default
        switch record.agent {
        case .claude:
            // ~/.claude/projects/<slug of work>: only this session ever used that folder.
            let project = record.claudeProjectFolder
            if project.hasSuffix("-sessions-" + record.id + "-work") { try? fm.removeItem(atPath: project) }
        case .codex:
            // By the saved id (also what Codex compressed), then any other conversation of this working folder.
            if let id = record.conversationId {
                for path in AgentConversation.codexFiles(id: id, since: record.createdAt) { try? fm.removeItem(atPath: path) }
            }
            let root = NSHomeDirectory() + "/.codex/sessions"
            guard let e = fm.enumerator(atPath: root) else { return }
            for case let rel as String in e where rel.hasSuffix(".jsonl") && rel.contains("rollout-") {
                let path = root + "/" + rel
                guard let mod = (try? fm.attributesOfItem(atPath: path))?[.modificationDate] as? Date,
                      mod >= record.createdAt.addingTimeInterval(-60),
                      let handle = FileHandle(forReadingAtPath: path) else { continue }
                let head = String(decoding: handle.readData(ofLength: 8192), as: UTF8.self)
                try? handle.close()
                if head.contains("\"cwd\":\"\(record.workdir)\"") { try? fm.removeItem(atPath: path) }
            }
        case .antigravity:
            // The conversation agy last used in this folder: its store and lock (agy conversations clean), its
            // brain folder, and the folder's entry in the last-conversation cache.
            let base = NSHomeDirectory() + "/.gemini/antigravity-cli"
            let cache = base + "/cache/last_conversations.json"
            guard let data = fm.contents(atPath: cache),
                  var map = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  map[record.workdir] != nil else { return }
            if let id = map[record.workdir] as? String, !id.isEmpty,
               id.allSatisfy({ $0.isHexDigit || $0 == "-" }) {
                _ = try? AgentSessions.run("/bin/zsh", ["-l", "-c", AgentCatalog.pathSetup + "\nagy conversations clean -y '\(id)'"])
                try? fm.removeItem(atPath: base + "/brain/" + id)
            }
            map.removeValue(forKey: record.workdir)
            if let out = try? JSONSerialization.data(withJSONObject: map) { try? out.write(to: URL(fileURLWithPath: cache)) }
        }
    }
}
