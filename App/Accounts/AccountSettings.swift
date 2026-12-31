import MossMailCore
import SwiftUI

// Settings → Accounts (DESIGN.md §46), in both looks: the accounts in their order, adding and removing one, the mail that
// removed accounts left on this Mac, and the settings of one account in five parts. Everything else in Settings is for
// all accounts.

extension AppModel.SettingsTab {
    /// The Mail look shows an account's parts on its Accounts page.
    static let accountParts: [Self] = [.account, .notifications, .signatures, .mailFilters, .agentAccess]
    /// The toolbar's pane this belongs to in the Mail look.
    var pane: Self { isAccount ? .accounts : self }
    /// The part shown on the Accounts page.
    var part: Self { isAccount ? self : .account }

    var partTitle: String {
        switch self {
        case .account: return "Account"
        case .agentAccess: return "Agents"
        default: return title
        }
    }
}

/// The question before the mail of a removed account is deleted.
struct RemovedMailAsk: Equatable {
    let id: String
    let email: String
    var local: LocalOnly?
    var busy = false
    var error: String?
}

extension AccountHub {
    /// Disk space of accounts, counted when Settings shows it.
    func countSize(_ id: String) {
        guard sizes[id] == nil else { return }
        let folder = dataFolder
        Task {
            let n = await Task.detached(priority: .utility) { folder.accountSize(id) }.value
            sizes[id] = n
        }
    }

    func size(_ id: String) -> String { sizes[id].map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "…" }

    func askDeleteMail(_ a: AccountRecord) {
        guard removedAsk == nil else { return }
        removedAsk = RemovedMailAsk(id: a.id, email: a.email)
        let folder = dataFolder
        Task {
            let local = await Task.detached(priority: .userInitiated) { folder.localOnly(accountId: a.id) }.value
            if removedAsk?.id == a.id { removedAsk?.local = local }
        }
    }

    /// Only of an account that isn't in the app any more. Gmail is never touched.
    func deleteRemovedMail() {
        guard let ask = removedAsk, !ask.busy, model(ask.id) == nil else { return }
        guard Self.changesLibrary else { removedAsk = nil; current.mail.notice = "preview: nothing deleted"; return }
        removedAsk?.busy = true
        removedAsk?.error = nil
        let folder = dataFolder, id = ask.id
        Task {
            do {
                try await Task.detached(priority: .userInitiated) {
                    let sessions = AgentSessionStore(folder: folder)
                    for s in sessions.list() where s.accountId == id { try sessions.delete(s) }
                    try folder.deleteAccount(id)
                    try MailIndex(path: folder.path + "/" + MailIndex.fileName).removeAccount(id)
                }.value
                UserDefaults.standard.removeObject(forKey: "rulesStepDone-\(id)")
                AppLog.shared.write(.info, "account", "the mail of a removed account was deleted")
                removedAsk = nil
                sizes[id] = nil
                reloadRemoved()
                current.accountsRow = min(current.accountsRow, max(0, models.count + removed.count - 1))
            } catch {
                AppLog.shared.write(.error, "account", "deleting the mail of a removed account failed: \(error)")
                removedAsk?.busy = false
                removedAsk?.error = "Not everything could be deleted: \(error)"
            }
        }
    }

    func handleRemovedAsk(isEscape: Bool, isReturn: Bool) {
        guard let ask = removedAsk, !ask.busy else { return }
        if isEscape { removedAsk = nil } else if isReturn { deleteRemovedMail() }
    }
}

extension AppModel {
    /// The keys of the accounts' list, both looks. `row`: the one they are on.
    func accountsKey(_ chars: String, row: Int, pick: (Int) -> Void) -> Bool {
        let all = hub.models, count = all.count + hub.removed.count
        let account = all.indices.contains(row) ? all[row] : nil
        switch chars {
        case "j", "\u{F701}": pick(min(count - 1, row + 1))
        case "k", "\u{F700}": pick(max(0, row - 1))
        case "J", "K":
            guard let id = account?.accountId else { break }
            let to = max(0, min(all.count - 1, row + (chars == "J" ? 1 : -1)))
            hub.move(id, to: to)
            pick(to)
        case "a": hub.add()
        case "s": hub.setOffersAdd(!hub.offersAdd)
        case "x":
            if let account { account.accountId == nil ? hub.dropSetup(account) : account.askSignOut() }
            else if hub.removed.indices.contains(row - all.count) { hub.askDeleteMail(hub.removed[row - all.count]) }
        default: return false
        }
        return true
    }

