import MossMailCore
import SwiftUI

// The pages of the library's update, in both looks (DESIGN.md §45).

struct LibraryUpdatePage: View {
    @ObservedObject var update: LibraryUpdate
    @EnvironmentObject private var look: LookPrefs

    var body: some View {
        if look.isMail { MailUpdatePage(update: update) } else { TerminalUpdatePage(update: update) }
    }
}

/// What the page says about a step that failed. When putting back failed too, it doesn't say everything is as before.
private struct FailedWords {
    let line: String
    let facts: [String]

    init(_ f: LibraryUpdate.Failure) {
        if f.restored {
            line = "MOSS Mail tried twice. Everything is back as it was, and nothing is lost."
            facts = ["Your mail, drafts and sign-ins are as before the update", "New mail is still in Gmail and comes in afterwards"]
        } else {
            line = "MOSS Mail stopped in the middle and couldn't put everything back. The old files are kept in the library."
            facts = ["The old files are in the library, in migrations/\(f.number)", "Your mail is still in Gmail"]
        }
    }
}

private struct RepairStep: Identifiable {
    enum State { case done, now, later }
    let id: Int
    let title: String
    let text: String
    let state: State

    @MainActor static func all(_ u: LibraryUpdate) -> [RepairStep] {
        let sessions = u.hub?.current.mail.sessions
        let s = u.repairSession
        let waits = s.map { sessions?.needsYou.contains($0.id) ?? false } ?? false
        let changed = u.agentChangedSomething
        let now = u.busy ? 3 : changed ? 2 : waits ? 1 : 0
        func state(_ i: Int) -> State { i < now ? .done : i == now ? .now : .later }
        return [RepairStep(id: 0, title: "Read what went wrong", text: "It got the guide for this step", state: state(0)),
                RepairStep(id: 1, title: "Waiting for your answer", text: "In the pane on the right", state: state(1)),
                RepairStep(id: 2, title: "Change the library", text: "The old values stay in the library, so it can be undone", state: state(2)),
                RepairStep(id: 3, title: "MOSS Mail checks it", text: "Right: the app opens. Not right: you see what is missing", state: state(3))]
    }
}

/// The app update that may have the fix, and what a click does.
@MainActor private func fix(_ p: Updates.Phase) -> (title: String, text: String, button: String?)? {
    switch p {
    case .found(let v): return ("MOSS Mail \(v) is out", "It may already have the fix.", "Install and Restart")
    case .downloading(let v, _), .preparing(let v): return ("MOSS Mail \(v) is out", "Downloading it now…", nil)
    case .ready(let v): return ("MOSS Mail \(v) is out", "It may already have the fix.", "Restart to Update")
    case .installing(let v): return ("MOSS Mail \(v) is out", "Installing…", nil)
    default: return nil
    }
}

// MARK: Mail look

private struct MailUpdatePage: View {
    @ObservedObject var update: LibraryUpdate
    @ObservedObject private var updates = Updates.shared
    @EnvironmentObject private var look: LookPrefs

    var body: some View {
        VStack(spacing: 0) {
            bar
            ZStack {
                MailSetupBackdrop()
                switch update.page {
                case .working: MailUpdating()
                case .names: if let f = update.form { names(f).id(f.id) }
                case .failed(let f): failed(f)
                case .repairing: repairing
                case .none: EmptyView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            hints
        }
        .background(MS.bg).foregroundStyle(MS.ink).font(MS.body).tint(MS.btn)
        .overlay { if let p = update.picker { ZStack { MS.scrim; MailAgentPickerSheet(picker: p).modifier(MailPanelPlacement(width: 600)) } } }
        .ignoresSafeArea()
    }

    private var bar: some View {
        HStack(spacing: 10) {
            Color.clear.frame(width: look.trafficLightsEnd > 0 ? look.trafficLightsEnd + 6 : 6, height: 1)
            HStack(spacing: 2) {
                ForEach(MailTabs.titles, id: \.self) {
                    Text($0).font(MS.font(13, .medium)).foregroundStyle(MS.ink3).lineLimit(1).fixedSize().padding(.horizontal, 10).frame(height: 26)
                }
            }
            .padding(3).background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MS.subtle)).opacity(0.45)
            Spacer(minLength: 8)
            if let (text, color) = status {
                HStack(spacing: 6) { Circle().fill(color).frame(width: 7, height: 7); Text(text).font(MS.small).foregroundStyle(MS.ink3).lineLimit(1) }
            }
        }
        .padding(.trailing, 16).frame(height: mailTitleBarHeight)
        .background { ZStack { MS.titleBg; WindowDragArea() } }
        .overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
    }

