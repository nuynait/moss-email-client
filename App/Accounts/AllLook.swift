import Combine
import MossMailCore
import SwiftUI

// What All Accounts adds to the pages (DESIGN.md §46): whose email a row is, one status and one count for all accounts.

/// Whose email it is: the account's tile and its name in its colour.
struct AccountTag: View {
    let name: String
    let letter: String
    let color: AccountColor
    var size: CGFloat = 16

    init(_ m: AppModel, size: CGFloat = 16) {
        name = m.accountTitle
        letter = m.accountLetter
        color = m.hub.color(of: m)
        self.size = size
    }

    var body: some View {
        HStack(spacing: 5) {
            AccountTile(letter: letter, color: color, size: size)
            Text(name).font(MS.font(12, .semibold)).foregroundStyle(color.text).lineLimit(1).truncationMode(.tail)
        }
        .accessibilityElement().accessibilityLabel("Account: \(name)")
    }
}

/// The same in the Terminal look: the name in its colour.
struct TerminalAccountName: View {
    let name: String
    let color: AccountColor

    init(_ m: AppModel) {
        name = m.accountTitle
        color = m.hub.color(of: m)
    }

    var body: some View { Text(name).foregroundStyle(color.terminal).lineLimit(1).truncationMode(.tail) }
}

/// All Accounts: up to three tiles, one behind the other.
struct AccountStack: View {
    let colors: [AccountColor]
    var size: CGFloat = 22
    let ground: Color

    var body: some View {
        let shown = Array(colors.prefix(3)), n = CGFloat(max(1, shown.count - 1))
        let step = size * (shown.count > 2 ? 0.17 : 0.27), tile = size - step * n
        ZStack(alignment: .topLeading) {
            ForEach(Array(shown.enumerated()), id: \.offset) { i, c in
                RoundedRectangle(cornerRadius: tile * 0.28, style: .continuous).fill(c.solid)
                    .frame(width: tile, height: tile)
                    .background(RoundedRectangle(cornerRadius: tile * 0.34, style: .continuous).fill(ground).padding(-1.5))
                    .offset(x: step * CGFloat(i), y: step * CGFloat(i))
            }
        }
        .frame(width: size, height: size, alignment: .topLeading)
        .accessibilityHidden(true)
    }
}

/// Whose session it is. One that was started in All Accounts is for all of them.
struct SessionAccountTag: View {
    let model: AppModel
    let record: AgentSessionRecord

    init(_ model: AppModel, _ record: AgentSessionRecord) {
        self.model = model
        self.record = record
    }

    private var isForAll: Bool { record.accountId == AgentSessionRecord.everyAccount }

    var body: some View {
        if isForAll {
            HStack(spacing: 5) {
                AccountStack(colors: model.hub.all.models.map(model.hub.color), size: 16, ground: MS.listBg)
                Text(model.hub.allTitle).font(MS.font(12, .semibold)).foregroundStyle(MS.ink3)
            }
        } else { AccountTag(model) }
    }

    @ViewBuilder var terminal: some View {
        if isForAll { Text("all accounts").foregroundStyle(Theme.text) } else { TerminalAccountName(model) }
    }
}

/// The line under an open email's title in All Accounts: which account it is in.
struct AccountOfPage: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if hub.inAll {
            HStack(spacing: 7) {
                AccountTag(model, size: 18).font(MS.body).fixedSize()
                Text(model.mail.account?.email ?? "").foregroundStyle(MS.muted).lineLimit(1)
                Rectangle().fill(MS.line2).frame(width: 1, height: 14).padding(.horizontal, 4)
            }
            .layoutPriority(1)
        }
    }
}

struct TerminalAccountOfPage: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if hub.inAll {
            TerminalAccountName(model).fixedSize()
            Text(model.mail.account?.email ?? "").foregroundStyle(Theme.dim).lineLimit(1).fixedSize()
            Text("│").foregroundStyle(Theme.separator)
        }
    }
}

/// How fetching goes in one account.
struct FetchState {
    var text: String
    var color: Color
    var detail: String
    /// The higher, the more it matters. 0: all is well.
    var weight = 0
}

