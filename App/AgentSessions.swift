import AppKit
import MossMailCore
import SwiftTerm
import SwiftUI

/// App-managed agent sessions (DESIGN.md §13, §25, §43). Every agent the app uses runs here: in the tmux that ships
/// inside the app, on a server of its own (own socket, own config, never the user's tmux), in its own working folder,
/// shown only in the in-app agent pane.
///
/// A session is in tmux only while its agent works or its pane is on screen (§43.3). Otherwise it is stopped; the
/// record and the agent's own history stay, and opening the pane resumes the same conversation.
@MainActor
final class AgentSessions: ObservableObject {
    @Published private(set) var sessions: [AgentSessionRecord] = []
    /// tmux sessions that exist now, by name, with the agent's exit status when it has ended (the pane is kept).
    @Published private(set) var panes: [String: Int?] = [:]
    @Published var lastError: String? {
        didSet { if let e = lastError, e != oldValue { AppLog.shared.write(.error, "session", e) } }
    }

    private var store: AgentSessionStore?
    /// Whose sessions these are (DESIGN.md §46); nil while the account is being added.
    private var accountId: String?
    /// Also the ones without an account, from before there were several.
    private(set) var ownsOthers = false

    func own(_ id: String?, others: Bool) {
        // The setup's session goes on as the new account's.
        if accountId == nil, let id { for var r in sessions where r.accountId == nil { r.accountId = id; save(r) } }
        guard accountId != id || ownsOthers != others else { return }
        accountId = id
        ownsOthers = others
        if store != nil { reload() }
    }

    /// tmux inside the app (scripts/vendor.sh builds it). Homebrew's is never used, so a Mac without it works too.
    nonisolated static let tmuxPath = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/tmux").path

    /// The server's socket, in the app's own folder: a debug build or a test copy has its own bundle id, so its own
    /// server. A Unix socket path may be at most 103 bytes; a very long home folder uses /tmp.
    nonisolated static let socketPath: String = {
        let dir = NSHomeDirectory() + "/Library/Application Support/" + (Bundle.main.bundleIdentifier ?? AppSettings.domain)
        let path = dir + "/tmux.sock"
        let folder = path.utf8.count <= 100 ? dir : "/tmp/mossmail-\(getuid())"
        try? DataPaths.makePrivate(folder)
        return folder + "/tmux.sock"
    }()

    @discardableResult
    nonisolated static func tmux(_ args: [String]) throws -> RunResult { try run(tmuxPath, ["-S", socketPath] + args) }

    /// Starting and stopping go through one queue, in order: a stop that is still saving a conversation id can't end
    /// the session that was just started again under the same name.
    nonisolated private static let changes = DispatchQueue(label: "com.bite.moss.email.sessions", qos: .userInitiated)

    /// agent-browser's control sockets: a short path, because a Unix socket path may be at most 103 bytes and the
    /// default temp folder is long.
    nonisolated static var browserSocketDir: String {
        let dir = DataPaths.current.browserSockets
        try? DataPaths.makePrivate(dir)
        return dir
    }

    /// The app's tmux settings: no status bar or prefix surprises from the user's own config, mouse scrolling,
    /// panes kept after the agent exits so its last words stay readable.
    nonisolated static var tmuxConfig: String {
        let path = DataPaths.current.tmuxConfig
        let text = """
        # Written by MOSS Mail for its own tmux server. Changes are overwritten.
        set -g status off
        set -g mouse on
        set -g escape-time 0
        set -g focus-events on
        set -g history-limit 50000
        set -g default-terminal "xterm-256color"
        set -g remain-on-exit on
        set -g prefix None
        unbind-key C-b

        """
        if (try? String(contentsOfFile: path, encoding: .utf8)) != text {
            try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                     withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
        }
        return path
    }

    /// Screenshots of a copied data folder (`-previewOnly`) never start, stop or attach to a session: the copied records
    /// name the real app's working folders. `-previewSessions YES` allows it, for tests on a folder with its own.
    nonisolated static let preview = UserDefaults.standard.bool(forKey: "previewOnly")
        && !UserDefaults.standard.bool(forKey: "previewSessions")
    /// `-previewAgentText <file>`: a preview's sessions count as running and show this captured screen (pictures for
    /// the guide).
    nonisolated static let previewText: String? = {
        guard preview, let file = UserDefaults.standard.string(forKey: "previewAgentText") else { return nil }
        return try? String(contentsOfFile: file, encoding: .utf8)
    }()

