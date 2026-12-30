import AppKit
import MossMailCore

/// Settings → General → Export logs (`e`, DESIGN.md §43.9): a zip in a folder the person picks, for sending to whoever
/// looks into a problem. It holds what the app is and runs on, its settings, its logs of the last week and macOS's
/// crash reports for it; no mail, subjects, addresses or sign-ins.
@MainActor
final class LogExport: ObservableObject {
    static let shared = LogExport()

    enum Phase: Equatable { case idle, working, done(String), failed(String) }
    @Published private(set) var phase: Phase = .idle

    func ask(_ model: AppModel) {
        guard phase != .working else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.prompt = "Export"
        panel.message = "Choose where to save the zip with MOSS Mail's logs"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        export(model, to: url)
    }

    func export(_ model: AppModel, to dir: URL, reveal: Bool = true) {
        phase = .working
        let about = Self.about(model), folder = model.mail.dataFolder
        Task {
            let r = await Task.detached(priority: .userInitiated) { Result { try Self.write(to: dir, about: about, folder: folder) } }.value
            switch r {
            case .success(let zip):
                phase = .done(zip.lastPathComponent)
                if reveal { NSWorkspace.shared.activateFileViewerSelecting([zip]) }
            case .failure(let e): phase = .failed("not exported: \(e)")
            }
        }
    }

    nonisolated private static func write(to dir: URL, about: String, folder: DataFolder) throws -> URL {
        AppLog.shared.finish()
        let fm = FileManager.default
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        let name = "MOSS Mail logs \(f.string(from: Date()))"
        let tmp = fm.temporaryDirectory.appendingPathComponent("mossmail-export-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent(name)
        try fm.createDirectory(at: root.appendingPathComponent("logs"), withIntermediateDirectories: true)
        try Data(about.utf8).write(to: root.appendingPathComponent("about.txt"))
        for path in AppLog.files(folder) {
            try fm.copyItem(atPath: path, toPath: root.path + "/logs/" + (path as NSString).lastPathComponent)
        }
        let crashes = crashReports()
        if !crashes.isEmpty { try fm.createDirectory(at: root.appendingPathComponent("crash reports"), withIntermediateDirectories: true) }
        for c in crashes {
            guard let text = try? String(contentsOf: c, encoding: .utf8) else { continue }
            try Data(AppLog.clean(text, oneLine: false).utf8).write(to: root.appendingPathComponent("crash reports/" + c.lastPathComponent))
        }
        let zip = dir.appendingPathComponent(name + ".zip")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--keepParent", "--norsrc", root.path, zip.path]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw AgentSkillInstall.SetupFailure("the zip could not be written there") }
        return zip
    }

    /// macOS's crash reports for the app and its command, the newest 20 of the last month.
    nonisolated private static func crashReports() -> [URL] {
        let dir = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Logs/DiagnosticReports")
        let since = Date().addingTimeInterval(-30 * 86_400)
        let all = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return all.filter { ($0.lastPathComponent.hasPrefix("MOSS Mail") || $0.lastPathComponent.hasPrefix("mossmail")) && $0.pathExtension == "ips" }
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) }
            .filter { $0.1 > since }.sorted { $0.1 > $1.1 }.prefix(20).map(\.0)
    }

    // MARK: about.txt

    nonisolated static var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }

    nonisolated static var macModel: String {
        var size = 0
        sysctlbyname("hw.model", nil, &size, nil, 0)
        guard size > 0 else { return "?" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname("hw.model", &buf, &size, nil, 0)
        return String(cString: buf)
    }

    /// Only these settings are written: none of them can hold an address, a name or mail.
    private static let settings = ["look", "appearance", "mailShowList", "dimInactiveSide", "trackedByStatus", "replyWindow", "fetchForegroundSeconds",
                                   "fetchBackgroundSeconds", "vimEditing", "wrapWidth", "wrapOnOpen", "joinOnSave", "keepVersions",
                                   "notifyTrackedReplies", "notifyTrackedAfterSummary", "notifyThreadReplies", "notifyAllMail",
                                   "autoSummary", "autoMessageSummaries", "summaryAgent", "summaryModel", "summaryEffort", "agentLast",
                                   "inlineImages", "SUEnableAutomaticChecks", "SUAutomaticallyUpdate", "SULastCheckTime"]

    private static func about(_ model: AppModel) -> String {
        let mail = model.mail, d = UserDefaults.standard
        var out = ["MOSS Mail \(version)",
                   "macOS \(ProcessInfo.processInfo.operatingSystemVersionString) · \(macModel) · \(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) GB",
                   "exported \(ISO8601DateFormatter().string(from: Date()))", ""]
        switch mail.folder.state {
        case .ready(let info):
            let free = info.freeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "?"
            out.append("data folder: ready, \(free) free, \(mail.dataFolder.path.hasPrefix(NSHomeDirectory()) ? "in the home folder" : "outside the home folder")")
        case .unavailable(_, let p): out.append("data folder: \(AppLog.clean(p.summary))")
        }
        out.append("account: \(mail.account.map { $0.googleClient == .workspace ? "Google Workspace" : "Gmail" } ?? "not signed in")")
        out.append("threads: \(mail.counts[.all] ?? 0) · first download \(mail.progress.firstSyncDone ? "done" : "not done")")
        out.append("last fetch: \(mail.lastFetchAt.map { ISO8601DateFormatter().string(from: $0) } ?? "none")")
        out.append("agents reach Gmail: \(model.agentAccess.signedIn ? "yes" : "no")")
        let kinds = Dictionary(grouping: mail.sessions.sessions, by: { "\($0.agent.rawValue) \($0.kind.rawValue)" }).map { "\($0.key) \($0.value.count)" }.sorted()
        out.append("agent sessions: \(kinds.isEmpty ? "none" : kinds.joined(separator: ", ")) · running \(mail.sessions.sessions.filter(mail.sessions.isLive).count)")
        out += ["", "settings"]
        for k in settings { if let v = d.object(forKey: k) { out.append("  \(k) = \(AppLog.clean("\(v)"))") } }
        return out.joined(separator: "\n") + "\n"
    }

    // MARK: the run itself

    private static let runningKey = "runDidNotEnd"

    static func started() {
        let d = UserDefaults.standard
        AppLog.shared.write(.info, "app", "MOSS Mail \(version) started · macOS \(ProcessInfo.processInfo.operatingSystemVersionString) · \(macModel)")
        if d.bool(forKey: runningKey) { AppLog.shared.write(.warn, "app", "the last run didn't end normally (a crash, a force quit or a power loss)") }
        d.set(true, forKey: runningKey)
    }

    static func ended() {
        UserDefaults.standard.set(false, forKey: runningKey)
        AppLog.shared.write(.info, "app", "quit")
        AppLog.shared.finish()
    }
}
