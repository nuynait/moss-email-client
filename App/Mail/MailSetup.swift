import AppKit
import MossMailCore
import SwiftUI

// First launch and setup in the Mail look (DESIGN.md §41): the look picker, the Google client, signing in, agent
// access, the rules step and the first download, plus the screens for a missing data folder and an unusable index.
// Every button does what a key already did in the Terminal look; the keys still work (AppModel.handle).

/// Setup choices the views and the key handler share.
@MainActor
final class MailSetupFlow: ObservableObject {
    static let shared = MailSetupFlow()

    /// How to get a Google client: a file, an agent, or by hand.
    enum Way: Equatable { case file, agent, steps }

    /// The look highlighted on the welcome card (`m` / `t`, ← →).
    @Published var lookChoice: AppLook = .mail
    @Published var clientWay: Way = .file
    /// The data folder on the welcome card couldn't be made.
    @Published var folderError: String?
    @Published var agentWay: Way = .file

    /// Another account's setup begins like the first one did.
    func startAgain() { (clientWay, agentWay) = (.file, .file) }
}

// MARK: routing

/// Everything before mail: picked by the data folder and the account's state.
struct MailSetupContent: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var folder: DataFolderMonitor
    @EnvironmentObject private var mail: MailController

    private enum Stage: Hashable { case missing, opening, storage, login, signingIn, name, agent, tools, filters, none }

    private var stage: Stage {
        guard folder.state.isReady else { return .missing }
        switch mail.accountState {
        case .unknown: return .opening
        case .signedOut, .failed: return .login
        case .storageFailed: return .storage
        case .signingIn: return .signingIn
        case .filtersStep where model.nameStep, .ready where model.nameStep: return .name
        case .filtersStep where model.agentStep, .ready where model.agentStep: return .agent
        case .filtersStep where model.toolsStep: return .tools
        case .filtersStep: return .filters
        case .ready: return .none
        }
    }

    var body: some View {
        ZStack {
            MailSetupBackdrop()
            switch stage {
            case .missing: MailDataMissing().transition(.opacity)
            case .opening: MailOpening().transition(.opacity)
            case .storage:
                if case .storageFailed(let why, let inaccessible) = mail.accountState {
                    MailStorageFailed(why: why, inaccessible: inaccessible, path: folder.path).transition(.opacity)
                }
            case .login, .signingIn, .name, .agent, .tools, .filters:
                MailSetupFrame(step: step, sessions: mail.sessions, showsAgent: stage == .login || stage == .agent) {
                    Group {
                        switch stage {
                        case .login: MailClientStep(setup: mail.clientSetup, sessions: mail.sessions)
                        case .signingIn: MailSignInStep()
                        case .name: if let f = model.nameForm { MailNameStep(form: f) }
                        case .agent: MailAgentAccessStep(access: model.agentAccess, sessions: mail.sessions)
                        case .tools: MailAgentToolsStep(tools: model.tools)
                        default: MailFiltersStep(filters: mail.filters)
                        }
                    }
                    .id(stage)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .offset(x: 28)),
                                            removal: .opacity.combined(with: .offset(x: -28))))
                }
                .transition(.opacity)
            case .none: Color.clear
            }
        }
        .animation(MS.spring, value: stage)
    }

    private var step: SetupStep {
        switch stage {
        case .signingIn: return .signIn
        case .name: return .name
        case .agent: return .agent
        case .tools: return .tools
        case .filters: return .filters
        default: return .client
        }
    }
}

// MARK: frame

/// The soft backdrop behind setup screens: the list colour with a faint indigo and pink light. Static, no blur.
struct MailSetupBackdrop: View {
    var body: some View {
        ZStack {
            MS.listBg
            RadialGradient(colors: [MS.selBg, MS.selBg.opacity(0)], center: .topLeading, startRadius: 0, endRadius: 760)
            RadialGradient(colors: [MS.aiBg.opacity(0.8), MS.aiBg.opacity(0)], center: .bottomTrailing, startRadius: 0, endRadius: 700)
        }
        .allowsHitTesting(false)
    }
}

/// The steps across the top of a setup card.
struct MailSetupSteps: View {
    @EnvironmentObject private var model: AppModel
    let step: SetupStep
    private var steps: [SetupStep] { SetupStep.all(adding: model.isAdding) }
    private var current: Int { steps.firstIndex(of: step) ?? 0 }

    var body: some View {
        // Every name when the card is wide enough; else only the current step's name.
        ViewThatFits(in: .horizontal) {
            row(allNames: true)
            row(allNames: false)
        }
        .padding(.horizontal, 26).padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
        .animation(MS.spring, value: current)
    }

    private func row(allNames: Bool) -> some View {
        HStack(spacing: 5) {
            ForEach(Array(steps.map(\.rawValue).enumerated()), id: \.offset) { i, name in
                HStack(spacing: 6) {
                    dot(i)
                    if allNames || i == current {
                        Text(name)
                            .font(MS.font(12, i == current ? .semibold : .medium))
                            .foregroundStyle(i == current ? MS.ink : MS.muted)
                            .lineLimit(1).fixedSize()
                    }
                }
                .help(name)
                if i < steps.count - 1 {
                    Capsule().fill(i < current ? MS.btn : MS.line2).frame(height: 1.5).frame(minWidth: 6)
                }
            }
        }
    }

    private func dot(_ i: Int) -> some View {
        let done = i < current, on = i == current
        return ZStack {
            Circle().fill(done ? MS.btn : (on ? MS.selBg : MS.bg))
            Circle().strokeBorder(done || on ? MS.btn : MS.line3, lineWidth: 1.5)
            if done {
                Image(systemName: "checkmark").font(MS.font(10, .heavy)).foregroundStyle(.white)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Text("\(i + 1)").font(MS.font(11, .bold)).foregroundStyle(on ? MS.accent : MS.muted)
            }
        }
        .frame(width: 22, height: 22)
    }
}

/// A setup card: the steps, the step's content, and the setup agent's pane beside it while one exists. An account that
/// works already gets the one page without the steps: nothing else is ahead.
struct MailSetupFrame<Content: View>: View {
    @EnvironmentObject private var mail: MailController
    let step: SetupStep
    @ObservedObject var sessions: AgentSessions
    var showsAgent = true
    @ViewBuilder let content: () -> Content

