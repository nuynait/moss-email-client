import AppKit
import MossMailCore

/// What the person does and how the app keeps up, for its log (DESIGN.md §43.9): the keys and buttons used, the screens
/// they lead to, changed settings, moments when the window didn't react, and once an hour what the app used. Never what
/// is typed: a key is noted only while no text field, editor, search or agent has the keyboard, or with ⌘ held.
@MainActor
enum ActivityLog {
    private static var observers: [NSObjectProtocol] = []

    static func start() {
        watchTheMainThread()
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            AppLog.info("app", "in front")
        })
        observers.append(nc.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            AppLog.info("app", "behind other apps")
        })
        known = settingValues()
        observers.append(nc.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { settingsChangedSoon() }
        })
    }

    /// The app is up: how long it took since macOS started the process.
    static func launched() {
        if let began = openedAt { AppLog.info("app", "ready · \(AppLog.took(since: began)) after it was opened") }
    }

    static var openedAt: Date? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let t = info.kp_proc.p_starttime
        return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1e6)
    }

    // MARK: keys and buttons

    /// Whether the letters typed now are words (a search or a filter), not commands.
    private static func isTyping(_ m: AppModel, inText: Bool, inEditor: Bool) -> Bool {
        // Palette, date picker and help take letters without a text field.
        inText || inEditor || m.paletteOpen || m.deferPicker != nil || (m.showHelp && m.help.searching)
    }

    /// The line for a key, made before the key does its work (it can change the screen). Nil for typing.
    static func key(_ e: NSEvent, _ m: AppModel, inText: Bool, inEditor: Bool) -> String? {
        let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
        if !f.contains(.command), isTyping(m, inText: inText, inEditor: inEditor) { return nil }
        return "\(m.helpContext) · \(name(e, f))"
    }

    private static func name(_ e: NSEvent, _ f: NSEvent.ModifierFlags) -> String {
        let special: [UInt16: String] = [36: "↩", 76: "↩", 48: "⇥", 49: "space", 51: "⌫", 53: "esc", 117: "⌦", 123: "←", 124: "→", 125: "↓", 126: "↑",
                                         115: "home", 119: "end", 116: "page up", 121: "page down"]
        let mods = (f.contains(.control) ? "⌃" : "") + (f.contains(.option) ? "⌥" : "") + (f.contains(.shift) ? "⇧" : "") + (f.contains(.command) ? "⌘" : "")
        return mods + (special[e.keyCode] ?? (e.charactersIgnoringModifiers ?? "").uppercased())
    }

    static func click(_ what: String) { AppLog.info("click", what) }

    // MARK: settings

    private static var known: [String: String] = [:]
    private static var looking = false

    private static func settingValues() -> [String: String] {
        let d = UserDefaults.standard
        var out: [String: String] = [:]
        for k in Diagnostics.settings where k != "SULastCheckTime" { if let v = d.object(forKey: k) { out[k] = "\(v)" } }
        return out
    }

    /// Any default the app writes says "changed", also window positions: looked at once, a moment later.
    private static func settingsChangedSoon() {
        guard !looking else { return }
        looking = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            looking = false
            let now = settingValues()
            for (k, v) in now.sorted(by: { $0.key < $1.key }) where known[k] != v {
                AppLog.info("settings", "\(k) = \(v)" + (known[k].map { ", was \($0)" } ?? ""))
            }
            known = now
        }
    }

    // MARK: moments without an answer

    /// From when the main thread wakes up for something until it waits again. Costs nothing while nothing happens, unlike a
    /// timer that asks every second.
    private static func watchTheMainThread() {
        var woke: UInt64 = 0
        let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue | CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { _, what in
            // This clock stands still while the Mac sleeps.
            let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            if what == .afterWaiting { woke = now; return }
            guard woke > 0 else { return }
            let ms = (now - woke) / 1_000_000
            woke = 0
            if ms >= 400 { AppLog.shared.write(ms >= 1000 ? .warn : .info, "app", "didn't react for \(ms) ms") }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
    }

    // MARK: once an hour

    private static var since = Date()
    private static var cpuThen = 0.0
    private static var fetches = 0

    /// After each look for new mail, so it needs no timer of its own.
    static func fetched(_ mail: MailController) {
        fetches += 1
        if Date().timeIntervalSince(since) >= 3600 { sumUp(mail) }
    }

    static func sumUp(_ mail: MailController) {
        let seconds = Date().timeIntervalSince(since), cpu = cpuSeconds()
        guard seconds >= 60 else { return }
        var parts = ["the last \(Int((seconds / 60).rounded())) min: \(memoryMB()) MB, " + String(format: "%.1f %% CPU", max(0, cpu - cpuThen) / seconds * 100)]
        if let r = mail.requestTotals() {
            parts.append("\(fetches) looks for new mail")
            parts.append("\(r.requests) requests to Gmail, \(r.failed) failed, \(AppLog.size(r.bytes)), \(r.units) quota units"
                + (r.requests > 0 ? String(format: ", %.0f ms each, slowest %.1f s", r.seconds / Double(r.requests) * 1000, r.slowest) : ""))
        }
        parts.append("\(mail.counts[.all] ?? 0) threads stored, \(mail.sessions.sessions.filter(mail.sessions.isLive).count) agents running")
        AppLog.info("app", parts.joined(separator: " · "))
        since = Date()
        cpuThen = cpu
        fetches = 0
    }

    static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }

    static func memoryMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : 0
    }
}

extension AppModel.Screen {
    /// For the log: which screen, with Gmail's thread id or the draft's.
    var logName: String {
        switch self {
        case .tab(let n): return AppModel.tabNames.indices.contains(n - 1) ? AppModel.tabNames[n - 1] : "tab \(n)"
        case .settings: return "settings"
        case .thread(let id, _): return "thread \(id)"
        case .draft(let id, _, _): return "draft \(id)"
        }
    }
}