extension MailController {
    func fetchState(now: Date, library: Bool) -> FetchState {
        guard library else { return FetchState(text: "Paused", color: MS.danger, detail: "Your library isn't available, so nothing is fetched", weight: 9) }
        switch accountState {
        case .ready: break
        case .signingIn: return FetchState(text: "Signing in…", color: MS.warn, detail: "Waiting for Google", weight: 3)
        case .filtersStep: return FetchState(text: "Signed in", color: MS.ok, detail: "The first download starts after this step", weight: 1)
        default: return FetchState(text: "Not signed in", color: MS.faint, detail: "Sign in to fetch mail", weight: 3)
        }
        if signInEnded {
            return FetchState(text: "Signed out by Google", color: MS.danger, detail: "Google ended the sign-in · click to sign in again (⌘R)", weight: 7)
        }
        if isStalled, let since = stalledSince {
            return FetchState(text: "Not updated for \(Format.span(now.timeIntervalSince(since)))", color: MS.danger, detail: stallCause, weight: 6)
        }
        if let until = budget.pausedUntil, until > now {
            return FetchState(text: "Gmail busy · retry in \(Format.countdown(until.timeIntervalSince(now)))", color: MS.warn, detail: "Gmail asked the app to slow down", weight: 5)
        }
        if fetching { return FetchState(text: "Updating…", color: MS.dot, detail: "Fetching new mail", weight: 2) }
        if let e = progress.lastError { return FetchState(text: "Last update failed", color: MS.danger, detail: e, weight: 4) }
        guard let last = lastFetchAt else { return FetchState(text: "Updating…", color: MS.dot, detail: "First fetch", weight: 2) }
        let ago = now.timeIntervalSince(last)
        return FetchState(text: ago < 60 ? "Updated just now" : "Updated \(Format.span(ago)) ago", color: MS.dot,
                          detail: "Last fetch \(Format.clock(last)) · click to fetch now (⌘R)")
    }
}

extension AppModel {
    /// The status in the title bar. In All Accounts: the one that needs a look, by its name, or how old the oldest news is.
    func fetchState(now: Date) -> FetchState {
        let (m, named) = fetchFocus(now: now)
        var s = m.mail.fetchState(now: now, library: dataFolder.state.isReady)
        if named { s.text = "\(m.accountTitle): \(s.text.lowercasedFirst)" }
        return s
    }

    /// The account the status is about. `named`: the others are in another state (with no network, or while all fetch, it is
    /// about all of them).
    func fetchFocus(now: Date) -> (AppModel, named: Bool) {
        guard hub.inAll, dataFolder.state.isReady else { return (self, false) }
        let states = hub.shown.map { ($0, $0.mail.fetchState(now: now, library: true).weight) }
        guard let (m, weight) = states.max(by: { $0.1 < $1.1 }) else { return (self, false) }
        guard weight > 0 else {
            return (states.min { ($0.0.mail.lastFetchAt ?? .distantPast) < ($1.0.mail.lastFetchAt ?? .distantPast) }?.0 ?? m, false)
        }
        return (m, weight > 2 && states.contains { $0.1 != weight })
    }

    /// The accounts with a line under the title bar: each one that Google signed out, and one for all that get no mail.
    var banners: [AppModel] {
        let bad = hub.shown.filter { $0.mail.accountState == .ready && $0.mail.showsBanner }
        return bad.filter(\.mail.signInEnded) + bad.filter { !$0.mail.signInEnded }.prefix(1)
    }

    /// The account's name on its line; nil when the line is about all of them.
    var bannerName: String? {
        guard hub.inAll else { return nil }
        if mail.signInEnded { return accountTitle }
        return hub.shown.contains { !$0.mail.isStalled && !$0.mail.signInEnded } ? accountTitle : nil
    }

    func hideBanner() {
        for m in mail.signInEnded ? [self] : hub.shown.filter({ !$0.mail.signInEnded && $0.mail.showsBanner }) { m.mail.bannerHidden = true }
    }

    /// The short message at the bottom of the window.
    var shownNotice: String? { hub.inAll ? hub.all.notice : mail.notice }

    func clearNotice(_ text: String? = nil) {
        guard text == nil || shownNotice == text else { return }
        if hub.inAll { hub.all.notice = nil } else { mail.notice = nil }
    }

    /// The number on a tab: all accounts together.
    func tabCount(_ n: Int) -> Int {
        hub.shown.reduce(0) { $0 + $1.ownCount(n) }
    }

    private func ownCount(_ n: Int) -> Int {
        switch n {
        case 1: return mail.inboxTopics
        case 2: return tracking.openCount
        case 3: return tracking.followUpCount
        case 4: return draftList.count
        case 7: return mail.sessions.sessions.count { mail.sessions.isLive($0) }
        default: return 0
        }
    }

    /// A menu or a button is about a row of this account, which may not be the one under the cursor.
    func onRow(_ id: String, _ go: @escaping () -> Void) {
        guard hub.inAll, self !== hub.current else { mail.selectedId = id; go(); return }
        hub.bring(self) { [self] in
            hub.all.put(id: rowKey(id))
            hub.all.settle()
            go()
        }
    }
}