    var body: some View {
        let agent = showsAgent ? sessions.session(kind: .googleSetup) : nil
        HStack(spacing: 18) {
            VStack(spacing: 0) {
                if mail.accountState != .ready { MailSetupSteps(step: step) }
                content()
            }
            .frame(width: agent == nil ? 860 : 600)
            .frame(maxHeight: agent == nil ? 720 : .infinity)
            .fixedSize(horizontal: false, vertical: agent == nil)
            .msFloating(radius: 18)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            if let agent {
                MailSetupAgentPane(session: agent, sessions: sessions)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(MS.spring, value: agent?.id)
    }
}

/// A step's body and its footer bar. The body scrolls only when it doesn't fit.
struct MailStepBody<Content: View, Footer: View>: View {
    @ViewBuilder let content: () -> Content
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        VStack(spacing: 0) {
            ViewThatFits(in: .vertical) {
                inner
                ScrollView { inner }.scrollBounceBehavior(.basedOnSize)
            }
            HStack(spacing: 8) { footer() }
                .padding(.horizontal, 26).padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(MS.popBg)
                .overlay(alignment: .top) { Rectangle().fill(MS.line).frame(height: 1) }
        }
    }

    private var inner: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(.horizontal, 40).padding(.top, 26).padding(.bottom, 24)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Opens the guide at a setup page's part (`h`).
struct MailGuideButton: View {
    @EnvironmentObject private var model: AppModel
    let id: String

    var body: some View {
        MButton("Guide", icon: "book", kind: .ghost, small: false, help: "How this step works, in the guide (h)", key: "h") {
            GuideWindow.open(model, id)
        }
    }
}

/// The big icon, title and line at the top of a step.
struct MailHero: View {
    let icon: String
    let title: String
    let text: String
    var ai = false
    var tint: Color?

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: icon)
                .font(MS.font(24, .medium))
                .foregroundStyle(tint ?? (ai ? MS.ai : MS.accent))
                .frame(width: 56, height: 56)
                .background(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(LinearGradient(colors: ai ? [MS.aiBg, MS.selBg] : [MS.selBg, MS.aiBg],
                                         startPoint: .topLeading, endPoint: .bottomTrailing)))
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(MS.font(22, .bold)).kerning(-0.2)
                Text(text).foregroundStyle(MS.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.bottom, 22)
    }
}

/// A disabled-looking footer button with a spinner: "Waiting for Google…".
struct MailWaitingButton: View {
    let title: String
    var body: some View {
        HStack(spacing: 7) {
            MSSpinner(size: 11)
            Text(title)
        }
        .font(MS.font(13, .medium)).foregroundStyle(MS.muted)
        .padding(.horizontal, 13).frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(MS.subtle))
        .fixedSize()
    }
}

/// One choice in a list of ways (radio card); its details open under it when picked.
struct MailWayCard<Details: View>: View {
    let selected: Bool
    let icon: String
    let title: String
    let text: String
    var ai = false
    let pick: () -> Void
    @ViewBuilder let details: () -> Details
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: pick) {
                HStack(alignment: .top, spacing: 12) {
                    radio.padding(.top, 2)
                    Image(systemName: icon).font(MS.font(17, .medium)).foregroundStyle(ai ? MS.ai : MS.accent).frame(width: 22)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                        Text(text).foregroundStyle(MS.muted).lineSpacing(1.5).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if selected {
                details()
                    .padding(.leading, 62).padding(.top, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(selected ? MS.selBg : (hovering ? MS.hover : MS.bg)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous)
            .strokeBorder(selected ? MS.btn : MS.line2, lineWidth: selected ? 1.5 : 1))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .onHover { hovering = $0 }
        .animation(MS.quick, value: hovering)
    }

    private var radio: some View {
        Circle()
            .strokeBorder(selected ? MS.btn : MS.line3, lineWidth: selected ? 5 : 1.5)
            .background(Circle().fill(MS.bg))
            .frame(width: 16, height: 16)
            .animation(MS.spring, value: selected)
    }
}

/// A numbered list of steps (Google Cloud Console by hand).
struct MailNumberedSteps: View {
    let steps: [(String, String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, step in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text("\(i + 1)")
                        .font(MS.font(11, .bold)).foregroundStyle(MS.accent)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(MS.bg))
                        .overlay(Circle().strokeBorder(MS.selLine, lineWidth: 1))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(step.0).font(MS.font(13, .semibold))
                        Text(step.1).font(MS.small).foregroundStyle(MS.muted).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}

/// A red line under a step when something failed.
struct MailErrorLine: View {
    let text: String
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(MS.danger)
            Text(text).foregroundStyle(MS.danger).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MS.dangerBg))
    }
}

// MARK: step 1 · Google client

