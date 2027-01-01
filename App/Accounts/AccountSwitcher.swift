import MossMailCore
import SwiftUI

// The switcher in the title bar (DESIGN.md §46): the account on screen, how many emails wait in the others, and a menu
// with all of them. ⌘1…⌘9 and ⌘⇧[ ⌘⇧] do the same without it.

extension AccountHub {
    /// With one account it holds only Add Account; without that row there is no switcher until there is a second one.
    var showsSwitcher: Bool { stage == .open && (several || offersAdd) }

    var offersAdd: Bool { UserDefaults.standard.object(forKey: Keys.addInSwitcher) as? Bool ?? true }

    func setOffersAdd(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Keys.addInSwitcher)
        objectWillChange.send()
    }

    /// Tracked emails in the accounts that aren't on screen.
    var waitingElsewhere: Int { inAll ? 0 : models.reduce(0) { $0 + ($1 === current ? 0 : $1.attention) } }

    enum SwitcherRow: Equatable { case all, account(Int), search, settings, add }

    /// The row the menu opens on: what is on screen.
    var switcherStart: Int {
        let at = inAll ? .all : SwitcherRow.account(models.firstIndex { $0 === current } ?? 0)
        return switcherRows.firstIndex(of: at) ?? 0
    }

    var allTitle: String { "All Accounts" }
    var allLine: String { "The mail of \(all.models.count) accounts in one list" }

    var switcherRows: [SwitcherRow] {
        (all.isPossible ? [.all] : []) + models.indices.map { .account($0) } + (several ? [.search] : []) + [.settings] + (offersAdd ? [.add] : [])
    }

    func pick(_ row: SwitcherRow) {
        switcher = nil
        switch row {
        case .all: showAll()
        case .account(let i): if models.indices.contains(i) { show(models[i]) }
        case .search: openGlobalSearch()
        case .settings: current.openSettings(); (look.isMail ? MailSettingsWindow.shown ?? current : current).settingsTab = .accounts
        case .add: add()
        }
    }

    /// While the menu is open it has the keyboard.
    func switcherKey(_ e: NSEvent) -> Bool {
        guard let at = switcher else { return false }
        let rows = switcherRows, chars = e.charactersIgnoringModifiers ?? ""
        switch e.keyCode {
        case 53: switcher = nil
        case 36, 76: if rows.indices.contains(at) { pick(rows[at]) }
        case 125: switcher = min(rows.count - 1, at + 1)
        case 126: switcher = max(0, at - 1)
        default:
            if chars == "j" { switcher = min(rows.count - 1, at + 1) } else if chars == "k" { switcher = max(0, at - 1) }
            else if chars == "0", rows.contains(.all) { pick(.all) }
            else if let n = Int(chars), models.indices.contains(n - 1) { pick(.account(n - 1)) }
        }
        return true
    }
}

extension AppModel {
    /// Signed in, but the setup was left before its end.
    var setupUnfinished: Bool {
        if accountId == nil { return true }
        if case .filtersStep = mail.accountState { return true }
        return mail.account.map { !$0.isNamed } ?? false
    }

    var accountTitle: String { mail.account?.title ?? "New account" }
    var accountLetter: String { mail.account == nil ? "+" : String(accountTitle.prefix(1)).uppercased() }

    /// What a row says under the name: the address, or what is wrong.
    var accountLine: (text: String, bad: Bool) {
        if mail.signInEnded { return ("Google ended the sign-in", true) }
        if setupUnfinished { return ("Setup isn't finished", false) }
        return (mail.account?.email ?? "", false)
    }
}

// MARK: Mail look

struct MailAccountSwitcher: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel
    @State private var hover = false

    var body: some View {
        if hub.showsSwitcher {
            Button { hub.switcher = hub.switcher == nil ? hub.switcherStart : nil } label: {
                HStack(spacing: 7) {
                    if hub.inAll { AccountStack(colors: hub.all.models.map(hub.color), ground: MS.titleBg) }
                    else { AccountTile(letter: model.accountLetter, color: hub.color(of: model)) }
                    Text(hub.inAll ? hub.allTitle : model.accountTitle).font(MS.font(13, .semibold)).foregroundStyle(MS.ink).lineLimit(1).frame(maxWidth: 150).fixedSize()
                    Image(systemName: "chevron.down").font(MS.font(9, .bold)).foregroundStyle(MS.muted)
                    if hub.waitingElsewhere > 0 { AccountCount(n: hub.waitingElsewhere) }
                }
                .padding(.leading, 5).padding(.trailing, 8).frame(height: 32)
                .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(hover || hub.switcher != nil ? MS.hover : .clear))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).onHover { hover = $0 }
            .help(hub.several ? "Your accounts (\(hub.all.isPossible ? "⌘0" : "⌘1") … ⌘\(min(9, hub.models.count)))" : "Add another account")
            .accessibilityLabel("Account: \(hub.inAll ? hub.allTitle : model.accountTitle)")
            .background(GeometryReader { g in Color.clear.preference(key: SwitcherPlace.self, value: g.frame(in: .named("mailWindow")).minX) })
        }
    }
}