    func saveIdentity(name: String? = nil, about: String? = nil, color: AccountColor? = nil) {
        guard var a = mail.account else { return }
        let clean = { (s: String?) in s.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } }
        a.name = clean(name) ?? a.name
        a.description = clean(about) ?? a.description
        a.color = color ?? a.color
        guard a != mail.account else { return }
        do { try mail.saveAccount(a) } catch { mail.failed("account", "not saved: \(error)") }
    }
}

// MARK: Mail look

/// The page: the accounts at the left, one of them at the right.
struct MSAccountsPane: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        HStack(alignment: .top, spacing: 22) {
            VStack(alignment: .leading, spacing: 0) {
                MSAccountList()
                if !hub.removed.isEmpty { MSRemovedAccounts().padding(.top, 26) }
            }
            .frame(width: 290)
            VStack(alignment: .leading, spacing: 18) {
                if let a = mail.account {
                    header(a)
                    MSSegmented(options: AppModel.SettingsTab.accountParts.map { ($0, $0.partTitle) },
                                selection: Binding(get: { model.settingsTab.part }, set: { model.settingsTab = $0 }), small: false)
                    switch model.settingsTab.part {
                    case .notifications: MSNotificationsPane()
                    case .signatures: MSSignaturesPane()
                    case .mailFilters: MSFiltersPane(filters: mail.filters)
                    case .agentAccess: MSAgentAccessGroup(access: model.agentAccess)
                    default: MSAccountPart(a: a).id(a.id)
                    }
                } else {
                    SGroup {
                        SRow("Setup isn't finished", sub: "Sign in with Google to fetch mail. The account's settings show up here after.") {
                            MButton("Continue Setup", kind: .primary) { MailSettingsWindow.close(); hub.show(model); model.showMainWindow() }
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private func header(_ a: AccountRecord) -> some View {
        HStack(spacing: 14) {
            AccountTile(letter: model.accountLetter, color: hub.color(of: model), size: 44)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(a.title).font(MS.font(18, .bold)).foregroundStyle(MS.ink).lineLimit(1)
                    if mail.devReadOnly { MTag(text: "Read-only", fg: MS.warn, bg: MS.warnBg) }
                }
                Text("\(a.email) · \(a.googleClient == .workspace ? "Google Workspace" : "Gmail")")
                    .font(MS.body).foregroundStyle(MS.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 8)
            MButton("Remove Account…", small: false, help: "Asks whether to keep its mail on this Mac (x)") { model.askSignOut() }
        }
    }
}

/// The accounts in their order. A row is dragged to another place.
private struct MSAccountList: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel
    @State private var dragged: Int?
    @State private var moved: CGFloat = 0
    private static let rowHeight: CGFloat = 55

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(spacing: 0) {
                ForEach(Array(hub.models.enumerated()), id: \.element.identity) { i, m in
                    row(m, i)
                        .offset(y: offset(i)).zIndex(dragged == i ? 1 : 0)
                        .animation(dragged == i ? nil : MS.quick, value: target)
                }
            }
            .padding(5).background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
            if hub.several {
                Text("Drag to change the order. The first nine get ⌘1 to ⌘9.").font(MS.small).foregroundStyle(MS.muted)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4).padding(.top, 10)
            }
            HStack(spacing: 10) {
                MButton("Add Account", icon: "plus", kind: .primary, small: false, help: "Set up another account (a)") { hub.add() }
                Spacer(minLength: 0)
                Text("Show in switcher").font(MS.small).foregroundStyle(MS.ink3).fixedSize()
                MSSwitch(hub.offersAdd, label: "Add Account in the switcher (s)") { hub.setOffersAdd($0) }
            }
            .padding(.top, 12)
        }
    }

    /// Where the dragged row would land.
    private var target: Int? {
        dragged.map { max(0, min(hub.models.count - 1, $0 + Int((moved / Self.rowHeight).rounded()))) }
    }

    private func offset(_ i: Int) -> CGFloat {
        guard let from = dragged, let to = target else { return 0 }
        if i == from { return moved }
        if from < i, i <= to { return -Self.rowHeight }
        if to <= i, i < from { return Self.rowHeight }
        return 0
    }

    private func row(_ m: AppModel, _ i: Int) -> some View {
        let on = m === model, line = m.accountLine
        return HStack(spacing: 9) {
            GripDots().opacity(hub.several && m.accountId != nil ? 1 : 0)
            AccountTile(letter: m.accountLetter, color: hub.color(of: m), size: 28)
            VStack(alignment: .leading, spacing: 1) {
                Text(m.accountTitle).font(MS.font(13, .semibold)).lineLimit(1)
                Text(line.text).font(MS.small).foregroundStyle(line.bad ? MS.danger : MS.muted).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 4)
            if i < 9, hub.several { Kbd("⌘\(i + 1)") }
        }
        .padding(.horizontal, 8).frame(height: Self.rowHeight - 3)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(on ? MS.selBg : MS.card))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(on ? MS.selLine : .clear, lineWidth: 1))
        .padding(.vertical, 1.5).contentShape(Rectangle())
        .onTapGesture { MailSettingsWindow.follow(m) }
        .gesture(DragGesture(minimumDistance: 4, coordinateSpace: .global)
            .onChanged { g in
                guard hub.several, m.accountId != nil else { return }
                dragged = i
                moved = g.translation.height
            }
            .onEnded { _ in
                if let id = m.accountId, let to = target { hub.move(id, to: to) }
                dragged = nil
                moved = 0
            })
    }
}

