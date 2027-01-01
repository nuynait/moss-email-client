#if DEBUG
import AppKit
import Combine
import SwiftUI
import MossMailCore
import SwiftTerm

// Hands-on tests without touching the person's screen (debug builds, `-previewOnly` only): `-uiScript <file>` runs
// one step per line against the app's own window. Keys go the way the window's key monitor sends them (the model
// first, then the menus, then the focused view); clicks are posted to this app only. After each `shot` the window
// (and any popover or second window) is written to `-uiOut <folder>`; `state` lines go to `<folder>/state.log`.
//
//   key j | key shift+s | key cmd+k | key esc | key ctrl+cmd+s     one key (names: esc return tab space delete
//                                                                  up down left right pageup pagedown)
//   keys jjko                                                      plain keys in a row
//   type some words                                                characters into the focused field
//   click 500 300 | dclick x y                                     window points from the top-left
//   scroll x y lines                                               mouse wheel, positive = down
//   wait 0.4 | shot name | state label | menu View>Show Topic List | appearance dark|light|automatic
//   time label                                                     ms since the last `time` (to state.log)
//   hit x y                                                        logs the view under a point (no click)
//   trace N                                                        the next N model changes log who sent them
//   hold K N MS                                                    key K held: pressed, then N-1 repeats MS apart
//   flags cmd | flags none                                         a modifier change (the hint bar's ⌘ held)
//   undomoment archive|batch|untrack                               the hint bar's undo moment (no real archive)
//   pointer in|out                                                 the thread pane acts as if the pointer were over
//                                                                  it (synthetic mouse moves don't reach SwiftUI)
//   sendok                                                         the send hold ends as if Gmail took it (nothing
//                                                                  is sent; the script moves the draft folder itself)
//   quit
@MainActor
enum UIScript {
    private static var out = ""
    private static var lines: [String] = []
    private static var mark = Date()
    private static var clickMode = 0
    private static var label = ""
    static var clickUntil = Date.distantPast
    /// `pointer in|out`: MailThreadPane takes it as the pointer being over it.
    static let pointer = PassthroughSubject<Bool, Never>()
    private static var noAnimation = false

    private static var started = false

