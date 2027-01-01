import MossMailCore
import SwiftUI

// Sending with several accounts (DESIGN.md §46): the account in a wide band over every question before sending, the account
// list of a new email (its From line, and Change Account in the question), and another account's question or countdown
// over the account on screen.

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

    /// Change Account: the new email moves to `other`, and the same question goes on there. The person's own email takes the
    /// app along to that account; an agent's request comes over whatever is on screen.
    func send(from other: AppModel, insteadOf m: AppModel) {
        guard var c = m.confirm, c.canChangeAccount else { return }
        c.picking = nil
        m.confirm = c
        guard other !== m else { return }
        let id = c.record.draftId, track = c.track
        if let open = m.compose, open.record.draftId == id, !c.full {
            changeAccount(of: open, in: m, to: other) { other.askToSend(id, track: track) }
            return
        }
        guard let r = move(id, from: m, to: other) else { return }
        m.confirm = nil
        if c.full { other.showSendRequest(r, track: track, forward: false); return }
        let tab = m.currentTab
        bring(other) { other.goTab(tab); other.askToSend(id, track: track) }
    }

    private func move(_ id: String, from m: AppModel, to other: AppModel) -> DraftRecord? {
        guard let mine = m.mail.drafts, let theirs = other.mail.drafts, let email = other.mail.account?.email else { return nil }
        do {
            let r = try mine.move(id, to: theirs, email: email)
            m.reloadDrafts()
            other.reloadDrafts()
            return r
        } catch {
            current.mail.notice = "still from \(m.accountTitle): \(error)"
            AppLog.shared.write(.error, "send", "\(id) didn't change its account: \(error)")
            return nil
        }
    }

    /// From: the open new email moves to `other` with everything in it and stays open, so the app goes along to that
    /// account, on the same tab. The account it was in is as if the draft had been closed.
    func changeAccount(of c: ComposeModel, in m: AppModel, to other: AppModel, then: (() -> Void)? = nil) {
        guard other !== m, c.canChangeAccount else { return }
        let fresh = c.untouchedFresh, id = c.record.draftId, start = c.cursorNow
        Task {
            guard await c.save() else { return }
            // A draft open over there is kept as it is there; one page has room for one.
            if let open = other.compose { _ = await other.leave(open); if other.compose === open { other.compose = nil } }
            guard move(id, from: m, to: other) != nil else { return }
            m.confirm = nil
            // The old page lets go of the keyboard before it leaves; SwiftUI would take it from the new one otherwise.
            c.find.text?.window?.makeFirstResponder(nil)
            c.close()
            if m.compose === c { m.compose = nil }
            // In All Accounts one stays there, and closing it goes back to the email it was begun over.
            let back = inAll ? all.draftBack : nil
            all.draftBack = nil
            m.backFromDraft()
            let tab = m.currentTab
            bring(other) { [self] in
                other.goTab(tab)
                other.openDraft(id, fresh: fresh)
                all.draftBack = back
                other.compose?.start = start
                then?()
            }
        }
    }
}

/// One of the hub's accounts, for lists of them.
extension AppModel: Identifiable {}

extension AppModel.SendConfirm {
    var canChangeAccount: Bool { record.staysInAccount == nil }
}

extension DraftRecord {
    /// A reply and a forward belong to the mail they answer, and that is in one account. nil: any account can send it.
    var staysInAccount: String? {
        if kind == .new, threadId == nil { return nil }
        return "a \(kind == .forward ? "forward" : kind == .reply ? "reply" : "topic's email") stays in its account"
    }
}

extension ComposeModel {
    var canChangeAccount: Bool { record.staysInAccount == nil }

    /// Where the cursor is, for the same draft on a page of its own a moment later.
    var cursorNow: Start {
        if let before { return before }
        if let field { return .field(field) }
        guard let t = find.text, t.window?.firstResponder === t else { return .nowhere }
        return .text(t.selectedRange())
    }
}

extension AppModel {
    var sendRequests: [DraftRecord] {
        (mail.drafts?.list() ?? []).filter { $0.status == .sendRequested && $0.recipientCount > 0 }
    }

    /// `a` in a draft outside its text, or a click on From: the accounts the new email can go out from.
    func pickDraftAccount() {
        guard let c = compose, hub.senders.count > 1 else { return }
        if c.picking != nil { closeDraftAccounts(c); return }
        if let why = c.record.staysInAccount { mail.notice = why; return }
        // The keys are the list's while it is open; the cursor comes back after it.
        c.before = c.cursorNow
        c.field = nil
        c.find.text?.window?.makeFirstResponder(nil)
        c.picking = hub.senders.firstIndex { $0 === self } ?? 0
    }

