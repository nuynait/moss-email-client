import AppKit
import MossMailCore
import SwiftUI

// 7:sessions in the Mail look, the Session Center (DESIGN.md §6.5, §13, §41): every agent session the app runs, the
// selected one's live terminal beside the list, and what can be done with it. Keys (both looks):
// AppModel.handleMailSessionsTab. The Terminal look's screen is App/TerminalSessions.swift.

/// The Session Center's selection and its message field, shared by the view and the keys.
@MainActor
final class MailSessionCenter: ObservableObject {
    static let shared = MailSessionCenter()
    @Published var selectedId: String? { didSet { if selectedId != oldValue { openedId = nil } } }
    /// The stopped session whose conversation the person opened here (`t`); moving to another one leaves it.
    @Published var openedId: String?
    @Published var messageFocusTick = 0
    @Published var messageBlurTick = 0
}

struct MailSessionsTab: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        MailSessionCenterView(sessions: mail.sessions, summaries: model.summaries)
    }
}

/// What a session is doing, from its tmux pane and the summary jobs.
enum MailSessionState: Equatable {
    case writing, resuming, needsYou, running, ended, failed(Int), stopped

    @MainActor static func of(_ r: AgentSessionRecord, sessions: AgentSessions, summaries: SummaryCenter?) -> MailSessionState {
        if let summaries, summaries.jobs.values.contains(where: { $0.sessionId == r.id && $0.phase == .writing }) { return .writing }
        if sessions.opening[r.id] != nil { return .resuming }
        if sessions.needsYou.contains(r.id) { return .needsYou }
        guard let pane = sessions.panes[r.tmuxSession] else { return .stopped }
        guard let code = pane else { return .running }
        return code == 0 ? .ended : .failed(code)
    }

    var label: String {
        switch self {
        case .writing: return "Writing a summary"
        case .resuming: return "Resuming"
        case .needsYou: return "Needs you"
        case .running: return "Running"
        case .ended: return "Ended"
        case .failed(let code): return "Ended · exit \(code)"
        case .stopped: return "Stopped"
        }
    }

    var colors: (fg: Color, bg: Color?) {
        switch self {
        case .writing: return (MS.ai, MS.aiBg)
        case .resuming, .running: return (MS.accent, MS.selBg)
        case .needsYou: return (MS.orange, MS.orangeBg)
        case .ended: return (MS.ok, MS.okBg)
        case .failed: return (MS.danger, MS.dangerBg)
        case .stopped: return (MS.muted, nil)
        }
    }

    var live: Bool { self == .running || self == .writing || self == .needsYou }
}

struct MailSessionStateChip: View {
    let state: MailSessionState

    var body: some View {
        let c = state.colors
        HStack(spacing: 5) {
            Circle().fill(c.fg).frame(width: 6, height: 6)
            Text(state.label)
        }
        .font(MS.font(11, .semibold))
        .foregroundStyle(c.fg)
        .lineLimit(1).fixedSize()
        .padding(.horizontal, 8).padding(.vertical, 2)
        .background(Capsule().fill(c.bg ?? .clear))
        .overlay { if c.bg == nil { Capsule().strokeBorder(MS.line3, lineWidth: 1) } }
        .animation(MS.quick, value: state)
    }
}

/// An agent's round mark: Claude orange, Codex grey, Antigravity blue.
struct MailAgentBadge: View {
    let agent: AgentSessionRecord.Agent
    var size: CGFloat = 32

    var body: some View {
        let pair: (Color, Color) = {
            switch agent {
            case .claude: return (MS.orangeBg, MS.orange)
            case .codex: return (MS.subtle, MS.ink2)
            case .antigravity: return MS.avatars[0]
            }
        }()
        Image(systemName: icon)
            .font(MS.font(size * 0.42, .semibold))
            .foregroundStyle(pair.1)
            .frame(width: size, height: size)
            .background(Circle().fill(pair.0))
            .help(agent.title)
    }

    private var icon: String {
        switch agent {
        case .claude: return "asterisk"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .antigravity: return "arrow.up.right"
        }
    }
}