/// Six dots: this row can be dragged.
private struct GripDots: View {
    var body: some View {
        VStack(spacing: 2.5) {
            ForEach(0..<3, id: \.self) { _ in
                HStack(spacing: 2.5) { ForEach(0..<2, id: \.self) { _ in Circle().frame(width: 2, height: 2) } }
            }
        }
        .foregroundStyle(MS.muted).frame(width: 9)
    }
}

extension AppModel { var identity: ObjectIdentifier { ObjectIdentifier(self) } }

private struct MSRemovedAccounts: View {
    @EnvironmentObject private var hub: AccountHub

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Mail of removed accounts").font(MS.font(13, .semibold)).foregroundStyle(MS.ink2).padding(.horizontal, 4)
            Text("Still on this Mac. It comes back when you add the account again.").font(MS.small).foregroundStyle(MS.muted)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 4).padding(.top, 2).padding(.bottom, 10)
            VStack(spacing: 0) {
                ForEach(hub.removed, id: \.id) { a in
                    if a.id != hub.removed.first?.id { Rectangle().fill(MS.line).frame(height: 1) }
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(a.email).font(MS.font(13, .semibold)).lineLimit(1).truncationMode(.middle)
                            Text(hub.size(a.id) + (a.removedAt.map { " · removed \(MSAccountPart.day($0))" } ?? "")).font(MS.small).foregroundStyle(MS.muted)
                        }
                        Spacer(minLength: 4)
                        MButton("Delete…", help: "Delete its mail from this Mac; asks first") { hub.askDeleteMail(a) }
                    }
                    .padding(12).onAppear { hub.countSize(a.id) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(MS.card))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(MS.line, lineWidth: 1))
        }
    }
}

/// Name, description and colour; saved while they are typed. An emptied field keeps the old words.
struct MSIdentityGroup: View {
    @EnvironmentObject private var model: AppModel
    let a: AccountRecord
    @State private var name = ""
    @State private var about = ""

    var body: some View {
        SGroup(note: "Agents read the name and the description to pick the right account.") {
            line("Name") { MSField(placeholder: a.name ?? "Work", text: $name) }
            line("Description") {
                TextField("", text: $about, prompt: Text(a.description ?? "What this account is for").foregroundStyle(MS.faint), axis: .vertical)
                    .textFieldStyle(.plain).font(MS.body).lineLimit(2...4).padding(.horizontal, 10).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(MS.field))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(MS.line2, lineWidth: 1))
            }
            line("Color") {
                HStack(spacing: 11) {
                    ForEach(AccountColor.allCases, id: \.self) { c in
                        Button { model.saveIdentity(color: c) } label: { AccountSwatch(color: c, on: a.color == c) }
                            .buttonStyle(.plain).help(c.title).accessibilityLabel(c.title).accessibilityAddTraits(a.color == c ? .isSelected : [])
                    }
                    Spacer()
                }
                .padding(.vertical, 3)
            }
        }
        .onAppear { (name, about) = (a.name ?? "", a.description ?? "") }
        .task(id: name + "\n" + about) {
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled { save() }
        }
        .onDisappear { save() }
    }

    private func save() { if !name.isEmpty || !about.isEmpty { model.saveIdentity(name: name, about: about) } }

    private func line(_ title: String, @ViewBuilder _ content: @escaping () -> some View) -> some View {
        SBlock {
            HStack(alignment: .top, spacing: 0) {
                Text(title).font(MS.font(13, .medium)).frame(width: 102, alignment: .leading).padding(.top, 6)
                content()
            }
        }
    }
}

struct AccountSwatch: View {
    let color: AccountColor
    let on: Bool

    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color.solid).frame(width: 24, height: 24)
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(MS.btn, lineWidth: on ? 2 : 0).padding(-4))
    }
}