struct MailClientStep: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var look: LookPrefs
    @ObservedObject var setup: GoogleClientSetup
    @ObservedObject var sessions: AgentSessions
    @ObservedObject private var flow = MailSetupFlow.shared

    var body: some View {
        MailStepBody {
            MailHero(icon: setup.hasClient ? "person.badge.key" : "lock.shield",
                     title: setup.hasClient ? "Sign in with Google" : "Connect a Google client",
                     text: setup.hasClient
                        ? "The Google client is ready. Sign in in your browser; MOSS Mail asks to read, label and send your mail."
                        : "MOSS Mail talks to Gmail through your own Google client. Nothing goes through anyone else's servers.")
            kindPicker.padding(.bottom, 16)
            if setup.hasClient {
                readyCard
                if model.isAdding, setup.canStartOver, setup.kind == .workspace { MailReuseClient(setup: setup).padding(.top, 10) }
            } else {
                ways
            }
            if case .failed(let why) = mail.accountState { MailErrorLine(text: why).padding(.top, 14) }
            if mail.gmailAPIOff {
                MButton("Turn On the Gmail API", icon: "arrow.up.right.square", help: "Open the Gmail API's page in Google Cloud Console (o)", key: "o") {
                    setup.openGmailAPI()
                }
                .padding(.top, 10)
            }
            if let e = setup.clientError { MailErrorLine(text: e).padding(.top, 14) }
        } footer: {
            if model.isAdding {
                MailFinishLater()
                MButton("Cancel", kind: .ghost, small: false, help: "Don't add an account (x)") { model.hub.dropSetup(model) }
            } else {
                MButton("Back", small: false, help: "Pick the look again") { withAnimation(MS.spring) { look.look = nil } }
            }
            MailGuideButton(id: "google-client")
            Spacer()
            if !setup.hasClient {
                Text("Waiting for the client file…").font(MS.small).foregroundStyle(MS.muted)
            }
            MButton("Sign in with Google", icon: "arrow.up.right", kind: .primary, small: false,
                    help: "Sign in with Google in your browser (↩)", key: "↩") { mail.beginSignIn() }
                .disabled(!setup.hasClient)
        }
        .animation(MS.spring, value: flow.clientWay)
        .animation(MS.spring, value: setup.hasClient)
        .animation(MS.spring, value: setup.kind)
        .onAppear { setup.watch(); if setup.kind == .personal { openUsualWay() } }
        .onChange(of: setup.kind) { openUsualWay() }
        .onDisappear { setup.stopWatching() }
    }

    /// A team's files for a company account; Google's one form for personal Gmail, whose client nobody else can use.
    private func openUsualWay() {
        guard flow.clientWay != .agent else { return }
        flow.clientWay = setup.kind == .workspace ? .file : .steps
    }

    private var kindPicker: some View {
        HStack(spacing: 12) {
            Text("Account").foregroundStyle(MS.muted)
            MSSegmented(options: GoogleClientKind.allCases.map { ($0, $0 == .workspace ? "Google Workspace" : "Personal Gmail") },
                        selection: $setup.kind)
                .help("Google Workspace (w) · personal Gmail (p)")
            Text(setup.kind.example).font(MS.small).foregroundStyle(MS.faint)
            Spacer()
            ForEach(GoogleClientKind.allCases, id: \.self) { k in
                if setup.ready.contains(k) {
                    Chip(text: "\(k == .workspace ? "Workspace" : "Personal") client ready", fg: MS.ok, bg: MS.okBg, icon: "checkmark")
                }
            }
        }
    }

    private var readyCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.badge.gearshape").font(MS.font(22)).foregroundStyle(MS.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text((setup.kind.resolvedPath ?? setup.kind.path).split(separator: "/").last.map(String.init) ?? "client.json")
                    .font(MS.font(13, .semibold))
                Text("Desktop app client · ready to sign in").font(MS.small).foregroundStyle(MS.ok)
            }
            Spacer()
            MButton("Choose Another…", icon: "folder", help: "Import another client file (i)") { setup.importClient() }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.bg))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.selLine, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
    }

    private var ways: some View {
        VStack(spacing: 10) {
            if setup.kind == .workspace {
                fileCard
                agentCard
                stepsCard
            } else {
                stepsCard
                agentCard
                fileCard
            }
        }
    }

    private var fileCard: some View {
        let shared = setup.kind == .workspace
        return MailWayCard(selected: flow.clientWay == .file, icon: "doc",
                           title: shared ? "I have the client files" : "I have the client file",
                           text: shared ? "Ask the person who gave you MOSS Mail for the two client files, then import them here. Choose both at once."
                               : "Choose the file you downloaded from Google. It works only for the Gmail account that made it.",
                           pick: { flow.clientWay = .file }) {
            HStack(spacing: 8) {
                MButton(shared ? "Choose Files…" : "Choose File…", icon: "folder", kind: .primary,
                        help: shared ? "Import the client files (i)" : "Import the client file (i)", key: "i") { setup.importClient() }
                Text(GoogleClientSetup.filesHint(setup.kind)).font(MS.small).foregroundStyle(MS.muted)
            }
        }
    }

    private var agentCard: some View {
        MailWayCard(selected: flow.clientWay == .agent, icon: "sparkles",
                    title: "Let an agent set it up",
                    text: "Claude Code, Codex or Antigravity opens Google Cloud in its own Chrome window and makes the client. It stops whenever Google needs you.",
                    ai: true, pick: { flow.clientWay = .agent }) {
            MailSetupAgentControls(agent: sessions.session(kind: .googleSetup), sessions: sessions) { model.startClientSetupAgent() }
        }
    }

    private var stepsCard: some View {
        let shared = setup.kind == .workspace
        return MailWayCard(selected: flow.clientWay == .steps, icon: "list.number",
                           title: shared ? "Show me the steps" : "Make it with Google’s form",
                           text: shared ? "Do it by hand in Google Cloud Console. About 5 minutes, free, no billing account."
                               : "One short form at Google. Free, no billing account.",
                           pick: { flow.clientWay = .steps }) {
            VStack(alignment: .leading, spacing: 12) {
                MailNumberedSteps(steps: GoogleClientSetup.steps(setup.kind))
                HStack(spacing: 8) {
                    if shared {
                        MButton("Open Cloud Console", icon: "arrow.up.right.square", help: "Open Google Cloud Console (o)") { setup.openConsole() }
                        MButton("Copy File Path", icon: "doc.on.doc", kind: .ghost, help: "Copy where the file goes (y)") {
                            setup.copyPath(); mail.notice = "path copied"
                        }
                    } else {
                        MButton("Open Google’s Page", icon: "arrow.up.right.square", kind: .primary, help: "Open Google's form (o)", key: "o") {
                            setup.openConsole()
                        }
                        MButton("Choose File…", icon: "folder", help: "Import the file you downloaded (i)", key: "i") { setup.importClient() }
                    }
                }
            }
        }
    }
}

/// Start, steer or end the setup agent from inside a way card.
struct MailSetupAgentControls: View {
    let agent: AgentSessionRecord?
    @ObservedObject var sessions: AgentSessions
    @ObservedObject private var chrome = ChromeCheck.shared
    @EnvironmentObject private var mail: MailController
    let start: () -> Void