    func closeDraftAccounts(_ c: ComposeModel) {
        c.picking = nil
        switch c.before {
        case .text: c.focusText?()
        case .field(let f): c.field = f
        default: break
        }
        c.before = nil
    }

    func sendDraft(from other: AppModel) {
        guard let c = compose else { return }
        if other === self { closeDraftAccounts(c); return }
        let start = c.cursorNow
        c.picking = nil
        c.before = start
        hub.changeAccount(of: c, in: self, to: other)
    }

    func draftAccountKey(_ c: ComposeModel, _ chars: String, keyCode: UInt16, isEscape: Bool, isReturn: Bool) {
        switch AccountPick.key(chars, keyCode: keyCode, isEscape: isEscape, isReturn: isReturn, row: c.picking ?? 0, of: hub.senders.count) {
        case .move(let row): c.picking = row
        case .use(let i): sendDraft(from: hub.senders[i])
        case .close: closeDraftAccounts(c)
        case .none: break
        }
    }

    /// `a` in the question before sending a new email: the same list.
    func pickSendAccount() {
        guard var c = confirm, hub.senders.count > 1 else { return }
        if let why = c.record.staysInAccount { hub.current.mail.notice = why; return }
        c.picking = c.picking == nil ? hub.senders.firstIndex { $0 === self } ?? 0 : nil
        confirm = c
    }

    func sendAccountKey(_ chars: String, keyCode: UInt16, isEscape: Bool, isReturn: Bool) -> Bool {
        guard var c = confirm, let row = c.picking else { return false }
        switch AccountPick.key(chars, keyCode: keyCode, isEscape: isEscape, isReturn: isReturn, row: row, of: hub.senders.count) {
        case .move(let row): c.picking = row; confirm = c
        case .use(let i): hub.send(from: hub.senders[i], insteadOf: self)
        case .close: c.picking = nil; confirm = c
        case .none: break
        }
        return true
    }
}

/// The keys of the account list: `j k` move, `↩` or a number picks, `esc` or `a` closes.
enum AccountPick {
    case move(Int), use(Int), close, none

    static func key(_ chars: String, keyCode: UInt16, isEscape: Bool, isReturn: Bool, row: Int, of count: Int) -> AccountPick {
        if let n = Int(chars), (1...count).contains(n) { return .use(n - 1) }
        if isReturn { return .use(min(row, count - 1)) }
        if chars == "j" || keyCode == 125 { return .move(min(row + 1, count - 1)) }
        if chars == "k" || keyCode == 126 { return .move(max(row - 1, 0)) }
        return isEscape || chars == "a" ? .close : .none
    }
}

// MARK: Mail look

/// The top of every question before sending: which account this goes out from, too large to miss.
struct MailSendBand: View {
    let confirm: AppModel.SendConfirm
    var margin: CGFloat = 28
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
            if let why = confirm.record.staysInAccount {
                Label(why.capitalizedFirst, systemImage: "lock.fill").font(MS.font(12.5, .medium)).fixedSize()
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
        .padding(.horizontal, margin).padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.solid)
    }
}

/// The accounts a new email can go out from: under its From line and under Change Account.
struct MailAccountList: View {
    let row: Int
    let use: (AppModel) -> Void
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var hub: AccountHub

    var body: some View {
        VStack(spacing: 2) {
            ForEach(Array(hub.senders.enumerated()), id: \.offset) { i, m in
                Button { use(m) } label: {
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
                        if i < 9 { Kbd("\(i + 1)") }
                        Image(systemName: "checkmark").font(MS.font(12, .semibold)).foregroundStyle(MS.accent).opacity(m === model ? 1 : 0)
                            .accessibilityHidden(m !== model)
                    }
                    .padding(.horizontal, 10).padding(.vertical, 8)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(i == row ? MS.selBg : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(6)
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
                if let why = confirm.record.staysInAccount {
                    Text(why).font(Theme.mono(12.5)).fixedSize()
                } else if hub.senders.count > 1 {
                    HStack(spacing: 7) { KeyCap("a"); Text("change account").font(Theme.mono(12.5, .medium)) }.fixedSize()
                }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 24).frame(height: 52)
            .background(hub.color(of: model).solid)
            if let row = confirm.picking { TerminalAccountList(row: row) { hub.send(from: $0, insteadOf: model) } }
        }
    }
}

struct TerminalAccountList: View {
    let row: Int
    let use: (AppModel) -> Void
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var hub: AccountHub

    var body: some View {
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
                .onTapGesture { use(m) }
            }
            HStack(spacing: 14) { KeyHint("j", "k", label: "move"); KeyHint("↩", label: "use this account"); KeyHint("esc", label: "close") }
                .padding(.horizontal, 24).padding(.vertical, 9)
        }
        .font(Theme.mono(13)).background(Theme.panel)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    }
}
