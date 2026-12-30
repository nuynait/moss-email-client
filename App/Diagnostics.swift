import AppKit
import MossMailCore
import SwiftUI
import UserNotifications

/// Settings → Diagnostics (DESIGN.md §43.9): one zip in a folder the person picks, for the problem report on GitHub. It
/// holds the logs of the last week, `environment.txt` (the app's version, the Mac, the settings) and macOS's crash
/// reports about the app; no mail, subjects, names, addresses, file names or sign-ins.
@MainActor
final class Diagnostics: ObservableObject {
    static let shared = Diagnostics()

    enum Phase: Equatable { case idle, working, done(String), failed(String) }
    @Published private(set) var phase: Phase = .idle
    /// What a zip made now would hold ("5 days, 1.2 MB"), read when the tab opens.
    @Published private(set) var logs = ""
    @Published private(set) var crashes = 0
    private var zip: URL?

    func refresh(_ folder: DataFolder) {
        Task {
            let (text, count) = await Task.detached(priority: .userInitiated) { () -> (String, Int) in
                AppLog.shared.finish()
                let files = AppLog.files(folder)
                let bytes = files.reduce(0) { $0 + (((try? FileManager.default.attributesOfItem(atPath: $1))?[.size] as? Int) ?? 0) }
                return (files.isEmpty ? "none yet" : "\(files.count) \(files.count == 1 ? "day" : "days"), \(AppLog.size(bytes))", Self.crashReports().count)
            }.value
            logs = text
            crashes = count
        }
    }

    // MARK: the form on GitHub

    private static let form = "https://github.com/nuynait/moss-email-client/issues/new"

    /// The form in the browser, with the version and macOS filled in. The person adds the zip, the time and the steps.
    static func report() {
        var c = URLComponents(string: form)!
        let os = ProcessInfo.processInfo.operatingSystemVersion
        c.queryItems = [URLQueryItem(name: "template", value: "bug_report.yml"),
                        URLQueryItem(name: "version", value: "MOSS Mail \(version), macOS \(os.majorVersion).\(os.minorVersion).\(os.patchVersion)")]
        AppLog.info("app", "the problem form opens in the browser")
        guard !UserDefaults.standard.bool(forKey: "previewOnly"), let url = c.url else { return }
        NSWorkspace.shared.open(url)
    }