    private var status: (String, Color)? {
        switch update.page {
        case .names: return update.form.map { ("\($0.email) · new mail keeps coming in", MS.dot) }
        case .failed, .repairing: return ("Your library needs a repair", MS.warn)
        default: return nil
        }
    }

    private var hints: some View {
        HStack(spacing: 16) {
            ForEach(update.keys, id: \.0) { k in
                HStack(spacing: 7) { Kbd(k.0); Text(k.1).font(MS.small).foregroundStyle(MS.ink3) }
            }
            Spacer()
        }
        .padding(.horizontal, 14).frame(height: 30).background(MS.titleBg)
        .overlay(alignment: .top) { Rectangle().fill(MS.line).frame(height: 1) }
    }

    private func card(_ width: CGFloat, @ViewBuilder _ content: () -> some View, @ViewBuilder footer: () -> some View) -> some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 38).padding(.top, 30).padding(.bottom, 24).frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 9) { footer() }
                .padding(.horizontal, 26).padding(.vertical, 14).overlay(alignment: .top) { Rectangle().fill(MS.line).frame(height: 1) }
        }
        .frame(width: width).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).msFloating(radius: 18)
    }

    private func names(_ f: AccountForm) -> some View {
        card(760) {
            Text("New in this version: several accounts").font(MS.font(12, .semibold)).foregroundStyle(MS.accent)
                .padding(.horizontal, 9).padding(.vertical, 4).background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(MS.selBg))
                .padding(.bottom, 16)
            AccountFormHero(form: f, title: "Give your account a name",
                            text: "You can add more accounts now, so this one needs a name. This page comes only once.")
            AccountFormFields(form: f)
        } footer: {
            Text("You can change all of it later in Settings → Accounts").font(MS.small).foregroundStyle(MS.muted)
            Spacer()
            MButton("Save and Go On", kind: .primary, small: false) { update.saveNames() }.disabled(update.busy)
        }
    }

    private func failed(_ f: LibraryUpdate.Failure) -> some View {
        let words = FailedWords(f)
        return card(680) {
            HStack(spacing: 16) {
                Image(systemName: "shippingbox").font(MS.font(24, .medium)).foregroundStyle(MS.warn).frame(width: 56, height: 56)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(MS.warnBg))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Your library couldn't be updated").font(MS.font(22, .bold)).kerning(-0.2)
                    Text(words.line).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, 22)
            VStack(alignment: .leading, spacing: 13) {
                fact("xmark", MS.danger, Text(f.title).fontWeight(.semibold) + Text(" stopped: \(f.why)"))
                ForEach(words.facts, id: \.self) { fact(f.restored ? "checkmark" : "info.circle", f.restored ? MS.ok : MS.warn, Text($0)) }
            }
            .padding(15).frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
            if let u = fix(updates.phase) {
                HStack(spacing: 13) {
                    Image(systemName: "arrow.down.to.line").font(MS.font(14, .semibold)).foregroundStyle(MS.ok)
                    VStack(alignment: .leading, spacing: 2) { Text(u.title).fontWeight(.semibold); Text(u.text).font(MS.small).foregroundStyle(MS.ink3) }
                    Spacer()
                    if let b = u.button { MButton(b) { updates.press() } }
                }
                .padding(.horizontal, 15).padding(.vertical, 11)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.okBg)).padding(.top, 12)
            }
            if f.agentCanHelp {
                Text("An agent can repair the library for you. It tells you what it found and asks before it changes anything.")
                    .foregroundStyle(MS.ink3).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
            }
            if let e = update.error { Text(e).font(MS.small).foregroundStyle(MS.danger).padding(.top, 10) }
        } footer: {
            if f.agentCanHelp { MButton("Ask Agent to Fix It", icon: "sparkle", kind: .primary, small: false) { update.askAgent() } }
            MButton(update.busy ? "Trying…" : "Try Again", icon: "arrow.clockwise", small: false) { update.tryAgain() }.disabled(update.busy)
            Spacer()
            MButton("Report a Problem…", icon: "bubble.left", kind: .ghost, small: false) { Diagnostics.report() }
        }
    }

    private func fact(_ icon: String, _ color: Color, _ text: Text) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Image(systemName: icon).font(MS.font(11.5, .bold)).foregroundStyle(color).frame(width: 14)
            text.fixedSize(horizontal: false, vertical: true)
        }
    }

    private var repairing: some View {
        HStack(spacing: 20) {
            card(500) {
                HStack(spacing: 16) {
                    Image(systemName: "sparkle").font(MS.font(24, .medium)).foregroundStyle(MS.ai).frame(width: 56, height: 56)
                        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(MS.aiBg))
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(update.repairSession?.agent.title ?? "An agent") is repairing it").font(MS.font(22, .bold)).kerning(-0.2)
                        Text("MOSS Mail checks the result by itself.").foregroundStyle(MS.muted)
                    }
                }
                .padding(.bottom, 24)
                VStack(alignment: .leading, spacing: 17) {
                    ForEach(RepairStep.all(update)) { s in
                        HStack(alignment: .top, spacing: 13) {
                            Group {
                                if s.state == .done { Image(systemName: "checkmark").font(MS.font(12, .bold)).foregroundStyle(MS.ok) }
                                else { Circle().fill(s.state == .now ? MS.btn : MS.line3).frame(width: 12, height: 12) }
                            }
                            .frame(width: 18, height: 18)
                            VStack(alignment: .leading, spacing: 2) { Text(s.title).fontWeight(.semibold); Text(s.text).font(MS.small).foregroundStyle(MS.muted) }
                        }
                    }
                }
                if !update.missing.isEmpty {
                    Text("Still missing: " + update.missing.joined(separator: " · ")).font(MS.small).foregroundStyle(MS.warn)
                        .fixedSize(horizontal: false, vertical: true).padding(.top, 14)
                }
            } footer: {
                MButton("Stop the Agent", small: false) { update.stopAgent() }.disabled(update.busy)
                Spacer()
                MButton(update.busy ? "Checking…" : "Check Now", icon: "arrow.clockwise", small: false) { update.check() }.disabled(update.busy)
            }
            if let hub = update.hub, let s = update.repairSession {
                VStack(spacing: 0) {
                    HStack(spacing: 10) {
                        Image(systemName: "sparkle").foregroundStyle(MS.ai)
                        Text("Repair agent").fontWeight(.semibold) + Text(" \(s.agent.title)").foregroundStyle(MS.muted)
                        Spacer()
                        MailSessionStateChip(state: .of(s, sessions: hub.current.mail.sessions, summaries: nil))
                    }
                    .padding(.horizontal, 20).frame(height: 46).overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
                    AgentPane(session: s, sessions: hub.current.mail.sessions, style: .mail).id(s.id).padding(10)
                }
                .accountEnvironment(hub.current, hub)
                .frame(maxWidth: 640, maxHeight: 620).clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous)).msFloating(radius: 18)
            }
        }
        .padding(28)
    }
}