    var body: some View {
        if let agent {
            HStack(spacing: 8) {
                MailSessionStateChip(state: .of(agent, sessions: sessions, summaries: nil))
                if sessions.isLive(agent) {
                    MButton("Open Browser Again", icon: "safari", help: "Reopen the agent's browser (b)") { sessions.reopenBrowser(agent) }
                }
                MButton("End and Delete", icon: "trash", kind: .ghost, help: "End and delete the setup agent (X)") {
                    sessions.delete(agent); mail.notice = "setup agent ended and deleted"
                }
            }
        } else if chrome.installed {
            HStack(spacing: 8) {
                MButton("Start the Setup Agent", icon: "sparkles", kind: .primary, help: "Pick an agent and start it (a)", action: start)
                Text("It opens beside this card").font(MS.small).foregroundStyle(MS.muted)
            }
        } else {
            HStack(spacing: 10) {
                MButton("Get Google Chrome", icon: "arrow.down.circle", kind: .primary, help: "Open Chrome's download page (a)", key: "a", action: start)
                Text("The agent needs Chrome, which isn't on this Mac. Install it, then come back. The other ways work without it.")
                    .font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The setup agent's live pane beside the setup card.
struct MailSetupAgentPane: View {
    let session: AgentSessionRecord
    @ObservedObject var sessions: AgentSessions
    @EnvironmentObject private var mail: MailController

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                MailAgentBadge(agent: session.agent, size: 30)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Setup agent").font(MS.font(13, .semibold))
                    Text(MailAgentLabels.line(session)).font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
                }
                MailSessionStateChip(state: .of(session, sessions: sessions, summaries: nil))
                Spacer()
                IconButton(icon: "keyboard", help: "Type to the agent · again: back to the app (⌘J)") {
                    _ = AgentFocus.toggle(in: NSApp.keyWindow)
                }
                if sessions.isLive(session) {
                    IconButton(icon: "safari", help: "Reopen the agent's browser (b)") { sessions.reopenBrowser(session) }
                }
                IconButton(icon: "trash", help: "End and delete the setup agent (X)") {
                    sessions.delete(session); mail.notice = "setup agent ended and deleted"
                }
            }
            .padding(.horizontal, 14).frame(height: 54)
            .overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
            AgentPane(session: session, sessions: sessions, style: .mail).id(session.id)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .padding(10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .msFloating(radius: 18)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        // The pane's process doesn't end when the agent exits (tmux keeps the last screen), so poll the status.
        .onReceive(Timer.publish(every: 2, tolerance: 0.5, on: .main, in: .common).autoconnect()) { _ in
            sessions.refreshLive()
        }
    }
}

// MARK: step 2 · signing in

struct MailSignInStep: View {
    @EnvironmentObject private var mail: MailController

    private var current: Int { if case .signingIn(let s, _) = mail.accountState { return s }; return 1 }

    var body: some View {
        MailStepBody {
            MailHero(icon: "person.crop.circle.badge.checkmark", title: "Sign in with Google",
                     text: mail.clientSetup.kind == .workspace
                        ? "Finish in the browser window that just opened. Come back here when it says you're done."
                        : "Finish in your browser, with the Gmail account that made the client. Google calls the app personal-mode-app there: tick Select all, then Continue.")
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 0) {
                    row(0, "Google opened in your browser")
                    row(1, "You allow MOSS Mail to use Gmail")
                    row(2, "Find or make the label for tracked topics")
                    row(3, "Open your mailbox")
                    HStack(spacing: 8) {
                        MButton("Open the Browser Again", icon: "safari", help: "Open the sign-in page again (r)") { mail.reopenBrowser() }
                        MButton("Copy Sign-in Link", icon: "link", kind: .ghost, help: "Copy the sign-in link (y)") { mail.copySignInLink() }
                    }
                    .padding(.top, 14)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                scopes.frame(width: 290)
            }
            if mail.clientSetup.kind == .personal { otherAccount.padding(.top, 14) }
        } footer: {
            MButton("Cancel", small: false, help: "Stop signing in (esc)") { mail.cancelSignIn() }
            MailGuideButton(id: "sign-in")
            Spacer()
            MailWaitingButton(title: "Waiting for Google…")
        }
        .animation(MS.spring, value: current)
    }

    private var otherAccount: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "info.circle").foregroundStyle(MS.accent)
            Text("Does Google say client_user_mismatch? Then this client file was made by another Gmail account. Cancel, and make one with this account: it is one short form.")
                .foregroundStyle(MS.ink3).fixedSize(horizontal: false, vertical: true)
        }
        .font(MS.small)
    }

    private func row(_ i: Int, _ title: String) -> some View {
        let done = i < current, on = i == current
        return HStack(spacing: 12) {
            ZStack {
                if done {
                    Circle().fill(MS.okBg)
                    Image(systemName: "checkmark").font(MS.font(11, .heavy)).foregroundStyle(MS.ok)
                } else if on {
                    Circle().fill(MS.selBg)
                    MSSpinner(size: 12)
                } else {
                    Circle().strokeBorder(MS.line3, lineWidth: 1.5)
                }
            }
            .frame(width: 24, height: 24)
            .transition(.scale.combined(with: .opacity))
            Text(title)
                .font(MS.font(13, on ? .semibold : .medium))
                .foregroundStyle(done || on ? MS.ink : MS.muted)
        }
        .padding(.vertical, 9)
    }

    private var scopes: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text("What the app can do").font(MS.font(13, .semibold)).padding(.bottom, 2)
            scope("eye", "Read your mail and labels")
            scope("paperplane", "Send mail you approve")
            scope("tag", "Add and remove the label for tracked topics")
            Text("Your sign-in is stored in your library on this Mac, readable only by your Mac user.")
                .font(MS.small).foregroundStyle(MS.muted).lineSpacing(1.5)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        }
        .msCard(padding: 16)
    }

    private func scope(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 9) {
            Image(systemName: icon).font(MS.font(12)).foregroundStyle(MS.muted).frame(width: 16)
            Text(text)
        }
    }
}

// MARK: step 3 · agent access