    func attach(folder: DataFolder) {
        // Everything the app keeps lives in the data folder; files from the old ~/.config/mossmail move in.
        DataPaths(root: folder.path).moveOldClients()
        _ = Self.tmuxConfig
        AgentCatalog.refreshInstalled()
        let store = AgentSessionStore(folder: folder)
        if !Self.preview { store.followMove() }
        self.store = store
        reload()
        // Agents that were still working when the app quit: stopped once they finish.
        if !Self.preview { for r in sessions where hasPane(r) { watch(r.id) } }
    }

    func reload() {
        guard let store else { return }
        sessions = store.list().filter { $0.accountId == accountId || (($0.accountId == nil || $0.accountId == AgentSessionRecord.everyAccount) && ownsOthers) }
        refreshLive()
    }

    func session(kind: AgentSessionRecord.Kind) -> AgentSessionRecord? {
        sessions.last { $0.kind == kind }
    }

    /// The thread's own session (one per thread, §13), if it has one.
    func session(thread id: String) -> AgentSessionRecord? {
        sessions.last { $0.kind == .thread && $0.threadId == id }
    }

    /// The topic a thread belongs to (DESIGN.md §31), set by the app; a grouped thread uses its topic's session.
    var topicOf: ((String) -> String?)?

    /// The session that works for a thread: its topic's when it is in one, else its own.
    func session(for threadId: String) -> AgentSessionRecord? {
        session(thread: topicOf?(threadId) ?? threadId)
    }

    /// The tmux session is there (running, or ended with its last screen kept).
    func hasPane(_ s: AgentSessionRecord) -> Bool { panes[s.tmuxSession] != nil }
    /// The agent is still running.
    func isLive(_ s: AgentSessionRecord) -> Bool { panes[s.tmuxSession].map { $0 == nil } ?? false }

    var hasWorkingAgent: Bool { workingCount > 0 }
    var workingCount: Int { sessions.filter { isLive($0) && !needsYou.contains($0.id) }.count }

    func status(_ s: AgentSessionRecord) -> String {
        if opening[s.id] != nil { return "◌ resuming" }
        if needsYou.contains(s.id) { return "● needs you" }
        guard let p = panes[s.tmuxSession] else { return "○ stopped" }
        guard let code = p else { return "● running" }
        return code == 0 ? "○ ended" : "○ ended (exit \(code))"
    }

    func refreshLive() { setPanes(Self.listPanes() ?? [:]) }

