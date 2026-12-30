import AppKit
import MossMailCore
import SwiftTerm
import SwiftUI

// The in-app agent pane (DESIGN.md §13, §43.3): the terminal attached to a session's tmux session, and what shows while
// a stopped session is resumed.

/// Colours and font of a pane: the Terminal look's amber on near-black, or the Mail look's dark panel (agents draw for a
/// dark terminal, so the panel stays dark in Light mode too).
enum AgentPaneStyle {
    case terminal, mail

    var background: NSColor { self == .mail ? NSColor(rgb: 0x0E0E0E) : NSColor(rgb: 0x0A0B09) }
    var foreground: NSColor { self == .mail ? NSColor(rgb: 0xE4E4E4) : NSColor(rgb: 0xD8D4C4) }
    var caret: NSColor { self == .mail ? NSColor(rgb: 0x9EB1FF) : NSColor(rgb: 0xFFB547) }
    var accent: SwiftUI.Color { SwiftUI.Color(nsColor: caret) }
    var bright: SwiftUI.Color { SwiftUI.Color(nsColor: foreground) }
    var dim: SwiftUI.Color { SwiftUI.Color(nsColor: self == .mail ? NSColor(rgb: 0x8E8E93) : NSColor(rgb: 0x8F8B78)) }
    var line: SwiftUI.Color { SwiftUI.Color(nsColor: self == .mail ? NSColor(rgb: 0x2A2A2C) : NSColor(rgb: 0x2B2C24)) }
    var terminalFont: NSFont {
        self == .mail ? .monospacedSystemFont(ofSize: 12.5, weight: .regular)
            : (NSFont(name: "IBMPlexMono", size: 13) ?? .monospacedSystemFont(ofSize: 13, weight: .regular))
    }
    func font(_ size: CGFloat, _ weight: SwiftUI.Font.Weight = .regular) -> SwiftUI.Font {
        self == .mail ? MS.font(size, weight) : Theme.mono(size, weight == .semibold ? .semibold : .regular)
    }
}

/// The terminal. Typing goes to the agent while it has focus; `⌘J` gives the keyboard back to the app.
final class AgentTerminalView: LocalProcessTerminalView {
    var record: AgentSessionRecord?
    var onExit: (() -> Void)?
    /// The agent has drawn its input box or a question.
    var onReady: (() -> Void)?
    /// The person typed or pasted here: only then can the input box hold unsent text of theirs.
    private var typed = false
    private var readyTimer: Timer?

    func attach() {
        guard let record else { return }
        // Screenshots of a copied data folder (`-previewOnly`) never attach to a live session: a tmux client resizes
        // the session it joins.
        if AgentSessions.preview {
            if let text = AgentSessions.previewText { feed(text: text.replacingOccurrences(of: "\n", with: "\r\n")); return }
            feed(text: "\r\n  The live agent session shows here. Previews don't attach to a real session.\r\n")
            return
        }
        var env = ProcessInfo.processInfo.environment
        for k in ["TMUX", "TMUX_PANE", "TMUX_TMPDIR"] { env.removeValue(forKey: k) }
        env["TERM"] = "xterm-256color"
        env["LANG"] = env["LANG"] ?? "en_US.UTF-8"
        startProcess(executable: AgentSessions.tmuxPath,
                     args: ["-S", AgentSessions.socketPath, "attach-session", "-t", "=" + record.tmuxSession],
                     environment: env.map { "\($0.key)=\($0.value)" })
        waitUntilReady()
    }

    func detach() {
        onExit = nil
        onReady = nil
        readyTimer?.invalidate()
        readyTimer = nil
        // Only the viewer ends; tmux keeps the session, and AgentSessions decides whether it stops.
        terminate()
    }

