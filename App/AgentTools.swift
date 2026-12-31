import MossMailCore
import SwiftUI

// The "Agent tools" setup step (DESIGN.md §43.6), in both looks: the `mossmail` command and the Gmail skill for every
// agent on this Mac, installed with one key. The work itself is AgentSkillInstall's (Settings → Integrations).

@MainActor
final class AgentTools: ObservableObject {
    struct Row: Identifiable, Equatable {
        let id: String
        let title: String
        let detail: String
        /// The agent is on this Mac (the command's row always is).
        let present: Bool
        let installed: Bool
    }

    @Published private(set) var rows: [Row] = []
    @Published private(set) var installing = false
    @Published private(set) var error: String?
    /// The command's folder isn't on the PATH of the person's terminal; the skill names the full path too.
    @Published private(set) var offPath: String?
    /// The data folder now: it can still change during the setup.
    private let folder: () -> DataFolder
    /// A preview of a copied folder shows the install and changes nothing on this Mac.
    private let pretends: Bool

    init(pretends: Bool, folder: @escaping () -> DataFolder) {
        self.pretends = pretends
        self.folder = folder
        reload()
    }

    /// Everything that can be installed is.
    var done: Bool { !rows.contains { $0.present && !$0.installed } }
    var anyAgent: Bool { rows.contains { $0.present && $0.id != "cli" } }

    func reload() {
        let known = AgentCatalog.installedCache ?? []
        let cli = AgentSkillInstall.cliLinks.first, folder = folder()
        var out = [Row(id: "cli", title: "The mossmail command", detail: cli.map(AppModel.tildePath) ?? "Agents search, read and draft with it",
                       present: true, installed: cli != nil)]
        for t in AgentSkillInstall.targets {
            let state = AgentSkillInstall.state(t, folder)
            let present = AgentSkillInstall.present(t) || known.contains(t.agent)
            var installed = false, detail = present ? "Teaches it to use your mail" : "Not on this Mac"
            switch state {
            case .installed(let via): installed = true; detail = via.map { "Installed, through \($0)" } ?? "Installed"
            case .other: detail = "Replaces the gmail skill it has now, which is kept aside"
            case .notInstalled, .noAgent: break
            }
            out.append(Row(id: t.id, title: "Gmail skill for \(t.title)", detail: detail, present: present, installed: installed))
        }
        if out != rows { rows = out }
    }

    /// `↩`: the command, and the skill for each agent found.
    func installAll() {
        guard !installing else { return }
        installing = true
        error = nil
        if pretends {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                guard let self else { return }
                self.installing = false
                self.rows = self.rows.map { $0.present ? Row(id: $0.id, title: $0.title, detail: $0.id == "cli" ? "~/.local/bin/mossmail" : "Installed", present: true, installed: true) : $0 }
            }
            return
        }
        let folder = folder(), agents = AgentSkillInstall.targets.filter { t in rows.contains { $0.id == t.id && $0.present && !$0.installed } }
        Task {
            // Off the main thread: it reads the PATH of the person's terminal.
            let result: Result<String?, Error> = await Task.detached {
                Result {
                    let off = try AgentSkillInstall.installCLI()
                    for t in agents { try AgentSkillInstall.install(t, folder) }
                    return off
                }
            }.value
            switch result {
            case .success(let off): offPath = off
            case .failure(let e): error = "\(e)"
            }
            installing = false
            reload()
        }
    }
}

extension AppModel {
    /// The step's keys, both looks.
    func handleToolsStep(chars: String, isEscape: Bool, isReturn: Bool) -> Bool {
        if isReturn { if tools.done { leaveToolsStep() } else { tools.installAll() }; return true }
        switch chars {
        case "s": leaveToolsStep()
        case "h": GuideWindow.open(self, "agent-tools")
        default: return isEscape
        }
        return true
    }

    func leaveToolsStep() {
        guard !tools.installing else { return }
        toolsStep = false
        if !tools.done { mail.notice = "you can install them later in Settings → Integrations" }
    }

    /// What agents can reach, in one line.
    var agentReach: String {
        agentAccess.signedIn
            ? "Your agents can search all of your Gmail, read-only: you turned on agent access."
            : "Your agents can read the mail on this Mac. To let them search all of your Gmail, turn on agent access in Settings → Accounts."
    }
}

// MARK: Mail look

