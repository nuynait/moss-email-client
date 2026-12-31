import MossMailCore
import SwiftUI

// Sending with several accounts (DESIGN.md §46): the account in a wide band over an agent's send request, Change Account
// for a new email, and another account's question or countdown over the account on screen.

extension AccountHub {
    /// The accounts an email can go out from.
    var senders: [AppModel] { models.filter { !$0.setupUnfinished && $0.mail.drafts != nil } }

    /// The oldest request of all accounts, one at a time, whichever account is on screen.
    func checkSendRequests() {
        guard stage == .open, current.confirm == nil, !models.contains(where: { $0.confirm?.full == true }) else { return }
        let waiting = models.flatMap { m in m.sendRequests.map { (model: m, draft: $0) } }.sorted { $0.draft.updatedAt < $1.draft.updatedAt }
        guard let first = waiting.first else { return }
        first.model.showSendRequest(first.draft)
        if waiting.count > 1 {
            current.mail.notice = "\(waiting.count - 1) more send request\(waiting.count == 2 ? "" : "s") after this one"
        }
    }

    /// Change Account: the new email moves to `other`, and the same question goes on there.
    func send(from other: AppModel, insteadOf m: AppModel) {
        guard var c = m.confirm, c.canChangeAccount else { return }
        c.picking = nil
        m.confirm = c
        guard other !== m, let mine = m.mail.drafts, let theirs = other.mail.drafts, let email = other.mail.account?.email else { return }
        do {
            let r = try mine.move(c.record.draftId, to: theirs, email: email)
            m.confirm = nil
            m.reloadDrafts()
            other.reloadDrafts()
            other.showSendRequest(r, track: c.track, forward: false)
        } catch {
            current.mail.notice = "still from \(m.accountTitle): \(error)"
            AppLog.shared.write(.error, "send", "\(c.record.draftId) didn't change its account: \(error)")
        }
    }
}

/// One of the hub's accounts, for lists of them.
extension AppModel: Identifiable {}

extension AppModel.SendConfirm {
    /// A reply and a forward belong to the mail they answer, and that is in one account.
    var canChangeAccount: Bool { full && record.kind == .new && record.threadId == nil }
}

extension AppModel {
    var sendRequests: [DraftRecord] {
        (mail.drafts?.list() ?? []).filter { $0.status == .sendRequested && $0.recipientCount > 0 }
    }

    /// `a` on an agent's request for a new email: the accounts it can go out from.
    func pickSendAccount() {
        guard var c = confirm, c.canChangeAccount, hub.senders.count > 1 else { return }
        c.picking = c.picking == nil ? hub.senders.firstIndex { $0 === self } ?? 0 : nil
        confirm = c
    }

    /// Keys while that list is open: `j k` move, `↩` or its number picks, `esc` closes.
    func sendAccountKey(_ chars: String, keyCode: UInt16, isEscape: Bool, isReturn: Bool) -> Bool {
        guard var c = confirm, let row = c.picking else { return false }
        let all = hub.senders
        if let n = Int(chars), all.indices.contains(n - 1) { hub.send(from: all[n - 1], insteadOf: self); return true }
        if isReturn { if all.indices.contains(row) { hub.send(from: all[row], insteadOf: self) }; return true }
        if chars == "j" || keyCode == 125 { c.picking = min(row + 1, all.count - 1) }
        else if chars == "k" || keyCode == 126 { c.picking = max(row - 1, 0) }
        else if isEscape || chars == "a" { c.picking = nil }
        confirm = c
        return true
    }
}

// MARK: Mail look

/// The top of an agent's send request: which account this goes out from, too large to miss.
struct MailSendBand: View {
    let confirm: AppModel.SendConfirm
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var hub: AccountHub

    var body: some View {
        let color = hub.color(of: model)
        HStack(spacing: 15) {
            Text(model.accountLetter).font(.system(size: 24, weight: .bold)).foregroundStyle(color.solid)
                .frame(width: 44, height: 44)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.white))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Sending from \(model.accountTitle)").font(MS.font(21, .bold)).lineLimit(1)
                Text(model.mail.account?.email ?? "").font(MS.font(13.5, .medium)).lineLimit(1).truncationMode(.middle)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            if !confirm.canChangeAccount {
                Label("A \(confirm.record.kind == .forward ? "forward" : "reply") stays in its account", systemImage: "lock.fill")
                    .font(MS.font(12.5, .medium)).fixedSize()
            } else if hub.senders.count > 1 {
                Button(action: model.pickSendAccount) {
                    HStack(spacing: 7) {
                        Text("Change Account").font(MS.font(13, .semibold))
                        Image(systemName: "chevron.down").font(MS.font(9.5, .bold))
                    }
                    .padding(.horizontal, 12).frame(height: 30)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.white.opacity(confirm.picking == nil ? 0.14 : 0.28)))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(.white.opacity(0.5), lineWidth: 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).fixedSize()
                .help("Send it from another account (a)")
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 28).padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.solid)
    }
}

