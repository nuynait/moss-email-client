import AppKit
import Carbon.HIToolbox
import MossMailCore
import SwiftUI
import UserNotifications

@main
struct MossMailApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(hub: delegate.hub)
        } label: {
            MenuBarLabel(hub: delegate.hub)
        }
        .menuBarExtraStyle(.window)
        .commands {
            CommandGroup(after: .appInfo) {
                if Updates.shared.available { Button("Check for Updates…") { delegate.model.updateFromMenu() } }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Library…") { delegate.model.newLibrary() }
                Button("Open Library…") { delegate.model.openLibrary() }
                Menu("Open Recent") {
                    let others = delegate.model.otherLibraries
                    if others.isEmpty { Text("No Other Libraries") }
                    ForEach(others, id: \.self) { path in Button(path) { delegate.model.openRecentLibrary(path) } }
                }
                Button("Show Library in Finder") { delegate.model.showLibrary() }
                Divider()
                Button("Back Up Library…") { delegate.model.backUpLibrary() }
            }
            CommandGroup(replacing: .help) {
                Button("MOSS Mail Guide") { GuideWindow.open(delegate.model) }
                Button("What's New") { GuideWindow.openWhatsNew(delegate.model) }
                Button("Keyboard Shortcuts") { delegate.model.showMainWindow(); delegate.model.openHelp() }
                Divider()
                Button("Diagnostics…") { delegate.model.openDiagnostics() }
                Button("Report a Problem…") { Diagnostics.report() }
                Button("Licenses") { GuideWindow.openLicenses(delegate.model) }
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let hub: AccountHub = {
        // One copy works on the mail at a time. A copy that can move to Applications asks that first.
        if !MoveToApplications.applies, OtherCopy.show() { exit(0) }
        SettingsCarryOver.runAtLaunch()
        if !MoveToApplications.applies, !LibraryPanels.chooseAtLaunch() { exit(0) }
        LibraryKeeper.shared.start()
        Diagnostics.started()
        ActivityLog.start()
        return AccountHub()
    }()
    /// The account on screen.
    var model: AppModel { hub.current }
    private lazy var mainWindow = MainWindowController(hub: hub)
    private var hotKey: GlobalHotKey?
    /// `y` was given to losing an agent's unsent text; the quit runs again without asking.
    fileprivate var quitAgreed = false
    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var wakeCenter: WakeCenter?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if MoveToApplications.offer() { return }
        if OtherCopy.show() { NSApp.terminate(nil); return }
        VimSession.removeLeftovers()
        hub.openMainWindow = { [weak self] in self?.mainWindow.show() }
        // Notifications show while the app is in front; a click opens its thread (in its topic, if linked).
        UNUserNotificationCenter.current().delegate = NotificationRouter.shared
        NotificationRouter.shared.open = { [weak self] account, thread in
            guard let hub = self?.hub else { return }
            let model = hub.model(account) ?? hub.current!
            hub.openMainWindow?()
            hub.show(model) { if let thread { model.openThread(model.mail.sessions.topicOf?(thread) ?? thread) } }
        }
        hub.isWindowInFront = { [weak self] in self?.mainWindow.isInFront ?? false }
        // `mossmail send` (an agent) signals a send request; the app also looks at launch and when it comes forward.
        // A preview of a copied folder doesn't listen: the signal is for the real app.
        if !AccountHub.previewOnly { CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(),
                                        { _, observer, _, _, _ in
            guard let observer else { return }
            let me = Unmanaged<AppDelegate>.fromOpaque(observer).takeUnretainedValue()
            DispatchQueue.main.async { MainActor.assumeIsolated { me.hub.models.forEach { $0.draftsChangedOutside() }; me.hub.checkSendRequests() } }
        }, AppSignal.request as CFString, nil, .deliverImmediately) }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.hub.checkSendRequests(); self?.hub.models.forEach { $0.mail.filters.appBecameActive() } }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in self?.hub.checkSendRequests() }
        MailMenus.install(hub: hub)
        // Opened by macOS at login, or again by an update while no window was open: only the menu bar icon.
        if Updates.restartedQuietly() || openedAtLogin {
            AppLog.shared.write(.info, "app", "opened in the menu bar")
        } else {
            mainWindow.show(activate: shouldActivateOnOpen)
        }
        DispatchQueue.main.async { ActivityLog.launched() }
        Updates.shared.isQuiet = { [weak self] in self?.isQuiet ?? false }
        // Not part of the launch itself.
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { Updates.shared.start() }
        // A preview (`-previewOnly`) only draws the window: no wake-ups, no global key.
        if !AccountHub.previewOnly {
            let wake = WakeCenter(sessions: { [weak self] in self?.hub.models.map(\.mail.sessions) ?? [] }) { [weak self] sessions in
                guard let hub = self?.hub else { return }
                hub.openMainWindow?()
                if let m = hub.models.first(where: { $0.mail.sessions === sessions }) { hub.show(m) }
            }
            wake.start()
            wakeCenter = wake
            if let message = UserDefaults.standard.string(forKey: "testWake") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) { wake.showTest(message) }
            }
            // ⌥⌘M opens the window from anywhere (DESIGN.md §23.10).
            hotKey = GlobalHotKey(keyCode: UInt32(kVK_ANSI_M), modifiers: UInt32(cmdKey | optionKey)) { [weak self] in
                self?.hub.openMainWindow?()
            }
        }
        mainWindow.scheduleShot()
        if let dir = UserDefaults.standard.string(forKey: "menuBarDump") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { MenuBarLabel.dump(to: dir); NSApp.terminate(nil) }
        }
        // Single-letter keys for the main window. A focused text field keeps its keys.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let window = event.window, window.identifier?.rawValue == "main" else { return event }
            // The Mail look's hint bar: an undo moment ends on the next key, the key's cap presses down.
            let hints = MailHintState.shared
            hints.willHandle(event)
            defer { hints.didHandle(event) }
            let inText = (window.firstResponder as? NSTextView)?.isEditable == true
            // The draft editor and the agent pane get every key except the app's ⌘ shortcuts.
            let inEditor = window.firstResponder is VimTerminalView || window.firstResponder is AgentTerminalView
            let line = ActivityLog.key(event, self.model, inText: inText, inEditor: inEditor)
            guard self.hub.handle(event, inText: inText, inEditor: inEditor) else { return event }
            if let line { AppLog.info("key", line) }
            self.hub.look.noteInput(keys: true)
            return nil
        }
        // A click in the main window ends keyboard use there: the faded side comes back (Settings → General).
        mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .otherMouseDown]) { [weak self] event in
            if event.window?.identifier?.rawValue == "main" {
                self?.hub.look.noteInput(keys: false)
                MailHintState.shared.noteMouse(event)
            }
            return event
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    private var openedAtLogin: Bool {
        guard let e = NSAppleEventManager.shared().currentAppleEvent, e.eventID == kAEOpenApplication else { return false }
        return e.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }

    /// An update may restart the app now: no window or menu is open, no email waits in its hold, no agent works.
    /// (An agent that waits for the person stays in tmux over the restart.)
    private var isQuiet: Bool {
        let open = NSApp.windows.contains { ($0.isVisible || $0.isMiniaturized) && !$0.className.contains("StatusBar") }
        return !open && hub.stage == .open && !hub.isHolding && hub.sessionsWorking == 0 && hub.models.allSatisfy { $0.compose == nil }
    }

    // Finder and launchers request activation in the open event. A login item or `open -g` can open in the background.
    private var shouldActivateOnOpen: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return NSApp.isActive || event?.paramDescriptor(forKeyword: AEKeyword(kAEApplicationActivationExpected))?.booleanValue == true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        mainWindow.show(activate: shouldActivateOnOpen)
        return false
    }

    /// ⌘Q during a send hold asks: send now and quit, or stay (§23.3). An open draft is left as `esc` leaves it
    /// first (§39): typing from the last second is saved, and a draft this visit started and nothing was written in
    /// is removed instead of staying as an empty draft.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // Text typed to an agent and not sent goes with its session: asked in the window, then the quit runs again.
        if !quitAgreed, hub.nextLibrary == nil, AgentFocus.unsent() != nil {
            model.leavingPane { [weak self] in
                self?.quitAgreed = true
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
            mainWindow.show()
            return .terminateCancel
        }
        if !hub.isHolding {
            // Every account can have a draft open.
            let open = hub.models.compactMap { m in m.compose.map { (m, $0) } }.filter { !$0.0.removeIfUntouched($0.1) }
            guard !open.isEmpty else { return .terminateNow }
            final class Once { var done = false }
            let once = Once()
            let reply = { if !once.done { once.done = true; NSApp.reply(toApplicationShouldTerminate: true) } }
            Task { @MainActor in
                for (m, c) in open { await m.leave(c) }
                reply()
            }
            // A draft that can't be read back in time (Vim not answering) doesn't hold the quit up. A run loop timer:
            // it fires in AppKit's wait for the reply even when the main queue is busy (a quit from a queued block).
            let timer = Timer(timeInterval: 3, repeats: false) { _ in MainActor.assumeIsolated { reply() } }
            RunLoop.main.add(timer, forMode: .common)
            return .terminateLater
        }
        // Already on its way: the app quits when Gmail has answered.
        guard hub.models.contains(where: \.send.canUndo) else { return quitAfterSend() }
        let alert = NSAlert()
        alert.messageText = "An email is waiting to send"
        alert.informativeText = "It is in its 10 second hold. Send it now and quit, or stay in MOSS Mail."
        alert.addButton(withTitle: "Send Now and Quit")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }
        // The hold can end while the question is open.
        guard hub.isHolding else { return .terminateNow }
        let reply = quitAfterSend()
        hub.models.forEach { $0.send.sendNow() }
        return reply
    }

    private func quitAfterSend() -> NSApplication.TerminateReply {
        // The last one that is on its way answers; one that wasn't sent keeps the app open, with its draft.
        let sending = hub.models.filter(\.send.isHolding)
        var left = sending.count
        for m in sending {
            m.send.quitAfterSend = { sent in
                left -= 1
                if !sent, left >= 0 { left = -1; NSApp.reply(toApplicationShouldTerminate: false) }
                if left == 0 { NSApp.reply(toApplicationShouldTerminate: true) }
            }
        }
        return .terminateLater
    }
}