/// "Claude · Opus 5.5 · high": model labels from the catalog, read once per agent.
@MainActor
enum MailAgentLabels {
    private static var cache: [AgentSessionRecord.Agent: [String: String]] = [:]

    static func model(_ agent: AgentSessionRecord.Agent, _ id: String?) -> String? {
        guard let id else { return nil }
        if cache[agent] == nil {
            cache[agent] = Dictionary(AgentCatalog.models(for: agent).map { ($0.id, $0.label) }, uniquingKeysWith: { a, _ in a })
        }
        return cache[agent]?[id] ?? id
    }

    static func short(_ agent: AgentSessionRecord.Agent) -> String { agent == .claude ? "Claude" : agent.title }

    /// "12 min", "9 h", "4 d": how long ago a session started, short enough for a row.
    static func age(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 3600 { return "\(max(1, s / 60)) min" }
        if s < 86400 { return "\(s / 3600) h" }
        return "\(s / 86400) d"
    }

    static func line(_ r: AgentSessionRecord) -> String {
        [short(r.agent), model(r.agent, r.model), r.effort].compactMap { $0 }.joined(separator: " · ")
    }
}

struct MailSessionCenterView: View {
    @EnvironmentObject private var all: AllAccounts
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var sessions: AgentSessions
    @ObservedObject var summaries: SummaryCenter
    @ObservedObject private var center = MailSessionCenter.shared

    var body: some View {
        let list = model.listedSessions
        Group {
            if list.isEmpty {
                empty.transition(.opacity)
            } else {
                HStack(spacing: 0) {
                    listPane(list).frame(width: 400)
                    Rectangle().fill(MS.line).frame(width: 1)
                    if let r = model.selectedMailSession {
                        MailSessionDetail(record: r, sessions: sessions, summaries: summaries)
                            .id(r.id)
                            .transition(.opacity)
                    }
                }
            }
        }
        .animation(MS.spring, value: list.map(\.record.id))
        .animation(MS.quick, value: center.selectedId)
        .background(MS.bg)
        .onAppear { model.hub.shown.forEach { $0.mail.sessions.refreshLive() } }
        // A pane keeps its last screen after the agent exits, so the states are polled while the tab shows and
        // the app is in front; coming back to the app checks at once.
        .onReceive(Timer.publish(every: 2, tolerance: 0.5, on: .main, in: .common).autoconnect()) { _ in
            if NSApp.isActive { model.hub.shown.forEach { $0.mail.sessions.refreshLiveSoon() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.hub.shown.forEach { $0.mail.sessions.refreshLive() }
        }
    }

    private func listPane(_ list: [(model: AppModel, record: AgentSessionRecord)]) -> some View {
        let running = model.tabCount(7), selected = model.selectedMailSession?.id
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Sessions").font(MS.font(17, .bold))
                Text(running == 0 ? "none running" : "\(running) running").foregroundStyle(MS.muted)
                    .contentTransition(.numericText())
                Spacer()
                MButton("New", icon: "plus", kind: .primary, help: "New agent session: search your mail, help you write (c)") {
                    model.startMailAppAgent()
                }
            }
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 10)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(list, id: \.record.id) { m, r in
                            MailSessionRow(record: r, title: m.mailSessionTitle(r),
                                           state: .of(r, sessions: m.mail.sessions, summaries: m.summaries),
                                           selected: r.id == selected, account: model.hub.inAll ? SessionAccountTag(m, r) : nil)
                                .id(r.id)
                                .onTapGesture { if r.id != selected { model.leavingPane { model.onSession(r) } } }
                                .contextMenu { MailSessionMenu(record: r, sessions: m.mail.sessions).environmentObject(m) }
                        }
                    }
                    .padding(.horizontal, 10).padding(.bottom, 10)
                }
                .onChange(of: center.selectedId) { _, id in
                    if let id { withAnimation(MS.quick) { proxy.scrollTo(id) } }
                }
            }
            HStack(spacing: 8) {
                MButton("Stop All", icon: "stop.circle", help: "Stop every running session · history is kept (⇧X)") { model.askStopAllMailSessions() }
                    .disabled(running == 0)
                MButton("Defaults…", icon: "gearshape", kind: .ghost, help: "Agent, model and effort for new sessions: Settings → Sessions") {
                    model.settingsTab = .sessions
                    model.openSettings()
                }
                Spacer()
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .overlay(alignment: .top) { Rectangle().fill(MS.line).frame(height: 1) }
        }
        .background(MS.listBg)
    }

    private var empty: some View {
        VStack(spacing: 14) {
            Image(systemName: "terminal")
                .font(MS.font(24, .medium)).foregroundStyle(MS.accent)
                .frame(width: 60, height: 60)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(LinearGradient(colors: [MS.selBg, MS.aiBg], startPoint: .topLeading, endPoint: .bottomTrailing)))
            Text("No agent sessions yet").font(MS.font(17, .bold))
            Text("Agents start here when you ask for a summary or a follow-up. You can also start one to search your mail or help you write.")
                .foregroundStyle(MS.muted).multilineTextAlignment(.center).frame(maxWidth: 380)
            MButton("New Session", icon: "plus", kind: .primary, small: false, help: "New agent session (c)") { model.startMailAppAgent() }
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MS.listBg)
    }
}