struct MailAgentAccessStep: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @ObservedObject var access: AgentAccess
    @ObservedObject var sessions: AgentSessions
    @ObservedObject private var flow = MailSetupFlow.shared
    @ObservedObject private var chrome = ChromeCheck.shared

    var body: some View {
        MailStepBody {
            MailHero(icon: "sparkles", title: "Let agents read your mail?",
                     text: "Optional. Claude Code, Codex and Antigravity on this Mac can search and read your Gmail through MOSS Mail, read-only. They never send anything.",
                     ai: true)
            HStack(spacing: 12) {
                feature("magnifyingglass", "Search all of Gmail", "Even mail that isn't on this Mac")
                feature("doc.text", "Read whole threads", "Read-only, through Google's Gmail MCP")
                feature("hand.raised", "You approve", "Google's questions show up here, in the app")
            }
            .fixedSize(horizontal: false, vertical: true)
            .padding(.bottom, 12)
            Text("Without this step, agents can already read the mail that is stored on this Mac, in every account.")
                .font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true).padding(.bottom, 16)
            status.padding(.bottom, 14)
            if !access.hasClient { clientCard }
            if access.signedIn { usage }
            if let e = access.error { MailErrorLine(text: e).padding(.top, 12) }
        } footer: {
            MailFinishLater()
            MailGuideButton(id: "agent-access")
            Spacer()
            MButton(access.signedIn ? "Done" : "Skip for Now", kind: .ghost, small: false,
                    help: access.signedIn ? "Done (s)" : "Skip · Settings → Accounts sets it up later (s)") { model.leaveAgentStep() }
            if access.signedIn {
                MButton("Continue", kind: .primary, small: false, help: "Continue (↩)", key: "↩") { model.leaveAgentStep() }
            } else if access.signingIn {
                MailWaitingButton(title: "Waiting for Google…")
            } else {
                MButton("Sign In for Agents", icon: "arrow.up.right", kind: .primary, small: false,
                        help: "Sign in for agents, read-only (↩)", key: "↩") { access.beginSignIn() }
                    .disabled(!access.hasClient)
            }
        }
        .animation(MS.spring, value: access.hasClient)
        .animation(MS.spring, value: access.signedIn)
        .animation(MS.spring, value: flow.agentWay)
        .onReceive(Timer.publish(every: 2, tolerance: 0.5, on: .main, in: .common).autoconnect()) { _ in
            access.adoptDownloadedClient()
            if !access.hasClient { access.reload() }
        }
    }

    private func feature(_ icon: String, _ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Image(systemName: icon).font(MS.font(17, .medium)).foregroundStyle(MS.ai)
            Text(title).font(MS.font(13, .semibold))
            Text(text).font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .msCard(padding: 14)
    }

    private var status: some View {
        VStack(spacing: 0) {
            line(done: access.hasClient, on: !access.hasClient, "A client marked for AI agents",
                 access.hasClient ? "clients/agent.json" : "needed · see below")
            Divider().overlay(MS.line)
            line(done: access.signedIn, on: access.hasClient && !access.signedIn, "Read-only sign-in",
                 access.signingIn ? "waiting for Google in your browser…" : (access.signedIn ? "signed in" : "after the client"))
            Divider().overlay(MS.line)
            HStack {
                line(done: access.testOK, on: access.signedIn && !access.testOK, "Test the connection",
                     access.testing ? "asking Google…" : (access.testResult ?? (access.signedIn ? "not tested yet" : "after sign-in")))
                if access.signedIn {
                    MButton("Test", icon: "bolt", help: "Test agent access (t)") { access.test() }.padding(.trailing, 12)
                }
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
    }

    private func line(done: Bool, on: Bool, _ title: String, _ detail: String) -> some View {
        HStack(spacing: 10) {
            ZStack {
                if done {
                    Circle().fill(MS.okBg)
                    Image(systemName: "checkmark").font(MS.font(10, .heavy)).foregroundStyle(MS.ok)
                } else {
                    Circle().strokeBorder(on ? MS.btn : MS.line3, lineWidth: 1.5)
                }
            }
            .frame(width: 20, height: 20)
            Text(title).font(MS.font(13, on ? .semibold : .medium)).foregroundStyle(done || on ? MS.ink : MS.muted)
            Spacer()
            Text(detail).font(MS.small).foregroundStyle(on ? MS.accent : MS.muted).lineLimit(1).truncationMode(.middle)
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private var clientCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Needs a second Google client, marked for AI agents").font(MS.font(13, .semibold))
                    Text(chrome.installed ? "About 3 minutes in the same Google Cloud project: from a file, with an agent, or by hand."
                         : "From a file or by hand. An agent can do it too, but needs Google Chrome, which isn't on this Mac.")
                        .font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                MButton("Import File…", icon: "doc", help: "Import the client JSON (i)") { access.importClient() }
                MButton(chrome.installed ? "Set Up with an Agent" : "Get Google Chrome", icon: chrome.installed ? "sparkles" : "arrow.down.circle", kind: .soft,
                        help: chrome.installed ? "Pick an agent and start it (a)" : "Open Chrome's download page (a)") {
                    model.startAgentAccessSetupAgent()
                }
                IconButton(icon: flow.agentWay == .steps ? "chevron.up" : "list.number",
                           help: flow.agentWay == .steps ? "Hide the steps" : "Show the steps", on: flow.agentWay == .steps) {
                    flow.agentWay = flow.agentWay == .steps ? .file : .steps
                }
            }
            if let agent = sessions.session(kind: .googleSetup) {
                MailSetupAgentControls(agent: agent, sessions: sessions) {}
            }
            if flow.agentWay == .steps {
                VStack(alignment: .leading, spacing: 12) {
                    MailNumberedSteps(steps: AgentAccess.steps(access.clientKind))
                    MButton(access.clientKind == .workspace ? "Open Cloud Console" : "Open Google’s Page", icon: "arrow.up.right.square",
                            help: access.clientKind == .workspace ? "Open the Gmail MCP API in Google Cloud Console (o)" : "Open Google's form (o)") {
                        access.openConsole()
                    }
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .msCard(padding: 16)
    }

    private var usage: some View {
        let u = access.usage
        return HStack(spacing: 8) {
            Image(systemName: "gauge.with.dots.needle.33percent").foregroundStyle(MS.muted)
            Text(AgentUsageMeter.line(u)).foregroundStyle(u.limitReached ? MS.danger : MS.ink3)
        }
        .font(MS.small)
        .padding(.top, 12)
    }
}

// MARK: step 5 · first download

/// Over the inbox once the rules step ends: how far the first download is. The app is usable behind it.
struct MailFirstDownloadOverlay: View {
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var login = LoginItem.shared

    var body: some View {
        ZStack {
            if mail.firstDownload && mail.accountState == .ready && !model.hub.inAll {
                MSSheet(width: 640) { card }
            }
        }
        .animation(MS.spring, value: mail.firstDownload)
        .onChange(of: mail.accountState) { old, new in
            if old == .filtersStep && new == .ready { mail.firstDownload = true }
        }
    }

    private var card: some View {
        VStack(spacing: 0) {
            MailSetupSteps(step: .download)
            VStack(alignment: .leading, spacing: 0) {
                MailHero(icon: "arrow.down.circle", title: allDone ? "Your mail is here" : "Downloading your mail",
                         text: "You can start using the app now. Newest mail comes first; older mail keeps arriving in the background.")
                bar("Inbox and tracked topics", priorityFraction, priorityDetail)
                bar("The last 90 days", backfillFraction, backfillDetail)
                if let n = Optional(mail.filters.set.active.count), n > 0 {
                    Text("Skipped: mail of \(n) Gmail filter\(n == 1 ? " that skips" : "s that skip") the inbox").font(MS.small).foregroundStyle(MS.muted).padding(.bottom, 12)
                }
                HStack(spacing: 10) {
                    Image(systemName: "gauge.with.dots.needle.33percent").foregroundStyle(MS.accent)
                    Text("Gmail allows this pace. The app slows down by itself when Google asks.")
                        .foregroundStyle(MS.ink3).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .msCard(padding: 12)
                if !model.isAdding { HStack(spacing: 10) {
                    Image(systemName: "power").foregroundStyle(MS.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Open MOSS Mail at login").font(MS.font(13, .semibold))
                        Text(login.error ?? "It waits in the menu bar, so new mail is there when you need it.")
                            .font(MS.small).foregroundStyle(login.error == nil ? MS.muted : MS.danger)
                    }
                    Spacer(minLength: 8)
                    MSSwitch(login.on, label: "Open MOSS Mail at login (l)") { login.set($0) }
                }
                .msCard(padding: 12).padding(.top, 10) }
            }
            .padding(.horizontal, 32).padding(.top, 24).padding(.bottom, 22)
            HStack {
                MailGuideButton(id: "first-download")
                Text(allDone ? "All done" : "Keeps going while you work").font(MS.small).foregroundStyle(MS.muted)
                Spacer()
                MButton("Open the Inbox", kind: .primary, small: false, help: "Close this and use the app (↩)", key: "↩") { mail.firstDownload = false }
            }
            .padding(.horizontal, 26).padding(.vertical, 14)
            .overlay(alignment: .top) { Rectangle().fill(MS.line).frame(height: 1) }
        }
        .animation(MS.spring, value: mail.progress)
    }

    private var p: SyncProgress { mail.progress }
    private var priorityDone: Bool { p.phase != .priority && (mail.lastFetchAt != nil || p.firstSyncDone || p.phase == .backfill) }
    private var allDone: Bool { p.firstSyncDone && p.phase == .idle }

    private var priorityFraction: Double? {
        if priorityDone { return 1 }
        guard p.phase == .priority, p.total > 0 else { return nil }
        return min(1, Double(p.done) / Double(p.total))
    }

    private var priorityDetail: String {
        if priorityDone { return "done" }
        if p.phase == .priority, p.total > 0 { return "\(p.done) of \(p.total) threads" }
        return "starting…"
    }

    private var backfillFraction: Double? {
        if p.firstSyncDone { return 1 }
        return p.phase == .backfill ? nil : 0
    }

    private var backfillDetail: String {
        if p.firstSyncDone { return "done" }
        if p.phase == .backfill { return "\(p.done) threads so far" }
        return "next, in the background"
    }

    /// A labelled bar; nil fraction = working, amount unknown (a light runs along it).
    private func bar(_ title: String, _ fraction: Double?, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(MS.font(13, .semibold))
                Spacer()
                Text(detail).font(MS.small).foregroundStyle(MS.muted).contentTransition(.numericText())
            }
            MailProgressBar(fraction: fraction)
        }
        .padding(.bottom, 14)
    }
}

/// A rounded progress bar in indigo to pink. nil: indeterminate (a light runs along it while shown).
struct MailProgressBar: View {
    let fraction: Double?
    @State private var phase: CGFloat = -0.4

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(MS.line)
                if let fraction {
                    Capsule()
                        .fill(LinearGradient(colors: [MS.btn, MS.ai], startPoint: .leading, endPoint: .trailing))
                        .frame(width: max(8, geo.size.width * fraction))
                        .opacity(fraction == 0 ? 0 : 1)
                } else {
                    Capsule()
                        .fill(LinearGradient(colors: [MS.btn.opacity(0), MS.btn, MS.ai, MS.ai.opacity(0)], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * 0.35)
                        .offset(x: phase * geo.size.width)
                        .onAppear {
                            withAnimation(.easeInOut(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1 }
                        }
                }
            }
            .clipShape(Capsule())
        }
        .frame(height: 8)
        .animation(MS.spring, value: fraction)
    }
}

// MARK: data folder and storage

/// The data folder can't be found (DESIGN.md §4): the app pauses rather than writing anywhere else.
struct MailDataMissing: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var folder: DataFolderMonitor

    private var problem: DataFolderProblem? {
        if case .unavailable(_, let p) = folder.state { return p }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "externaldrive.badge.xmark")
                .font(MS.font(28, .medium)).foregroundStyle(MS.danger)
                .frame(width: 64, height: 64)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(MS.dangerBg))
                .padding(.bottom, 16)
            Text(title).font(MS.font(22, .bold)).padding(.bottom, 6)
            (Text("Your library is ") + Text(AppModel.tildePath(folder.path)).foregroundColor(MS.ink).bold()
             + Text(". \(explanation)"))
                .foregroundStyle(MS.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 16)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(checks.enumerated()), id: \.offset) { _, c in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: c.0 ? "checkmark" : "xmark")
                            .font(MS.font(12, .bold)).foregroundStyle(c.0 ? MS.ok : MS.danger).frame(width: 16)
                        Text(c.1).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 7)
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(MS.bg))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
            HStack(spacing: 8) {
                MButton("Try Again", icon: "arrow.clockwise", kind: .primary, small: false, help: "Check the folder again (↩)") { folder.recheck() }
                MButton("Open Another Library…", icon: "folder", small: false, help: "MOSS Mail restarts with it (o)", key: "o") {
                    model.openLibrary()
                }
                Spacer()
                TimelineView(.periodic(from: .now, by: 5)) { ctx in
                    Text(since(ctx.date)).font(MS.small).foregroundStyle(MS.muted)
                }
            }
            .padding(.top, 18)
            Text("A new, empty library is made with File → New Library…")
                .font(MS.small).foregroundStyle(MS.faint).padding(.top, 14)
        }
        .frame(width: 580)
        .padding(36)
        .msFloating(radius: 20)
    }

    private var title: String {
        switch problem {
        case .markerMissing, .markerInvalid: return "This isn't a MOSS Mail library"
        case .notWritable: return "MOSS Mail can't write to your library"
        default: return "Your library isn't available"
        }
    }

    private var explanation: String {
        switch problem {
        case .markerMissing: return "The folder is there but has no MOSS Mail files. If it lives on an external disk, the disk may be unplugged. The app has paused instead of saving anything in the wrong place."
        case .markerInvalid(let why): return "Its marker file can't be used (\(why)). The app has paused instead of changing anything."
        case .notWritable: return "Your Mac user can't write there, so the app has paused."
        default: return "It isn't there. If it lives on an external disk, the disk looks unplugged. The app has paused instead of saving anything in the wrong place."
        }
    }

    private var checks: [(Bool, String)] {
        var out: [(Bool, String)] = []
        switch problem {
        case .pathMissing?: out.append((false, "\(AppModel.tildePath(folder.path)) is not there"))
        case .markerMissing?:
            out.append((true, "\(AppModel.tildePath(folder.path)) exists"))
            out.append((false, "\(DataFolderMarker.fileName) not found"))
        case .markerInvalid(let why)?:
            out.append((false, "\(DataFolderMarker.fileName) is invalid: \(why)"))
        case .notWritable?: out.append((false, "Not writable by this Mac user"))
        case nil: out.append((false, "Can't read or write mail"))
        }
        out.append((true, "Nothing is written anywhere else, so nothing needs merging later"))
        out.append((true, "Agent sessions keep running; they save drafts when the folder is back"))
        return out
    }

    private func since(_ now: Date) -> String {
        var parts: [String] = []
        if let s = folder.unavailableSince { parts.append("Since \(Format.when(s, now: now))") }
        let ago = Int(now.timeIntervalSince(folder.lastCheck))
        parts.append(ago < 5 ? "checked just now" : "checked \(Format.ago(folder.lastCheck, now: now))")
        return parts.joined(separator: " · ")
    }
}