/// Usually over before it is seen, so it shows only after a moment.
private struct MailUpdating: View {
    @State private var shown = false
    var body: some View {
        HStack(spacing: 9) { MSSpinner(size: 13); Text("Updating your library…").foregroundStyle(MS.muted) }
            .opacity(shown ? 1 : 0)
            .task { try? await Task.sleep(nanoseconds: 400_000_000); shown = true }
    }
}

/// An optional step that didn't work: a line under the title bar.
struct MailUpdateNote: View {
    @ObservedObject var update: LibraryUpdate

    var body: some View {
        if let f = update.notes.first {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle").foregroundStyle(MS.warn)
                (Text("One part of the last update didn't work: \(f.title).").fontWeight(.semibold)
                    + Text(" Everything else does. MOSS Mail tries again after the next update.")).lineLimit(2)
                Spacer(minLength: 8)
                MButton(update.busy ? "Trying…" : "Try Again") { update.tryNoteAgain() }.disabled(update.busy)
                if f.agentCanHelp { MButton("Ask Agent to Fix It…", icon: "sparkle") { update.askAgentAboutNote() }.disabled(update.busy) }
                MButton("Report…", kind: .ghost) { Diagnostics.report() }
                IconButton(icon: "xmark", help: "Close this note") { update.closeNote() }
            }
            .font(MS.small).padding(.horizontal, 16).padding(.vertical, 7).background(MS.warnBg)
            .overlay(alignment: .bottom) { Rectangle().fill(MS.line).frame(height: 1) }
        }
    }
}

// MARK: Terminal look

private struct TerminalUpdatePage: View {
    @ObservedObject var update: LibraryUpdate
    @ObservedObject private var updates = Updates.shared

    var body: some View {
        VStack(spacing: 0) {
            HStack { Spacer(); Text(top).font(Theme.mono(13)).foregroundStyle(Theme.dimmer) }
                .padding(.horizontal, 16).frame(height: 40).background(Theme.panel)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            HStack(spacing: 14) {
                ModeBadge(mode: "LIBRARY", color: update.failure == nil ? Theme.amber : Theme.red)
                ForEach(update.keys, id: \.0) { KeyHint($0.0, label: $0.1.lowercased()) }
                Spacer()
            }
            .padding(.horizontal, 16).frame(height: 32).background(Theme.panel)
        }
        .background(Theme.background).foregroundStyle(Theme.text).font(Theme.mono(13.5))
        .overlay { if let p = update.picker { AgentPickerOverlay(picker: p) } }
        .ignoresSafeArea()
    }

