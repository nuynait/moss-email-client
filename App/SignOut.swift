import MossMailCore
import SwiftUI

// Removing an account (DESIGN.md §46), in both looks: keep its mail on this Mac, or delete it. The dialog lists what
// exists only here. Gmail is never touched.

/// The open dialog.
struct SignOutAsk: Equatable {
    let id: String
    let name: String
    let email: String
    /// What only this Mac has; nil while it is counted.
    var local: LocalOnly?
    var deletes = false
    var busy = false
    var error: String?
}

extension AppModel {
    func askSignOut() {
        guard signOutAsk == nil, let a = mail.account else { return }
        guard !send.isHolding else { mail.notice = "an email is about to be sent · undo it or wait a moment, then remove the account"; return }
        signOutAsk = SignOutAsk(id: a.id, name: a.title, email: a.email)
        hub.countSize(a.id)
        let folder = mail.dataFolder, id = a.id
        Task {
            // Thousands of small files: counted off the main thread.
            let local = await Task.detached(priority: .userInitiated) { folder.localOnly(accountId: id) }.value
            signOutAsk?.local = local
        }
    }

    /// Every key while the dialog is open. `k` keep, `d` delete, `↩` removes the account, `esc` leaves it.
    func handleSignOut(chars: String, isEscape: Bool, isReturn: Bool) {
        guard let ask = signOutAsk, !ask.busy else { return }
        if isEscape { signOutAsk = nil } else if isReturn { signOutNow() } else {
            switch chars {
            case "k": signOutAsk?.deletes = false
            case "d": signOutAsk?.deletes = true
            case "j", "\u{F700}", "\u{F701}": signOutAsk?.deletes.toggle()
            default: break
            }
        }
    }

    func signOutNow() {
        guard let ask = signOutAsk, !ask.busy, let account = mail.account else { return }
        // `-testSignOut YES`: a copy made for the test is really signed out.
        if mail.previewOnly, !UserDefaults.standard.bool(forKey: "testSignOut") { signOutAsk = nil; mail.notice = "preview: nothing removed"; return }
        signOutAsk?.busy = true
        signOutAsk?.error = nil
        Task {
            // The open draft is saved first, as leaving it does.
            await closeDraft(returning: false)
            closeSettings()
            goTab(1)
            let mine = mail.sessions.sessions.filter { $0.accountId == account.id }
            for s in mine { if ask.deletes { mail.sessions.delete(s) } else if mail.sessions.isLive(s) { mail.sessions.stop(s) } }
            // The agents' sign-in goes too, and with it their way in through the app.
            agentAccess.signOut()
            do {
                try await mail.remove(deleteMail: ask.deletes)
                signOutAsk = nil
                agentStep = false
                toolsStep = false
                hub.wasRemoved(self)
                if ask.deletes { hub.sizes[ask.id] = nil }
                hub.current.mail.notice = "\(ask.name) is removed · its mail on this Mac is \(ask.deletes ? "deleted, Gmail still has it" : "kept")"
            } catch {
                AppLog.shared.write(.error, "account", "deleting the mail on this Mac failed: \(error)")
                signOutAsk?.busy = false
                signOutAsk?.error = "Not everything could be deleted: \(error)"
            }
        }
    }
}

// MARK: Mail look

