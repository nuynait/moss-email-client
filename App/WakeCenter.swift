import AppKit
import MossMailCore
import SwiftUI

/// Wake-ups from agent sessions (DESIGN.md §25). A session runs `./wake-me [--browser] "message"` (the
/// mossmail-wake-up skill); the script only writes a note into the session's own folder
/// (`work/.mossmail/wake/*.txt`), which every agent may do, the Codex sandbox included. MOSS Mail reads the notes
/// and shows a native floating panel above every app that beeps until the person answers. Nothing here needs
/// another app.
@MainActor
final class WakeCenter {
    /// Every account's sessions.
    private let all: () -> [AgentSessions]
    /// Brings the window forward, with the account whose sessions these are.
    private let showApp: (AgentSessions) -> Void
    private var panels: [String: WakePanelController] = [:]
    private var timer: Timer?

    init(sessions all: @escaping () -> [AgentSessions], showApp: @escaping (AgentSessions) -> Void) {
        self.all = all
        self.showApp = showApp
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.scan() }
        }
        // Lets macOS fire it together with other work instead of waking the Mac on its own each second.
        timer?.tolerance = 0.3
    }

    static func wakeFolder(_ record: AgentSessionRecord) -> String { record.workdir + "/.mossmail/wake" }

    private func scan() {
        let fm = FileManager.default
        let live = Set(all().flatMap { $0.sessions.map(\.id) })
        for (id, panel) in panels where !live.contains(id) {
            panel.close()
            panels.removeValue(forKey: id)
        }
        for sessions in all() { for record in sessions.sessions {
            let dir = Self.wakeFolder(record)
            guard let names = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for name in names.filter({ $0.hasSuffix(".txt") }).sorted() {
                let path = dir + "/" + name
                let text = (try? String(contentsOfFile: path, encoding: .utf8)) ?? ""
                try? fm.removeItem(atPath: path)
                guard let wake = Wake(record: record, text: text) else { continue }
                show(wake, sessions)
            }
        } }
    }

    private func show(_ wake: Wake, _ sessions: AgentSessions) {
        if let panel = panels[wake.record.id] {
            panel.update(wake)
            return
        }
        let panel = WakePanelController(wake: wake, sessions: sessions, showApp: { [showApp] in showApp(sessions) }) { [weak self] in
            self?.panels.removeValue(forKey: wake.record.id)
        }
        panels[wake.record.id] = panel
        // Test only: -testWakeAutoReply <text> answers the panel after 6 s, as if typed and sent.
        if let reply = UserDefaults.standard.string(forKey: "testWakeAutoReply") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { panel.testReply(reply) }
        }
    }

    /// The `-testWake <message>` launch argument shows a panel for the first session, without an agent.
    func showTest(_ message: String) {
        guard let sessions = all().first(where: { !$0.sessions.isEmpty }), let record = sessions.sessions.first else { return }
        show(Wake(record: record, message: message, target: .browser), sessions)
    }
}

struct Wake {
    enum Target: String { case app, browser }
    let record: AgentSessionRecord
    let message: String
    let target: Target
    let at = Date()

    init(record: AgentSessionRecord, message: String, target: Target) {
        self.record = record
        self.message = message
        self.target = target
    }

    /// Note format, written by `./wake-me`: first line `open=app|browser`, then the message.
    init?(record: AgentSessionRecord, text: String) {
        var lines = text.components(separatedBy: "\n")
        var target = Target.app
        if let first = lines.first, first.hasPrefix("open=") {
            target = Target(rawValue: String(first.dropFirst(5)).trimmingCharacters(in: .whitespaces)) ?? .app
            lines.removeFirst()
        }
        let message = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty else { return nil }
        self.init(record: record, message: String(message.prefix(1000)), target: target)
    }
}

/// The panel: floats above every app on every Space, does not take the keyboard until clicked (a nonactivating
/// panel), and beeps every 3 s until the person opens, replies or dismisses (at most 10 minutes).
@MainActor
final class WakePanelController: NSObject, NSWindowDelegate {
    final class Panel: NSPanel {
        override var canBecomeKey: Bool { true }
    }

    final class Model: ObservableObject {
        @Published var wake: Wake
        @Published var reply = ""
        @Published var acknowledged = false
        init(wake: Wake) { self.wake = wake }
    }

    private let model: Model
    private let sessions: AgentSessions
    private let showApp: () -> Void
    private let onClose: () -> Void
    private let panel: Panel
    private var beepTimer: Timer?
    private var beeps = 0

