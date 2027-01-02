import AppKit
import Foundation
import Combine
import MossMailCore

/// The browser a browser session drives (DESIGN.md §25). The app opens Google Chrome itself, through Launch
/// Services like any Mac app, so the person can click and type in it; it gets its own profile and a DevTools port.
/// Agents never start a browser: `./agent-browser` in the session's working folder runs the agent-browser that ships in
/// the app, connected to this one. That is the same for Claude Code, Codex and Antigravity, and Codex can keep its sandbox.
enum SessionBrowser {
    /// The profile, in the data folder (`browser/setup`), shared by setup sessions so a Google sign-in survives a
    /// new attempt. Never the person's own Chrome profile.
    static func profile(_ record: AgentSessionRecord) -> String { DataPaths(sessionWorkdir: record.workdir).browserProfile }

    /// Where this browser saves downloads (set in the profile before Chrome starts): the data folder's
    /// `tmp/downloads`. GoogleClientSetup moves Google's client JSON from there to `clients/<kind>.json`. Not
    /// ~/Downloads: agent-browser's own download path does nothing on a Chrome it attached to (tested 2026-12-10),
    /// and the file holds the client secret.
    static func downloads(_ record: AgentSessionRecord) -> String { DataPaths(sessionWorkdir: record.workdir).downloads }

    struct Info: Codable, Equatable {
        var port: Int
        var pid: Int32
    }

    struct BrowserError: Error, CustomStringConvertible {
        let description: String
        init(_ d: String) { description = d }
    }

    static func infoPath(_ record: AgentSessionRecord) -> String {
        (record.workdir as NSString).deletingLastPathComponent + "/browser.json"
    }

    /// Short agent-browser session name for this MOSS Mail session (its socket path must stay short).
    static func sessionName(_ record: AgentSessionRecord) -> String {
        "mm" + String(record.id.suffix(4))
    }

    static func info(_ record: AgentSessionRecord) -> Info? {
        guard let data = FileManager.default.contents(atPath: infoPath(record)) else { return nil }
        return try? JSONDecoder().decode(Info.self, from: data)
    }

    static func isOpen(_ record: AgentSessionRecord) -> Bool {
        guard let info = info(record) else { return false }
        return kill(info.pid, 0) == 0 && portAnswers(info.port)
    }

    /// Opens the session's browser unless it is already open, and points agent-browser at it.
    @discardableResult
    static func ensure(_ record: AgentSessionRecord) throws -> Info {
        if let info = info(record), kill(info.pid, 0) == 0, portAnswers(info.port) {
            try writeAgentConfig(record, port: info.port)
            return info
        }
        guard let app = chrome else {
            throw BrowserError("Google Chrome is not installed · install it from google.com/chrome")
        }
        let profileDir = profile(record)
        // One Chrome per profile: an older browser on this profile (a previous setup session) would take the new
        // window and ignore the port, so it is closed first.
        if let holder = profileHolder(profileDir), kill(holder, 0) == 0 {
            terminate(holder)
        }
        // A profile from the old place (~/.config/mossmail/setup-browser) moves in, unless a browser still uses it.
        let old = DataPaths.oldConfig + "/setup-browser"
        if profileHolder(old).map({ kill($0, 0) != 0 }) ?? true {
            DataPaths(sessionWorkdir: record.workdir).moveOldBrowserProfile(from: old)
        }
        try DataPaths.makePrivate(profileDir)
        try setDownloadFolder(profile: profileDir, downloads: downloads(record))
        let port = freePort()
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = ["-n", "-a", app, "--args",
                          "--user-data-dir=" + profileDir, "--remote-debugging-port=\(port)",
                          "--no-first-run", "--no-default-browser-check", "about:blank"]
        try open.run()
        open.waitUntilExit()
        for _ in 0..<100 where !portAnswers(port) { Thread.sleep(forTimeInterval: 0.1) }
        guard portAnswers(port), let pid = profileHolder(profileDir) else {
            throw BrowserError("the setup browser did not start (no DevTools port \(port))")
        }
        let info = Info(port: port, pid: pid)
        try JSONEncoder().encode(info).write(to: URL(fileURLWithPath: infoPath(record)))
        try writeAgentConfig(record, port: port)
        return info
    }