struct MailAgentToolsStep: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var tools: AgentTools

    var body: some View {
        MailStepBody {
            MailHero(icon: "wrench.and.screwdriver", title: "Give your agents the tools",
                     text: "A small command and a skill let the agents on this Mac find, read and answer your mail. They write drafts; only you can send.",
                     ai: true)
            VStack(spacing: 0) {
                ForEach(Array(tools.rows.enumerated()), id: \.element.id) { i, row in
                    if i > 0 { Rectangle().fill(MS.line).frame(height: 1) }
                    line(row)
                }
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
            .padding(.bottom, 16)
            VStack(alignment: .leading, spacing: 8) {
                note(model.agentAccess.signedIn ? "globe" : "internaldrive", model.agentReach)
                note("checkmark.shield", "You don't need a separate Gmail MCP server: agents reach Gmail through MOSS Mail.")
                if !tools.anyAgent { note("info.circle", "No agent found yet. After you install one, add the skill in Settings → Integrations.") }
                if let p = tools.offPath { note("info.circle", "\(p) isn't on your terminal's PATH. Agents find the command anyway.") }
            }
            if let e = tools.error { MailErrorLine(text: e).padding(.top, 14) }
        } footer: {
            MailGuideButton(id: "agent-tools")
            Spacer()
            if tools.installing {
                MailWaitingButton(title: "Installing…")
            } else if tools.done {
                MButton("Continue", kind: .primary, small: false, help: "Continue (↩)", key: "↩") { model.leaveToolsStep() }
            } else {
                MButton("Skip for Now", kind: .ghost, small: false, help: "Skip · Settings → Integrations installs them later (s)") { model.leaveToolsStep() }
                MButton("Install", icon: "square.and.arrow.down", kind: .primary, small: false, help: "Install the command and the skills (↩)", key: "↩") {
                    tools.installAll()
                }
            }
        }
        .animation(MS.spring, value: tools.rows)
        .animation(MS.spring, value: tools.installing)
        .onAppear { tools.reload() }
    }

    private func line(_ r: AgentTools.Row) -> some View {
        HStack(spacing: 12) {
            ZStack {
                if r.installed {
                    Circle().fill(MS.okBg)
                    Image(systemName: "checkmark").font(MS.font(10, .heavy)).foregroundStyle(MS.ok)
                } else if tools.installing, r.present {
                    MSSpinner(size: 12)
                } else {
                    Circle().strokeBorder(r.present ? MS.btn : MS.line3, lineWidth: 1.5)
                }
            }
            .frame(width: 22, height: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(r.title).font(MS.font(13, .semibold)).foregroundStyle(r.present ? MS.ink : MS.muted)
                Text(r.detail).font(MS.small).foregroundStyle(MS.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            if r.installed { Chip(text: "Installed", fg: MS.ok, bg: MS.okBg) }
        }
        .padding(.horizontal, 14).padding(.vertical, 11)
        .opacity(r.present ? 1 : 0.55)
    }

    private func note(_ icon: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: icon).foregroundStyle(MS.accent).frame(width: 16)
            Text(text).foregroundStyle(MS.ink3).fixedSize(horizontal: false, vertical: true)
        }
        .font(MS.small)
    }
}

// MARK: Terminal look

struct AgentToolsStepView: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var tools: AgentTools

    var body: some View {
        CenteredPanel(width: 860) {
            Text("AGENT TOOLS").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber).kerning(1)
            Text("Let the agents on this Mac find, read and answer your mail.").font(Theme.mono(18, .medium)).foregroundStyle(Theme.bright)
            Text("They use the mossmail command, and a skill that teaches them how. They write drafts; only you can send.")
                .font(Theme.mono(13)).foregroundStyle(Theme.dim).lineSpacing(4)
            VStack(spacing: 0) {
                ForEach(tools.rows) { r in
                    HStack(spacing: 0) {
                        Text(r.installed ? "✓" : (r.present ? "·" : " ")).foregroundStyle(r.installed ? Theme.green : Theme.amber).frame(width: 28, alignment: .leading)
                        Text(r.title).foregroundStyle(r.present ? Theme.bright : Theme.faint).frame(width: 300, alignment: .leading)
                        Text(tools.installing && r.present && !r.installed ? "installing…" : r.detail)
                            .foregroundStyle(r.present ? Theme.dim : Theme.faint).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 0)
                    }
                    .font(Theme.mono(13.5)).padding(.vertical, 8)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.rowBorder).frame(height: 1) }
                }
            }
            .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
            VStack(alignment: .leading, spacing: 6) {
                Text(model.agentReach)
                Text("You don't need a separate Gmail MCP server: agents reach Gmail through MOSS Mail.")
                if let p = tools.offPath { Text("\(p) isn't on your terminal's PATH. Agents find the command anyway.") }
            }
            .font(Theme.mono(12.5)).foregroundStyle(Theme.dimmer).fixedSize(horizontal: false, vertical: true)
            if let e = tools.error { Text(e).font(Theme.mono(13)).foregroundStyle(Theme.red) }
            HStack(spacing: 14) {
                Text(tools.installing ? "Installing…" : (tools.done ? "↩  Continue" : "↩  Install")).font(Theme.mono(14, .semibold)).foregroundStyle(Theme.background)
                    .padding(.horizontal, 16).padding(.vertical, 8).background(Theme.amber)
                if !tools.done { KeyHint("s", label: "skip for now") }
                KeyHint("h", label: "guide")
            }
        }
        .onAppear { tools.reload() }
    }
}