struct MailRemovedSheet: View {
    @EnvironmentObject private var hub: AccountHub
    let ask: RemovedMailAsk

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Delete the mail of \(ask.email)?").font(MS.title).foregroundStyle(MS.ink).lineLimit(1).truncationMode(.middle)
            Text("\(hub.size(ask.id)) on this Mac. Gmail still has the mail. Only here, and gone for good:").font(MS.body).foregroundStyle(MS.muted).padding(.top, 3)
            OnlyHereLines(local: ask.local).padding(.top, 12)
            if let e = ask.error { MailErrorLine(text: e).padding(.top, 12) }
            HStack(spacing: 8) {
                Spacer()
                MButton("Cancel", small: false, help: "Keep it (esc)", key: "esc") { hub.removedAsk = nil }.disabled(ask.busy)
                if ask.busy { MailWaitingButton(title: "Deleting…") } else {
                    MButton("Delete Mail", kind: .danger, small: false, help: "Delete it from this Mac (↩)", key: "↩") { hub.deleteRemovedMail() }
                        .disabled(ask.local == nil)
                }
            }
            .padding(.top, 18)
        }
        .padding(EdgeInsets(top: 22, leading: 24, bottom: 20, trailing: 24))
    }
}

/// What exists only on this Mac, or that it is being counted.
struct OnlyHereLines: View {
    let local: LocalOnly?

    var body: some View {
        if let l = local {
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

struct TerminalAccountsPanel: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var mail: MailController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(hub.models.enumerated()), id: \.element.identity) { i, m in
                let line = m.accountLine
                row(i) {
                    Text(i < 9 ? "⌘\(i + 1)" : "").foregroundStyle(Theme.dimmer).frame(width: 44, alignment: .leading)
                    Text(m.accountTitle).font(Theme.mono(13.5, .semibold)).foregroundStyle(hub.color(of: m).terminal).frame(width: 200, alignment: .leading)
                    Text(line.text.lowercasedFirst).foregroundStyle(line.bad ? Theme.red : Theme.text)
                    Spacer(minLength: 8)
                    if m === model { Text("on screen").foregroundStyle(Theme.dimmer) }
                }
            }
            HStack(spacing: 14) {
                KeyHint("j", "k", label: "pick"); KeyHint("↩", label: "go to it")
                if hub.several { KeyHint("⇧J", "⇧K", label: "move down · up") }
                KeyHint("x", label: "remove"); KeyHint("a", label: "add account")
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            HStack(spacing: 10) {
                KeyCap("s"); Text(hub.offersAdd ? "[x]" : "[ ]").foregroundStyle(hub.offersAdd ? Theme.green : Theme.dim)
                Text("add account in the switcher").foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 18).padding(.bottom, 8)
            HStack(spacing: 10) {
                let on = mail.account?.trackSent == true
                KeyCap("⇧L"); Text(on ? "[x]" : "[ ]").foregroundStyle(on ? Theme.green : Theme.dim)
                Text("track every email I send, in all accounts").foregroundStyle(Theme.text)
            }
            .padding(.horizontal, 18).padding(.bottom, 16)
            if !hub.removed.isEmpty {
                Rectangle().fill(Theme.rowBorder).frame(height: 1)
                HStack(spacing: 10) {
                    Text("MAIL OF REMOVED ACCOUNTS").font(Theme.mono(12, .semibold)).tracking(1.2).foregroundStyle(Theme.faint)
                    Text("still on this Mac · it comes back when you add the account again").foregroundStyle(Theme.dimmer)
                }
                .padding(.horizontal, 18).padding(.top, 14).padding(.bottom, 6)
                ForEach(Array(hub.removed.enumerated()), id: \.element.id) { i, a in
                    row(hub.models.count + i) {
                        Text(a.email).foregroundStyle(Theme.text).frame(width: 320, alignment: .leading)
                        Text(hub.size(a.id) + (a.removedAt.map { " · removed \(MSAccountPart.day($0))" } ?? "")).foregroundStyle(Theme.dimmer)
                        Spacer(minLength: 8)
                        KeyHint("x", label: "delete")
                    }
                    .onAppear { hub.countSize(a.id) }
                }
                .padding(.bottom, 8)
            }
        }
        .font(Theme.mono(13.5))
    }

    private func row(_ i: Int, @ViewBuilder _ content: () -> some View) -> some View {
        let on = model.accountsRow == i
        return HStack(spacing: 0) {
            Text(on ? "›" : " ").foregroundStyle(Theme.amber).frame(width: 28, alignment: .leading)
            content()
        }
        .lineLimit(1).padding(.horizontal, 18).frame(height: 38).background(on ? Theme.panelRaised.opacity(0.55) : .clear)
        .contentShape(Rectangle()).onTapGesture { model.accountsRow = i }
    }
}

