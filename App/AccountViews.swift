import MossMailCore
import SwiftUI

/// Login (DESIGN.md §5, §24, §25): pick the account kind, get its Google client (steps, import, or the setup agent
/// in the pane on the right), then `↩` signs in with Google in the browser.
struct LoginView: View {
    @EnvironmentObject private var mail: MailController
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var setup: GoogleClientSetup
    @ObservedObject private var sessions: AgentSessions

    init(setup: GoogleClientSetup, sessions: AgentSessions) {
        self.setup = setup
        self.sessions = sessions
    }

    var body: some View {
        if let agent = sessions.session(kind: .googleSetup) {
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) { content }
                        .padding(28)
                }
                .frame(width: 640)
                Rectangle().fill(Theme.border).frame(width: 1)
                SetupAgentPane(session: agent, sessions: sessions)
            }
            // Backgrounds spread into the title-bar area by default; keep the pane below the tab bar.
            .clipped()
        } else {
            CenteredPanel(width: 860) { content }
        }
    }

    @ViewBuilder private var content: some View {
        Text("› MOSS MAIL").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber).kerning(1)
        Text("Sign in to your Gmail account.").font(Theme.mono(19, .medium)).foregroundStyle(Theme.bright)
        Text("Mail, drafts and session records are stored in your library (\(AppModel.tildePath(mail.dataFolder.path))). The sign-in token is kept there too, readable only by your Mac user.")
            .font(Theme.mono(13)).foregroundStyle(Theme.dim).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
        AccountKindPicker(setup: setup).padding(.top, 4)
        TerminalFinishLater()
        if setup.hasClient {
            HStack(spacing: 10) {
                Text("↩  Sign in with Google").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.background)
                    .padding(.horizontal, 16).padding(.vertical, 8).background(Theme.amber)
                KeyHint("h", label: "guide")
                KeyHint("⌘,", label: "settings")
                KeyHint("?", label: "keys")
                if model.isAdding { KeyHint("x", label: "don't add") }
            }
            .padding(.top, 8)
            if setup.canStartOver {
                HStack(spacing: 10) {
                    KeyHint("n", label: "another client file")
                    Text(setup.kind == .workspace ? "this one works for every account of the same Workspace · another company needs its own"
                         : "this one works only for the Gmail account that made it").foregroundStyle(Theme.dimmer)
                }
                .font(Theme.mono(12.5))
            }
        } else {
            GoogleClientSetupPanel(setup: setup)
        }
        if case .failed(let why) = mail.accountState {
            Text(why).font(Theme.mono(13)).foregroundStyle(Theme.red).textSelection(.enabled)
            if mail.gmailAPIOff { KeyHint("o", label: "turn on the Gmail API") }
        }
    }
}

/// The setup agent's pane on the Login screen: a header and the live session.
struct SetupAgentPane: View {
    let session: AgentSessionRecord
    @ObservedObject var sessions: AgentSessions

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("SETUP AGENT").font(Theme.mono(12, .semibold)).foregroundStyle(Theme.amber)
                Text([session.agent.title, session.model, session.effort].compactMap { $0 }.joined(separator: " · "))
                    .font(Theme.mono(12.5)).foregroundStyle(Theme.dim).lineLimit(1)
                Text(sessions.status(session))
                    .font(Theme.mono(12.5)).foregroundStyle(sessions.isLive(session) ? Theme.green : Theme.red)
                Spacer()
                KeyHint("⌘J", label: "switch keyboard").fixedSize()
                KeyHint("b", label: "browser").fixedSize()
                KeyHint("X", label: "end and delete").fixedSize()
            }
            .padding(.horizontal, 16).frame(height: 40)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
            AgentPane(session: session, sessions: sessions).id(session.id).padding(8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.background, ignoresSafeAreaEdges: [])
        // The pane's own process doesn't end when the agent exits (tmux keeps the last screen), so poll the status.
        .onReceive(Timer.publish(every: 2, tolerance: 0.5, on: .main, in: .common).autoconnect()) { _ in
            sessions.refreshLiveSoon()
        }
    }
}

/// Signing in (screen SignIn): browser opened → consent → moss label → first sync.
struct SignInView: View {
    @EnvironmentObject private var mail: MailController