struct SwitcherPlace: PreferenceKey {
    static let defaultValue: CGFloat = 80
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// How many tracked emails wait: a new response, or a reply owed.
struct AccountCount: View {
    let n: Int
    var body: some View {
        Text(n > 99 ? "99+" : "\(n)").font(MS.font(11, .bold)).foregroundStyle(MS.orange)
            .padding(.horizontal, 6).frame(minWidth: 19, minHeight: 18).background(Capsule().fill(MS.orangeBg))
            .help("\(n) tracked email\(n == 1 ? "" : "s") with a new response or a reply owed")
    }
}

/// The open menu. A layer of its own: the window isn't drawn again when it opens or its cursor moves.
struct MailAccountMenuLayer: View {
    @EnvironmentObject private var hub: AccountHub
    let x: CGFloat

    var body: some View {
        if hub.switcher != nil {
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle()).onTapGesture { hub.switcher = nil }
                MailAccountMenu().offset(x: x, y: mailTitleBarHeight - 6)
            }
        }
    }
}

struct MailAccountMenu: View {
    @EnvironmentObject private var hub: AccountHub

    var body: some View {
        let rows = hub.switcherRows
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                switch r {
                case .all: allAccounts(at: i); MailMenuSeparator()
                case .account(let n): if hub.models.indices.contains(n) { account(hub.models[n], n, at: i) }
                case .search: MailMenuSeparator(); action("Search All Accounts", icon: "globe", key: "⌘⇧F", at: i, r)
                case .settings: if !hub.several { MailMenuSeparator() }; action("Account Settings…", icon: "gearshape", at: i, r)
                case .add: MailMenuSeparator(); action("Add Account…", icon: "plus", at: i, r)
                }
            }
        }
        .padding(6).frame(width: 346).background(MS.popBg)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous)).msFloating(radius: 12)
    }

    private func back(_ i: Int) -> some View {
        RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hub.switcher == i ? MS.selBg : .clear)
    }

    private func allAccounts(at i: Int) -> some View {
        HStack(spacing: 10) {
            AccountStack(colors: hub.all.models.map(hub.color), size: 30, ground: hub.switcher == i ? MS.selBg : MS.popBg)
            VStack(alignment: .leading, spacing: 1) {
                Text(hub.allTitle).font(MS.font(13, .semibold)).lineLimit(1)
                Text(hub.allLine).font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
            }
            Spacer(minLength: 6)
            Kbd("⌘0")
            Image(systemName: "checkmark").font(MS.font(11, .bold)).foregroundStyle(MS.accent).opacity(hub.inAll ? 1 : 0).frame(width: 14)
        }
        .padding(.horizontal, 8).frame(height: 46).background(back(i)).contentShape(Rectangle())
        .onHover { if $0 { hub.switcher = i } }
        .onTapGesture { hub.pick(.all) }
    }

    private func account(_ m: AppModel, _ n: Int, at i: Int) -> some View {
        let line = m.accountLine
        return HStack(spacing: 10) {
            AccountTile(letter: m.accountLetter, color: hub.color(of: m), size: 30)
            VStack(alignment: .leading, spacing: 1) {
                Text(m.accountTitle).font(MS.font(13, .semibold)).lineLimit(1)
                Text(line.text).font(MS.small).foregroundStyle(line.bad ? MS.danger : MS.muted).lineLimit(1)
            }
            Spacer(minLength: 6)
            if m.mail.signInEnded {
                MButton("Sign In Again") { hub.switcher = nil; m.mail.signInAgain() }
            } else if m.setupUnfinished {
                MButton("Continue Setup") { hub.pick(.account(n)) }
            } else {
                if m.attention > 0 { AccountCount(n: m.attention) }
                if n < 9 { Kbd("⌘\(n + 1)") }
            }
            Image(systemName: "checkmark").font(MS.font(11, .bold)).foregroundStyle(MS.accent).opacity(m === hub.current && !hub.inAll ? 1 : 0).frame(width: 14)
        }
        .padding(.horizontal, 8).frame(height: 46).background(back(i)).contentShape(Rectangle())
        .onHover { if $0 { hub.switcher = i } }
        .onTapGesture { hub.pick(.account(n)) }
    }

    private func action(_ title: String, icon: String, key: String? = nil, at i: Int, _ row: AccountHub.SwitcherRow) -> some View {
        HStack(spacing: 10) {
            Image(systemName: icon).font(MS.font(12, .medium)).foregroundStyle(MS.ink3).frame(width: 30)
            Text(title)
            Spacer()
            if let key { Kbd(key).padding(.trailing, 24) }
        }
        .padding(.horizontal, 8).frame(height: 32).background(back(i)).contentShape(Rectangle())
        .onHover { if $0 { hub.switcher = i } }
        .onTapGesture { hub.pick(row) }
    }
}

