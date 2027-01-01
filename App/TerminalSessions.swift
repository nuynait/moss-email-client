import MossMailCore
import SwiftUI

// 7:sessions in the Terminal look (DESIGN.md §41): the same sessions, order, actions and keys as the Mail look's
// Session Center (App/Mail/MailSessions.swift holds the shared part), in the Terminal style.

extension MailSessionState {
    var terminalColor: Color {
        switch self {
        case .writing: return Theme.ai
        case .resuming: return Theme.amber
        case .needsYou: return Theme.orange
        case .running: return Theme.green
        case .ended, .stopped: return Theme.dimmer
        case .failed: return Theme.red
        }
    }

    var mark: String {
        switch self {
        case .running, .writing: return "●"
        case .needsYou: return "!"
        case .resuming: return "…"
        case .failed: return "×"
        case .ended, .stopped: return "○"
        }
    }
}

struct TerminalSessionsView: View {
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @ObservedObject var sessions: AgentSessions
    @ObservedObject var summaries: SummaryCenter
    @ObservedObject private var center = MailSessionCenter.shared

    var body: some View {
        let list = model.listedSessions
        let running = model.tabCount(7)
        VStack(spacing: 0) {
            HStack(spacing: 14) {
                Text("SESSIONS").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber)
                Text(list.isEmpty ? "none yet" : "\(list.count) session\(list.count == 1 ? "" : "s") · \(running) running")
                    .font(Theme.mono(13)).foregroundStyle(Theme.dimmer)
                Spacer()
                KeyHint("c", label: "new session")
                if running > 0 { KeyHint("⇧X", label: "stop all") }
            }
            .padding(.horizontal, 20).frame(height: 50)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
            if let selected = model.selectedMailSession {
                HStack(spacing: 0) {
                    rows(list, selected: selected.id).frame(width: 440)
                    Rectangle().fill(Theme.border).frame(width: 1)
                    TerminalSessionDetail(record: selected, sessions: sessions, summaries: summaries).id(selected.id)
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    Text("no agent sessions yet").foregroundStyle(Theme.dim)
                    Text("agents start here when you ask for a summary or a follow-up").foregroundStyle(Theme.dimmer)
                    KeyHint("c", label: "start one to search your mail or to help you write")
                    Spacer()
                }
                .font(Theme.mono(13.5)).padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { model.hub.shown.forEach { $0.mail.sessions.refreshLive() } }
        // As in the Mail look: the states are polled only while this tab shows and the app is in front.
        .onReceive(Timer.publish(every: 2, tolerance: 0.5, on: .main, in: .common).autoconnect()) { _ in
            if NSApp.isActive { model.hub.shown.forEach { $0.mail.sessions.refreshLiveSoon() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.hub.shown.forEach { $0.mail.sessions.refreshLive() }
        }
    }

    private func rows(_ list: [(model: AppModel, record: AgentSessionRecord)], selected: String) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(list, id: \.record.id) { m, r in
                        TerminalSessionRow(record: r, title: m.mailSessionTitle(r),
                                           state: .of(r, sessions: m.mail.sessions, summaries: m.summaries), selected: r.id == selected,
                                           account: model.hub.inAll ? SessionAccountTag(m, r) : nil)
                            .id(r.id)
                            .onTapGesture { if r.id != selected { model.leavingPane { model.onSession(r) } } }
                            .contextMenu { MailSessionMenu(record: r, sessions: m.mail.sessions).environmentObject(m) }
                    }
                }
            }
            .onChange(of: center.selectedId) { _, id in
                if let id { withAnimation(.linear(duration: 0.08)) { proxy.scrollTo(id) } }
            }
        }
    }
}