    var body: some View {
        let step: Int = { if case .signingIn(let s, _) = mail.accountState { return s }; return 1 }()
        CenteredPanel {
            Text("SIGNING IN").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber).kerning(1)
            Text("Waiting for Google… finish signing in in your browser.").font(Theme.mono(18, .medium)).foregroundStyle(Theme.bright)
            if mail.clientSetup.kind == .personal {
                Text("Use the Gmail account that made the client. Google calls the app personal-mode-app there: tick Select all, then Continue.")
                    .font(Theme.mono(13)).foregroundStyle(Theme.amber).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            }
            (Text("The app asks to read, label and send your mail (Gmail scopes ")
             + Text("gmail.modify").foregroundStyle(Theme.bright) + Text(", ")
             + Text("gmail.send").foregroundStyle(Theme.bright)
             + Text("). The sign-in is kept in your library (accounts/…/auth, readable only by your Mac user)."))
                .font(Theme.mono(13)).foregroundStyle(Theme.dim).lineSpacing(4)
            VStack(spacing: 0) {
                stepRow(0, step, "browser opened", "accounts.google.com")
                stepRow(1, step, "waiting for your consent", "in your browser")
                stepRow(2, step, "find or create the tracked label", "next")
                stepRow(3, step, "your Gmail filters, then the first download", "inbox · tracked label · last 90 days")
            }
            .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
            HStack(spacing: 16) {
                KeyHint("r", label: "reopen browser")
                KeyHint("y", label: "copy sign-in link")
                KeyHint("esc", label: "cancel")
                KeyHint("h", label: "guide")
            }
            if mail.clientSetup.kind == .personal {
                Text("Google says client_user_mismatch? Then this client file was made by another Gmail account: cancel, press n and make one with this account.")
                    .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func stepRow(_ i: Int, _ current: Int, _ title: String, _ detail: String) -> some View {
        let done = i < current
        let active = i == current
        return HStack(spacing: 0) {
            Group {
                if done { Text("✓").foregroundStyle(Theme.green) }
                else if active { Spinner() }
                else { Text("·").foregroundStyle(Theme.faint) }
            }
            .frame(width: 40, alignment: .leading)
            Text(title).font(Theme.mono(14, active ? .semibold : .regular))
                .foregroundStyle(active ? Theme.bright : (done ? Theme.text : Theme.dim))
                .frame(width: 312, alignment: .leading)
            Text(detail).foregroundStyle(active ? Theme.amber : Theme.dimmer)
            Spacer()
        }
        .font(Theme.mono(13.5))
        .padding(.vertical, 12)
        .background(active ? Theme.panelRaised.opacity(0.5) : .clear)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}

struct CenteredPanel<Content: View>: View {
    var width: CGFloat = 720
    @ViewBuilder let content: Content

    var body: some View {
        VStack {
            Spacer()
            VStack(alignment: .leading, spacing: 16) { content }
                .frame(width: width, alignment: .leading)
            Spacer()
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// The data folder's files can't be used (DESIGN.md §4). Not a sign-in problem, so not the Login screen: the token is
/// still in the data folder and nothing is lost. `inaccessible`: the folder can't be read or written; else the index
/// file itself failed.
struct StorageFailedView: View {
    let why: String
    let inaccessible: Bool
    let path: String

    var body: some View {
        CenteredPanel(width: 760) {
            Text("› MOSS MAIL").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber).kerning(1)
            Text(inaccessible ? "Your library is not accessible." : "Your mail index can't be opened.")
                .font(Theme.mono(19, .medium)).foregroundStyle(Theme.bright)
            HStack(spacing: 10) {
                Text("LIBRARY").font(Theme.mono(12, .semibold)).foregroundStyle(Theme.dim).kerning(1)
                Text(path).font(Theme.mono(15, .semibold)).foregroundStyle(Theme.bright).textSelection(.enabled)
            }
            .padding(.top, 2)
            Text(inaccessible
                 ? "MOSS Mail can't read or write files in it. If its disk was just unplugged or plugged back in, wait a moment and try again. You are still signed in; nothing needs to be set up again."
                 : "The index (index.sqlite in your library) would not open. You are still signed in, and your mail and drafts are safe in the library.")
                .font(Theme.mono(13)).foregroundStyle(Theme.dim).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
            Text(why).font(Theme.mono(13)).foregroundStyle(Theme.red).textSelection(.enabled)
            HStack(spacing: 10) {
                Text("↩  Try again").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.background)
                    .padding(.horizontal, 16).padding(.vertical, 8).background(Theme.amber)
                Text("If it keeps failing, quit (⌘Q) and open MOSS Mail again.").font(Theme.mono(13)).foregroundStyle(Theme.dim)
            }
            .padding(.top, 8)
        }
    }
}