// MARK: Terminal look

struct TerminalAccountSwitcher: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel

    var body: some View {
        if hub.showsSwitcher {
            HStack(spacing: 6) {
                Text(hub.inAll ? hub.allTitle : model.accountTitle).font(Theme.mono(13, .semibold))
                    .foregroundStyle(hub.inAll ? Theme.bright : hub.color(of: model).terminal).lineLimit(1)
                if hub.waitingElsewhere > 0 { Text("+\(hub.waitingElsewhere)").font(Theme.mono(13)).foregroundStyle(Theme.orange) }
                Text("▾").font(Theme.mono(12)).foregroundStyle(Theme.dimmer)
            }
            .fixedSize().padding(.trailing, 8).contentShape(Rectangle())
            .onTapGesture { hub.switcher = hub.switcherStart }
        }
    }
}

struct TerminalAccountMenuLayer: View {
    @EnvironmentObject private var hub: AccountHub

    var body: some View {
        if hub.switcher != nil {
            ZStack(alignment: .topLeading) {
                Color.black.opacity(0.35).onTapGesture { hub.switcher = nil }
                TerminalAccountMenu().padding(.top, 44).padding(.leading, 84)
            }
        }
    }
}

struct TerminalAccountMenu: View {
    @EnvironmentObject private var hub: AccountHub

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("ACCOUNTS").font(Theme.mono(13, .semibold)).foregroundStyle(Theme.amber).padding(.horizontal, 16).padding(.vertical, 10)
            ForEach(Array(hub.switcherRows.enumerated()), id: \.offset) { i, r in
                row(r).padding(.horizontal, 16).frame(height: 28).frame(maxWidth: .infinity, alignment: .leading)
                    .background(hub.switcher == i ? Theme.panelRaised : .clear).contentShape(Rectangle())
                    .onTapGesture { hub.pick(r) }
            }
            HStack(spacing: 14) { KeyHint("j", "k", label: "move"); KeyHint("↩", label: "open"); KeyHint("esc", label: "close") }
                .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .font(Theme.mono(13)).frame(width: 620).background(Theme.panel).overlay(Rectangle().strokeBorder(Theme.border, lineWidth: 1))
    }

    @ViewBuilder private func row(_ r: AccountHub.SwitcherRow) -> some View {
        switch r {
        case .all:
            HStack(spacing: 10) {
                Text(hub.inAll ? "›" : " ").foregroundStyle(Theme.amber)
                Text("⌘0").foregroundStyle(Theme.dimmer)
                Text(hub.allTitle).font(Theme.mono(13, .semibold)).foregroundStyle(Theme.bright)
                Text(hub.allLine.lowercasedFirst).foregroundStyle(Theme.dim).lineLimit(1)
            }
        case .account(let n):
            if hub.models.indices.contains(n) {
                let m = hub.models[n], line = m.accountLine
                HStack(spacing: 10) {
                    Text(m === hub.current && !hub.inAll ? "›" : " ").foregroundStyle(Theme.amber)
                    Text(n < 9 ? "⌘\(n + 1)" : "  ").foregroundStyle(Theme.dimmer)
                    Text(m.accountTitle).font(Theme.mono(13, .semibold)).foregroundStyle(hub.color(of: m).terminal).lineLimit(1)
                    Text(line.text.lowercased()).foregroundStyle(line.bad ? Theme.red : Theme.dim).lineLimit(1)
                    Spacer()
                    if m.mail.signInEnded { Text("sign in again").foregroundStyle(Theme.amber).onTapGesture { hub.switcher = nil; m.mail.signInAgain() } }
                    else if m.attention > 0 { Text("\(m.attention)").foregroundStyle(Theme.orange) }
                }
            }
        case .search: Text("     search all accounts  ⌘⇧F").foregroundStyle(Theme.text)
        case .settings: Text("     account settings").foregroundStyle(Theme.text)
        case .add: Text("   + add account").foregroundStyle(Theme.text)
        }
    }
}