struct MailSendAccountMenu: View {
    let row: Int
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var hub: AccountHub

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(hub.senders.enumerated()), id: \.offset) { i, m in
                Button { hub.send(from: m, insteadOf: model) } label: {
                    HStack(spacing: 11) {
                        AccountTile(letter: m.accountLetter, color: hub.color(of: m), size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 5) {
                                Text(m.accountTitle).font(MS.font(13, .semibold)).foregroundStyle(MS.ink).fixedSize()
                                Text(m.mail.account?.email ?? "").font(MS.font(13)).foregroundStyle(MS.ink3).truncationMode(.middle)
                            }
                            Text(m.mail.account?.description ?? "").font(MS.small).foregroundStyle(MS.muted)
                        }
                        .lineLimit(1)
                        Spacer(minLength: 8)
                        if m === model { Image(systemName: "checkmark").font(MS.font(12, .semibold)).foregroundStyle(MS.accent) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(i == row ? MS.selBg : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
        .frame(width: 430)
        .msFloating(radius: 14)
    }
}

/// Name and address behind a tile: the From line of a draft and of the send question.
struct MailFromAccount: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var hub: AccountHub

    var body: some View {
        HStack(spacing: 7) {
            AccountTile(letter: model.accountLetter, color: hub.color(of: model), size: 18)
            Text(model.accountTitle).font(MS.font(13, .semibold)).foregroundStyle(hub.color(of: model).text).fixedSize()
            Text(model.mail.account?.email ?? "").font(MS.body).foregroundStyle(MS.ink3).lineLimit(1).truncationMode(.middle)
        }
    }
}

/// Another account's question (an agent asks to send, Google asks about an agent's call) over the one on screen. A
/// layer of its own, so the window isn't drawn again for it.
struct MailAskingLayer: View {
    @EnvironmentObject private var hub: AccountHub

    var body: some View {
        ZStack {
            if let m = hub.asking {
                ZStack { MailComposeOverlays(); MailOverlayLayer() }
                    .accountEnvironment(m, hub).id(ObjectIdentifier(m)).transition(.opacity)
            }
        }
        .animation(MS.quick, value: hub.asking.map { ObjectIdentifier($0) })
    }
}

// MARK: Terminal look

struct TerminalAskingLayer: View {
    @EnvironmentObject private var hub: AccountHub
    var body: some View { if let m = hub.asking { TerminalAsking(model: m).accountEnvironment(m, hub) } }
}

private struct TerminalAsking: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ZStack {
            if let c = model.confirm { SendConfirmOverlay(confirm: c) }
            if let v = model.versionsView { VersionsOverlay(state: v) }
            if let a = model.agentAccess.approval { ApprovalOverlay(request: a, waiting: model.agentAccess.waitingCount) }
        }
    }
}

struct TerminalSendBand: View {
    let confirm: AppModel.SendConfirm
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var hub: AccountHub

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 14) {
                Text("SENDING FROM \(model.accountTitle.uppercased())").font(Theme.mono(18, .semibold)).kerning(1).lineLimit(1)
                Text(model.mail.account?.email ?? "").font(Theme.mono(13.5, .medium)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 12)
                if !confirm.canChangeAccount {
                    Text("a \(confirm.record.kind == .forward ? "forward" : "reply") stays in its account").font(Theme.mono(12.5)).fixedSize()
                } else if hub.senders.count > 1 {
                    HStack(spacing: 7) { KeyCap("a"); Text("change account").font(Theme.mono(12.5, .medium)) }.fixedSize()
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 24).frame(height: 52)
            .background(hub.color(of: model).solid)
            if let row = confirm.picking { list(row) }
        }
    }

    private func list(_ row: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(hub.senders.enumerated()), id: \.offset) { i, m in
                HStack(spacing: 10) {
                    Text(i == row ? "›" : " ").foregroundStyle(Theme.amber)
                    Text("\(i + 1)").foregroundStyle(Theme.dimmer)
                    Text(m.accountTitle).font(Theme.mono(13, .semibold)).foregroundStyle(hub.color(of: m).terminal)
                    Text(m.mail.account?.email ?? "").foregroundStyle(Theme.dim)
                    Text(m.mail.account?.description ?? "").foregroundStyle(Theme.dimmer)
                    Spacer(minLength: 8)
                    if m === model { Text("now").foregroundStyle(Theme.dimmer) }
                }
                .lineLimit(1).padding(.horizontal, 24).frame(height: 28)
                .background(i == row ? Theme.panelRaised : .clear).contentShape(Rectangle())
                .onTapGesture { hub.send(from: m, insteadOf: model) }
            }
            HStack(spacing: 14) { KeyHint("j", "k", label: "move"); KeyHint("↩", label: "use this account"); KeyHint("esc", label: "close") }
                .padding(.horizontal, 24).padding(.vertical, 9)
        }
        .font(Theme.mono(13)).background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}