struct MailSessionRow: View {
    let record: AgentSessionRecord
    let title: String
    let state: MailSessionState
    let selected: Bool
    var account: SessionAccountTag?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 12) {
            MailAgentBadge(agent: record.agent, size: 32)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title).font(MS.font(13, .semibold)).lineLimit(1)
                    if record.kind != .thread { MTag(text: record.kind == .app ? "App" : record.kind == .repair ? "Library" : "Setup", fg: MS.accent, bg: MS.selBg) }
                }
                Text(MailAgentLabels.line(record) + " · " + MailAgentLabels.age(record.createdAt))
                    .font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 5) {
                MailSessionStateChip(state: state)
                if let account { account.fixedSize() }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 11)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(selected ? MS.selBg : (hovering ? MS.hover : .clear)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(selected ? MS.selLine : .clear, lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
        .animation(MS.quick, value: selected)
    }
}

/// Right-click on a session: everything the buttons and keys do.
struct MailSessionMenu: View {
    @EnvironmentObject private var model: AppModel
    let record: AgentSessionRecord
    @ObservedObject var sessions: AgentSessions

    var body: some View {
        if let t = record.threadId { Button("Open Thread") { model.onSession(record) { model.openThread(t) } } }
        if model.mailSessionDraft(record) != nil { Button("Open Draft") { model.onSession(record) { model.openMailSessionDraft(record) } } }
        if sessions.isLive(record) { Button("Stop") { model.onSession(record) { model.stopMailSession(record) } } }
        Divider()
        Button("Delete…") { model.onSession(record) { model.askDeleteMailSession(record) } }
    }
}