    override func processTerminated(_ source: LocalProcess, exitCode: Int32?) {
        super.processTerminated(source, exitCode: exitCode)
        DispatchQueue.main.async { [weak self] in self?.onExit?() }
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        // Mouse and focus reports start with ESC; a paste does too ("ESC [ 200 ~").
        if let first = data.first, first >= 0x20 && first != 0x7F || data.starts(with: [0x1B, 0x5B, 0x32, 0x30, 0x30, 0x7E]) { typed = true }
        super.send(source: source, data: data)
    }

    private var screen: [String] {
        let t = getTerminal()
        return (0..<t.rows).map { t.getLine(row: $0)?.translateToString(trimRight: true) ?? "" }
    }

    /// What the person typed and didn't send, read from the agent's input box.
    var unsentText: String? {
        guard typed, let record else { return nil }
        let t = getTerminal()
        return AgentScreen.unsent(screen, faint: { row in
            // The first letter after the prompt marker.
            var marker = false
            for col in 0..<t.cols {
                guard let c = t.getCharData(col: col, row: row) else { break }
                let ch = c.getCharacter()
                if ch == " " || ch == "\u{0}" || ch == "\u{A0}" { continue }
                if !marker { marker = true; continue }
                return c.attribute.style.contains(.dim)
            }
            return false
        }, agent: record.agent)
    }

    /// Looks at this view's own screen (no tmux call) until the agent has drawn it, for at most 25 s.
    private func waitUntilReady() {
        guard let agent = record?.agent, onReady != nil else { return }
        let start = Date()
        var waiting = 0
        let t = Timer(timeInterval: 0.12, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let ready = self.onReady else { timer.invalidate(); return }
                let state = AgentScreen.state(self.screen, agent: agent)
                // A half-drawn screen looks like a dialog, so that must hold for a second.
                waiting = state == .needsYou ? waiting + 1 : 0
                guard state == .idle || state == .working || waiting >= 9 || Date().timeIntervalSince(start) > 25 else { return }
                timer.invalidate()
                self.onReady = nil
                ready()
            }
        }
        RunLoop.main.add(t, forMode: .common)
        readyTimer = t
    }
}

struct AgentTerminal: NSViewRepresentable {
    let session: AgentSessionRecord
    let sessions: AgentSessions
    var style = AgentPaneStyle.terminal
    var focusOnAppear = true

    func makeNSView(context: Context) -> AgentTerminalView {
        let view = AgentTerminalView(frame: NSRect(x: 0, y: 0, width: 700, height: 600))
        view.record = session
        view.font = style.terminalFont
        view.nativeBackgroundColor = style.background
        view.nativeForegroundColor = style.foreground
        view.caretColor = style.caret
        if style == .mail { view.selectedTextBackgroundColor = NSColor(rgb: 0x3A4F97) }
        view.allowMouseReporting = true
        view.optionAsMetaKey = false
        let id = session.id
        view.onExit = { [weak sessions] in sessions?.refreshLive() }
        if sessions.opening[id] != nil { view.onReady = { [weak sessions] in sessions?.opened(id) } }
        view.attach()
        if focusOnAppear {
            DispatchQueue.main.async { [weak view] in
                guard let view, let window = view.window else { return }
                window.makeFirstResponder(view)
            }
        }
        return view
    }

    func updateNSView(_ view: AgentTerminalView, context: Context) {}
    static func dismantleNSView(_ view: AgentTerminalView, coordinator: ()) { view.detach() }
}

/// A session's pane. Showing it counts as using the session: a stopped one is resumed (unless `opens` is false), and
/// when the last pane of a session goes, the session is stopped once its agent is done.
struct AgentPane: View {
    let session: AgentSessionRecord
    @ObservedObject var sessions: AgentSessions
    var style = AgentPaneStyle.terminal
    var focusOnAppear = true