    init(wake: Wake, sessions: AgentSessions, showApp: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.model = Model(wake: wake)
        self.sessions = sessions
        self.showApp = showApp
        self.onClose = onClose
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 460, height: 230),
                      styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                      backing: .buffered, defer: false)
        super.init()
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        panel.title = "MOSS Mail wake-up"
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.backgroundColor = NSColor(red: 0x0F / 255, green: 0x10 / 255, blue: 0x0C / 255, alpha: 1)
        panel.delegate = self
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            panel.standardWindowButton(button)?.isHidden = true
        }
        panel.contentView = NSHostingView(rootView: WakeView(
            model: model,
            open: { [weak self] in self?.open() },
            send: { [weak self] in self?.send() },
            dismiss: { [weak self] in self?.close() }))
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - 460 - 16, y: screen.maxY - 16))
        }
        panel.orderFrontRegardless()
        startBeeping()
    }

    func update(_ wake: Wake) {
        model.wake = wake
        model.acknowledged = false
        panel.orderFrontRegardless()
        startBeeping()
    }

    private func startBeeping() {
        beepTimer?.invalidate()
        beeps = 0
        NSSound.beep()
        beepTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.beeps += 1
                if self.model.acknowledged || self.beeps > 200 { self.stopBeeping(); return }
                NSSound.beep()
            }
        }
    }

    private func stopBeeping() {
        beepTimer?.invalidate()
        beepTimer = nil
        model.acknowledged = true
    }

    /// Clicking into the panel counts as answering the beep.
    func windowDidBecomeKey(_ notification: Notification) { stopBeeping() }

    /// Brings up what the agent needs: the session's browser (sign-in happens there) or MOSS Mail. The panel stays
    /// so the person can tell the agent when they are done.
    private func open() {
        stopBeeping()
        let record = model.wake.record
        if model.wake.target == .browser, record.kind.usesBrowser {
            // Off the main thread: a closed browser takes seconds to come back.
            Task.detached {
                let info = try? SessionBrowser.ensure(record)
                await MainActor.run {
                    if let info, let app = NSRunningApplication(processIdentifier: info.pid) { app.activate() } else { self.showApp() }
                }
            }
            return
        }
        showApp()
    }

    /// Types the reply (or "done") into the agent's pane and closes. The app's own tmux pane only.
    private func send() {
        let text = model.reply.trimmingCharacters(in: .whitespacesAndNewlines)
        sessions.type(text.isEmpty ? "done" : text, into: model.wake.record)
        close()
    }

    func testReply(_ text: String) {
        model.reply = text
        send()
    }

    func close() {
        stopBeeping()
        panel.orderOut(nil)
        panel.close()
        onClose()
    }

    func windowWillClose(_ notification: Notification) {
        beepTimer?.invalidate()
        beepTimer = nil
    }
}

private struct WakeView: View {
    @ObservedObject var model: WakePanelController.Model
    let open: () -> Void
    let send: () -> Void
    let dismiss: () -> Void
    @FocusState private var replyFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Circle().fill(model.acknowledged ? Theme.dimmer : Theme.amber).frame(width: 8, height: 8)
                Text("MOSS MAIL · AGENT NEEDS YOU").font(Theme.mono(11.5, .semibold)).foregroundStyle(Theme.amber)
                Spacer()
                Text(model.wake.at, style: .time).font(Theme.mono(11)).foregroundStyle(Theme.dimmer)
            }
            Text(model.wake.record.title).font(Theme.mono(11.5)).foregroundStyle(Theme.dim).lineLimit(1)
            ScrollView {
                Text(model.wake.message).font(Theme.mono(13)).foregroundStyle(Theme.bright)
                    .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            }
            .frame(maxHeight: 80)
            TextField("", text: $model.reply, prompt: Text("reply to the agent · never a password")
                .foregroundStyle(Theme.faint))
                .textFieldStyle(.plain).font(Theme.mono(12.5)).foregroundStyle(Theme.text)
                .padding(.horizontal, 10).padding(.vertical, 7)
                .background(Theme.panelRaised).overlay(Rectangle().stroke(Theme.border))
                .focused($replyFocused)
                .onSubmit(send)
            HStack(spacing: 8) {
                Button(action: open) {
                    Text(model.wake.target == .browser && model.wake.record.kind.usesBrowser ? "Open Chrome" : "Open MOSS Mail")
                }
                Button(action: send) { Text(model.reply.isEmpty ? "Send \"done\"" : "Send") }
                Spacer()
                Button(action: dismiss) { Text("Dismiss") }.keyboardShortcut(.cancelAction)
            }
            .font(Theme.mono(12)).buttonStyle(.bordered)
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 14)
        .frame(width: 460, height: 230, alignment: .topLeading)
        .background(Theme.panel)
    }
}