    static func showLogs(_ folder: DataFolder) {
        guard !UserDefaults.standard.bool(forKey: "previewOnly") else { return }
        if let newest = AppLog.files(folder).last { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: newest)]) }
    }

    func showZip() {
        if let zip { NSWorkspace.shared.activateFileViewerSelecting([zip]) }
    }

    // MARK: the zip

    func ask(_ model: AppModel) {
        guard phase != .working else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        panel.prompt = "Export"
        panel.message = "Choose where to save the zip with MOSS Mail's diagnostics"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        export(model, to: url)
    }

    func export(_ model: AppModel, to dir: URL, reveal: Bool = true) {
        guard phase != .working else { return }
        phase = .working
        ActivityLog.sumUp(model.mail)
        AppLog.info("app", "diagnostics asked for")
        let app = Self.appPart(model), folder = model.mail.dataFolder
        Task {
            let permission = await Self.notificationPermission()
            let r = await Task.detached(priority: .userInitiated) {
                Result { try Self.write(to: dir, about: app + Self.macPart(folder, notifications: permission) + Self.settingsPart(), folder: folder) }
            }.value
            switch r {
            case .success(let made):
                zip = made
                phase = .done(made.lastPathComponent)
                if reveal { showZip() }
            case .failure(let e):
                phase = .failed("not exported: \(e)")
                AppLog.error("app", "diagnostics not exported: \(e)")
            }
            refresh(folder)
        }
    }

    nonisolated private static func write(to dir: URL, about: [String], folder: DataFolder) throws -> URL {
        AppLog.shared.finish()
        let fm = FileManager.default
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        let name = "MOSS Mail diagnostics \(f.string(from: Date()))"
        let tmp = fm.temporaryDirectory.appendingPathComponent("mossmail-export-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: tmp) }
        let root = tmp.appendingPathComponent(name)
        try fm.createDirectory(at: root.appendingPathComponent("logs"), withIntermediateDirectories: true)
        try Data((about.joined(separator: "\n") + "\n").utf8).write(to: root.appendingPathComponent("environment.txt"))
        // Cleaned again on the way out: an older version may have written them with fewer rules.
        for path in AppLog.files(folder) {
            guard let data = fm.contents(atPath: path) else { continue }
            let text = AppLog.clean(String(decoding: data, as: UTF8.self), library: folder.path, oneLine: false)
            try Data(text.utf8).write(to: root.appendingPathComponent("logs/" + (path as NSString).lastPathComponent))
        }
        let waiting = AppLog.shared.waiting()
        if !waiting.isEmpty { try Data(waiting.utf8).write(to: root.appendingPathComponent("logs/while the library is away.log")) }
        let crashes = crashReports()
        if !crashes.isEmpty { try fm.createDirectory(at: root.appendingPathComponent("crash reports"), withIntermediateDirectories: true) }
        for c in crashes {
            guard let text = try? String(contentsOf: c, encoding: .utf8) else { continue }
            // macOS puts numbers in that stand for this Mac.
            let anonymous = AppLog.clean(text, library: folder.path, oneLine: false)
                .replacingOccurrences(of: #"("(?:crashReporterKey|bootSessionUUID|sleepWakeUUID|deviceIdentifierForVendor)"\s*:\s*)"[^"]*""#,
                                      with: "$1\"\"", options: .regularExpression)
            try Data(anonymous.utf8).write(to: root.appendingPathComponent("crash reports/" + c.lastPathComponent))
        }
        let zip = dir.appendingPathComponent(name + ".zip")
        guard run("/usr/bin/ditto", ["-c", "-k", "--keepParent", "--norsrc", root.path, zip.path], limit: 120) != nil else {
            throw AgentSkillInstall.SetupFailure("the zip could not be written there")
        }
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

    /// What a program prints, or nil when it fails or takes longer than `limit` seconds.
    nonisolated private static func run(_ path: String, _ args: [String], limit: TimeInterval) -> String? {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        guard (try? p.run()) != nil else { return nil }
        guard done.wait(timeout: .now() + limit) == .success else { p.terminate(); return nil }
        guard p.terminationStatus == 0 else { return nil }
        return String(decoding: out.fileHandleForReading.availableData, as: UTF8.self)
    }

    // MARK: environment.txt

    nonisolated static var version: String {
        let i = Bundle.main.infoDictionary
        return "\(i?["CFBundleShortVersionString"] as? String ?? "?") (\(i?["CFBundleVersion"] as? String ?? "?"))"
    }

    nonisolated private static func hardware(_ name: String) -> String {
        var size = 0
        sysctlbyname(name, nil, &size, nil, 0)
        guard size > 0 else { return "?" }
        var buf = [CChar](repeating: 0, count: size)
        sysctlbyname(name, &buf, &size, nil, 0)
        return String(cString: buf)
    }

    private static func appPart(_ model: AppModel) -> [String] {
        let mail = model.mail, updates = Updates.shared
        var out = ["MOSS Mail \(version)",
                   "exported \(AppLog.stamp(Date()))",
                   "",
                   "APP",
                   "  comes from: \(updates.available ? "a release" : "a build made on this Mac")",
                   "  is in: \(Bundle.main.bundlePath.hasPrefix("/Applications/") ? "Applications" : AppLog.clean(Bundle.main.bundlePath))",
                   "  updates: \(updates.available ? "\(updates.line)\(updates.automatic ? "" : ", not automatic")" : "off in this build")",
                   "  open since: \(AppLog.stamp(ActivityLog.openedAt ?? Date())), \(ActivityLog.memoryMB()) MB",
                   "  opens at login: \(LoginItem.shared.on ? "yes" : "no")",
                   "  screen: \(model.screen.logName)"]
        if let w = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" }) {
            out.append("  window: \(Int(w.frame.width)) × \(Int(w.frame.height)), \(w.isVisible ? "open" : "closed")")
        }
        out += ["", "MAIL",
                "  account: \(mail.account.map { $0.googleClient == .workspace ? "Google Workspace" : "Gmail" } ?? "not signed in")",
                "  threads: \(mail.counts[.all] ?? 0), \(model.tracking.states.count) tracked",
                "  first download: \(mail.progress.firstSyncDone ? "done" : "not done, \(mail.progress.done) of \(mail.progress.total)")",
                "  last look for new mail: \(mail.lastFetchAt.map(AppLog.stamp) ?? "none")"]
        if let e = mail.progress.lastError { out.append("  last error: \(AppLog.clean(e))") }
        let set = mail.filters.set
        out.append("  Gmail filters that skip the inbox: \(set.filters.count), \(set.on ? set.active.count : 0) not downloaded")
        let kinds = Dictionary(grouping: mail.sessions.sessions, by: { "\($0.agent.rawValue) \($0.kind.rawValue)" }).map { "\($0.value.count) \($0.key)" }.sorted()
        out += ["", "AGENTS",
                "  sessions: \(kinds.isEmpty ? "none" : kinds.joined(separator: ", ")); \(mail.sessions.sessions.filter(mail.sessions.isLive).count) running",
                "  agents reach Gmail: \(model.agentAccess.signedIn ? "yes" : "no")"]
        let displays = NSScreen.screens.map { "\(Int($0.frame.width)) × \(Int($0.frame.height)) @\(Int($0.backingScaleFactor))x" }
        let ws = NSWorkspace.shared
        let seeing = [ws.accessibilityDisplayShouldReduceMotion ? "less motion" : nil, ws.accessibilityDisplayShouldIncreaseContrast ? "more contrast" : nil,
                      ws.accessibilityDisplayShouldReduceTransparency ? "less transparency" : nil, ws.isVoiceOverEnabled ? "VoiceOver" : nil].compactMap { $0 }
        out += ["", "MAC", "  displays: \(displays.joined(separator: ", "))"]
        if !seeing.isEmpty { out.append("  accessibility: \(seeing.joined(separator: ", "))") }
        return out
    }

    /// The Mac, the library's disk, and the agents' own versions (asked in a shell, so not on the main thread).
    nonisolated private static func macPart(_ folder: DataFolder, notifications: String) -> [String] {
        let info = ProcessInfo.processInfo
        let heat = [.nominal: "normal", .fair: "warm", .serious: "hot", .critical: "too hot"][info.thermalState] ?? "?"
        var out = ["  macOS \(info.operatingSystemVersionString.replacingOccurrences(of: "Version ", with: ""))",
                   "  \(hardware("hw.model")), \(hardware("machdep.cpu.brand_string")), \(info.activeProcessorCount) cores, \(info.physicalMemory / 1_073_741_824) GB",
                   "  up for \(Int(info.systemUptime / 3600)) h, temperature \(heat)\(info.isLowPowerModeEnabled ? ", low power mode" : "")",
                   "  language and region: \(Locale.preferredLanguages.first ?? "?"), \(Locale.current.identifier)",
                   "  notifications: \(notifications)",
                   "", "LIBRARY"]
        switch folder.check() {
        case .ready(let ready):
            let free = ready.freeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "?"
            out.append("  ready, \(folder.path.hasPrefix(NSHomeDirectory()) ? "in" : "outside") the home folder, \(free) free")
            let v = try? URL(fileURLWithPath: folder.path).resourceValues(forKeys: [.volumeLocalizedFormatDescriptionKey, .volumeIsLocalKey, .volumeIsInternalKey])
            out.append("  disk: \(v?.volumeLocalizedFormatDescription ?? "?"), \(v?.volumeIsLocal == false ? "on the network" : v?.volumeIsInternal == true ? "inside the Mac" : "external")")
            let index = (try? FileManager.default.attributesOfItem(atPath: folder.path + "/" + MailIndex.fileName))?[.size] as? Int
            out.append("  search index: \(index.map(AppLog.size) ?? "missing")")
        case .unavailable(_, let problem): out.append("  can't be used: \(AppLog.clean(problem.summary))")
        }
        out += ["", "AGENT PROGRAMS"]
        let names = AgentSessionRecord.Agent.allCases.map(\.binary)
        let ask = AgentCatalog.pathSetup + "\nfor c in \(names.joined(separator: " ")); do command -v $c >/dev/null && echo \"$c: $($c --version 2>/dev/null </dev/null | head -1)\"; done; true"
        let found = run("/bin/zsh", ["-l", "-c", ask], limit: 10).map { $0.split(separator: "\n").map { AppLog.clean(String($0)) } } ?? ["no answer in 10 s"]
        out += (found.isEmpty ? ["none"] : found.filter { line in line.hasPrefix("no answer") || names.contains { line.hasPrefix($0 + ": ") } }).map { "  " + $0 }
        return out
    }

    nonisolated private static func notificationPermission() async -> String {
        guard !UserDefaults.standard.bool(forKey: "previewOnly") else { return "not asked in a test copy" }
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .authorized: return "allowed"
        case .denied: return "not allowed"
        case .notDetermined: return "not asked yet"
        default: return "limited"
        }
    }

    /// Only these settings are written down: none of them can hold an address, a name or mail.
    nonisolated static let settings = ["look", "appearance", "mailShowList", "dimInactiveSide", "trackedByStatus", "replyWindow", "fetchForegroundSeconds",
                                       "fetchBackgroundSeconds", "vimEditing", "wrapWidth", "wrapOnOpen", "joinOnSave", "keepVersions",
                                       "notifyTrackedReplies", "notifyTrackedAfterSummary", "notifyThreadReplies", "notifyAllMail",
                                       "autoSummary", "autoMessageSummaries", "summaryAgent", "summaryModel", "summaryEffort", "agentLast",
                                       "inlineImages", "SUEnableAutomaticChecks", "SUAutomaticallyUpdate", "SULastCheckTime"]

    nonisolated private static func settingsPart() -> [String] {
        let d = UserDefaults.standard
        return ["", "SETTINGS (the ones that were changed or saved)"] + settings.compactMap { k in d.object(forKey: k).map { "  \(k) = \(AppLog.clean("\($0)"))" } }
    }

    // MARK: the run itself

    private static let runningKey = "runDidNotEnd"

    static func started() {
        let d = UserDefaults.standard
        AppLog.info("app", "MOSS Mail \(version) started · macOS \(ProcessInfo.processInfo.operatingSystemVersionString) · \(hardware("hw.model"))")
        if d.bool(forKey: runningKey) { AppLog.warn("app", "the last run didn't end normally (a crash, a force quit or a power loss)") }
        d.set(true, forKey: runningKey)
    }

    static func ended() {
        UserDefaults.standard.set(false, forKey: runningKey)
        AppLog.info("app", "quit")
        AppLog.shared.finish()
    }
}