extension AppDelegate {
    /// Agents that aren't working stop with the app; the others finish in the background (DESIGN.md §43.3).
    func applicationWillTerminate(_ notification: Notification) {
        if hub.nextLibrary != nil { hub.openNextLibrary() } else {
            hub.models.forEach { $0.mail.sessions.stopIdleForQuit() }
            LibraryKeeper.shared.save()
        }
        hub.models.forEach { ActivityLog.sumUp($0.mail) }
        Diagnostics.ended()
    }
}

/// A system-wide shortcut through Carbon's hot key API (no accessibility permission needed).
final class GlobalHotKey {
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        self.action = action
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let me = Unmanaged.passUnretained(self).toOpaque()
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { hotKey.action() }
            return noErr
        }, 1, &spec, me, &handler)
        guard status == noErr else { return nil }
        let id = EventHotKeyID(signature: OSType(0x4D4F5353), id: 1) // "MOSS"
        guard RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr else {
            return nil
        }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        if let handler { RemoveEventHandler(handler) }
    }
}

/// The main window, managed by AppKit so it opens on launch and from ⌥⌘M, and so its SwiftUI views are torn
/// down when it closes (the app keeps only the menu bar item; DESIGN.md §23.8).
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let hub: AccountHub
    private var model: AppModel { hub.current }
    private var window: NSWindow?
    private var closeAgreed = false

    init(hub: AccountHub) { self.hub = hub }

    /// The window is open, on screen and the app is active (no "not fetching" notification then, §23.11).
    var isInFront: Bool { NSApp.isActive && (window?.isKeyWindow ?? false) && (window?.occlusionState.contains(.visible) ?? false) }

    func show(activate: Bool = true) {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1440, height: 900),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                             backing: .buffered, defer: false)
            w.titlebarAppearsTransparent = true
            w.titleVisibility = .hidden
            w.title = "MOSS Mail"
            w.identifier = NSUserInterfaceItemIdentifier("main")
            w.isReleasedWhenClosed = false
            w.minSize = NSSize(width: 1100, height: 640)
            w.contentView = NSHostingView(rootView: HubRoot(hub: hub))
            w.delegate = self
            if AccountHub.previewOnly {
                // A preview draws off to the side, invisible and click-through, so it never covers the person's work.
                // `-previewInteractive YES` (hands-on tests of a copy) keeps a normal window, still read-only.
                // `-previewSize 1100x640` draws it at another size (the smallest window, for the key hint bar).
                let size = (UserDefaults.standard.string(forKey: "previewSize") ?? "").split(separator: "x").compactMap { Double($0) }
                let (width, height) = size.count == 2 ? (max(1100, size[0]), max(640, size[1])) : (1440, 900)
                w.setFrame(NSRect(x: 40, y: 40, width: width, height: height), display: false)
                if !UserDefaults.standard.bool(forKey: "previewInteractive") {
                    w.alphaValue = 0
                    w.ignoresMouseEvents = true
                }
            } else {
                if !w.setFrameUsingName("MossMailMain") { w.center() }
                w.setFrameAutosaveName("MossMailMain")
            }
            window = w
            applyLook()
            hub.look.onChange = { [weak self] in self?.applyLook() }
        }
        if AccountHub.previewOnly, !UserDefaults.standard.bool(forKey: "previewInteractive") {
            window?.orderBack(nil)
            releaseFieldFocus()
            return
        }
        // While the window is open the app is a regular app (Dock icon, ⌘Tab): tiling window managers such as
        // AeroSpace only track regular apps' windows; an accessory app's window gets misplaced and hidden.
        // Closing the window makes it a menu bar app again (DESIGN.md §23.8).
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if activate {
            if window?.isMiniaturized == true { window?.deminiaturize(nil) }
            window?.makeKeyAndOrderFront(nil)
            releaseFieldFocus()
            // A foreground launch can reach here before AppKit finishes switching to a regular app.
            DispatchQueue.main.async { [weak window] in
                if window?.isVisible == true { NSApp.activate(ignoringOtherApps: true) }
            }
        } else {
            window?.orderFront(nil)
            releaseFieldFocus()
        }
    }

    /// AppKit puts the cursor in the first text field when a window opens (the Mail look's search box); the keys
    /// belong to the lists until the person clicks a field.
    private func releaseFieldFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = self.window, w.firstResponder is NSTextView, !self.model.mail.searchActive,
                  case .tab = self.model.screen else { return }
            w.makeFirstResponder(nil)
        }
    }

    /// The Terminal look is always dark on its near-black; the Mail look follows Light / Dark / Automatic and has
    /// a taller title bar (an empty unified toolbar centres the window buttons in the tab bar).
    private func applyLook() {
        guard let w = window else { return }
        let look = hub.look
        if look.isMail {
            w.appearance = look.appearance.nsAppearance
            w.backgroundColor = .dynamic(0xFFFFFF, 0x191919)
            if w.toolbar == nil {
                let bar = NSToolbar(identifier: "MossMailMain")
                bar.showsBaselineSeparator = false
                w.toolbar = bar
            }
            w.toolbarStyle = .unified
        } else {
            w.appearance = NSAppearance(named: .darkAqua)
            w.backgroundColor = NSColor(red: 0x0A / 255, green: 0x0B / 255, blue: 0x09 / 255, alpha: 1)
            w.toolbar = nil
        }
        w.titlebarSeparatorStyle = .none
        measureTrafficLights()
    }

    /// The Mail look's title bar starts its controls after the traffic lights; AppKit places them once the toolbar
    /// is set, so they are measured on the next turn of the run loop (and again on entering / leaving full screen).
    private func measureTrafficLights() {
        DispatchQueue.main.async { [weak self] in
            guard let self, let w = self.window, let zoom = w.standardWindowButton(.zoomButton),
                  let host = zoom.superview else { return }
            let full = w.styleMask.contains(.fullScreen)
            let end = full ? 0 : ceil(host.convert(zoom.frame, to: nil).maxX)
            if self.hub.look.trafficLightsEnd != end { self.hub.look.trafficLightsEnd = end }
        }
    }

    /// Screenshots without screen capture: `-shot <file.png>` draws the window into a PNG after `-shotDelay`
    /// seconds (default 6); `-shotQuit YES` quits afterwards. `-debugHitTest <file>` writes which view takes a
    /// click at points along the title bar.
    func scheduleShot() {
        let d = UserDefaults.standard
        let delay = d.double(forKey: "shotDelay") > 0 ? d.double(forKey: "shotDelay") : 6
        if let file = d.string(forKey: "shot") {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.writeShot(to: file)
                if d.bool(forKey: "shotQuit") { NSApp.terminate(nil) }
            }
        }
        if let file = d.string(forKey: "debugHitTest") {
            DispatchQueue.main.asyncAfter(deadline: .now() + max(1, delay - 1)) { [weak self] in
                guard let frame = self?.window?.contentView?.superview else { return }
                let h = frame.bounds.height
                let lines = [20.0, 90, 160, 300, 600, 900, 1200, 1400].map { x -> String in
                    let p = NSPoint(x: x, y: h - 26)
                    let v = frame.hitTest(p)
                    var chain: [String] = []
                    var cur = v
                    while let c = cur, chain.count < 6 { chain.append(String(describing: type(of: c))); cur = c.superview }
                    return "x=\(Int(x)): " + chain.joined(separator: " < ")
                }
                let buttons = [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { t -> String? in
                    guard let b = self?.window?.standardWindowButton(t), let sv = b.superview else { return nil }
                    let r = sv.convert(b.frame, to: nil)
                    return "\(t.rawValue): x \(Int(r.minX))–\(Int(r.maxX))"
                }
                let end = "trafficLightsEnd \(self?.hub.look.trafficLightsEnd ?? -1) · " + buttons.joined(separator: ", ")
                try? ([end] + lines).joined(separator: "\n").write(toFile: file, atomically: true, encoding: .utf8)
            }
        }
    }

    private func writeShot(to file: String) {
        guard let view = window?.contentView?.superview ?? window?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
    }

    func windowDidEnterFullScreen(_ notification: Notification) { measureTrafficLights() }
    func windowDidExitFullScreen(_ notification: Notification) { measureTrafficLights() }

    /// Closing the window leaves its agent pane: unsent text there is asked about first.
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if closeAgreed || AgentFocus.unsent() == nil { closeAgreed = false; return true }
        model.leavingPane { [weak self, weak sender] in
            self?.closeAgreed = true
            DispatchQueue.main.async { sender?.performClose(nil) }
        }
        return false
    }

    func windowWillClose(_ notification: Notification) {
        hub.models.forEach { $0.imagePreview = nil }
        HTMLWeb.release()
        window?.contentView = nil
        window = nil
        NSApp.setActivationPolicy(.accessory)
    }
}