/// The data folder's files can't be used (DESIGN.md §4); still signed in, nothing lost.
struct MailStorageFailed: View {
    @EnvironmentObject private var mail: MailController
    let why: String
    let inaccessible: Bool
    let path: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: inaccessible ? "externaldrive.badge.exclamationmark" : "cylinder.split.1x2")
                .font(MS.font(28, .medium)).foregroundStyle(MS.warn)
                .frame(width: 64, height: 64)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(MS.warnBg))
                .padding(.bottom, 16)
            Text(inaccessible ? "Your library can't be used" : "Your mail index can't be opened")
                .font(MS.font(22, .bold)).padding(.bottom, 6)
            Text(inaccessible
                 ? "MOSS Mail can't read or write files in it. If its disk was just unplugged or plugged back in, wait a moment and try again. You are still signed in; nothing needs to be set up again."
                 : "The index (index.sqlite in your library) would not open. You are still signed in, and your mail and drafts are safe in the library.")
                .foregroundStyle(MS.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 16)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "folder").foregroundStyle(MS.muted)
                    Text(path).font(MS.font(13, .semibold)).textSelection(.enabled)
                }
                Text(why).font(MS.mono(11.5)).foregroundStyle(MS.danger).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.code))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
            HStack(spacing: 10) {
                MButton("Try Again", icon: "arrow.clockwise", kind: .primary, small: false, help: "Open the folder again (↩)") { mail.loadAccount() }
                Text("If it keeps failing, quit (⌘Q) and open MOSS Mail again.").font(MS.small).foregroundStyle(MS.muted)
            }
            .padding(.top, 18)
        }
        .frame(width: 580)
        .padding(36)
        .msFloating(radius: 20)
    }
}

/// The moment between launch and knowing the account.
struct MailOpening: View {
    var body: some View {
        VStack(spacing: 12) {
            ProgressView().controlSize(.regular)
            Text("Opening your mail…").font(MS.font(14, .medium)).foregroundStyle(MS.muted)
        }
    }
}

// MARK: first launch · the look