    static func startIfAsked(_ model: AppModel) {
        let d = UserDefaults.standard
        guard !started, model.mail.previewOnly, let file = d.string(forKey: "uiScript"),
              let text = try? String(contentsOfFile: file, encoding: .utf8) else { return }
        started = true
        out = d.string(forKey: "uiOut") ?? (file as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        let steps = text.split(separator: "\n", omittingEmptySubsequences: true).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        // The window takes synthetic clicks (posted to this app only); it stays invisible and off screen. SwiftUI
        // drops clicks in a window that isn't key in an active app, so this test process says it is (never
        // activating for real, which would take the person's keyboard).
        pretendActive()
        // Every change notice of the model is a redraw pass of the views that watch it; `cpu` lines count them.
        model.objectWillChange.sink { _ in
            modelChanges += 1
            if traceLeft > 0 { traceLeft -= 1; lines.append("  [change] " + changer()) }
        }.store(in: &watch)
        if let w = window {
            w.ignoresMouseEvents = false
            w.setFrameOrigin(NSPoint(x: -6000, y: 0))
            w.makeKey()
        }
        write()
        Task { @MainActor in
            for step in steps {
                await run(step, AccountHub.shared.current)
                // After every step: a run that is stopped from outside still shows how far it got.
                write()
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            write()
            quitApp(model)
        }
    }

    /// From a run loop block, as a ⌘Q from the menu is: AppKit's wait for an answer to "should terminate" (an open
    /// draft is saved first) then runs the main actor's work, which it doesn't from inside a main-actor task.
    /// A send still in its hold is undone first: its "send now and quit?" alert would wait for an answer nobody
    /// gives in the off-screen test window (the script ran into the 240 s limit).
    private static func quitApp(_ model: AppModel) {
        if model.send.isHolding { model.send.cancel() }
        RunLoop.main.perform { NSApp.terminate(nil) }
    }

    private static func pretendActive() {
        let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
        // NSApp.keyWindow is the target window, as for a person at the Mac, except while a click is delivered
        // (SwiftUI drops synthetic clicks then).
        let key: @convention(block) (AnyObject) -> NSWindow? = { _ in
            MainActor.assumeIsolated { Date() < UIScript.clickUntil ? nil : UIScript.window }
        }
        if let m = class_getInstanceMethod(NSApplication.self, #selector(getter: NSApplication.keyWindow)) {
            method_setImplementation(m, imp_implementationWithBlock(key))
        }

        for (cls, sel) in [(NSWindow.self as AnyClass, #selector(getter: NSWindow.isKeyWindow)),
                           (NSWindow.self as AnyClass, #selector(getter: NSWindow.isMainWindow)),
                           (NSApplication.self as AnyClass, #selector(getter: NSApplication.isActive))] {
            if let m = class_getInstanceMethod(cls, sel) { method_setImplementation(m, imp_implementationWithBlock(yes)) }
        }
    }

    /// The window that clicks and keys go to: the main window, or (`target <title>`) another one such as Settings.
    private static var targetTitle = ""
    static var window: NSWindow? {
        if !targetTitle.isEmpty, let w = NSApp.windows.first(where: {
            $0.isVisible && ($0.title.localizedCaseInsensitiveContains(targetTitle) || $0.identifier?.rawValue == targetTitle)
        }) { return w }
        return NSApp.windows.first { $0.identifier?.rawValue == "main" }
    }
    private static var cpuMark: Double = 0
    private static var mainMark: Double = 0
    private static var insMark: UInt64 = 0

    /// Instructions the app has run: unlike CPU time, the same work counts the same on a busy Mac.
    private static func instructions() -> UInt64 {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(getpid(), RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? info.ri_instructions : 0
    }

    /// Instructions this thread has run (the steps run on the main thread): what a redraw costs, without the
    /// files read and parsed on other threads, and the same on a busy Mac. 0 when the kernel doesn't count.
    private static func threadInstructions() -> UInt64 {
        var counts: (UInt64, UInt64) = (0, 0)  // instructions, cycles (THSC_CPI)
        let r = withUnsafeMutablePointer(to: &counts) { thread_selfcounts(1, $0, MemoryLayout<(UInt64, UInt64)>.size) }
        return r == 0 ? counts.0 : 0
    }
    private static var mainInsMark: UInt64 = 0
    private static var modelChanges = 0
    /// `trace N`: the next N model change notices log the app code that sent them.
    private static var traceLeft = 0

    /// The first frames of this app's code on the stack (the property's setter, then who set it).
    private static func changer() -> String {
        Thread.callStackSymbols.dropFirst(2)
            .filter { $0.contains("MOSS Mail") || $0.contains("MossMail") }
            .compactMap { line -> String? in
                guard let r = line.range(of: "$s") ?? line.range(of: "_$s") else { return nil }
                let sym = String(line[r.lowerBound...].prefix { $0 != " " })
                return demangle(sym)
            }
            .filter { !$0.contains("UIScript") && !$0.contains("Published") }
            .prefix(3).joined(separator: " ← ")
    }

    private static func demangle(_ s: String) -> String {
        typealias F = @convention(c) (UnsafePointer<CChar>?, Int, UnsafeMutablePointer<CChar>?, UnsafeMutablePointer<Int>?, UInt32) -> UnsafeMutablePointer<CChar>?
        guard let h = dlopen(nil, RTLD_NOW), let f = dlsym(h, "swift_demangle") else { return s }
        let fn = unsafeBitCast(f, to: F.self)
        guard let out = s.withCString({ fn($0, strlen($0), nil, nil, 0) }) else { return s }
        defer { free(out) }
        let d = String(cString: out)
        return String(d.prefix(140))
    }
    private static var watch: Set<AnyCancellable> = []

    /// This thread's CPU time (the steps run on the main thread).
    private static func mainThreadCPU() -> Double {
        var info = thread_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.size / MemoryLayout<natural_t>.size)
        let port = mach_thread_self()
        defer { mach_port_deallocate(mach_task_self_, port) }
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { thread_info(port, thread_flavor_t(THREAD_BASIC_INFO), $0, &count) }
        }
        guard r == KERN_SUCCESS else { return 0 }
        return Double(info.user_time.seconds + info.system_time.seconds)
            + Double(info.user_time.microseconds + info.system_time.microseconds) / 1e6
    }

    /// The memory the system charges the app (Activity Monitor's "Memory").
    private static func footprintMB() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let r = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return r == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
    }

    /// Which accounts there are and what covers them; nothing for one account with nothing over it.
    private static func accounts() -> String {
        let hub = AccountHub.shared!
        guard hub.several || hub.update.covers || !hub.update.notes.isEmpty else { return "" }
        let all = hub.models.map { m in (m === hub.current ? "*" : "") + (m.mail.account?.title ?? "new") + (m.attention > 0 ? " \(m.attention)" : "") }
        return "\(hub.inAll ? "ALL \(everyone(hub)) · " : "")accounts \(all.joined(separator: ", ")) · update \(hub.update.page)"
            + (hub.update.notes.isEmpty ? "" : " · notes \(hub.update.notes.map(\.number))") + " · "
    }

    /// All Accounts: where the cursor is, and an account that isn't where the owner is (never right).
    private static func everyone(_ hub: AccountHub) -> String {
        let rows = hub.all.rows, i = rows.firstIndex { $0.id == hub.all.cursor.id }
        var s = "\(rows.count) rows, at \(i.map { "\($0) “\(rows[$0].row.subject)” \(rows[$0].model.accountTitle)" } ?? "nothing (\(hub.all.cursor.id ?? "nil"))")"
        if let r = i.map({ rows[$0] }), r.model !== hub.current || r.model.mail.selectedId != r.row.id { s += " OWNER DIFFERS" }
        if let p = hub.all.pending { s += " pending \(p.accountTitle)" }
        let odd = hub.all.models.filter { $0 !== hub.current && ($0.screen != .tab(hub.current.currentTab) || $0.threadVM != nil || $0.compose != nil || $0.groupView != nil) }
        if !odd.isEmpty { s += " ODD " + odd.map { "\($0.accountTitle) \($0.screen)" }.joined(separator: ", ") }
        return s + " marked \(hub.all.marked)"
    }

    private static func run(_ step: String, _ model: AppModel) async {
        let parts = step.split(separator: " ", maxSplits: 1).map(String.init)
        let cmd = parts[0], arg = parts.count > 1 ? parts[1] : ""
        let nums = arg.split(separator: " ").compactMap { Double($0) }
        switch cmd {
        case "key": key(arg, model)
        case "keys": for c in arg { key(String(c), model); try? await Task.sleep(nanoseconds: 60_000_000) }
        case "type":
            // A person's pace at the fastest: the app's focus moves (↩ from the subject to the text) take a turn.
            for c in arg { key(c == " " ? "space" : String(c), model, literal: true); try? await Task.sleep(nanoseconds: 25_000_000) }
        case "size" where nums.count == 2:
            // The window's size in points (the app's minimum is 1100 × 640); it stays off screen.
            if let w = window { w.setFrame(NSRect(x: w.frame.minX, y: w.frame.minY, width: nums[0], height: nums[1]), display: true) }
        case "click" where nums.count == 2: await releaseKey(); click(nums[0], nums[1])
        case "press" where nums.count == 2: press(nums[0], nums[1])
        case "clickA" where nums.count == 2: await releaseKey(); clickMode = 1; click(nums[0], nums[1]); clickMode = 0
        case "clickB" where nums.count == 2: await releaseKey(); clickMode = 2; click(nums[0], nums[1]); clickMode = 0
        case "dclick" where nums.count == 2: await releaseKey(); click(nums[0], nums[1], count: 2)
        case "scroll" where nums.count == 3: scroll(nums[0], nums[1], nums[2])
        case "wait": try? await Task.sleep(nanoseconds: UInt64((Double(arg) ?? 0.3) * 1e9))
        case "shot": shot(arg)
        case "guide": GuideWindow.open(model, arg)
        case "licenses": GuideWindow.openLicenses(model)
        case "whatsnew": GuideWindow.openWhatsNew(model)
        case "export":
            // Export the diagnostics into a folder, without the Open panel and Finder.
            Diagnostics.shared.export(model, to: URL(fileURLWithPath: arg), reveal: false)
        case "import":
            // Client files as the Open panel would give them, separated by commas.
            do { try model.mail.clientSetup.importFiles(arg.split(separator: ",").map(String.init)); lines.append("[import] ok") }
            catch { lines.append("[import] \(error)") }
        case "term":
            // The text of the terminal on screen (an agent pane or Vim).
            if let root = NSApp.windows.first(where: { $0.identifier?.rawValue == "main" })?.contentView {
                for t in terminals(root) {
                    let term = t.getTerminal()
                    let rows = (0..<term.rows).compactMap { term.getLine(row: $0)?.translateToString(trimRight: true) }
                    lines.append("[term \(arg)] " + rows.filter { !$0.isEmpty }.joined(separator: "\n    "))
                }
            }
        case "state": lines.append("[\(arg)] " + accounts() + state(model))
        case "menu": menu(arg)
        case "appearance": model.look.appearance = AppAppearance(rawValue: arg) ?? .light
        case "time":
            lines.append("[time \(arg)] \(Int(Date().timeIntervalSince(mark) * 1000)) ms")
            mark = Date()
        case "busy":
            // The main thread's stalls for a while after an action: each 10 ms sleep that comes back late was a
            // frame the person would feel. Worst stall and the count over 50 ms go to state.log.
            let until = Date().addingTimeInterval(Double(arg) ?? 1)
            var worst = 0.0, slow = 0, total = 0.0
            while Date() < until {
                let t0 = Date()
                try? await Task.sleep(nanoseconds: 10_000_000)
                let lag = Date().timeIntervalSince(t0) - 0.010
                worst = max(worst, lag); total += max(lag, 0)
                if lag > 0.050 { slow += 1 }
            }
            lines.append("[busy \(label)] worst \(Int(worst * 1000)) ms · \(slow) stalls over 50 ms · \(Int(total * 1000)) ms late in all")
        case "nudge":
            // `nudge model|mail|selection N`: N change notices with nothing changed, each followed by a 50 ms
            // pause: what one redraw pass costs on the current screen (measure with `cpu` before and after).
            let parts = arg.split(separator: " ")
            let n = parts.count > 1 ? Int(parts[1]) ?? 1 : 1
            for _ in 0..<n {
                switch parts.first {
                case "mail": model.mail.objectWillChange.send()
                case "selection": model.mail.selection.objectWillChange.send()
                default: model.objectWillChange.send()
                }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
        case "sendok": model.send.endHoldAsSentForTest()
        case "trace": traceLeft = Int(arg) ?? 10
        case "hold":
            // `hold j 30 35`: a key held down: the press, then repeats every 35 ms (steps have 120 ms between them,
            // so separate `key` steps never look held). macOS repeats about every 90 ms by default, 30 at the fastest.
            let p = arg.split(separator: " ").map(String.init)
            let k = p.first ?? "j", n = p.count > 1 ? Int(p[1]) ?? 10 : 10, ms = p.count > 2 ? Double(p[2]) ?? 35 : 35
            for i in 0..<n {
                key(k, model, isRepeat: i > 0)
                try? await Task.sleep(nanoseconds: UInt64(ms * 1_000_000))
            }
        case "flags":
            // `flags cmd` / `flags none`: a modifier change (⌘ held for the key hint bar), through the app's event
            // queue so its monitors see it.
            var f: CGEventFlags = []
            for m in arg.split(separator: "+") {
                switch m {
                case "cmd": f.insert(.maskCommand)
                case "shift": f.insert(.maskShift)
                case "ctrl": f.insert(.maskControl)
                case "opt", "alt": f.insert(.maskAlternate)
                default: break
                }
            }
            if let cg = CGEvent(keyboardEventSource: nil, virtualKey: 55, keyDown: !f.isEmpty) {
                cg.type = .flagsChanged
                cg.flags = f
                if let e = NSEvent(cgEvent: cg) { NSApp.postEvent(e, atStart: false) }
            }
        case "global":
            let hub = model.hub, g = model.results
            let parts = g.sections.map { "\($0.model.accountTitle) \($0.shown.count)+\($0.hidden)\($0.part.running ? " running" : "")\($0.part.signedOut ? " signed-out kept \($0.part.kept.count)" : "")" }
            lines.append("[results \(arg)] on \(model.accountTitle), \(model.screen), \(model.findState) [\(parts.joined(separator: ", "))] at \(g.selected.map { "\(hub.model($0.account)?.accountTitle ?? "?")/\($0.isMore ? "more" : g.result($0)?.subject ?? "?")" } ?? "nothing") marked \(g.marked.count)")
        case "hub":
            // What the hub shows: the account that asks, and every hold and request.
            let h = model.hub
            lines.append("  hub: on screen \(h.current.accountTitle) · asking \(h.asking?.accountTitle ?? "-") · " + h.models.map { m in
                "\(m.accountTitle): confirm=\(m.confirm?.record.subject ?? "-") hold=\(m.send.hold?.subject ?? "-") drafts=\(m.mail.drafts?.list().map { "\($0.status.rawValue)" }.joined(separator: ",") ?? "-")"
            }.joined(separator: " | "))
        case "settingskey":
            // A bare key in the Mail look's Settings window (its own key handling); `ret` is return.
            _ = MailSettingsWindow.shown?.settingsWindowKey(arg == "ret" ? "\r" : arg, isReturn: arg == "ret")
        case "settingsshot":
            MailSettingsWindow.writeShot(to: "\(out)/\(arg).png")
        case "undomoment":
            // `undomoment archive|batch|untrack`: the hint bar's undo moment, as after that action (the test copy is
            // read-only and can't archive).
            MailHintState.shared.noteUndoable(archived: arg == "untrack" ? nil : (arg == "batch" ? 3 : 1))
        case "pointer": pointer.send(arg == "in")
        case "hit" where nums.count == 2:
            if let window, let hit = window.contentView?.superview?.hitTest(NSPoint(x: nums[0], y: window.frame.height - nums[1])) {
                var chain: [String] = []
                var v: NSView? = hit
                while let x = v, chain.count < 4 { chain.append("\(type(of: x))"); v = x.superview }
                lines.append("[hit \(Int(nums[0])),\(Int(nums[1]))] " + chain.joined(separator: " < "))
            }
        case "label": label = arg
        case "animations": noAnimation = arg == "off"
        case "target": targetTitle = arg == "main" ? "" : arg
        case "cpu":
            var u = rusage()
            getrusage(RUSAGE_SELF, &u)
            let t = Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
            let main = mainThreadCPU()
            let ins = instructions()
            let mainIns = threadInstructions()
            lines.append("[cpu \(arg)] \((ins - insMark) / 1_000_000) M instructions · \(Int((t - cpuMark) * 1000)) ms cpu (main thread \(Int((main - mainMark) * 1000)) ms, \((mainIns - mainInsMark) / 1_000_000) M instructions) · \(modelChanges) model changes · footprint \(footprintMB()) MB")
            modelChanges = 0
            cpuMark = t
            mainMark = main
            insMark = ins
            mainInsMark = mainIns
        case "quit": write(); quitApp(model)
        default: lines.append("?? \(step)")
        }
    }

    // MARK: keys

    private static let codes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
        "return": 36, "tab": 48, "space": 49, "delete": 51, "esc": 53, "left": 123, "right": 124, "down": 125,
        "up": 126, "pageup": 116, "pagedown": 121,
    ]
    private static let shifted: [Character: Character] = [
        "?": "/", "!": "1", "@": "2", "#": "3", "$": "4", "%": "5", "^": "6", "&": "7", "*": "8", "(": "9", ")": "0",
        "_": "-", "+": "=", "{": "[", "}": "]", ":": ";", "\"": "'", "<": ",", ">": ".", "~": "`", "|": "\\",
    ]

    private static func key(_ spec: String, _ model: AppModel, literal: Bool = false, isRepeat: Bool = false) {
        guard let window else { return }
        var flags: NSEvent.ModifierFlags = []
        var name = spec
        if !literal || spec.count > 1 {
            let bits = spec.split(separator: "+").map(String.init)
            if bits.count > 1 || !literal {
                for m in bits.dropLast() {
                    switch m {
                    case "shift": flags.insert(.shift)
                    case "cmd": flags.insert(.command)
                    case "ctrl": flags.insert(.control)
                    case "opt", "alt": flags.insert(.option)
                    default: break
                    }
                }
                name = bits.last ?? spec
            }
        }
        var chars: String
        var code: UInt16
        if let c = name.first, name.count == 1 {
            var base = c
            if c.isUppercase { flags.insert(.shift); base = Character(c.lowercased()) }
            if let b = shifted[c] { flags.insert(.shift); base = b }
            code = codes[String(base)] ?? 0
            chars = flags.contains(.shift) ? String(c).uppercased() : String(c)
            if flags.contains(.shift), base.isLetter { chars = String(base).uppercased() }
        } else {
            code = codes[name] ?? 0
            switch name {
            case "return": chars = "\r"
            case "tab": chars = "\t"
            case "space": chars = " "
            case "delete": chars = "\u{7f}"
            case "esc": chars = "\u{1b}"
            case "up": chars = String(UnicodeScalar(NSUpArrowFunctionKey)!); flags.insert(.function)
            case "down": chars = String(UnicodeScalar(NSDownArrowFunctionKey)!); flags.insert(.function)
            case "left": chars = String(UnicodeScalar(NSLeftArrowFunctionKey)!); flags.insert(.function)
            case "right": chars = String(UnicodeScalar(NSRightArrowFunctionKey)!); flags.insert(.function)
            case "pageup": chars = String(UnicodeScalar(NSPageUpFunctionKey)!)
            case "pagedown": chars = String(UnicodeScalar(NSPageDownFunctionKey)!)
            default: chars = name
            }
        }
        guard let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags,
                                       timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, characters: chars, charactersIgnoringModifiers: chars,
                                       isARepeat: isRepeat, keyCode: code) else { return }
        // The way the window's key monitor sees it (MossMailApp), then the menus, then the focused view.
        let inText = (window.firstResponder as? NSTextView)?.isEditable == true
        let inEditor = window.firstResponder is VimTerminalView || window.firstResponder is AgentTerminalView
        // Another window (Settings) gets its keys itself: the app's key monitor only takes the main window's.
        if window.identifier?.rawValue != "main" {
            if flags.contains(.command), window.performKeyEquivalent(with: e) { return }
            window.sendEvent(e)
            return
        }
        // As the app's key monitor does: the hint bar's undo moment and pressed cap.
        let hints = MailHintState.shared
        hints.willHandle(e)
        defer { hints.didHandle(e) }
        let line = ActivityLog.key(e, model, inText: inText, inEditor: inEditor)
        if noAnimation {
            var t = Transaction()
            t.disablesAnimations = true
            if withTransaction(t, { AccountHub.shared.handle(e, inText: inText, inEditor: inEditor) }) { if let line { AppLog.info("key", line) }; model.look.noteInput(keys: true); return }
        } else if AccountHub.shared.handle(e, inText: inText, inEditor: inEditor) { if let line { AppLog.info("key", line) }; model.look.noteInput(keys: true); return }
        if flags.contains(.command), NSApp.mainMenu?.performKeyEquivalent(with: e) == true { return }
        if window.performKeyEquivalent(with: e) { return }
        window.sendEvent(e)
    }

    // MARK: mouse

    /// Clicks go in while the window is not the app's key window (SwiftUI drops them otherwise).
    private static func releaseKey() async {
        let wasKey = Date() >= clickUntil
        clickUntil = Date().addingTimeInterval(2)
        guard wasKey else { return }
        // The first click after that is used up; it goes to an empty spot of the title bar (at 1440 points).
        try? await Task.sleep(nanoseconds: 300_000_000)
        click(AccountHub.shared.look.isMail ? 955 : 900, 26)
        try? await Task.sleep(nanoseconds: 300_000_000)
    }

    private static func click(_ x: Double, _ y: Double, count: Int = 1) {
        guard let window else { return }
        let p = NSPoint(x: x, y: window.frame.height - y)
        func event(_ type: NSEvent.EventType, _ n: Int) -> NSEvent? {
            NSEvent.mouseEvent(with: type, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                               windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1)
        }
        if let hit = window.contentView?.superview?.hitTest(p) { lines.append("  click \(Int(x)),\(Int(y)) → \(type(of: hit))") }
        for n in 1...count {
            switch clickMode {
            case 1:
                if let down = event(.leftMouseDown, n) { NSApp.postEvent(down, atStart: false) }
                if let up = event(.leftMouseUp, n) { NSApp.postEvent(up, atStart: false) }
            case 2:
                if let down = event(.leftMouseDown, n) { window.sendEvent(down) }
                if let up = event(.leftMouseUp, n) { window.sendEvent(up) }
            default:
                // The up waits in the queue, so a view that tracks the mouse after the down finds it there.
                if let up = event(.leftMouseUp, n) { NSApp.postEvent(up, atStart: false) }
                if let down = event(.leftMouseDown, n) { window.sendEvent(down) }
            }
        }
    }

    /// A click as the accessibility "press" of the control under the point (SwiftUI takes no synthetic mouse
    /// events in a window whose app isn't active, and activating would take the person's keyboard). A text field
    /// under the point gets the keyboard instead.
    private static func press(_ x: Double, _ y: Double) {
        guard let window else { return }
        let p = NSPoint(x: x, y: window.frame.height - y)
        if let hit = window.contentView?.superview?.hitTest(p), hit is NSTextField || hit is NSTextView {
            window.makeFirstResponder(hit)
            lines.append("  click \(Int(x)),\(Int(y)) → focus \(type(of: hit))")
            return
        }
        let screen = window.convertPoint(toScreen: p)
        // SwiftUI builds its accessibility elements only when asked: walk the tree once so the hit test finds them.
        func walk(_ o: Any?, _ depth: Int) {
            guard depth < 40, let e = o as? NSAccessibilityProtocol else { return }
            for c in e.accessibilityChildren() ?? [] { walk(c, depth + 1) }
        }
        walk(window, 0)
        var el = window.accessibilityHitTest(screen) as AnyObject?
        lines.append("  key=\(window.isKeyWindow) active=\(NSApp.isActive) ax=\(el.map { String(describing: type(of: $0)) } ?? "nil") role=\((el as? NSAccessibilityProtocol)?.accessibilityRole()?.rawValue ?? "-")")
        var hops = 0
        while let e = el as? NSAccessibilityProtocol, hops < 8 {
            let label = [e.accessibilityLabel(), e.accessibilityTitle()].compactMap { $0 }.first ?? ""
            if e.accessibilityPerformPress() {
                lines.append("  click \(Int(x)),\(Int(y)) → pressed \(e.accessibilityRole()?.rawValue ?? "?") '\(label.prefix(40))'")
                return
            }
            lines.append("    no press: \(type(of: e)) \(e.accessibilityRole()?.rawValue ?? "-") '\(label.prefix(30))'")
            el = e.accessibilityParent() as AnyObject?
            hops += 1
        }
        lines.append("  click \(Int(x)),\(Int(y)) → nothing to press")
    }

    private static func scroll(_ x: Double, _ y: Double, _ lines: Double) {
        guard let window, let screen = window.screen ?? NSScreen.main else { return }
        let p = NSPoint(x: window.frame.minX + x, y: window.frame.maxY - y)
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1, wheel1: Int32(-lines), wheel2: 0, wheel3: 0) else { return }
        cg.location = CGPoint(x: p.x, y: screen.frame.maxY - p.y)
        if let e = NSEvent(cgEvent: cg) { window.sendEvent(e) }
    }

    private static func menu(_ path: String) {
        // Menu items ask whether the main window has the keyboard; this test app's window never truly does.
        MailMenus.assumeMainKey = targetTitle.isEmpty
        defer { MailMenus.assumeMainKey = false }
        // Titles that change (Hide/Show Topic List) are set when a menu opens.
        func refresh(_ m: NSMenu?) { m?.update(); m?.items.forEach { refresh($0.submenu) } }
        refresh(NSApp.mainMenu)
        let names = path.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }
        var menu = NSApp.mainMenu
        for (i, name) in names.enumerated() {
            guard let m = menu, let index = m.items.firstIndex(where: { $0.title == name }) else {
                lines.append("?? menu \(path)"); return
            }
            if i == names.count - 1 {
                m.update()
                if m.items[index].isEnabled { m.performActionForItem(at: index) } else { lines.append("(off) menu \(path)") }
            } else { menu = m.items[index].submenu }
        }
    }