/// The selected session: who and what, its buttons, the live terminal and a line to type to it.
struct MailSessionDetail: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    let record: AgentSessionRecord
    @ObservedObject var sessions: AgentSessions
    @ObservedObject var summaries: SummaryCenter

    var body: some View {
        let state = MailSessionState.of(record, sessions: sessions, summaries: summaries)
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    MailAgentBadge(agent: record.agent, size: 38)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.mailSessionTitle(record)).font(MS.font(18, .bold)).lineLimit(1)
                        Text(subtitle).foregroundStyle(MS.muted).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    MailSessionStateChip(state: state)
                }
                HStack(spacing: 6) {
                    if let t = record.threadId {
                        MButton("Open Thread", icon: "envelope", help: "Open the session's thread (↩)") { model.openThread(t) }
                    }
                    if model.mailSessionDraft(record) != nil {
                        MButton("Open Draft", icon: "pencil", help: "Open the thread's draft (d)") { model.openMailSessionDraft(record) }
                    }
                    if sessions.hasPane(record), sessions.opening[record.id] == nil {
                        MButton("Type in Terminal", icon: "keyboard", help: "Keyboard into the terminal · again: back to the app (t or ⌘J)") {
                            _ = AgentFocus.toggle(in: NSApp.keyWindow)
                        }
                    }
                    if state.live {
                        MButton("Stop", icon: "stop.circle", help: "Stop the agent · history is kept (s)") { model.stopMailSession(record) }
                    }
                    MButton("Delete", icon: "trash", help: "Delete the session forever (x)") { model.askDeleteMailSession(record) }
                }
            }
            .padding(.horizontal, 24).padding(.top, 16).padding(.bottom, 14)
            .overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
            MailTerminalArea(session: record, sessions: sessions, focusOnAppear: false, gone: goneText)
                .padding(.horizontal, 16).padding(.top, 14)
            MailSessionMessageField(record: record, sessions: sessions, live: state.live)
                .padding(.horizontal, 16).padding(.vertical, 12)
        }
    }

    private var subtitle: String {
        var parts = [MailAgentLabels.line(record), "started \(Format.ago(record.createdAt))"]
        switch record.kind {
        case .thread: parts.append(ThreadGroup.isGroupId(record.threadId ?? "") ? "linked topics" : "this thread's session")
        case .app where record.accountId == AgentSessionRecord.everyAccount: parts.append("app agent for all accounts")
        case .app: parts.append("app agent")
        case .googleSetup: parts.append("Google client setup")
        case .repair: parts.append("library repair")
        }
        return parts.joined(separator: " · ")
    }

    private var goneText: String {
        switch record.kind {
        case .thread, .app: return "Not running. Its conversation is kept, and goes on from here when you open it."
        case .googleSetup: return "The setup agent isn't running. Its conversation is kept."
        case .repair: return "This agent repaired the library. Its conversation is kept."
        }
    }
}

/// "Tell the agent what to do next…": typed into the agent's pane as the next message, then sent.
struct MailSessionMessageField: View {
    let record: AgentSessionRecord
    @ObservedObject var sessions: AgentSessions
    let live: Bool
    @ObservedObject private var center = MailSessionCenter.shared
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "sparkles").font(MS.font(12, .medium)).foregroundStyle(MS.ai)
            TextField("", text: $text, prompt: Text(live ? "Tell the agent what to do next…" : "Write to the agent · it picks the conversation up again")
                .foregroundStyle(MS.faint))
                .textFieldStyle(.plain)
                .focused($focused)
                .onSubmit(send)
            if !text.isEmpty {
                MButton("Send", icon: "arrow.up", kind: .primary, help: "Send to the agent (↩)", action: send)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            } else if !focused {
                Kbd("i").opacity(0.8)
            }
        }
        .padding(.horizontal, 12).frame(height: 38)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MS.field))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(focused ? MS.btn : MS.line2, lineWidth: 1))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.selBg, lineWidth: focused ? 3 : 0).padding(-3))
        .animation(MS.quick, value: focused)
        .animation(MS.quick, value: text.isEmpty)
        .refocus($focused, on: center.messageFocusTick, blur: center.messageBlurTick)
    }

    private func send() {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        AgentMessage.send(t, to: record, sessions: sessions, live: live)
        text = ""
    }
}

/// The message line of 7:sessions, in both looks: typed into a running agent, or the stopped conversation goes on with it.
@MainActor
enum AgentMessage {
    static func send(_ text: String, to record: AgentSessionRecord, sessions: AgentSessions, live: Bool) {
        if live { sessions.type(text, into: record); return }
        MailSessionCenter.shared.openedId = record.id
        sessions.open(record, message: text)
    }
}

// MARK: the terminal

/// A session's terminal in a dark rounded panel. A session that isn't running is not started by walking over the list:
/// the panel offers to open it (`t`).
struct MailTerminalArea: View {
    @EnvironmentObject private var mail: MailController
    let session: AgentSessionRecord
    @ObservedObject var sessions: AgentSessions
    var focusOnAppear = false
    let gone: String
    @ObservedObject private var center = MailSessionCenter.shared