/// Over the Settings window's Accounts pane.
struct MailSignOutSheet: View {
    @EnvironmentObject private var model: AppModel
    let ask: SignOutAsk

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                AccountTile(letter: model.accountLetter, color: model.hub.color(of: model), size: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Remove \(ask.name) from MOSS Mail?").font(MS.title).foregroundStyle(MS.ink).lineLimit(1).truncationMode(.middle)
                    Text("\(ask.email) · nothing changes in Gmail").font(MS.body).foregroundStyle(MS.muted).lineLimit(1).truncationMode(.middle)
                }
            }
            VStack(spacing: 10) {
                option(false, "k", "Keep its mail on this Mac", "\(model.hub.size(ask.id)). Add the account again and everything is back.")
                option(true, "d", "Delete its mail from this Mac", "Gmail still has your mail. What is listed here exists only on this Mac, and is gone for good.")
            }
            .padding(.top, 16)
            Text(model.hub.several ? "It leaves the switcher, and agents no longer see it." : "Agents no longer see it. The setup starts again for another account.")
                .font(MS.small).foregroundStyle(MS.ink3).padding(.top, 14)
            if let e = ask.error { MailErrorLine(text: e).padding(.top, 12) }
            HStack(spacing: 8) {
                Spacer()
                MButton("Cancel", small: false, help: "Leave it (esc)", key: "esc") { model.signOutAsk = nil }.disabled(ask.busy)
                if ask.busy {
                    MailWaitingButton(title: ask.deletes ? "Deleting…" : "Removing…")
                } else {
                    MButton(ask.deletes ? "Remove and Delete Mail" : "Remove Account", kind: ask.deletes ? .danger : .primary, small: false,
                            help: ask.deletes ? "Remove it and delete its mail from this Mac (↩)" : "Remove it (↩)", key: "↩") { model.signOutNow() }
                }
            }
            .padding(.top, 18)
        }
        .padding(EdgeInsets(top: 22, leading: 24, bottom: 20, trailing: 24))
        .animation(MS.spring, value: ask.deletes)
        .animation(MS.spring, value: ask.local)
    }

    private func option(_ deletes: Bool, _ key: String, _ title: String, _ sub: String) -> some View {
        let on = ask.deletes == deletes
        return Button { model.signOutAsk?.deletes = deletes } label: {
            HStack(alignment: .top, spacing: 11) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").font(MS.font(15, .medium))
                    .foregroundStyle(on ? (deletes ? MS.danger : MS.accent) : MS.faint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(MS.font(13, .semibold)).foregroundStyle(MS.ink)
                    Text(sub).font(MS.small).foregroundStyle(MS.ink3).fixedSize(horizontal: false, vertical: true)
                    if deletes, on { OnlyHereLines(local: ask.local).padding(.top, 6) }
                }
                Spacer(minLength: 0)
                Kbd(key)
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(on ? (deletes ? MS.dangerBg : MS.selBg) : MS.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(on ? (deletes ? MS.danger : MS.accent) : MS.line, lineWidth: on ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(ask.busy)
    }
}

// MARK: Terminal look

struct SignOutOverlay: View {
    @EnvironmentObject private var model: AppModel
    let ask: SignOutAsk

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                Text("REMOVE \(ask.name.uppercased())?").font(Theme.mono(15, .semibold)).foregroundStyle(ask.deletes ? Theme.red : Theme.amber).kerning(1)
                Text(ask.email).font(Theme.mono(14)).foregroundStyle(Theme.bright)
                Text("nothing changes in Gmail · agents no longer see it").font(Theme.mono(13)).foregroundStyle(Theme.dim)
                option(false, "k", "keep its mail on this Mac", "\(model.hub.size(ask.id)) · add it again and all is back")
                option(true, "d", "delete its mail from this Mac", "Gmail still has your mail")
                if ask.deletes { TerminalOnlyHere(local: ask.local).padding(.leading, 26) }
                if let e = ask.error { Text(e).font(Theme.mono(13)).foregroundStyle(Theme.red) }
                if ask.busy {
                    HStack(spacing: 8) { Spinner(); Text(ask.deletes ? "deleting…" : "removing…").font(Theme.mono(13)).foregroundStyle(Theme.dim) }
                } else {
                    HStack(spacing: 14) {
                        KeyHint("↩", label: ask.deletes ? "remove and delete" : "remove")
                        KeyHint("esc", label: "leave it")
                    }
                }
            }
            .padding(24).frame(width: 620, alignment: .leading)
            .background(Color(hex: 0x11120D))
            .overlay(Rectangle().stroke(ask.deletes ? Theme.red : Theme.amber, lineWidth: 1))
        }
    }

    private func option(_ deletes: Bool, _ key: String, _ title: String, _ sub: String) -> some View {
        let on = ask.deletes == deletes
        return HStack(spacing: 10) {
            KeyCap(key)
            Text(on ? "(•)" : "( )").foregroundStyle(on ? (deletes ? Theme.red : Theme.amber) : Theme.faint)
            Text(title).foregroundStyle(on ? Theme.bright : Theme.dim)
            Text(sub).foregroundStyle(Theme.dimmer)
        }
        .font(Theme.mono(13)).lineLimit(1)
    }
}