    /// Chrome reads `Default/Preferences` at start: downloads go to `downloads` without asking.
    private static func setDownloadFolder(profile: String, downloads: String) throws {
        let fm = FileManager.default
        try DataPaths.makePrivate(downloads)
        try DataPaths.makePrivate(profile + "/Default")
        let path = profile + "/Default/Preferences"
        var prefs = (fm.contents(atPath: path).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]) ?? [:]
        var download = prefs["download"] as? [String: Any] ?? [:]
        download["default_directory"] = downloads
        download["prompt_for_download"] = false
        download["directory_upgrade"] = true
        prefs["download"] = download
        var savefile = prefs["savefile"] as? [String: Any] ?? [:]
        savefile["default_directory"] = downloads
        prefs["savefile"] = savefile
        try JSONSerialization.data(withJSONObject: prefs).write(to: URL(fileURLWithPath: path))
    }

    /// Closes the session's browser (only the Chrome it opened on the setup profile).
    static func close(_ record: AgentSessionRecord) {
        guard let info = info(record) else { return }
        // The profile in the data folder, or the old one a session from before the move still uses.
        if [profile(record), DataPaths.oldConfig + "/setup-browser"].contains(where: { profileHolder($0) == info.pid }) {
            terminate(info.pid)
        }
        try? FileManager.default.removeItem(atPath: infoPath(record))
        stopDaemon(record)
        // Temporary downloads go with the session (the client file was already moved out).
        let downloads = downloads(record)
        for name in (try? FileManager.default.contentsOfDirectory(atPath: downloads)) ?? [] {
            try? FileManager.default.removeItem(atPath: downloads + "/" + name)
        }
    }

    /// agent-browser keeps one background process per session name. Its socket is in the app's folder, or in
    /// ~/.agent-browser when the agent's shell drops AGENT_BROWSER_SOCKET_DIR (Codex does).
    private static func stopDaemon(_ record: AgentSessionRecord) {
        let name = sessionName(record)
        for dir in [DataPaths(sessionWorkdir: record.workdir).browserSockets, NSHomeDirectory() + "/.config/mossmail/ab",
                    NSHomeDirectory() + "/.agent-browser"] {
            let pidFile = dir + "/" + name + ".pid"
            guard let text = try? String(contentsOfFile: pidFile, encoding: .utf8),
                  let pid = Int32(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
            var path = [CChar](repeating: 0, count: 4096)
            if proc_pidpath(pid, &path, UInt32(path.count)) > 0, String(cString: path).contains("agent-browser") {
                kill(pid, SIGTERM)
            }
            for ext in ["pid", "sock"] { try? FileManager.default.removeItem(atPath: dir + "/" + name + "." + ext) }
        }
    }

    /// The tools of a browser session, written at every start (the app may have moved since). `./agent-browser` is the
    /// app's own, so nobody has to install it and another version on the Mac doesn't matter. It reads
    /// `agent-browser.json` from the working folder, before env and flags: every command connects to this browser over
    /// CDP in its own agent-browser session. `./google-client` says what is in a downloaded client file, without its secret.
    private static func writeAgentConfig(_ record: AgentSessionRecord, port: Int) throws {
        let config: [String: String] = ["cdp": String(port), "session": sessionName(record)]
        let data = try JSONSerialization.data(withJSONObject: config, options: [.prettyPrinted, .sortedKeys])
        try data.write(to: URL(fileURLWithPath: record.workdir + "/agent-browser.json"))
        try SessionContext.writeTool("agent-browser", in: record.workdir, about: "the agent-browser in the app, connected to this session's Chrome window", """
        cd "$(dirname "$0")" || exit 1
        export AGENT_BROWSER_SOCKET_DIR=\(SessionContext.quoted(AgentSessions.browserSocketDir))
        exec \(SessionContext.helper("agent-browser")) "$@"
        """)
        try SessionContext.writeTool("google-client", in: record.workdir, about: "./google-client workspace | personal | agent", """
        exec \(SessionContext.helper("mossmail")) google-client "$@" -dataFolderPath \(SessionContext.quoted(DataPaths(sessionWorkdir: record.workdir).root))
        """)
    }

    /// Google Chrome on this Mac. Only Chrome: the setup is tested with it. Tests: `-chromePath <app>` looks there instead.
    static var chrome: String? {
        (UserDefaults.standard.string(forKey: "chromePath").map { [$0] }
            ?? ["/Applications/Google Chrome.app", NSHomeDirectory() + "/Applications/Google Chrome.app"])
            .first { FileManager.default.fileExists(atPath: $0) }
    }

    private static func terminate(_ pid: Int32) {
        if let app = NSRunningApplication(processIdentifier: pid) {
            app.terminate()
        } else {
            kill(pid, SIGTERM)
        }
        for _ in 0..<50 where kill(pid, 0) == 0 { Thread.sleep(forTimeInterval: 0.1) }
    }

    /// The process holding the setup profile: Chrome's `SingletonLock` link reads "<host>-<pid>".
    private static func profileHolder(_ profile: String) -> Int32? {
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: profile + "/SingletonLock"),
              let dash = target.lastIndex(of: "-") else { return nil }
        return Int32(target[target.index(after: dash)...])
    }

    private static func freePort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = 0
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, len) }
        }
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &len) }
        }
        let port = Int(UInt16(bigEndian: addr.sin_port))
        return port > 0 ? port : 9333
    }

    private static func portAnswers(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        addr.sin_port = UInt16(port).bigEndian
        return withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }
}

/// Whether the setup agent has its browser. The setup screens say it before an agent starts, and offer the download
/// (DESIGN.md §25). Looked up again whenever the person comes back to the app, so no timer runs.
@MainActor
final class ChromeCheck: ObservableObject {
    static let shared = ChromeCheck()
    static let page = URL(string: "https://www.google.com/chrome/")!
    @Published private(set) var installed = SessionBrowser.chrome != nil
    private var back: AnyCancellable?

    private init() {
        back = NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.look() } }
    }

    private func look() {
        let now = SessionBrowser.chrome != nil
        if now != installed { installed = now }
    }

    /// True when Chrome is here. Otherwise its download page opens, and no agent starts.
    func readyOrDownload(_ mail: MailController) -> Bool {
        look()
        if installed { return true }
        AppLog.info("session", "setup agent not started: no Google Chrome")
        if mail.previewOnly { mail.notice = "preview: would open \(Self.page.absoluteString)" } else { NSWorkspace.shared.open(Self.page) }
        return false
    }
}