    /// `refreshLive` with tmux run off the main thread: for the timers that poll every 2 s while a pane shows
    /// (starting a process and waiting for it held the main thread each time). One at a time.
    func refreshLiveSoon() {
        guard !liveRefreshing else { return }
        liveRefreshing = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = Self.listPanes() ?? [:]
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.liveRefreshing = false
                    self.setPanes(found)
                }
            }
        }
    }
    private var liveRefreshing = false

    private func setPanes(_ found: [String: Int?]) {
        let found = Self.previewText == nil ? found : Dictionary(sessions.map { ($0.tmuxSession, Optional<Int>.none) }, uniquingKeysWith: { a, _ in a })
        if found != panes { panes = found }
    }

    /// Each tmux session's pane: nil while it runs, its exit status once it ended. Nil when tmux fails (no server
    /// runs, when no session does).
    nonisolated private static func listPanes() -> [String: Int?]? {
        guard FileManager.default.fileExists(atPath: socketPath),
              let out = try? tmux(["list-panes", "-a", "-F", "#{session_name}\t#{pane_dead}\t#{pane_dead_status}"]),
              out.status == 0 else { return nil }
        var found: [String: Int?] = [:]
        for line in out.stdout.split(separator: "\n") {
            let f = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard f.count >= 3 else { continue }
            found[f[0]] = f[1] == "1" ? Optional(Int(f[2]) ?? -1) : Optional<Int>.none
        }
        return found
    }

    struct SessionError: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    /// Starts a new session with the agent, model and effort the person picked: record, working folder with the
    /// app's skills and context files, prompt file, then the agent in tmux.
    @discardableResult
    func start(kind: AgentSessionRecord.Kind, choice: AgentChoice, title: String, prompt: String, accountId: String? = nil,
               threadId: String? = nil, allowedTools: [String] = [], files: [String: String] = [:],
               remember: Bool = true) throws -> AgentSessionRecord {
        if Self.preview { throw SessionError("previews don't start agent sessions") }
        guard let store else { throw SessionError("the library is not there") }
        let id = AgentSessionRecord.newId()
        let record = AgentSessionRecord(id: id, kind: kind, agent: choice.agent, model: choice.model, effort: choice.effort,
                                        title: title, accountId: accountId ?? self.accountId, threadId: threadId, workdir: store.workdir(id))
        try store.create(record)
        try SessionContext.write(for: record, prompt: prompt)
        for (name, text) in files { try text.write(toFile: record.workdir + "/" + name, atomically: true, encoding: .utf8) }
        if kind.usesBrowser {
            // Chrome takes seconds to start: the pane shows the progress, and the window stays usable.
            if remember { AgentCatalog.remember(choice) }
            reload()
            openErrors[id] = nil
            opening[id] = Opening(expected: 6, resumes: false, browser: true)
            startInBackground(record) { try Self.launch(record, allowedTools: allowedTools) }
            return record
        }

        do { try Self.launch(record, allowedTools: allowedTools) } catch {
            try? store.delete(record)
            AppLog.shared.write(.error, "session", "\(record.agent.rawValue) did not start: \(error)")
            throw error
        }
        if remember { AgentCatalog.remember(choice) }
        reload()
        watch(record.id)
        return record
    }

    /// Runs the agent for a record in a new tmux session (an old one with its name is closed first), in the record's
    /// folder: a new conversation, or `resume`; with `prompt.md` as the next message, or none.
    nonisolated private static func launch(_ record: AgentSessionRecord, allowedTools: [String] = [], resume: String? = nil,
                                           prompt: Bool = true) throws {
        let binary = record.agent.binary
        var allowedTools = allowedTools
        if record.kind.usesBrowser, !allowedTools.contains("Bash(agent-browser:*)") { allowedTools.append("Bash(agent-browser:*)") }
        let script = """
        \(AgentCatalog.pathSetup)
        if ! command -v \(binary) >/dev/null; then echo "\(record.agent.title) (\(binary)) is not installed."; exit 1; fi
        \(record.launchCommand(allowedTools: record.agent == .claude ? allowedTools + ["Bash(./wake-me:*)"] + (record.kind == .repair ? ["Bash(./library-repair:*)"] : []) : [], resume: resume, prompt: prompt))
        """
        let config = tmuxConfig, browser = browserSocketDir
        let r = try changes.sync { () throws -> RunResult in
            _ = try? tmux(["kill-session", "-t", "=" + record.tmuxSession])
            return try run(tmuxPath, ["-S", socketPath, "-f", config, "new-session", "-d",
                                      "-s", record.tmuxSession, "-c", record.workdir, "-x", "160", "-y", "48",
                                      "-e", "AGENT_BROWSER_SOCKET_DIR=" + browser,
                                      "-e", "MOSSMAIL_SESSION_ID=" + record.id,
                                      "-e", "MOSSMAIL_ACCOUNT=" + (record.accountId == AgentSessionRecord.everyAccount ? "" : record.accountId ?? ""),
                                      "-e", "AGENT_BROWSER_SESSION=" + SessionBrowser.sessionName(record),
                                      "/bin/zsh", "-l", "-c", script])
        }
        guard r.status == 0 else {
            throw SessionError("the session could not start: \(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        if record.agent == .antigravity { answerTrustPrompt(record) }
    }

    /// Gives a session its next request: typed in when its agent runs, else the conversation is resumed with it.
    /// `fresh` is the full request, for an agent that no longer has the conversation.
    func ask(_ record: AgentSessionRecord, again: String, fresh: String) throws {
        if Self.preview { throw SessionError("previews don't start agent sessions") }
        AppLog.info("session", "\(record.id) (\(record.agent.rawValue)) gets its next request, \(isLive(record) ? "running" : "stopped")")
        if isLive(record), opening[record.id] == nil { type(again, into: record); watch(record.id); return }
        var record = record
        let id = conversation(of: &record)
        try (id == nil ? fresh : again).write(toFile: record.workdir + "/prompt.md", atomically: true, encoding: .utf8)
        try Self.launch(record, resume: id)
        refreshLive()
        watch(record.id)
    }

    /// The conversation to resume, or nil when the agent doesn't have it any more; the record then gets a new id for
    /// the new conversation (Claude refuses one it has seen).
    private func conversation(of record: inout AgentSessionRecord) -> String? {
        if let id = AgentConversation.id(of: record), AgentConversation.exists(id, for: record) {
            if record.conversationId != id { record.conversationId = id; save(record) }
            return id
        }
        record.conversationId = record.agent == .claude ? UUID().uuidString.lowercased() : nil
        save(record)
        return nil
    }

    private func save(_ record: AgentSessionRecord) {
        guard !Self.preview else { return }
        try? store?.update(record)
        if let i = sessions.firstIndex(where: { $0.id == record.id }), sessions[i] != record { sessions[i] = record }
    }

    // MARK: opening a pane (§43.3)

    /// A stopped session whose pane was opened: its agent is starting with the old conversation. The pane shows the
    /// progress (`ResumingView`) until the agent has drawn its screen.
    struct Opening: Equatable {
        var since = Date()
        /// How long this agent took the last time; the progress moves at that speed.
        var expected: Double
        /// False when the agent no longer has the conversation and starts a new one.
        var resumes = true
        /// Its browser opens first.
        var browser = false
        var started = false
        var ready = false
    }
    @Published private(set) var opening: [String: Opening] = [:]
    /// Why the last open failed, by session id.
    @Published private(set) var openErrors: [String: String] = [:]

    /// Opens a stopped session where it was left. `message`: also sends this as the person's next message.
    func open(_ record: AgentSessionRecord, message: String? = nil) {
        guard opening[record.id] == nil else { return }
        if isLive(record) { if let message { type(message, into: record) }; return }
        let expected = UserDefaults.standard.double(forKey: "resumeSeconds-" + record.agent.rawValue)
        openErrors[record.id] = nil
        opening[record.id] = Opening(expected: expected > 0 ? min(max(expected, 0.8), 15) : 3)
        if Self.preview { return }
        // The pane's first frame draws before the agent is started.
        DispatchQueue.main.async { [weak self] in
            guard let self, var r = self.sessions.first(where: { $0.id == record.id }) else { return }
            let id = self.conversation(of: &r)
            AppLog.info("session", "\(r.id) (\(r.agent.rawValue)) opens, \(id == nil ? "a new conversation" : "goes on where it was")")
            if let message { try? message.write(toFile: r.workdir + "/prompt.md", atomically: true, encoding: .utf8) }
            self.opening[r.id]?.resumes = id != nil
            SessionContext.refreshSkills(of: r)
            let launching = r
            // A browser session that never got to start still has its first request in prompt.md.
            self.startInBackground(launching) { try Self.launch(launching, resume: id, prompt: message != nil || (launching.kind.usesBrowser && id == nil)) }
        }
    }

    /// Runs a start off the main thread, after the session's browser when it has one; then the pane shows the agent,
    /// or why it didn't start.
    private func startInBackground(_ record: AgentSessionRecord, _ launch: @escaping @Sendable () throws -> Void) {
        Task.detached {
            let failure: String? = {
                do {
                    if record.kind.usesBrowser { try SessionBrowser.ensure(record) }
                    try launch()
                    return nil
                } catch { return "\(error)" }
            }()
            let found = Self.listPanes()
            await MainActor.run {
                if let found { self.setPanes(found) }
                if let failure {
                    self.opening[record.id] = nil
                    self.openErrors[record.id] = failure
                    AppLog.shared.write(.error, "session", "\(record.agent.rawValue) did not start: \(failure)")
                    return
                }
                self.opening[record.id]?.started = true
                self.watch(record.id)
            }
        }
    }

    /// The agent's screen is there: the progress finishes, then gives way to the terminal.
    func opened(_ id: String) {
        guard let o = opening[id], !o.ready else { return }
        opening[id]?.ready = true
        AppLog.info("session", "\(id) on screen · \(AppLog.took(since: o.since))")
        if let r = sessions.first(where: { $0.id == id }), !Self.preview {
            UserDefaults.standard.set(Date().timeIntervalSince(o.since), forKey: "resumeSeconds-" + r.agent.rawValue)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.28) { [weak self] in self?.opening[id] = nil }
    }

    // MARK: stopping what nobody uses (§43.3)

    /// Panes on screen, by session id.
    private var viewers: [String: Int] = [:]
    /// Sessions in tmux that the app keeps an eye on, to stop them once their agent is done and no pane shows them.
    private var watched: [String: Watch] = [:]
    private struct Watch { var idleReads = 0; var waitingSince: Date?; var due = Date(); var since = Date() }
    private var watchTimer: Timer?
    private var watchBusy = false
    /// Sessions that wait for the person: a question or a permission prompt. Kept for a day after their pane is left.
    @Published private(set) var needsYou: Set<String> = []
    /// A summary still waits for this session (set by SummaryCenter): it isn't stopped yet.
    var hasJob: ((String) -> Bool)?
    static let waitLimit: TimeInterval = 24 * 3600

    func paneAppeared(_ record: AgentSessionRecord) {
        viewers[record.id, default: 0] += 1
        if needsYou.contains(record.id) { needsYou.remove(record.id) }
        if !isLive(record) { open(record) }
    }

    /// The pane is gone: closed, another thread opened, or the window closed. A pane that is only drawn again (another
    /// layout) is back within the half second.
    func paneGone(_ id: String) {
        viewers[id, default: 1] -= 1
        guard viewers[id] ?? 0 <= 0 else { return }
        viewers[id] = nil
        if opening[id]?.started == false || Self.preview { opening[id] = nil }
        guard !Self.preview else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.viewers[id] == nil else { return }
            self.opening[id] = nil
            self.watch(id)
        }
    }

    private func watch(_ id: String) {
        guard !Self.preview else { return }
        watched[id] = Watch()
        guard watchTimer == nil else { return }
        let t = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
        t.tolerance = 0.5
        RunLoop.main.add(t, forMode: .common)
        watchTimer = t
    }

    /// Reads the screens of the watched sessions off the main thread. The timer runs only while there are any.
    private func look() {
        if watched.isEmpty { watchTimer?.invalidate(); watchTimer = nil; return }
        let now = Date()
        let due = sessions.filter { r in viewers[r.id] == nil && (watched[r.id].map { $0.due <= now } ?? false) }
        for id in watched.keys where !sessions.contains(where: { $0.id == id }) { watched[id] = nil }
        guard !due.isEmpty, !watchBusy else { return }
        watchBusy = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let panes = Self.listPanes() ?? [:]
            var states: [String: AgentScreen.State] = [:]
            for r in due {
                guard let p = panes[r.tmuxSession], p == nil else { continue }
                states[r.id] = Self.screen(r).map { AgentScreen.state($0, agent: r.agent) } ?? .working
            }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.watchBusy = false
                    self.setPanes(panes)
                    for r in due { self.judge(r, states[r.id]) }
                }
            }
        }
    }

    /// `state` nil: the agent ended by itself.
    private func judge(_ r: AgentSessionRecord, _ state: AgentScreen.State?) {
        guard var w = watched[r.id], viewers[r.id] == nil else { return }
        let job = hasJob?(r.id) ?? false
        guard let state else {
            // Its last screen is kept while a job still has to notice that it ended.
            AppLog.info("session", "\(r.id) ended by itself" + ((panes[r.tmuxSession] ?? nil).map { ", exit \($0)" } ?? ""))
            if !job { watched[r.id] = nil; if panes[r.tmuxSession] != nil { stop(r) } }
            return
        }
        // The setup agent works together with the person in a browser: between two steps it waits for them.
        var now = state
        if now == .idle, r.kind == .googleSetup { now = .needsYou }
        if now == .starting, Date().timeIntervalSince(w.since) > 60 { now = .idle }
        w.idleReads = now == .idle ? w.idleReads + 1 : 0
        if now == .needsYou {
            let since = w.waitingSince ?? Date()
            w.waitingSince = since
            // Twice in a row, so a screen that is half drawn doesn't count.
            if Date().timeIntervalSince(since) > 1, !needsYou.contains(r.id) {
                needsYou.insert(r.id)
                AppLog.info("session", "\(r.id) waits for the person")
            }
            w.due = Date().addingTimeInterval(Date().timeIntervalSince(since) > 10 ? 20 : 1.5)
            if !job, Date().timeIntervalSince(since) > Self.waitLimit { stop(r); return }
        } else {
            w.waitingSince = nil
            if needsYou.contains(r.id) { needsYou.remove(r.id) }
            w.due = Date()
        }
        // Two reads in a row: between two steps an agent can look done for a moment.
        if !job, w.idleReads >= 2 { stop(r); return }
        watched[r.id] = w
    }

    /// Its turn is over: it waits for the person, or it ended. Read from its screen, so also right while its pane is open
    /// (`needsYou` is about panes nobody looks at).
    nonisolated static func waits(_ r: AgentSessionRecord) -> Bool {
        guard let lines = screen(r) else { return true }
        let state = AgentScreen.state(lines, agent: r.agent)
        return state == .idle || state == .needsYou
    }

    nonisolated private static func screen(_ r: AgentSessionRecord) -> [String]? {
        guard let cap = try? tmux(["capture-pane", "-p", "-t", "=" + r.tmuxSession + ":"]), cap.status == 0 else { return nil }
        return cap.stdout.components(separatedBy: "\n")
    }

    /// Quitting: what isn't working is stopped now. An agent that works, or waits for the person, stays in tmux; the
    /// next launch takes it over again.
    func stopIdleForQuit() {
        guard !Self.preview, let live = Self.listPanes() else { return }
        for r in sessions {
            guard let pane = live[r.tmuxSession] else { continue }
            if pane == nil, let lines = Self.screen(r) {
                let state = AgentScreen.state(lines, agent: r.agent)
                if state == .working || state == .needsYou || r.kind == .googleSetup { continue }
            }
            Self.end(r, store: store)
        }
    }

    /// Opening another library: every agent of this one stops. One that went on would work in this library while its
    /// `mossmail` commands reach the other one.
    func stopAllForQuit() {
        guard !Self.preview, let live = Self.listPanes() else { return }
        for r in sessions where live[r.tmuxSession] != nil {
            Self.end(r, store: store)
            if r.kind.usesBrowser { SessionBrowser.close(r) }
        }
    }

    /// Typed into this session's own pane as the person's next message (a summary request, the wake-up panel's
    /// reply), then sent. Codex and Claude read keys that arrive together as a paste, and an Enter inside a paste
    /// can be dropped (the request then sits in the input box and nothing runs): Enter goes 0.4 s after the text,
    /// and is pressed again, up to 3 times, while the text still sits unsent.
    func type(_ text: String, into record: AgentSessionRecord) {
        guard !Self.preview, isLive(record) else { return }
        let target = "=" + record.tmuxSession + ":"
        let start = String(text.prefix(40))
        Task.detached {
            _ = try? Self.tmux(["send-keys", "-t", target, "-l", text])
            try? await Task.sleep(nanoseconds: 400_000_000)
            _ = try? Self.tmux(["send-keys", "-t", target, "Enter"])
            for _ in 0..<3 {
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                guard let cap = try? Self.tmux(["capture-pane", "-p", "-t", target]),
                      cap.status == 0, Self.unsent(start, screen: cap.stdout) else { return }
                _ = try? Self.tmux(["send-keys", "-t", target, "Enter"])
            }
        }
    }

    /// Whether text that starts with `start` still sits in the agent's input box: its last appearance is near the
    /// bottom of the screen (only the input box's footer below it) and the agent isn't working. A sent message
    /// shows the agent working ("esc to interrupt"), or the agent's output below it.
    nonisolated static func unsent(_ start: String, screen: String) -> Bool {
        let lines = screen.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard let last = lines.lastIndex(where: { $0.contains(start) }) else { return false }
        if screen.contains("esc to interrupt") { return false }
        return lines.count - 1 - last <= 4
    }

    /// `b`: opens the session's browser again after the person closed it (same profile, so sign-ins stay).
    func reopenBrowser(_ record: AgentSessionRecord) {
        if Self.preview { return }
        Task.detached {
            do { try SessionBrowser.ensure(record) } catch { await MainActor.run { self.lastError = "\(error)" } }
        }
    }

    /// agy asks whether to trust a folder it has not seen; every session folder is new and made by the app, so the
    /// app answers yes for its own panes only. Watches the pane
    /// for up to 30 s and presses Enter once, only while the trust question is on screen with "Yes" selected.
    nonisolated private static func answerTrustPrompt(_ record: AgentSessionRecord) {
        // A pane target needs the trailing colon ("=name:"); "=name" alone only names a session.
        let target = "=" + record.tmuxSession + ":"
        Task.detached {
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let cap = try? Self.tmux(["capture-pane", "-p", "-t", target]), cap.status == 0 else { return }
                let screen = cap.stdout
                if screen.contains("Do you trust the contents of this project?"),
                   screen.contains(record.workdir),
                   screen.contains("> Yes, I trust this folder") {
                    _ = try? Self.tmux(["send-keys", "-t", target, "Enter"])
                    return
                }
            }
        }
    }

    /// Stops the agent and closes its tmux session. The record, the agent's history and the conversation id stay:
    /// opening the pane, or the thread's next summary, goes on from here.
    func stop(_ record: AgentSessionRecord) {
        if Self.preview { return }
        AppLog.info("session", "\(record.id) stopped")
        forget(record)
        let store = store, id = record.id
        Self.changes.async { [weak self] in
            let saved = Self.end(record, store: store)
            if record.kind.usesBrowser { SessionBrowser.close(record) }
            guard let saved else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, let i = self.sessions.firstIndex(where: { $0.id == id }) else { return }
                    self.sessions[i].conversationId = saved
                }
            }
        }
    }

    /// Off the lists at once; tmux follows on its queue.
    private func forget(_ record: AgentSessionRecord) {
        watched[record.id] = nil
        opening[record.id] = nil
        if needsYou.contains(record.id) { needsYou.remove(record.id) }
        if panes[record.tmuxSession] != nil { panes[record.tmuxSession] = nil }
    }

    /// Ends the tmux session, after the conversation's id is saved. Returns an id the record didn't have yet.
    @discardableResult
    nonisolated private static func end(_ record: AgentSessionRecord, store: AgentSessionStore?) -> String? {
        var saved: String?
        if var r = store?.load(record.id), let id = AgentConversation.id(of: r), r.conversationId != id {
            r.conversationId = id
            try? store?.update(r)
            saved = id
        }
        _ = try? tmux(["kill-session", "-t", "=" + record.tmuxSession])
        return saved
    }

    /// Archive = delete forever: stop the agent, close its tmux session, delete its folder and transcript.
    func delete(_ record: AgentSessionRecord) {
        if Self.preview { return }
        forget(record)
        // Found before the folder goes: Codex and Antigravity are looked up by it.
        var last = record
        last.conversationId = AgentConversation.id(of: record) ?? record.conversationId
        Self.changes.sync { _ = try? Self.tmux(["kill-session", "-t", "=" + record.tmuxSession]) }
        if record.kind.usesBrowser { SessionBrowser.close(record) }
        do { try store?.delete(record) } catch { lastError = "\(error)" }
        reload()
        // An agent can still write its history while it exits (Antigravity rewrites its conversation store and
        // folder cache), so its own history is deleted a few seconds after it was stopped.
        let gone = last
        Task.detached {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            SessionContext.deleteTranscripts(of: gone)
        }
    }

    struct RunResult {
        var status: Int32
        var stdout: String
        var stderr: String
    }

    nonisolated static func run(_ executable: String, _ args: [String]) throws -> RunResult {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        for k in ["TMUX", "TMUX_PANE", "TMUX_TMPDIR"] { env.removeValue(forKey: k) }
        p.environment = env
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        // Not `waitUntilExit`: on the main thread it runs timers while it waits, and one of them could come back here.
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile()
        let e = err.fileHandleForReading.readDataToEndOfFile()
        done.wait()
        return RunResult(status: p.terminationStatus, stdout: String(decoding: o, as: UTF8.self),
                         stderr: String(decoding: e, as: UTF8.self))
    }
}