    private var top: String {
        switch update.page {
        case .names: return update.form.map { "\($0.email) · new mail keeps coming in" } ?? ""
        case .failed, .repairing: return "your library needs a repair"
        default: return ""
        }
    }

    @ViewBuilder private var content: some View {
        switch update.page {
        case .working: CenteredPanel { HStack(spacing: 8) { Spinner(); Text("updating your library…").foregroundStyle(Theme.dim) } }
        case .names:
            if let f = update.form {
                CenteredPanel(width: 820) {
                    head("GIVE YOUR ACCOUNT A NAME", "you can add more accounts now, so this one needs a name · this page comes only once")
                    TerminalAccountForm(form: f)
                    Text("you can change all of it later in Settings → Accounts").foregroundStyle(Theme.dimmer)
                }
                .id(f.id)
            }
        case .failed(let f):
            let words = FailedWords(f)
            CenteredPanel(width: 820) {
                head("YOUR LIBRARY COULDN'T BE UPDATED", words.line)
                VStack(alignment: .leading, spacing: 8) {
                    line("✗", Theme.red, "\(f.title) stopped: \(f.why)")
                    ForEach(words.facts, id: \.self) { line(f.restored ? "✓" : "·", f.restored ? Theme.green : Theme.amber, $0) }
                }
                if let u = fix(updates.phase) { line("↓", Theme.green, "\(u.title) · \(u.text)") }
                if f.agentCanHelp {
                    Text("an agent can repair the library for you: it tells you what it found and asks before it changes anything").foregroundStyle(Theme.dim)
                }
                if let e = update.error { Text(e).foregroundStyle(Theme.red) }
            }
        case .repairing:
            HStack(spacing: 0) {
                VStack(alignment: .leading, spacing: 14) {
                    head("\((update.repairSession?.agent.title ?? "an agent").uppercased()) IS REPAIRING IT", "MOSS Mail checks the result by itself")
                    ForEach(RepairStep.all(update)) { s in
                        line(s.state == .done ? "✓" : s.state == .now ? "●" : "○", s.state == .done ? Theme.green : s.state == .now ? Theme.amber : Theme.faint, s.title)
                    }
                    if !update.missing.isEmpty { Text("still missing: " + update.missing.joined(separator: " · ")).foregroundStyle(Theme.amber) }
                    Text("stop the agent").foregroundStyle(Theme.amber).onTapGesture { update.stopAgent() }
                    Spacer()
                }
                .padding(24).frame(width: 440, alignment: .leading)
                Rectangle().fill(Theme.border).frame(width: 1)
                if let hub = update.hub, let s = update.repairSession {
                    AgentPane(session: s, sessions: hub.current.mail.sessions).id(s.id).accountEnvironment(hub.current, hub)
                }
            }
        case .none: EmptyView()
        }
    }

    private func head(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Theme.mono(14, .semibold)).foregroundStyle(Theme.amber)
            Text(text).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func line(_ mark: String, _ color: Color, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(mark).foregroundStyle(color)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}

struct TerminalUpdateNote: View {
    @ObservedObject var update: LibraryUpdate

    var body: some View {
        if let f = update.notes.first {
            HStack(spacing: 14) {
                Text("one part of the last update didn't work: \(f.title.lowercased()) · tried again after the next update").foregroundStyle(Theme.amber).lineLimit(1)
                Spacer(minLength: 8)
                Text(update.busy ? "trying…" : "try again").foregroundStyle(Theme.bright).onTapGesture { update.tryNoteAgain() }
                if f.agentCanHelp { Text("ask an agent").foregroundStyle(Theme.bright).onTapGesture { update.askAgentAboutNote() } }
                Text("report").foregroundStyle(Theme.bright).onTapGesture { Diagnostics.report() }
                Text("close").foregroundStyle(Theme.dimmer).onTapGesture { update.closeNote() }
            }
            .font(Theme.mono(12.5)).padding(.horizontal, 20).frame(height: 26).background(Theme.panel)
        }
    }
}

extension LibraryUpdate {
    /// The keys of the page, for the bar at the bottom.
    var keys: [(String, String)] {
        if picker != nil { return [("↩", "Start"), ("esc", "Cancel")] }
        switch page {
        case .names: return [("↩", "Save and go on"), ("h", "Guide")]
        case .failed(let f):
            return (f.agentCanHelp ? [("a", "Ask agent")] : []) + [("r", "Try again")]
                + (fix(Updates.shared.phase)?.button == nil ? [] : [("u", "Install the update")]) + [("p", "Report a problem")]
        case .repairing: return [("↩", "Answer the agent"), ("r", "Check now"), ("p", "Report a problem")]
        case .working, .none: return []
        }
    }
}