/// The first launch with looks (and anyone who hasn't picked one yet): Mail or Terminal, and the appearance.
struct MailLookPicker: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var look: LookPrefs
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var folder: DataFolderMonitor
    @ObservedObject private var flow = MailSetupFlow.shared

    /// Signed in already: the steps don't apply, only the choice.
    private var returning: Bool { mail.accountState == .ready }

    var body: some View {
        ZStack {
            if returning {
                MS.scrim.ignoresSafeArea()
            } else {
                MailSetupBackdrop().ignoresSafeArea()
            }
            VStack(spacing: 0) {
                if !returning { MailSetupSteps(step: .look) }
                VStack(alignment: .leading, spacing: 0) {
                    MailHero(icon: "envelope.open",
                             title: returning ? "Choose how MOSS Mail looks" : "Welcome to MOSS Mail",
                             text: returning
                                ? "MOSS Mail has a new look. Pick the one you like; you can switch any time from the ⋯ menu."
                                : "Gmail on your Mac, with replies tracked for you and agents that help you write. First, pick a look.")
                    HStack(spacing: 16) {
                        MailLookCard(look: .mail, selected: flow.lookChoice == .mail,
                                     text: "A normal Mac mail app: buttons, menus and the mouse. Keyboard shortcuts are there when you want them.") {
                            flow.lookChoice = .mail
                        }
                        MailLookCard(look: .terminal, selected: flow.lookChoice == .terminal,
                                     text: "Dense and keyboard-first, for people who live in the terminal.") {
                            flow.lookChoice = .terminal
                        }
                    }
                    HStack(spacing: 12) {
                        Text("Appearance").foregroundStyle(MS.muted)
                        MSSegmented(options: [(AppAppearance.light, "Light"), (.dark, "Dark"), (.automatic, "Automatic")],
                                    selection: $look.appearance)
                            .help("Light (l) · Dark (d) · Automatic (a)")
                            .disabled(flow.lookChoice == .terminal)
                            .opacity(flow.lookChoice == .terminal ? 0.45 : 1)
                        Spacer()
                        Text(flow.lookChoice == .terminal ? "The Terminal look is always dark." : "You can change both later in Settings.")
                            .font(MS.small).foregroundStyle(MS.muted)
                    }
                    .padding(.top, 20)
                    if !returning { dataFolderLine.padding(.top, 18) }
                }
                .padding(.horizontal, 32).padding(.top, 26).padding(.bottom, 24)
                HStack {
                    if !returning { MailGuideButton(id: "look-and-library") }
                    Spacer()
                    MButton("Continue", kind: .primary, small: false, help: "Continue (↩)", key: "↩") { model.leaveLookPicker() }
                }
                .padding(.horizontal, 26).padding(.vertical, 14)
                .overlay(alignment: .top) { Rectangle().fill(MS.line).frame(height: 1) }
            }
            .frame(width: 860)
            .msFloating(radius: 18)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .transition(.scale(scale: 0.97).combined(with: .opacity))
        }
        .transition(.opacity)
        .animation(MS.spring, value: flow.lookChoice)
    }

    /// The library had an account before.
    private var used: Bool {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path + "/accounts")) ?? []
        return names.contains { $0.hasPrefix("a-") }
    }

    /// Where the mail goes: the default is right for almost everyone.
    private var dataFolderLine: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                Image(systemName: "folder").font(MS.font(15, .medium)).foregroundStyle(MS.accent).frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(folder.state.isReady ? "Your library is" : "Your library will be").foregroundStyle(MS.ink3)
                        Text(AppModel.tildePath(folder.path)).font(MS.font(13, .semibold)).lineLimit(1).truncationMode(.middle)
                    }
                    Text(!folder.state.isReady ? "One folder with your mail, drafts and settings. Change it if you want it somewhere else, or if you have a library already."
                         : (used ? "MOSS Mail has used this library before, and carries on with it." : "It is new and empty."))
                        .font(MS.small).foregroundStyle(MS.muted)
                }
                Spacer(minLength: 8)
                MButton(folder.state.isReady ? "Open Another…" : "Change…",
                        help: folder.state.isReady ? "Another library; MOSS Mail restarts with it (c)" : "Another place, or a library you have (c)", key: "c") { model.chooseSetupFolder() }
            }
            .padding(.horizontal, 14).padding(.vertical, 11)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
            if let e = flow.folderError { MailErrorLine(text: e) }
        }
    }
}

/// One look on the welcome card, with a small picture of it.
struct MailLookCard: View {
    let look: AppLook
    let selected: Bool
    let text: String
    let pick: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if look == .mail { MailMiniPreview() } else { TerminalMiniPreview() }
                }
                .frame(height: 150)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                HStack(spacing: 8) {
                    Circle()
                        .strokeBorder(selected ? MS.btn : MS.line3, lineWidth: selected ? 5 : 1.5)
                        .background(Circle().fill(MS.bg))
                        .frame(width: 16, height: 16)
                    Text(look.title).font(MS.font(15, .bold)).foregroundStyle(MS.ink)
                    Spacer()
                    Kbd(look == .mail ? "M" : "T")
                }
                .padding(.top, 12)
                Text(text).foregroundStyle(MS.muted).lineSpacing(1.5).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 24).padding(.top, 4)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(selected ? MS.selBg : (hovering ? MS.hover : MS.bg)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(selected ? MS.btn : MS.line2, lineWidth: 2))
            .scaleEffect(selected ? 1 : 0.985)
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(MS.spring, value: selected)
        .animation(MS.quick, value: hovering)
        .help("\(look.title) look (\(look == .mail ? "m" : "t"))")
    }
}

/// A drawing of the Mail look: the list beside a thread.
struct MailMiniPreview: View {
    var body: some View {
        HStack(spacing: 8) {
            VStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { k in
                    HStack(spacing: 6) {
                        Circle().fill(MS.avatars[k % 5].0).frame(width: 14, height: 14)
                        VStack(alignment: .leading, spacing: 3) {
                            Capsule().fill(k == 0 ? MS.ink3 : MS.line3).frame(width: 52, height: 4)
                            Capsule().fill(MS.line2).frame(width: 38, height: 3)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(k == 0 ? MS.selBg : MS.bg))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(k == 0 ? MS.selLine : .clear, lineWidth: 1))
                }
            }
            .frame(width: 118)
            VStack(alignment: .leading, spacing: 7) {
                Capsule().fill(MS.ink3).frame(width: 110, height: 7)
                HStack(spacing: 5) {
                    Image(systemName: "sparkle").font(MS.font(7, .bold)).foregroundStyle(MS.ai)
                    Capsule().fill(MS.ai.opacity(0.35)).frame(width: 90, height: 4)
                }
                .padding(7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(MS.card))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
                Capsule().fill(MS.line3).frame(height: 4)
                Capsule().fill(MS.line3).frame(width: 90, height: 4)
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    Capsule().fill(MS.btn).frame(width: 40, height: 14)
                    Capsule().strokeBorder(MS.line2, lineWidth: 1).frame(width: 40, height: 14)
                }
            }
            .padding(9)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.bg))
        }
        .padding(10)
        .background(MS.subtle)
    }
}

