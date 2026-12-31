import AppKit
import MossMailCore
import SwiftUI

// Settings → Notifications, Integrations, Signatures and Editor in the Mail look.

// MARK: Notifications

struct MSNotificationsPane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        let n = mail.account?.notify ?? AccountNotifications()
        let summaries = SummarySettings.autoMessages
        let waitDimmed = !n.trackedReplies || !summaries
        VStack(alignment: .leading, spacing: 22) {
            SGroup(model.hub.several ? "Tell me when, in \(model.accountTitle)" : "Tell me when",
                   note: (model.hub.several ? "Other accounts have their own switches. Each notification names its account. " : "")
                       + "Each email notifies once. More than three at once make one notification with the count.") {
                SRow("Someone replies in a tracked thread",
                     sub: "A new email from someone else, whatever the thread's status (finished threads aside)") {
                    MSSwitch(n.trackedReplies, label: "Tracked thread replies") { _ in toggle(0) }
                }
                SRow("Wait for the reply's summary",
                     sub: summaries ? "The notification waits until the message summary is written and shows it · a failed summary notifies at once · never more than 20 minutes late"
                                    : "Message summaries are off (Settings → Agents) · notifications go out at once",
                     dimmed: waitDimmed) {
                    MSSwitch(n.afterSummary, label: "Wait for its summary") { _ in toggle(1) }
                }
                .padding(.leading, 18)
                .overlay(alignment: .topLeading) {
                    Image(systemName: "arrow.turn.down.right").font(MS.font(10.5, .semibold)).foregroundStyle(MS.faint)
                        .padding(.leading, 15).padding(.top, 13).opacity(waitDimmed ? 0.55 : 1)
                }
                SRow("Replies in any thread", sub: "A new email in a thread that already has messages, tracked or not") {
                    MSSwitch(n.threadReplies, label: "Replies in any thread") { _ in toggle(2) }
                }
                SRow("Every new email", sub: "Any email that arrives in the inbox, new threads included") {
                    MSSwitch(n.allMail, label: "Every new email") { _ in toggle(3) }
                }
            }
            SGroup(model.hub.several ? "For all accounts" : "Banners and sounds") {
                SRow("Style, sound and badges", sub: "Set for MOSS Mail in System Settings → Notifications") {
                    MButton("Open System Settings…") {
                        let id = Bundle.main.bundleIdentifier ?? AppSettings.domain
                        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(id)") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            }
        }
    }

    /// Settings → Notifications `space` on a row.
    private func toggle(_ row: Int) {
        model.notificationsRow = row
        model.toggleNotificationsRow()
    }
}

// MARK: Integrations

struct MSIntegrationsPane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        let df = mail.dataFolder
        VStack(alignment: .leading, spacing: 22) {
            SGroup("Gmail skill for agents",
                   note: "The skill lives in \(AppModel.tildePath(AgentSkillInstall.skillDir(df))) and updates with the app; installing only links ~/.claude/skills/gmail (and the others) to it. A gmail skill that was there before is moved to \(AppModel.tildePath(AgentSkillInstall.copyDir(df)))/replaced, never deleted.") {
                ForEach(AgentSkillInstall.targets) { target in
                    skillRow(target, AgentSkillInstall.state(target, df), df)
                }
            }
            SGroup("Command line",
                   note: "Agents use MOSS Mail through the mossmail command and the Gmail skill: the local copy first, Google's Gmail MCP (through the app) only when needed, drafts and sending only with your review in the app.") {
                SRow("mossmail", sub: cliDetail) {
                    if AgentSkillInstall.cliLinks.isEmpty {
                        MButton("Install", kind: .primary, help: "Put the command on your PATH, linked to the app's copy") { model.installCLI() }
                    } else {
                        Chip(text: "On the PATH", fg: MS.ok, bg: MS.okBg, icon: "checkmark")
                    }
                }
            }
            if let e = model.integrationError { SStatus(.bad, e) }
        }
        .id(model.integrationsRevision)
    }

    private var cliDetail: String {
        let links = AgentSkillInstall.cliLinks
        return links.isEmpty ? "The command is inside the app; agents and scripts need it on the PATH"
            : links.map { AppModel.tildePath($0) }.joined(separator: " · ") + " → the app's copy"
    }

    private func skillRow(_ t: AgentSkillInstall.Target, _ s: AgentSkillInstall.State, _ df: DataFolder) -> some View {
        HStack(spacing: 12) {
            Avatar(name: t.title, size: 30)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                Text(detail(t, s)).font(MS.mono(11.5)).foregroundStyle(MS.muted).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            switch s {
            case .noAgent:
                Chip(text: "Agent not found", fg: MS.muted)
            case .notInstalled:
                MButton("Install") { install(t, df) }
            case .other:
                MButton("Install…", help: "Moves the other gmail skill aside, then links this one") { install(t, df) }
            case .installed(let via):
                HStack(spacing: 6) {
                    Chip(text: "Installed", fg: MS.ok, bg: MS.okBg, icon: "checkmark")
                    if via == nil {
                        MButton("Remove", kind: .ghost, help: "Removes the link; the skill stays in your library") {
                            run {
                                AgentSkillInstall.uninstall(t, df)
                                mail.notice = "Gmail skill link removed for \(t.title)"
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 10)
    }

    private func detail(_ t: AgentSkillInstall.Target, _ s: AgentSkillInstall.State) -> String {
        switch s {
        case .noAgent: return "\(AppModel.tildePath(t.dir)) does not exist"
        case .notInstalled: return AppModel.tildePath(t.link)
        case .installed(let via): return AppModel.tildePath(t.link) + (via.map { " · through \($0)'s link" } ?? " → your library's copy")
        case .other(let path): return "\(AppModel.tildePath(t.link)) is \(path) · installing moves it aside"
        }
    }

    private func install(_ t: AgentSkillInstall.Target, _ df: DataFolder) {
        run {
            try AgentSkillInstall.install(t, df)
            mail.notice = "Gmail skill installed for \(t.title)"
        }
    }

    /// What Settings → Integrations `↩` / `⌫` do around an install.
    private func run(_ action: () throws -> Void) {
        model.integrationError = nil
        do { try action() } catch {
            model.integrationError = "\(error)"
            AppLog.error("agents", "skill or command not installed: \(error)")
        }
        model.integrationsRevision += 1
    }
}

// MARK: Signatures

/// Saves signature edits a moment after the last keystroke, and at once when the window closes.
@MainActor
final class SignatureAutosave {
    static let shared = SignatureAutosave()
    private var task: Task<Void, Never>?
    private weak var model: AppModel?

    func schedule(_ model: AppModel) {
        self.model = model
        task?.cancel()
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        task?.cancel()
        task = nil
        guard let model else { return }
        self.model = nil
        model.saveSignatures()
    }
}

struct MSSignaturesPane: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController
    @State private var selectedId: String?
    @State private var confirmRemove = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let a = mail.account {
                HStack(alignment: .top, spacing: 16) {
                    list
                    editor
                }
                .frame(height: 300)
                SGroup("Use", note: "For \(a.email) · stored with the account in your library.") {
                    SRow("Add to new emails, replies and forwards",
                         sub: "Starts each draft with the default signature · drafts by agents never get it; they sign themselves") {
                        MSSwitch(model.signatures.insertInNewDrafts, label: "Insert in new drafts") { on in
                            model.signatures.insertInNewDrafts = on
                            model.saveSignatures()
                        }
                    }
                    SRow("Let agents see your signatures",
                         sub: "mossmail signatures lists them, so the Gmail skill signs emails the way you do") {
                        MSSwitch(model.signatures.shareWithAgents, label: "Share with agents") { on in
                            model.signatures.shareWithAgents = on
                            model.saveSignatures()
                        }
                    }
                }
            } else {
                SCallout(tint: MS.muted, fill: MS.subtle, icon: "person.crop.circle.badge.exclamationmark") {
                    Text("Sign in first: signatures belong to the account.").font(MS.body).foregroundStyle(MS.ink2)
                }
            }
        }
        .onAppear {
            if selectedId == nil { selectedId = model.signatures.defaultSignature?.id }
        }
        .onChange(of: model.signatures.signatures.map(\.id)) { _, ids in
            if selectedId == nil || !ids.contains(selectedId!) { selectedId = model.signatures.defaultSignature?.id }
        }
        .confirmationDialog("Remove the signature “\(selected.map { model.signatures.signatures[$0].name } ?? "")”?",
                            isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) { remove() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Drafts that already end with it keep their text.")
        }
    }

    private var selected: Int? {
        model.signatures.signatures.firstIndex { $0.id == selectedId }
    }

    private var list: some View {
        VStack(spacing: 2) {
            ScrollView {
                VStack(spacing: 2) {
                    ForEach(model.signatures.signatures) { sig in
                        let on = sig.id == selectedId
                        let isDefault = model.signatures.defaultSignature?.id == sig.id
                        Button {
                            SignatureAutosave.shared.flush()
                            withAnimation(MS.quick) { selectedId = sig.id }
                        } label: {
                            HStack(spacing: 8) {
                                Text(sig.name.isEmpty ? "No name" : sig.name)
                                    .font(MS.font(13, on ? .semibold : .medium))
                                    .foregroundStyle(sig.name.isEmpty ? MS.faint : (on ? MS.ink : MS.ink2))
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                if isDefault { MTag(text: "Default", fg: MS.accent, bg: on ? MS.bg : MS.selBg) }
                            }
                            .padding(.horizontal, 10).frame(height: 32)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(on ? MS.selBg : .clear))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            Rectangle().fill(MS.line).frame(height: 1).padding(.horizontal, -6)
            HStack(spacing: 2) {
                IconButton(icon: "plus", help: "Add a signature", size: 26) { add() }
                IconButton(icon: "minus", help: "Remove the signature", size: 26) { confirmRemove = true }
                    .disabled(selected == nil)
                    .opacity(selected == nil ? 0.4 : 1)
                Spacer()
            }
            .padding(.top, 2)
        }
        .padding(6)
        .frame(width: 220)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.card))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
    }

    @ViewBuilder private var editor: some View {
        if let i = selected {
            let sig = model.signatures.signatures[i]
            let isDefault = model.signatures.defaultSignature?.id == sig.id
            VStack(alignment: .leading, spacing: 10) {
                MSField(placeholder: "Name", text: binding(\.name))
                TextEditor(text: binding(\.text))
                    .font(MS.body)
                    .foregroundStyle(MS.ink)
                    .lineSpacing(3)
                    .scrollContentBackground(.hidden)
                    .padding(.horizontal, 9).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MS.field))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
                    .overlay(alignment: .topLeading) {
                        if sig.text.isEmpty {
                            Text("Write the signature: your name, role, phone…").font(MS.body).foregroundStyle(MS.faint)
                                .padding(.horizontal, 14).padding(.vertical, 8).allowsHitTesting(false)
                        }
                    }
                HStack(spacing: 8) {
                    if isDefault {
                        Chip(text: "Default signature", fg: MS.accent, bg: MS.selBg, icon: "checkmark")
                    } else {
                        MButton("Make Default") {
                            model.signatures.defaultId = sig.id
                            model.saveSignatures()
                            mail.notice = "default signature · \(sig.name)"
                        }
                    }
                    Spacer()
                    Text("Saved as you type").font(MS.small).foregroundStyle(MS.faint)
                }
            }
            .id(sig.id)
            .transition(.opacity)
        } else {
            VStack(spacing: 10) {
                Image(systemName: "signature").font(.system(size: 28, weight: .light)).foregroundStyle(MS.faint)
                Text("No signatures yet").font(MS.font(14, .semibold)).foregroundStyle(MS.ink2)
                Text("Add one to sign your emails the same way every time.").font(MS.small).foregroundStyle(MS.muted)
                MButton("Add Signature", icon: "plus", kind: .primary) { add() }.padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line2, style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
        }
    }

    private func binding(_ key: WritableKeyPath<Signature, String>) -> Binding<String> {
        let id = selectedId
        return Binding(get: { model.signatures.signatures.first { $0.id == id }?[keyPath: key] ?? "" },
                       set: { value in
                           guard let i = model.signatures.signatures.firstIndex(where: { $0.id == id }) else { return }
                           model.signatures.signatures[i][keyPath: key] = value
                           SignatureAutosave.shared.schedule(model)
                       })
    }

    /// Settings → Signatures `a`.
    private func add() {
        SignatureAutosave.shared.flush()
        let sig = Signature(name: "Signature \(model.signatures.signatures.count + 1)", text: "")
        model.signatures.signatures.append(sig)
        model.saveSignatures()
        withAnimation(MS.quick) { selectedId = sig.id }
    }

    /// Settings → Signatures `x` twice.
    private func remove() {
        guard let i = selected else { return }
        SignatureAutosave.shared.flush()
        let name = model.signatures.signatures[i].name
        model.signatures.signatures.remove(at: i)
        model.saveSignatures()
        let next = model.signatures.signatures.indices.contains(i) ? i : model.signatures.signatures.count - 1
        selectedId = next >= 0 ? model.signatures.signatures[next].id : nil
        mail.notice = "signature removed · \(name)"
    }
}

// MARK: Editor

struct MSEditorPane: View {
    @EnvironmentObject private var model: AppModel
    @State private var width: Double = 72

    var body: some View {
        let s = AppSettings.load()
        VStack(alignment: .leading, spacing: 22) {
            SGroup("Writing") {
                SRow("Line width", sub: "The plain editor wraps long lines here on screen; the email keeps one line per paragraph") {
                    HStack(spacing: 10) {
                        MSSlider(value: $width, range: 50...120, label: "Line width") { change { $0.wrapWidth = Int(width) } }
                            .frame(width: 170)
                        Text("\(Int(width))").font(MS.font(13, .semibold)).foregroundStyle(MS.ink).monospacedDigit()
                            .frame(width: 30, alignment: .trailing)
                    }
                }
                SRow("Versions kept per draft",
                     sub: "Leaving a draft, ⌘S and each agent edit make a version · past this many the oldest goes · sending or deleting a draft removes all its versions") {
                    MSStepper(value: s.keepVersions, range: 10...500, step: 10) { v in change { $0.keepVersions = v } }
                }
            }
            SGroup("Vim") {
                SRow("Vim editing",
                     sub: "⌘E in a draft opens its text in Vim. It is the app's own copy: your Vim or Neovim and its settings are not touched") {
                    MSSwitch(s.vimEditing, label: "Vim editing") { on in
                        withAnimation(MS.quick) { change { $0.vimEditing = on } }
                    }
                }
                if s.vimEditing {
                    SRow("Wrap when the text opens",
                         sub: "Hard-wraps at column \(s.wrapWidth); each break it adds ends in a space") {
                        MSSwitch(s.wrapOnOpen, label: "Wrap on open") { on in change { $0.wrapOnOpen = on } }
                    }
                    SRow("Join lines when you save",
                         sub: "The breaks marked with a trailing space join back on :w and :wq, so the draft is soft-wrapped again · lines you ended with ↩ stay") {
                        MSSwitch(s.joinOnSave, label: "Join on save") { on in change { $0.joinOnSave = on } }
                    }
                }
            }
        }
        .onAppear {
            width = Double(s.wrapWidth)
        }
    }

    /// The Editor settings live in the app's preferences (as Settings → Editor's keys save them).
    private func change(_ edit: (inout AppSettings) -> Void) {
        var st = AppSettings.load()
        let before = st
        edit(&st)
        guard st != before else { return }
        st.save()
        model.objectWillChange.send()
    }
}

/// − 50 + : a number stepped by buttons.
struct MSStepper: View {
    let value: Int
    let range: ClosedRange<Int>
    var step = 1
    let set: (Int) -> Void

    var body: some View {
        HStack(spacing: 0) {
            button("minus", enabled: value > range.lowerBound) { set(max(range.lowerBound, value - step)) }
            Text("\(value)").font(MS.font(13, .semibold)).foregroundStyle(MS.ink).monospacedDigit()
                .frame(width: 46)
                .contentTransition(.numericText(value: Double(value)))
                .animation(MS.quick, value: value)
            button("plus", enabled: value < range.upperBound) { set(min(range.upperBound, value + step)) }
        }
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.field))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
    }

    private func button(_ icon: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(MS.font(11, .semibold)).foregroundStyle(enabled ? MS.ink3 : MS.faint)
                .frame(width: 28, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}