    var body: some View {
        let opening = sessions.opening[session.id]
        ZStack {
            SwiftUI.Color(nsColor: style.background)
            if sessions.hasPane(session), opening == nil || opening?.started == true {
                AgentTerminal(session: session, sessions: sessions, style: style, focusOnAppear: focusOnAppear)
                    .id(session.id)
                    .padding(.horizontal, style == .mail ? 12 : 0).padding(.vertical, style == .mail ? 10 : 0)
                    .opacity(opening == nil ? 1 : 0)
            } else if opening == nil {
                stopped
            }
            if let opening {
                ResumingView(session: session, opening: opening, style: style).transition(.opacity)
            }
            PanePresence(session: session, sessions: sessions).frame(width: 0, height: 0)
        }
        .animation(.easeOut(duration: 0.25), value: opening == nil)
    }

    /// Stopped while its pane shows (the Stop button), or it could not start.
    private var stopped: some View {
        let failure = sessions.openErrors[session.id]
        return VStack(spacing: 12) {
            Image(systemName: failure == nil ? "pause.circle" : "exclamationmark.triangle")
                .font(.system(size: 26, weight: .light)).foregroundStyle(failure == nil ? style.dim : style.accent)
            Text(failure == nil ? "Stopped" : "The session did not open").font(style.font(14, .semibold)).foregroundStyle(style.bright)
            Text(failure ?? "The conversation is kept.").font(style.font(12.5)).foregroundStyle(style.dim)
                .multilineTextAlignment(.center).frame(maxWidth: 380)
            Button { sessions.open(session) } label: {
                Text(failure == nil ? "Open It Again" : "Try Again").font(style.font(13, .semibold)).foregroundStyle(style.accent)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .overlay(RoundedRectangle(cornerRadius: style == .mail ? 8 : 0).strokeBorder(style.accent.opacity(0.5), lineWidth: 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(24)
    }
}

/// Tells AgentSessions that a pane is on screen. A view that AppKit makes and removes: it also reports a window that
/// closes, where SwiftUI's onDisappear isn't called.
private struct PanePresence: NSViewRepresentable {
    let session: AgentSessionRecord
    let sessions: AgentSessions

    final class Coordinator {
        var id: String?
        weak var sessions: AgentSessions?
    }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        show(session, context.coordinator)
        return NSView(frame: .zero)
    }

    func updateNSView(_ view: NSView, context: Context) {
        let c = context.coordinator
        guard c.id != session.id else { return }
        hide(c)
        show(session, c)
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        guard let id = coordinator.id, let sessions = coordinator.sessions else { return }
        coordinator.id = nil
        DispatchQueue.main.async { sessions.paneGone(id) }
    }

    // On the next turn of the run loop: published values must not change while SwiftUI is drawing.
    private func show(_ s: AgentSessionRecord, _ c: Coordinator) {
        c.id = s.id
        c.sessions = sessions
        DispatchQueue.main.async { [weak sessions] in sessions?.paneAppeared(s) }
    }

    private func hide(_ c: Coordinator) {
        guard let id = c.id else { return }
        DispatchQueue.main.async { [weak sessions] in sessions?.paneGone(id) }
    }
}

// MARK: resuming

/// Shown over the pane while a stopped session comes back (1–5 s). The ring moves at the speed this agent took the last
/// time, slows down near the end, and closes when the agent has drawn its screen. One animation per step, drawn by Core
/// Animation: nothing runs per frame in the app.
struct ResumingView: View {
    let session: AgentSessionRecord
    let opening: AgentSessions.Opening
    let style: AgentPaneStyle
    @State private var progress: CGFloat = 0
    @State private var shown = false

    private var step: Int { opening.ready ? 3 : (opening.started ? 1 : 0) }

    var body: some View {
        VStack(spacing: 0) {
            ring.padding(.bottom, 22)
            Text(opening.browser ? "Opening the agent's browser" : (opening.resumes ? "Picking up where you left off" : "Starting a new conversation"))
                .font(style.font(style == .mail ? 17 : 15, .semibold)).foregroundStyle(style.bright)
            Text(SummarySettings.label(AgentChoice(agent: session.agent, model: session.model ?? "", effort: session.effort)))
                .font(style.font(12.5)).foregroundStyle(style.dim).padding(.top, 6)
            if opening.browser {
                Text("Its own Chrome window: your own browser stays as it is.").font(style.font(12.5)).foregroundStyle(style.dim).padding(.top, 4)
            } else if !opening.resumes {
                Text("\(session.agent.title) no longer has the old one. The session's files are still here.")
                    .font(style.font(12.5)).foregroundStyle(style.dim).padding(.top, 4)
            }
            steps.padding(.top, 26)
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(SwiftUI.Color(nsColor: style.background))
        .opacity(shown ? 1 : 0)
        .scaleEffect(shown ? 1 : 0.985)
        .onAppear {
            withAnimation(.easeOut(duration: 0.22)) { shown = true }
            withAnimation(.timingCurve(0.2, 0.65, 0.35, 1, duration: opening.expected * 1.25)) { progress = 0.92 }
        }
        .onChange(of: opening.ready) { _, ready in
            if ready { withAnimation(.easeOut(duration: 0.2)) { progress = 1 } }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Opening the \(session.agent.title) session")
    }

    private var ring: some View {
        ZStack {
            Circle().fill(style.accent.opacity(0.07))
            Circle().strokeBorder(style.line, lineWidth: 3)
            Circle().inset(by: 1.5).trim(from: 0, to: progress)
                .stroke(style.accent, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .shadow(color: style.accent.opacity(0.45), radius: 6)
            Image(systemName: opening.ready ? "checkmark" : symbol)
                .font(.system(size: 24, weight: .semibold)).foregroundStyle(style.accent)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: 72, height: 72)
    }

    private var symbol: String {
        switch session.agent {
        case .claude: return "asterisk"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .antigravity: return "arrow.up.right"
        }
    }

    private var steps: some View {
        HStack(spacing: 10) {
            stepLabel(0, "Start \(MailAgentLabels.short(session.agent))")
            connector(0)
            stepLabel(1, opening.browser ? "Open the browser" : (opening.resumes ? "Load the conversation" : "Prepare"))
            connector(1)
            stepLabel(2, "Ready")
        }
        .fixedSize()
        .animation(.easeOut(duration: 0.2), value: step)
    }

    private func stepLabel(_ n: Int, _ text: String) -> some View {
        let done = step > n, now = step == n
        return HStack(spacing: 6) {
            Image(systemName: done ? "checkmark.circle.fill" : (now ? "circle.dotted.circle" : "circle"))
                .font(.system(size: 12)).foregroundStyle(done || now ? style.accent : style.dim.opacity(0.6))
                .contentTransition(.symbolEffect(.replace))
            Text(text).font(style.font(12, now ? .semibold : .regular)).foregroundStyle(now ? style.bright : style.dim)
        }
    }

    private func connector(_ n: Int) -> some View {
        Rectangle().fill(step > n ? style.accent.opacity(0.6) : style.line).frame(width: 22, height: 1)
    }
}

/// Focus helpers for `⌘J`, and the text the person would lose by leaving a pane.
enum AgentFocus {
    @MainActor static func pane(in window: NSWindow?) -> AgentTerminalView? {
        func find(_ v: NSView) -> AgentTerminalView? {
            if let t = v as? AgentTerminalView { return t }
            for s in v.subviews { if let t = find(s) { return t } }
            return nil
        }
        guard let content = window?.contentView else { return nil }
        return find(content)
    }

    /// The window's pane, when its input box holds text that wasn't sent.
    @MainActor static func unsent() -> String? {
        pane(in: NSApp.windows.first { $0.identifier?.rawValue == "main" })?.unsentText
    }

    /// Moves the keyboard into the pane, or back to the app when the pane has it. False when there is no pane.
    @MainActor static func toggle(in window: NSWindow?) -> Bool {
        guard let window, let pane = pane(in: window) else { return false }
        if window.firstResponder === pane {
            window.makeFirstResponder(nil)
        } else {
            window.makeFirstResponder(pane)
        }
        return true
    }
}