private struct TerminalSessionRow: View {
    let record: AgentSessionRecord
    let title: String
    let state: MailSessionState
    let selected: Bool
    var account: SessionAccountTag?

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text(selected ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 18, alignment: .leading)
            Text(state.mark).foregroundStyle(state.terminalColor).frame(width: 20, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(Theme.mono(13.5, .semibold)).foregroundStyle(Theme.bright).lineLimit(1)
                Text(MailAgentLabels.line(record).lowercased() + " · " + MailAgentLabels.age(record.createdAt))
                    .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer).lineLimit(1)
                HStack(spacing: 0) {
                    if let account { account.terminal.font(Theme.mono(12.5, .semibold)); Text(" · ").font(Theme.mono(12.5)).foregroundStyle(Theme.faint) }
                    Text(state.label.lowercased()).font(Theme.mono(12.5)).foregroundStyle(state.terminalColor)
                }
            }
            Spacer(minLength: 0)
        }
        .font(Theme.mono(13.5, .semibold))
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(selected ? Theme.panelRaised.opacity(0.55) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.rowBorder).frame(height: 1) }
        .contentShape(Rectangle())
    }
}

private struct TerminalSessionDetail: View {
    @EnvironmentObject private var model: AppModel
    let record: AgentSessionRecord
    @ObservedObject var sessions: AgentSessions
    @ObservedObject var summaries: SummaryCenter
    @ObservedObject private var center = MailSessionCenter.shared

    private var shows: Bool {
        sessions.hasPane(record) || sessions.opening[record.id] != nil || sessions.openErrors[record.id] != nil
            || center.openedId == record.id
    }

    var body: some View {
        let state = MailSessionState.of(record, sessions: sessions, summaries: summaries)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 12) {
                    Text(model.mailSessionTitle(record)).font(Theme.mono(14, .semibold)).foregroundStyle(Theme.bright).lineLimit(1)
                    Text("\(state.mark) \(state.label.lowercased())").font(Theme.mono(12.5)).foregroundStyle(state.terminalColor).fixedSize()
                    Spacer(minLength: 0)
                }
                HintRow(spacing: 14) {
                    if record.threadId != nil { KeyHint("↩", label: "open thread") }
                    if model.mailSessionDraft(record) != nil { KeyHint("d", label: "open draft") }
                    KeyHint("t", label: shows ? "keyboard into the terminal" : "open the conversation")
                    KeyHint("i", label: "tell the agent")
                    if state.live { KeyHint("s", label: "stop") }
                    KeyHint("x", label: "delete")
                }
                .frame(maxWidth: .infinity, alignment: .leading).clipped()
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
            if shows {
                AgentPane(session: record, sessions: sessions, focusOnAppear: center.openedId == record.id).padding(8)
            } else {
                VStack(spacing: 12) {
                    Text("not running · its conversation is kept").foregroundStyle(Theme.dim)
                    KeyHint("t", label: "open it where it was left")
                }
                .font(Theme.mono(13)).frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .onTapGesture { center.openedId = record.id }
            }
            TerminalSessionMessage(record: record, sessions: sessions, live: state.live)
        }
        .background(Theme.background)
    }
}

/// `i`: a line for the agent, sent with `↩`; `esc` leaves it.
private struct TerminalSessionMessage: View {
    let record: AgentSessionRecord
    @ObservedObject var sessions: AgentSessions
    let live: Bool
    @ObservedObject private var center = MailSessionCenter.shared
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Text("›").foregroundStyle(Theme.amber)
            TextField("", text: $text, prompt: Text(live ? "tell the agent what to do next" : "write to the agent · it picks the conversation up again")
                .foregroundStyle(Theme.faint))
                .textFieldStyle(.plain).foregroundStyle(Theme.bright)
                .focused($focused)
                .onSubmit(send)
            if focused { KeyHint("↩", label: "send"); KeyHint("esc", label: "leave") } else { KeyCap("i") }
        }
        .font(Theme.mono(13.5))
        .padding(.horizontal, 16).frame(height: 38)
        .background(Theme.panel)
        .overlay(alignment: .top) { Rectangle().fill(focused ? Theme.amber.opacity(0.7) : Theme.border).frame(height: 1) }
        .refocus($focused, on: center.messageFocusTick, blur: center.messageBlurTick)
    }

    private func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        AgentMessage.send(t, to: record, sessions: sessions, live: live)
        text = ""
    }
}