/// What the tab says, the same in both looks.
enum DiagnosticsText {
    static let export = "One zip with everything below. Choose where to save it"
    static let report = "On GitHub, where everyone can read it. Add the zip, the time it happened, and the steps that make it happen again"
    static let logs = "What MOSS Mail did in the last 7 days, with times. Older days are deleted"
    static let environment = "The version of MOSS Mail, your Mac and macOS, your settings here, and the versions of your agents"
    static let crashes = "What macOS wrote down when MOSS Mail crashed, in the last 30 days"
    static let never = "Never in it: your mail, subjects, names, addresses, what you searched for, names of files, or your sign-in."

    /// The Terminal look writes in small letters, with dots between two sentences.
    static func terminal(_ s: String) -> String {
        s.trimmingCharacters(in: CharacterSet(charactersIn: ".")).components(separatedBy: ". ").map(\.lowercasedFirst).joined(separator: " · ")
    }
}

extension AppModel {
    func openDiagnostics() {
        settingsTab = .diagnostics
        openSettings()
    }

    /// The tab's keys, the same in both looks. False: not one of them.
    func diagnosticsKey(_ chars: String) -> Bool {
        switch chars {
        case "e": Diagnostics.shared.ask(self)
        case "r": Diagnostics.report()
        case "o": Diagnostics.showLogs(mail.dataFolder)
        default: return false
        }
        return true
    }
}