    // MARK: output

    private static func shot(_ name: String) {
        var n = 0
        // The main window, Settings, popovers and menus (not the Dock tile's window).
        for w in NSApp.windows where w.identifier?.rawValue == "main"
            || (w.isVisible && (!w.title.isEmpty || w is NSPanel || String(describing: type(of: w)).contains("Popover")
                                || w.level.rawValue > NSWindow.Level.normal.rawValue)) {
            guard let view = w.contentView?.superview ?? w.contentView, view.bounds.width > 20,
                  let rep = bitmap(view) else { continue }
            view.cacheDisplay(in: view.bounds, to: rep)
            fillTerminals(in: view, rep)
            let suffix = w.identifier?.rawValue == "main" ? "" : "-w\(n)"
            if w.identifier?.rawValue != "main" { n += 1 }
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(out)/\(name)\(suffix).png"))
        }
    }

    /// `-uiShotScale 2` draws at twice the size (pictures for the README and the guide).
    private static func bitmap(_ view: NSView) -> NSBitmapImageRep? {
        let scale = UserDefaults.standard.integer(forKey: "uiShotScale")
        guard scale > 1 else { return view.bitmapImageRepForCachingDisplay(in: view.bounds) }
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * scale, pixelsHigh: Int(view.bounds.height) * scale,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)
        rep?.size = view.bounds.size
        return rep
    }

    private static func terminals(_ v: NSView) -> [TerminalView] {
        (v as? TerminalView).map { [$0] } ?? v.subviews.flatMap(terminals)
    }

    /// A terminal leaves its default background to its layer, which `cacheDisplay` doesn't draw.
    private static func fillTerminals(in root: NSView, _ rep: NSBitmapImageRep) {
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        for t in terminals(root) where !t.isHiddenOrHasHiddenAncestor {
            var r = t.convert(t.bounds, to: root)
            if root.isFlipped { r.origin.y = root.bounds.height - r.maxY }
            t.nativeBackgroundColor.setFill()
            r.fill(using: .destinationOver)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private static func state(_ m: AppModel) -> String {
        var s: [String] = []
        s.append("screen=\(m.screen)")
        s.append("sel=\(m.mail.selectedId ?? "-")")
        if let v = m.threadVM { s.append("thread=\(v.threadId) open=\(v.open.map(String.init) ?? "-") sel=\(v.selected) pane=\(v.showPane) full=\(v.full) html=\(v.showHTML)") }
        if let v = m.peekVM { s.append("peek=\(v.threadId)") }
        if let g = m.groupView { s.append("group=\(g.gid) row=\(g.row)") }
        if let c = m.compose { s.append("compose=\(c.record.draftId)") }
        if m.statusPicker != nil { s.append("statusPicker") }
        if m.deferPicker != nil { s.append("deferPicker") }
        if m.mail.filtered.on { s.append("filtered=\(m.mail.filtered.rows.count)\(m.mail.filtered.loading ? "…" : "")") }
        if m.showHelp { s.append("help") }
        if m.paletteOpen { s.append("palette") }
        if m.agentPicker != nil { s.append("agentPicker") }
        if m.confirm != nil { s.append("confirm") }
        if m.deleteDraft != nil { s.append("deleteDraft") }
        if m.draftPicker != nil { s.append("draftPicker") }
        if m.versionsView != nil { s.append("versions") }
        if m.link != nil { s.append(m.linkState) }
        if let q = m.question { s.append("question='\(q.text)'") }
        let ss = m.mail.sessions
        if !AgentSessions.preview, !ss.sessions.isEmpty {
            s.append("sessions=" + ss.sessions.map { "\($0.agent.rawValue):\(ss.status($0)):\($0.conversationId == nil ? "-" : "id")" }.joined(separator: ","))
            s.append("summary=\(m.mail.selectedId.flatMap { m.summaries.summary($0) } != nil)")
        }
        if m.imagePreview != nil { s.append("image") }
        s.append(m.findState)
        if !m.mail.marked.isEmpty { s.append("marked=\(m.mail.marked.count)") }
        s.append("list=\(m.look.showList) look=\(m.look.look.map { "\($0)" } ?? "nil") appearance=\(m.look.appearance)")
        s.append("rows=\(m.mail.visibleRows.count)")
        if let r = window?.firstResponder { s.append("fr=\(type(of: r))") }
        if let n = m.shownNotice { s.append("notice='\(n)'") }
        if let e = m.lastError { s.append("error='\(e)'") }
        return s.joined(separator: " · ")
    }

    private static func write() {
        try? lines.joined(separator: "\n").write(toFile: "\(out)/state.log", atomically: true, encoding: .utf8)
    }
}
/// The kernel's per-thread counters (libsystem_kernel; type 1 = instructions and cycles).
@_silgen_name("thread_selfcounts")
private func thread_selfcounts(_ type: Int32, _ buf: UnsafeMutableRawPointer, _ size: Int) -> Int32
#endif
