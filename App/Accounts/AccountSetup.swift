import MossMailCore
import SwiftUI

// Setting up an account (DESIGN.md §46): the step that asks for its name, and what is different when it isn't the first
// one: what is once per Mac is left out, and the setup can wait while the other accounts go on.

enum SetupStep: String, CaseIterable {
    case look = "Look", client = "Google client", signIn = "Sign in", name = "Name", agent = "Agent access", tools = "Agent tools",
         filters = "Mail filters", download = "Download"

    static func all(adding: Bool) -> [SetupStep] { adding ? allCases.filter { $0 != .look && $0 != .tools } : allCases }
}

extension AppModel {
    /// The setup of one more account, beside those that work already.
    var isAdding: Bool { hub.several }

    /// Signed in, and nobody has said yet what this account is. Asked right after the sign-in.
    var nameStep: Bool {
        guard mail.accountState == .filtersStep || mail.accountState == .ready, let a = mail.account, !a.isNamed else { return false }
        return AccountHub.changesLibrary || nameFormShown
    }

    /// A page of the setup is in the place of the mail, also for an account that works already: its name after an update
    /// from a version that didn't ask for one, or agent access.
    var onSetupPage: Bool { nameStep || agentStep }

    /// Why it asks: after the sign-in, or after an update from a version with one account only.
    var nameReason: String {
        mail.accountState == .ready ? "MOSS Mail can have several accounts now, so each gets a name. Agents read the name and the description too."
            : "\(mail.account?.email ?? "The account") is signed in. Agents read the name and the description too."
    }

    /// The form keeps what was typed while another account is on screen.
    var nameForm: AccountForm? {
        guard let a = mail.account else { return nil }
        if let f = keptNameForm, f.id == a.id { return f }
        let f = AccountForm(a, color: a.color ?? AccountColor.free(hub.models.compactMap { $0.mail.account?.color }))
        keptNameForm = f
        return f
    }

    func saveName() {
        guard let f = nameForm else { return }
        guard f.isComplete else { f.showsMissing = true; return }
        f.save(to: mail)
        if mail.account?.isNamed == true { keptNameForm = nil; nameFormShown = false }
        NSApp.keyWindow?.makeFirstResponder(nil)
        objectWillChange.send()
    }

    /// nil: not a key of this step.
    func handleNameStep(chars: String, flags: NSEvent.ModifierFlags, isEscape: Bool, isReturn: Bool, inText: Bool) -> Bool? {
        if isReturn, !(inText && flags.contains(.shift)) { saveName(); return true }
        if inText { return nil }
        if chars == "h" { GuideWindow.open(self, "name-and-description"); return true }
        if isEscape { finishLater(); return true }
        return nil
    }

    /// Back to the account that was on screen before. The setup waits in the switcher.
    func finishLater() { if isAdding { hub.leaveSetup(self) } }
}

// MARK: Mail look

struct MailNameStep: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var form: AccountForm

    var body: some View {
        MailStepBody {
            AccountFormHero(form: form, title: "What is this account for?",
                            text: model.nameReason)
            AccountFormFields(form: form)
        } footer: {
            MailFinishLater()
            MailGuideButton(id: "accounts")
            Spacer()
            Text(model.hub.before(model).map { "\($0.accountTitle) goes on as usual meanwhile" } ?? "You can change all of it later in Settings → Accounts")
                .font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
            MButton("Continue", kind: .primary, small: false, help: "Save and go on (↩)", key: "↩") { model.saveName() }
        }
    }
}

/// First in the footer of every setup step of a further account.
struct MailFinishLater: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.isAdding {
            MButton("Finish Later", small: false, help: "Back to \(model.hub.before(model)?.accountTitle ?? "your mail") (esc)") { model.finishLater() }
        }
    }
}

/// Another account of a company: the client file that is here works for everybody in the same Google Workspace.
struct MailReuseClient: View {
    @ObservedObject var setup: GoogleClientSetup

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "building.2").font(MS.font(18)).foregroundStyle(MS.accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text("Is it the same company?").font(MS.font(13, .semibold))
                Text("The client file you already have works for every account of that Workspace. Another company needs its own.")
                    .font(MS.small).foregroundStyle(MS.muted).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            MButton("Other Company…", icon: "doc.badge.plus", help: "Use another client file (n)", key: "n") { setup.startOver() }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.bg))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
    }
}

// MARK: Terminal look

struct TerminalNameStep: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject var form: AccountForm

    var body: some View {
        CenteredPanel(width: 860) {
            Text("NAME").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.amber).kerning(1)
            Text("What is this account for?").font(Theme.mono(18, .medium)).foregroundStyle(Theme.bright)
            Text(model.nameReason).font(Theme.mono(13)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
            TerminalAccountForm(form: form).padding(.vertical, 4)
            HStack(spacing: 14) {
                Text("↩  Continue").font(Theme.mono(14, .semibold)).foregroundStyle(Theme.background)
                    .padding(.horizontal, 16).padding(.vertical, 8).background(Theme.amber)
                    .contentShape(Rectangle()).onTapGesture { model.saveName() }
                TerminalFinishLater()
            }
            Text("you can change all of it later in Settings → Accounts").font(Theme.mono(12.5)).foregroundStyle(Theme.faint)
        }
    }
}

struct TerminalFinishLater: View {
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if model.isAdding { KeyHint("esc", label: model.hub.before(model).map { "finish later · \($0.accountTitle) goes on meanwhile" } ?? "finish later") }
    }
}