/// A name or description being changed in the Terminal look.
struct AccountEdit: Equatable {
    enum Field { case name, about }
    let field: Field
    var text: String
}

struct TerminalIdentity: View {
    @EnvironmentObject private var model: AppModel
    @FocusState private var focus: Bool
    let a: AccountRecord

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            line("name", "n", .name, a.name)
            line("description", "d", .about, a.description)
            HStack(spacing: 10) {
                Text("color").foregroundStyle(Theme.faint).frame(width: 140, alignment: .leading)
                ForEach(AccountColor.allCases, id: \.self) { c in
                    Text(a.color == c ? "[\(c.title.lowercased())]" : c.title.lowercased()).foregroundStyle(c.terminal)
                        .contentShape(Rectangle()).onTapGesture { model.saveIdentity(color: c) }
                }
                KeyCap("c"); Text("next").foregroundStyle(Theme.dimmer)
            }
        }
    }

    private func line(_ title: String, _ key: String, _ field: AccountEdit.Field, _ value: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(title).foregroundStyle(Theme.faint).frame(width: 140, alignment: .leading)
            if model.accountEdit?.field == field {
                TextField("", text: Binding(get: { model.accountEdit?.text ?? "" }, set: { model.accountEdit?.text = $0 }))
                    .textFieldStyle(.plain).foregroundStyle(Theme.bright).focused($focus).frame(maxWidth: 620)
                    .padding(.horizontal, 8).padding(.vertical, 4).overlay(Rectangle().stroke(Theme.amber, lineWidth: 1))
                    .onAppear {
                        DispatchQueue.main.async {
                            focus = true
                            // A description is usually continued, a name replaced.
                            guard field == .about else { return }
                            DispatchQueue.main.async { (NSApp.keyWindow?.firstResponder as? NSTextView)?.moveToEndOfDocument(nil) }
                        }
                    }
                KeyCap("↩"); Text("save").foregroundStyle(Theme.dimmer); KeyCap("esc"); Text("leave it").foregroundStyle(Theme.dimmer)
            } else {
                Text(value ?? "").foregroundStyle(Theme.bright).fixedSize(horizontal: false, vertical: true)
                KeyCap(key); Text("change").foregroundStyle(Theme.dimmer)
            }
        }
    }
}

/// A layer of its own, so the window isn't drawn again for every change in the hub.
struct RemovedMailLayer: View {
    @EnvironmentObject private var hub: AccountHub
    var body: some View { if let ask = hub.removedAsk { RemovedMailOverlay(ask: ask) } }
}

struct RemovedMailOverlay: View {
    @EnvironmentObject private var hub: AccountHub
    let ask: RemovedMailAsk

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 14) {
                Text("DELETE THIS MAIL?").font(Theme.mono(15, .semibold)).foregroundStyle(Theme.red).kerning(1)
                Text("\(ask.email) · \(hub.size(ask.id))").font(Theme.mono(14)).foregroundStyle(Theme.bright)
                Text("it leaves this Mac for good · Gmail still has the mail").font(Theme.mono(13)).foregroundStyle(Theme.dim)
                TerminalOnlyHere(local: ask.local)
                if let e = ask.error { Text(e).font(Theme.mono(13)).foregroundStyle(Theme.red) }
                if ask.busy {
                    HStack(spacing: 8) { Spinner(); Text("deleting…").font(Theme.mono(13)).foregroundStyle(Theme.dim) }
                } else {
                    HStack(spacing: 14) { KeyHint("↩", label: "delete"); KeyHint("esc", label: "keep it") }
                }
            }
            .padding(24).frame(width: 620, alignment: .leading)
            .background(Color(hex: 0x11120D)).overlay(Rectangle().stroke(Theme.red, lineWidth: 1))
        }
    }
}

struct TerminalOnlyHere: View {
    let local: LocalOnly?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let l = local {
                Text(l.lines.isEmpty ? "nothing exists only here" : "ONLY ON THIS MAC, GONE WITH IT").font(Theme.mono(11.5)).foregroundStyle(Theme.faint)
                ForEach(l.lines, id: \.self) { Text("· " + $0).foregroundStyle(Theme.redSoft) }
            } else {
                HStack(spacing: 8) { Spinner(); Text("looking at what only this Mac has…").foregroundStyle(Theme.dim) }
            }
        }
        .font(Theme.mono(13))
    }
}