// MARK: Mail look

struct MSDiagnosticsPane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var folder: DataFolderMonitor
    @ObservedObject private var d = Diagnostics.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SGroup("When something doesn't work") {
                SRow("1. Export the diagnostics", sub: exportSub, subColor: exportColor) {
                    if case .done = d.phase { MButton("Show in Finder", kind: .ghost) { d.showZip() } }
                    MButton(d.phase == .working ? "Exporting…" : "Export Diagnostics…", icon: "square.and.arrow.up", kind: .primary,
                            help: "Save the zip (e)", key: "e") { d.ask(model) }
                        .disabled(d.phase == .working)
                }
                SRow("2. Report the problem", sub: DiagnosticsText.report) {
                    MButton("Report a Problem…", icon: "arrow.up.right", help: "Open the form on GitHub (r)", key: "r") { Diagnostics.report() }
                }
            }
            SGroup("In the zip", note: DiagnosticsText.never) {
                SRow("Logs", sub: DiagnosticsText.logs) {
                    Text(d.logs).font(MS.small).foregroundStyle(MS.ink3).fixedSize()
                    MButton("Show in Finder", help: "Show the log files (o)", key: "o") { Diagnostics.showLogs(model.mail.dataFolder) }
                        .disabled(!folder.state.isReady)
                }
                SRow("Environment", sub: DiagnosticsText.environment) {
                    Text("MOSS Mail \(Updates.current)").font(MS.small).foregroundStyle(MS.ink3).fixedSize()
                }
                SRow("Crash reports", sub: DiagnosticsText.crashes) {
                    Text(d.crashes == 0 ? "none" : "\(d.crashes)").font(MS.small).foregroundStyle(MS.ink3).fixedSize()
                }
            }
        }
        .onAppear { d.refresh(model.mail.dataFolder) }
    }

    private var exportSub: String {
        switch d.phase {
        case .idle, .working: return DiagnosticsText.export
        case .done(let name): return "Saved as \(name)"
        case .failed(let why): return why.capitalizedFirst
        }
    }

    private var exportColor: Color {
        switch d.phase {
        case .done: return MS.ok
        case .failed: return MS.danger
        default: return MS.muted
        }
    }
}