    private var shows: Bool {
        sessions.hasPane(session) || sessions.opening[session.id] != nil || sessions.openErrors[session.id] != nil
            || center.openedId == session.id
    }

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: AgentPaneStyle.mail.background))
            if shows {
                AgentPane(session: session, sessions: sessions, style: .mail, focusOnAppear: focusOnAppear || center.openedId == session.id)
                    .id(session.id)
            } else {
                stopped
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
    }

    private var stopped: some View {
        VStack(spacing: 14) {
            Image(systemName: "moon.zzz").font(MS.font(26, .light)).foregroundStyle(AgentPaneStyle.mail.dim)
            Text(gone).font(MS.font(13)).foregroundStyle(AgentPaneStyle.mail.dim).multilineTextAlignment(.center).frame(maxWidth: 400)
            MButton("Open the Conversation", icon: "arrow.uturn.forward", kind: .primary, help: "Resume it where it was left (t)") {
                center.openedId = session.id
            }
        }
        .padding(24)
    }
}

// MARK: actions and keys

extension AppModel {
    /// Every session, newest first.
    var mailSessionList: [AgentSessionRecord] { mail.sessions.sessions.reversed() }

    var selectedMailSession: AgentSessionRecord? {
        let list = mailSessionList
        let id = MailSessionCenter.shared.selectedId
        return list.first { $0.id == id } ?? list.first
    }

    /// A thread session shows its thread's subject (or its linked topics' title); others their own title.
    func mailSessionTitle(_ r: AgentSessionRecord) -> String {
        switch r.kind {
        case .thread:
            if let t = r.threadId, let row = row(t), !row.subject.isEmpty { return row.subject }
            return r.title
        case .app: return "App agent · search and writing help"
        case .googleSetup, .repair: return r.title
        }
    }

    func mailSessionDraft(_ r: AgentSessionRecord) -> DraftRecord? {
        guard let t = r.threadId else { return nil }
        return draftList.first { $0.threadId == t }
    }

    func openMailSessionDraft(_ r: AgentSessionRecord) {
        guard let d = mailSessionDraft(r) else { mail.notice = "no draft on this thread"; return }
        openDraft(d.draftId)
    }

    func stopMailSession(_ r: AgentSessionRecord) {
        mail.sessions.stop(r)
        MailSessionCenter.shared.openedId = nil
        mail.notice = "session stopped · its conversation is kept"
    }

    func askDeleteMailSession(_ r: AgentSessionRecord) {
        let sessions = mail.sessions
        let title = mailSessionTitle(r)
        question = Question(text: "Delete this session forever?",
                            detail: "“\(title)” · the agent stops; its folder and history are deleted",
                            noNotice: "session kept") { [weak self] in
            sessions.delete(r)
            self?.mail.notice = "session deleted"
        }
    }

    func askStopAllMailSessions() {
        let running = listedSessions.filter { $0.model.mail.sessions.isLive($0.record) }
        guard !running.isEmpty else { mail.notice = "no session is running"; return }
        question = Question(text: "Stop all \(running.count) running session\(running.count == 1 ? "" : "s")?",
                            detail: "the conversations are kept · open one to go on with it",
                            noNotice: "nothing stopped") { [weak self] in
            for s in running { s.model.mail.sessions.stop(s.record) }
            self?.mail.notice = "stopped \(running.count) session\(running.count == 1 ? "" : "s") · history kept"
        }
    }