/// A drawing of the Terminal look: amber on near-black, mono.
struct TerminalMiniPreview: View {
    private let amber = Color(nsColor: NSColor(rgb: 0xD6A648))
    private let text = Color(nsColor: NSColor(rgb: 0xCFCAB8))

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("1:inbox 12  2:tracked 12  3:waiting 3").foregroundStyle(text.opacity(0.7))
            Text("▌ Friday tasting          NEEDS A REPLY").foregroundStyle(amber)
            Text("  ✦ who brings the cups?").foregroundStyle(text.opacity(0.55))
            Text("  Quote for two grinders  WAITING").foregroundStyle(text)
            Text("  Container arrival date  NEW").foregroundStyle(text)
            Spacer(minLength: 0)
        }
        .font(.system(size: 10.5, design: .monospaced))
        .lineLimit(1)
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: NSColor(rgb: 0x0D0E0B)))
    }
}

// MARK: actions the buttons share with the keys

extension AppModel {
    /// `a` on the client step: pick an agent, then it sets up the Google client in its own browser. Without Chrome: its
    /// download page.
    func startClientSetupAgent() {
        let setup = mail.clientSetup
        let sessions = mail.sessions
        MailSetupFlow.shared.clientWay = .agent
        guard ChromeCheck.shared.readyOrDownload(mail) else { return }
        agentPicker = AgentPicker(title: "Google client setup · \(setup.kind.title)") { choice in
            if let old = sessions.session(kind: .googleSetup) { sessions.delete(old) }
            setup.startAgent(sessions: sessions, choice: choice)
        }
    }

    /// `a` on the agent-access step: an agent makes the client marked for AI agents.
    func startAgentAccessSetupAgent() {
        let access = agentAccess
        let sessions = mail.sessions
        guard !access.hasClient, ChromeCheck.shared.readyOrDownload(mail) else { return }
        agentPicker = AgentPicker(title: "Agent access setup · Gmail MCP client") { choice in
            if let old = sessions.session(kind: .googleSetup) { sessions.delete(old) }
            access.startSetupAgent(sessions: sessions, choice: choice)
        }
    }

    /// `s` (and `↩` once signed in) on the agent-access step: on to the rules step or the mail.
    func leaveAgentStep() {
        let sessions = mail.sessions
        agentStep = false
        if let agent = sessions.session(kind: .googleSetup) { sessions.delete(agent) }
        mail.notice = agentAccess.signedIn ? "agent access is on · agents use mossmail gmail" : "agent access skipped · Settings → Accounts sets it up later"
    }

    /// Keys that come before everything else: the message field of 7:sessions leaves on `esc` (both looks); the look
    /// picker and the first-download card take every key while shown (Mail look). nil: not handled here.
    func mailEarlyKeys(chars: String, keyCode: UInt16, flags: NSEvent.ModifierFlags, isEscape: Bool, isReturn: Bool,
                       inText: Bool) -> Bool? {
        if !flags.contains(.command), inText, isEscape, case .tab(7) = screen {
            MailSessionCenter.shared.messageBlurTick += 1
            NSApp.keyWindow?.makeFirstResponder(nil)
            return true
        }
        guard look.isMail, !flags.contains(.command) else { return nil }
        let flow = MailSetupFlow.shared
        if look.look == nil {
            switch chars.lowercased() {
            case "?": openHelp()
            case "m": flow.lookChoice = .mail
            case "t": flow.lookChoice = .terminal
            case "l": look.appearance = .light
            case "d": look.appearance = .dark
            case "a": look.appearance = .automatic
            case "h" where mail.accountState != .ready: GuideWindow.open(self, "look-and-library")
            case "c" where mail.accountState != .ready: chooseSetupFolder()
            default:
                if keyCode == 123 || keyCode == 124 { flow.lookChoice = flow.lookChoice == .mail ? .terminal : .mail }
                if isReturn { leaveLookPicker() }
            }
            return true
        }
        if mail.firstDownload, mail.accountState == .ready, !inText, agentPicker == nil, question == nil {
            if isReturn || isEscape { mail.firstDownload = false }
            if chars == "?" { openHelp() }
            if chars == "h" { GuideWindow.open(self, "first-download") }
            if chars == "l", !isAdding { LoginItem.shared.toggle() }
            return true
        }
        // The client step's keys also pick the matching way, so its card opens (the key still does its job).
        if !inText, isSignedOutOrFailed {
            switch chars {
            case "i": if flow.clientWay != .steps || mail.clientSetup.kind == .workspace { flow.clientWay = .file }
            case "o", "y": flow.clientWay = .steps
            case "a": flow.clientWay = .agent
            default: break
            }
        }
        return nil
    }

    /// The key sheet section for a Mail-look screen that the shared `helpContext` doesn't know; nil = use it.
    var mailHelpContext: String? {
        guard look.isMail else { return nil }
        if look.look == nil { return "lookPicker" }
        if mail.firstDownload, mail.accountState == .ready { return "firstDownload" }
        if isPaused, !isSettingsScreen { return "dataFolder" }
        return nil
    }

    var isSettingsScreen: Bool { if case .settings = screen { return true }; return false }

    private var isSignedOutOrFailed: Bool {
        switch mail.accountState {
        case .signedOut, .failed: return true
        default: return false
        }
    }
}

#if DEBUG
extension MailPreviewHooks {
    /// `-startSetup opening|login|login-agent-way|login-steps|api-off|failed|signin|agent|agent-steps|agent-later|tools|filters|download`: a setup
    /// screen on the copied data folder, without Google. (The look picker: `-look ""`.)
    static func setup(_ model: AppModel) {
        sessions(model)
        guard let which = UserDefaults.standard.string(forKey: "startSetup") else { return }
        let mail = model.mail
        let flow = MailSetupFlow.shared
        switch which {
        case "opening": mail.showStateForPreview(.unknown)
        case "login": mail.showStateForPreview(.signedOut)
        case "login-agent-way": flow.clientWay = .agent; mail.showStateForPreview(.signedOut)
        case "login-steps": flow.clientWay = .steps; mail.showStateForPreview(.signedOut)
        case "api-off": mail.showStateForPreview(.failed(GmailError.apiDisabled.description))
        case "failed": mail.showStateForPreview(.failed("Google said: access_denied (the app is not allowed for this account)"))
        case "signin": mail.showStateForPreview(.signingIn(step: 1, url: nil))
        case "agent": model.agentStep = true; mail.showStateForPreview(.filtersStep)
        case "agent-steps": model.agentStep = true; flow.agentWay = .steps; mail.showStateForPreview(.filtersStep)
        case "agent-later": model.agentStep = true   // from Settings, for an account that works already
        case "name": model.nameFormShown = true; mail.forgetNameForPreview(); mail.showStateForPreview(.filtersStep)
        case "tools": model.toolsStep = true; mail.showStateForPreview(.filtersStep)
        case "filters": mail.filters.refresh(); mail.showStateForPreview(.filtersStep)
        case "download": mail.firstDownload = true
        default: break
        }
    }
}
#endif