// MARK: Terminal look

struct DiagnosticsPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var d = Diagnostics.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("when something doesn't work").foregroundStyle(Theme.dimmer).padding(.horizontal, 18).padding(.top, 14)
            row("1. export", key: "e", d.phase == .working ? "exporting…" : "export the diagnostics…") {
                switch d.phase {
                case .done(let name): Text("saved as \(name)").foregroundStyle(Theme.green)
                case .failed(let why): Text(why).foregroundStyle(Theme.red)
                default: Text(DiagnosticsText.terminal(DiagnosticsText.export)).foregroundStyle(Theme.dimmer)
                }
            }
            row("2. report", key: "r", "report the problem…") {
                Text(DiagnosticsText.terminal(DiagnosticsText.report)).foregroundStyle(Theme.dimmer)
            }
            Rectangle().fill(Theme.rowBorder).frame(height: 1)
            Text("in the zip").foregroundStyle(Theme.dimmer).padding(.horizontal, 18).padding(.top, 14)
            row("logs", key: "o", "show the files · \(d.logs)") { Text(DiagnosticsText.terminal(DiagnosticsText.logs)).foregroundStyle(Theme.dimmer) }
            row("environment", key: nil, "MOSS Mail \(Updates.current)") { Text(DiagnosticsText.terminal(DiagnosticsText.environment)).foregroundStyle(Theme.dimmer) }
            row("crash reports", key: nil, d.crashes == 0 ? "none" : "\(d.crashes)") { Text(DiagnosticsText.terminal(DiagnosticsText.crashes)).foregroundStyle(Theme.dimmer) }
            Rectangle().fill(Theme.rowBorder).frame(height: 1)
            Text(DiagnosticsText.terminal(DiagnosticsText.never)).foregroundStyle(Theme.dim).padding(18)
        }
        .font(Theme.mono(13))
        .onAppear { d.refresh(model.mail.dataFolder) }
    }

    private func row<C: View>(_ title: String, key: String?, _ text: String, @ViewBuilder _ more: () -> C) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text(title).font(Theme.mono(13.5)).foregroundStyle(Theme.text).frame(width: 170, alignment: .leading)
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 10) { if let key { KeyCap(key) }; Text(text).foregroundStyle(Theme.text) }
                more().fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 13)
    }
}