    /// `c`: an app agent the person talks to in its pane: finds email and helps write (it reads the gmail skill).
    func startMailAppAgent() {
        // In All Accounts it is nobody's: it looks in the account that fits, then in the others. The first account keeps it.
        let keeper = hub.inAll ? hub.all.models.first(where: \.mail.sessions.ownsOthers) : nil
        let sessions = (keeper ?? self).mail.sessions
        agentPicker = AgentPicker(title: "New agent session · search your mail, help you write") { [weak self] choice in
            guard let self else { return }
            let skill = AgentSkillInstall.bundled
                .flatMap { try? String(contentsOf: $0.appendingPathComponent("gmail/SKILL.md"), encoding: .utf8) } ?? ""
            do {
                let r = try sessions.start(kind: .app, choice: choice, title: "App agent · search and writing help",
                                           prompt: Self.mailAppAgentPrompt + (keeper == nil ? "" : "\n\n" + Self.everyAccountPrompt),
                                           accountId: keeper == nil ? self.mail.account?.id : AgentSessionRecord.everyAccount,
                                           allowedTools: ["Bash(mossmail:*)"],
                                           files: skill.isEmpty ? [:] : ["gmail-skill.md": skill])
                MailSessionCenter.shared.selectedId = r.id
                self.mail.notice = "\(MailAgentLabels.short(choice.agent)) session started"
            } catch {
                self.mail.notice = "the session did not start: \(error)"
            }
        }
    }

    static let mailAppAgentPrompt = """
    You are MOSS Mail's app agent. The person talks to you in this pane to find email and to get help writing. \
    Before you touch mail, read gmail-skill.md in this folder: it explains the `mossmail` command (search the copy on \
    this Mac first and all of Gmail only when needed, read threads, save attachments, write drafts the person reviews \
    and sends in the app). Never send email. Say in one short line that you are ready and what you can do, then wait \
    for the person's request.
    """

    static let everyAccountPrompt = """
    The person has several mail accounts and this session is for all of them. `mossmail accounts` lists them with what \
    each one is for. For every request, pick the account whose description fits best and look there first (pass \
    `--account <name>`), then in the other accounts if it isn't there. Always say which account something was found in, \
    and ask before you write a draft when it isn't clear which account it should go out from.
    """

    /// 7:sessions keys, in both looks. nil: not handled here.
    func handleMailSessionsTab(chars: String, keyCode: UInt16, isReturn: Bool) -> Bool? {
        let list = listedSessions.map(\.record)
        let center = MailSessionCenter.shared
        let selected = selectedMailSession
        func select(_ id: String?) {
            guard id != selected?.id, let r = list.first(where: { $0.id == id }) else { return }
            leavingPane { self.onSession(r) }
        }
        func move(_ d: Int) {
            guard !list.isEmpty else { return }
            let i = list.firstIndex { $0.id == selected?.id } ?? 0
            select(list[max(0, min(list.count - 1, i + d))].id)
        }
        if keyCode == 125 { move(1); return true }
        if keyCode == 126 { move(-1); return true }
        if goPending {
            guard chars == "g" else { return nil }
            goPending = false; select(list.first?.id); return true
        }
        switch chars {
        case "j": move(1)
        case "k": move(-1)
        case "G": select(list.last?.id)
        case "c": startMailAppAgent()
        case "X": askStopAllMailSessions()
        case "i": if selected != nil { center.messageFocusTick += 1 }
        case "t":
            if let r = selected, !mail.sessions.hasPane(r), mail.sessions.opening[r.id] == nil { center.openedId = r.id }
            else { _ = AgentFocus.toggle(in: NSApp.keyWindow) }
        case "s": if let r = selected, mail.sessions.isLive(r) { stopMailSession(r) }
        case "x": if let r = selected { askDeleteMailSession(r) }
        case "d": if let r = selected { openMailSessionDraft(r) }
        default:
            if isReturn, let r = selected {
                if let t = r.threadId { openThread(t) } else { _ = AgentFocus.toggle(in: NSApp.keyWindow) }
                return true
            }
            return nil
        }
        return true
    }
}

#if DEBUG
extension MailPreviewHooks {
    /// `-startSession <n>`: on 7:sessions, select the n-th session (0 = newest).
    static func sessions(_ model: AppModel) {
        guard let n = Int(UserDefaults.standard.string(forKey: "startSession") ?? "") else { return }
        let list = model.mailSessionList
        if list.indices.contains(n) { MailSessionCenter.shared.selectedId = list[n].id }
    }
}
#endif
