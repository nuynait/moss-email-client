import MossMailCore
import SwiftUI

// Signing out (DESIGN.md §43.9), in both looks: keep the mail on this Mac, or delete it. The dialog lists what exists
// only here. Gmail is never touched, and the Google client files stay for the next sign-in.

/// The open dialog.
struct SignOutAsk: Equatable {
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
        guard !send.isHolding else { mail.notice = "an email is about to be sent · undo it or wait a moment, then sign out"; return }
        signOutAsk = SignOutAsk(email: a.email)
        let folder = mail.dataFolder, id = a.id
        Task {
            // Thousands of small files: counted off the main thread.
            let local = await Task.detached(priority: .userInitiated) { folder.localOnly(accountId: id) }.value
            signOutAsk?.local = local
        }
    }

    /// Every key while the dialog is open. `k` keep, `d` delete, `↩` signs out, `esc` stays signed in.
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
        if mail.previewOnly, !UserDefaults.standard.bool(forKey: "testSignOut") { signOutAsk = nil; mail.notice = "preview: nothing signed out"; return }
        signOutAsk?.busy = true
        signOutAsk?.error = nil
        Task {
            // The open draft is saved first, as leaving it does.
            await closeDraft(returning: false)
            goTab(1)
            let mine = mail.sessions.sessions.filter { $0.accountId == account.id }
            for s in mine { if ask.deletes { mail.sessions.delete(s) } else if mail.sessions.isLive(s) { mail.sessions.stop(s) } }
            // The agents' sign-in goes too, and with it their way in through the app.
            agentAccess.signOut()
            do {
                try await mail.signOut(deleteMail: ask.deletes)
                signOutAsk = nil
                agentStep = false
                toolsStep = false
                MailSettingsWindow.close()
                mail.notice = ask.deletes ? "signed out · the mail on this Mac is deleted, Gmail still has it" : "signed out · the mail on this Mac is kept"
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
            Text("Sign out of \(ask.email)?").font(MS.title).foregroundStyle(MS.ink).lineLimit(1).truncationMode(.middle)
            Text("Your Gmail account doesn't change. Agents are signed out too.")
                .font(MS.body).foregroundStyle(MS.muted).padding(.top, 3)
            VStack(spacing: 10) {
                option(false, "k", "Keep the mail on this Mac", "Sign in again and everything is where you left it.")
                option(true, "d", "Delete the mail on this Mac", "Gmail keeps all your mail. What is listed here exists only on this Mac.")
            }
            .padding(.top, 16)
            if let e = ask.error { MailErrorLine(text: e).padding(.top, 12) }
            HStack(spacing: 8) {
                Spacer()
                MButton("Cancel", small: false, help: "Stay signed in (esc)", key: "esc") { model.signOutAsk = nil }.disabled(ask.busy)
                if ask.busy {
                    MailWaitingButton(title: ask.deletes ? "Deleting…" : "Signing out…")
                } else {
                    MButton(ask.deletes ? "Sign Out and Delete" : "Sign Out", kind: ask.deletes ? .danger : .primary, small: false,
                            help: ask.deletes ? "Sign out and delete the mail on this Mac (↩)" : "Sign out (↩)", key: "↩") { model.signOutNow() }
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
                    if deletes, on { onlyHere.padding(.top, 6) }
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

    @ViewBuilder private var onlyHere: some View {
        if let l = ask.local {
            if l.lines.isEmpty {
                Text("There is nothing that only this Mac has.").font(MS.small).foregroundStyle(MS.ink3)
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(l.lines, id: \.self) { line in
                        HStack(spacing: 7) {
                            Image(systemName: "minus.circle").foregroundStyle(MS.danger)
                            Text(line).foregroundStyle(MS.ink2)
                        }
                        .font(MS.small)
                    }
                }
            }
        } else {
            HStack(spacing: 7) { MSSpinner(); Text("Looking at what only this Mac has…").font(MS.small).foregroundStyle(MS.muted) }
        }
    }
}

// MARK: Terminal look

struct SignOutOverlay: View {
    let ask: SignOutAsk

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                Text("SIGN OUT?").font(Theme.mono(15, .semibold)).foregroundStyle(ask.deletes ? Theme.red : Theme.amber).kerning(1)
                Text(ask.email).font(Theme.mono(14)).foregroundStyle(Theme.bright)
                Text("Your Gmail account doesn't change. Agents are signed out too.").font(Theme.mono(13)).foregroundStyle(Theme.dim)
                option(false, "k", "keep the mail on this Mac", "sign in again and everything is where you left it")
                option(true, "d", "delete the mail on this Mac", "Gmail keeps all your mail")
                if ask.deletes {
                    VStack(alignment: .leading, spacing: 4) {
                        if let l = ask.local {
                            Text(l.lines.isEmpty ? "nothing exists only here" : "ONLY ON THIS MAC, GONE WITH IT").font(Theme.mono(11.5)).foregroundStyle(Theme.faint)
                            ForEach(l.lines, id: \.self) { Text("· " + $0).foregroundStyle(Theme.redSoft) }
                        } else {
                            HStack(spacing: 8) { Spinner(); Text("looking at what only this Mac has…").foregroundStyle(Theme.dim) }
                        }
                    }
                    .font(Theme.mono(13)).padding(.leading, 26)
                }
                if let e = ask.error { Text(e).font(Theme.mono(13)).foregroundStyle(Theme.red) }
                if ask.busy {
                    HStack(spacing: 8) { Spinner(); Text(ask.deletes ? "deleting…" : "signing out…").font(Theme.mono(13)).foregroundStyle(Theme.dim) }
                } else {
                    HStack(spacing: 14) {
                        KeyHint("↩", label: ask.deletes ? "sign out and delete" : "sign out")
                        KeyHint("esc", label: "stay signed in")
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
