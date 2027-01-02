import AppKit
import Combine
import MossMailCore
import SwiftUI

// The app's menus, in both looks (DESIGN.md §41): Message, View and Go show every action with its key. An item runs
// its key through AppModel.handle (MailKeys), so a menu item and its key do the same thing. Bare-letter keys never
// take typing: an item is off while a text field, the draft editor or an agent pane has the keyboard, while a dialog
// is open, and where it doesn't apply. The main window's own key handling still sees every key first.

@MainActor
enum MailMenus {
    private static var controller: MailMenuController?

    static func install(hub: AccountHub) {
        let c = MailMenuController(hub: hub)
        controller = c
        c.start()
    }

    /// Preview only (`-mlMenus`): items are checked as if the main window had the keyboard (the preview window
    /// never does).
    static var assumeMainKey = false

    /// The main menu as text (titles, keys, on or off), for the `-mlMenus <file>` preview argument.
    static func dump(to path: String) {
        guard let main = NSApp.mainMenu else { return }
        assumeMainKey = true
        defer { assumeMainKey = false }
        var lines: [String] = []
        func walk(_ menu: NSMenu, _ depth: Int) {
            menu.update()
            for item in menu.items {
                let pad = String(repeating: "  ", count: depth)
                if item.isSeparatorItem { lines.append(pad + "—"); continue }
                var key = ""
                if !item.keyEquivalent.isEmpty {
                    let m = item.keyEquivalentModifierMask
                    key = (m.contains(.control) ? "⌃" : "") + (m.contains(.option) ? "⌥" : "") + (m.contains(.shift) ? "⇧" : "")
                        + (m.contains(.command) ? "⌘" : "") + item.keyEquivalent
                }
                let state = item.state == .on ? " ✓" : ""
                lines.append("\(pad)\(item.title)\(key.isEmpty ? "" : "  [\(key)]")\(item.isEnabled ? "" : "  (off)")\(state)")
                if let sub = item.submenu, depth < 2 { walk(sub, depth + 1) }
            }
        }
        walk(main, 0)
        try? lines.joined(separator: "\n").write(toFile: path, atomically: true, encoding: .utf8)
    }
}

/// One menu item's action and when it applies.
private final class MenuCommand: NSObject {
    let spec: String?
    let applies: @MainActor (AppModel) -> Bool
    let run: (@MainActor (AppModel) -> Void)?
    let title: (@MainActor (AppModel) -> String)?
    let checked: (@MainActor (AppModel) -> Bool)?
    /// A bare key (no ⌘ ⌃ ⌥): off while something takes typing.
    let bare: Bool

    init(spec: String?, bare: Bool, applies: @escaping @MainActor (AppModel) -> Bool, run: (@MainActor (AppModel) -> Void)? = nil,
         title: (@MainActor (AppModel) -> String)? = nil, checked: (@MainActor (AppModel) -> Bool)? = nil) {
        self.spec = spec
        self.bare = bare
        self.applies = applies
        self.run = run
        self.title = title
        self.checked = checked
    }
}

@MainActor
final class MailMenuController: NSObject, NSMenuItemValidation {
    private let hub: AccountHub
    /// The account on screen: the menus are about it.
    private var model: AppModel { hub.current }
    private var added: [NSMenuItem] = []
    /// The look the added menus were made for: the View menu differs.
    private var addedFor: AppLook?
    /// The account names in the Go menu.
    private var addedAccounts: [String] = []
    private var bag = Set<AnyCancellable>()

    init(hub: AccountHub) { self.hub = hub }

    func start() {
        // The look can change while the app runs; SwiftUI may also rebuild the main menu, so look again when the app
        // comes forward.
        hub.look.$look.sink { [weak self] _ in DispatchQueue.main.async { self?.sync() } }.store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in self?.sync() }.store(in: &bag)
        NotificationCenter.default.publisher(for: NSApplication.didUpdateNotification)
            .throttle(for: .seconds(2), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.sync() }.store(in: &bag)
        DispatchQueue.main.async { self.sync() }
    }

    /// Adds the menus, again after the look changed or the main menu was rebuilt.
    private func sync() {
        guard let main = NSApp.mainMenu else { return }
        // Each item is still in a menu that is still in the main menu (SwiftUI may have rebuilt it).
        let present = !added.isEmpty && added.allSatisfy { item in
            guard let parent = item.menu else { return false }
            return parent === main || main.items.contains { $0.submenu === parent }
        }
        let look = hub.look.current
        let accounts = hub.several ? hub.models.map(\.accountTitle) : []
        if !present || addedFor != look || addedAccounts != accounts {
            remove()
            addedAccounts = accounts
            add(to: main)
            addedFor = look
        }
    }

    private func remove() {
        for item in added { item.menu?.removeItem(item) }
        added = []
    }

    private func add(to main: NSMenu) {
        // After Edit (or after the app menu), before Window and Help. A menu the app already has (SwiftUI's View)
        // gets these items at its top instead of a second menu of the same name.
        // The Mac's order: … Edit, View, Message, Go, Window, Help.
        let edit = main.items.firstIndex { $0.submenu?.title == "Edit" || $0.title == "Edit" }
        var at = (edit ?? 0) + 1
        for menu in [viewMenu(), messageMenu(), goMenu()] {
            if let existing = main.items.first(where: { $0.title == menu.title })?.submenu {
                let items = menu.items
                menu.removeAllItems()
                if !existing.items.isEmpty {
                    let separator = NSMenuItem.separator()
                    existing.insertItem(separator, at: 0)
                    added.append(separator)
                }
                for item in items.reversed() {
                    existing.insertItem(item, at: 0)
                    added.append(item)
                }
                if let i = main.items.firstIndex(where: { $0.submenu === existing }) { at = i + 1 }
                continue
            }
            let top = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
            top.submenu = menu
            main.insertItem(top, at: min(at, main.items.count))
            added.append(top)
            at += 1
        }
    }

    // MARK: the menus

    private func messageMenu() -> NSMenu {
        let m = NSMenu(title: "Message")
        m.autoenablesItems = true
        m.addItem(item("New Email", "c", applies: { $0.onMailScreen }))
        m.addItem(.separator())
        m.addItem(item("Reply", "r", applies: { $0.messageTarget(group: false) }))
        m.addItem(item("Reply All", "R", applies: { $0.messageTarget(group: false) }))
        m.addItem(item("Forward", "F", applies: { $0.threadOpen }))
        m.addItem(.separator())
        m.addItem(item("Archive", "e", applies: { $0.messageTarget(group: true) || $0.hasMarked }))
        m.addItem(item("Undo", "u", applies: { $0.onMailScreen }))
        m.addItem(item("Mark as Unread", "U", applies: { $0.messageTarget(group: false) }))
        m.addItem(item("Mark as Read", "I", applies: { $0.messageTarget(group: true) }))
        m.addItem(.separator())
        m.addItem(item("Track", "L", applies: { $0.messageTarget(group: true) },
                       title: { $0.targetTracked ? "Stop Tracking" : "Track" }))
        m.addItem(item("Change Status…", "t", applies: { $0.messageTarget(group: false) && $0.targetTracked }))
        m.addItem(item("Defer…", "d", applies: { $0.messageTarget(group: true) && $0.targetTracked }))
        m.addItem(item("Summarize", "S", applies: { $0.messageTarget(group: true) || $0.hasMarked },
                       title: { $0.threadOpen ? "Summarize Message" : ($0.hasMarked ? "Summarize Selected" : "Summarize Topic") }))
        m.addItem(.separator())
        m.addItem(item("Make a Gmail Filter for Sender…", "E", applies: { m in m.messageTarget(group: false) || m.mail.selectedId.flatMap(m.mail.filteredRow) != nil }))
        return m
    }

    private func viewMenu() -> NSMenu {
        let m = NSMenu(title: "View")
        let looks = NSMenuItem(title: "Look", action: nil, keyEquivalent: "")
        let lookMenu = NSMenu(title: "Look")
        for l in AppLook.allCases {
            lookMenu.addItem(command(l.title, key: "", mods: [],
                                     MenuCommand(spec: nil, bare: false, applies: { $0.look.look != nil }, run: { $0.switchLook(to: l) },
                                                 checked: { $0.look.current == l })))
        }
        looks.submenu = lookMenu
        m.addItem(looks)
        // The Terminal look is always dark and shows one screen at a time.
        if model.look.isMail {
            m.addItem(command("Hide Topic List", key: "s", mods: [.control, .command],
                              MenuCommand(spec: nil, bare: false, applies: { $0.look.isMail && $0.mainWindowKey },
                                          run: { m in withAnimation(MS.spring) { m.look.showList.toggle() } },
                                          title: { $0.look.showList ? "Hide Topic List" : "Show Topic List" })))
            let appearance = NSMenuItem(title: "Appearance", action: nil, keyEquivalent: "")
            let sub = NSMenu(title: "Appearance")
            for a in AppAppearance.allCases {
                sub.addItem(command(a.title, key: "", mods: [],
                                    MenuCommand(spec: nil, bare: false, applies: { _ in true }, run: { $0.look.appearance = a },
                                                checked: { $0.look.appearance == a })))
            }
            appearance.submenu = sub
            m.addItem(appearance)
        }
        m.addItem(.separator())
        m.addItem(item("Show Filtered-Out Mail", "f", applies: { $0.canShowFiltered },
                       title: { $0.filteredShown ? "Hide Filtered-Out Mail" : "Show Filtered-Out Mail" }))
        m.addItem(.separator())
        m.addItem(item("Show Whole Message", "v", applies: { $0.threadOpen }))
        m.addItem(item("Show Images", "m", applies: { $0.threadOpen }))
        m.addItem(item("View as Web Page", "h", applies: { $0.threadOpen }))
        m.addItem(.separator())
        m.addItem(command("Commands…", key: "k", mods: [.command],
                          MenuCommand(spec: nil, bare: false, applies: { $0.mainWindowKey && $0.noDialog }, run: { $0.openPalette() })))
        m.addItem(command("Keyboard Shortcuts", key: "?", mods: [],
                          MenuCommand(spec: nil, bare: true, applies: { $0.mainWindowKey && $0.noDialog }, run: { $0.openHelp() })))
        return m
    }

    private func goMenu() -> NSMenu {
        let m = NSMenu(title: "Go")
        for (i, title) in MailTabs.titles.enumerated() {
            let n = i + 1
            m.addItem(command(title, key: "\(n)", mods: [],
                              MenuCommand(spec: "\(n)", bare: true, applies: { $0.onMailScreen },
                                          checked: { if case .tab(n) = $0.screen { return true } else { return false } })))
        }
        m.addItem(.separator())
        if !addedAccounts.isEmpty {
            m.addItem(command("All Accounts", key: "0", mods: [.command],
                              MenuCommand(spec: nil, bare: false, applies: { $0.hub.all.isPossible && $0.imagePreview == nil },
                                          run: { $0.hub.openMainWindow?(); $0.hub.showAll() }, checked: { $0.hub.inAll })))
            for (i, name) in addedAccounts.enumerated() {
                m.addItem(command(name, key: i < 9 ? "\(i + 1)" : "", mods: [.command],
                                  MenuCommand(spec: nil, bare: false, applies: { $0.hub.stage == .open }, run: { m in
                                      if m.hub.models.indices.contains(i) { m.hub.openMainWindow?(); m.hub.show(m.hub.models[i]) }
                                  }, checked: { m in !m.hub.inAll && m.hub.models.indices.contains(i) && m.hub.models[i] === m })))
            }
            m.addItem(command("Previous Account", key: "[", mods: [.command, .shift],
                              MenuCommand(spec: nil, bare: false, applies: { $0.hub.stage == .open }, run: { $0.hub.step(-1) })))
            m.addItem(command("Next Account", key: "]", mods: [.command, .shift],
                              MenuCommand(spec: nil, bare: false, applies: { $0.hub.stage == .open }, run: { $0.hub.step(1) })))
            m.addItem(.separator())
            m.addItem(command("Search All Accounts", key: "f", mods: [.command, .shift],
                              MenuCommand(spec: nil, bare: false, applies: { $0.noDialog && $0.mail.accountState == .ready && !$0.nameStep },
                                          run: { $0.hub.openGlobalSearch() })))
            m.addItem(.separator())
        }
        m.addItem(command("Back to the List", key: "", mods: [],
                          MenuCommand(spec: "⎋", bare: true, applies: { $0.threadOpen })))
        return m
    }

    /// An item that is a key: `spec` as in KeySheetData (`r`, `R` for ⇧R).
    private func item(_ title: String, _ spec: String, applies: @escaping @MainActor (AppModel) -> Bool,
                      title dynamicTitle: (@MainActor (AppModel) -> String)? = nil) -> NSMenuItem {
        let stroke = KeyStroke.sequence(spec).first
        // An upper-case key equivalent is ⇧ and the letter, as the Mac shows it.
        let key = stroke.map { $0.shift ? $0.key.uppercased() : $0.key } ?? ""
        return command(title, key: key, mods: [], MenuCommand(spec: spec, bare: true, applies: applies, title: dynamicTitle))
    }

    private func command(_ title: String, key: String, mods: NSEvent.ModifierFlags, _ c: MenuCommand) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: #selector(runItem(_:)), keyEquivalent: key)
        item.keyEquivalentModifierMask = mods
        item.target = self
        item.representedObject = c
        return item
    }

    @objc private func runItem(_ sender: NSMenuItem) {
        // All Accounts: the row under the cursor is the one the menu is about.
        if model.hub.inAll { model.hub.all.settle() }
        guard let c = sender.representedObject as? MenuCommand, allowed(c) else { return }
        AppLog.info("menu", sender.title)
        if let run = c.run { run(model) } else if let spec = c.spec { MailKeys.press(model, spec) }
    }

    private func allowed(_ c: MenuCommand) -> Bool {
        if c.bare && !model.keysFree { return false }
        return c.applies(model)
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let c = item.representedObject as? MenuCommand else { return true }
        if let t = c.title { item.title = t(model) }
        if let k = c.checked { item.state = k(model) ? .on : .off }
        return allowed(c)
    }
}

// MARK: when a menu item applies

extension AppModel {
    /// The main window has the keyboard.
    var mainWindowKey: Bool { MailMenus.assumeMainKey || NSApp.keyWindow?.identifier?.rawValue == "main" }

    /// No dialog, picker or sheet is open.
    var noDialog: Bool {
        !showHelp && !paletteOpen && statusPicker == nil && deferPicker == nil && agentPicker == nil && question == nil
            && imagePreview == nil && agentAccess.approval == nil && confirm == nil && deleteDraft == nil
            && versionsView == nil && draftPicker == nil && !vimEditing
    }

    /// A bare key can go to the app: the main window has the keyboard, nothing there takes typing, no dialog is open.
    var keysFree: Bool {
        if !MailMenus.assumeMainKey {
            guard let w = NSApp.keyWindow, w.identifier?.rawValue == "main" else { return false }
            if (w.firstResponder as? NSTextView)?.isEditable == true { return false }
            if w.firstResponder is VimTerminalView || w.firstResponder is AgentTerminalView { return false }
        }
        return noDialog && mail.accountState == .ready && !isPaused && !onSetupPage
    }

    /// A list tab or a thread (where the mail keys work).
    var onMailScreen: Bool {
        switch screen {
        case .thread: return true
        case .tab: return link == nil
        default: return false
        }
    }

    var threadOpen: Bool { if case .thread = screen { return true } else { return false } }

    var hasMarked: Bool {
        if case .tab(let n) = screen, Self.mailbox(forTab: n) != nil, link == nil, groupView == nil { return markedCount > 0 }
        return false
    }

    /// The thread the message keys act on: the open one, or the row under the cursor on a list.
    var messageTargetId: String? {
        switch screen {
        case .thread(let id, _): return id
        case .tab(let n):
            guard Self.mailbox(forTab: n) != nil, link == nil, groupView == nil, markedCount == 0,
                  let id = mail.selectedId, mail.filteredRow(id) == nil else { return nil }
            return id
        default: return nil
        }
    }

    /// There is a thread to act on (`group`: a parent topic counts too).
    func messageTarget(group: Bool) -> Bool {
        guard let id = messageTargetId else { return false }
        return group || !ThreadGroup.isGroupId(id)
    }

    var targetTracked: Bool { messageTargetId.map(isTracked) ?? false }
}

// MARK: menu bar menu

/// Shows the Mail look's view or the Terminal look's, following the look setting (the menu bar menu).
struct MailLookSwitch<Mail: View, Terminal: View>: View {
    @ObservedObject var look: LookPrefs
    @ViewBuilder let mail: () -> Mail
    @ViewBuilder let terminal: () -> Terminal

    var body: some View {
        if look.isMail { mail() } else { terminal() }
    }
}

/// The menu bar icon's menu in the Mail look: the tracked counts, the topics that need you, and the app.
struct MailMenuBarView: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var folder: DataFolderMonitor
    @EnvironmentObject private var mail: MailController

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("MOSS Mail").font(MS.font(13, .bold)).foregroundStyle(MS.ink)
                Spacer()
                Text(hub.several ? "\(hub.models.count) accounts" : (mail.account?.email ?? "Not signed in")).font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
            }
            .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 4)
            if !folder.state.isReady {
                HStack(spacing: 8) {
                    Image(systemName: "externaldrive.badge.exclamationmark").foregroundStyle(MS.danger)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Library not found").font(MS.font(12.5, .semibold)).foregroundStyle(MS.danger)
                        Text(AppModel.tildePath(folder.path)).font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
                    }
                    Spacer()
                }
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(MS.dangerBg))
                .padding(.horizontal, 8).padding(.vertical, 4)
            }
            if hub.several {
                MailMenuBarAccounts()
                MailMenuSeparator()
                MailAccountsStatus().padding(.horizontal, 14).padding(.vertical, 3)
            } else if mail.accountState == .ready {
                MailMenuBarTracked(tracking: model.tracking) { id in
                    model.showMainWindow()
                    model.openThread(id)
                } openTracked: {
                    model.showMainWindow()
                    model.goTab(2)
                }
                MailMenuSeparator()
                HStack(spacing: 6) {
                    MailFetchStatus()
                    Text("· Inbox \(mail.inboxTopics)").font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 14).padding(.vertical, 3)
            }
            MailMenuSeparator()
            VStack(spacing: 0) {
                MailMenuBarItem(title: "Open MOSS Mail", icon: "envelope", key: "⌥⌘M") { model.showMainWindow() }
                MailMenuBarItem(title: "Sessions", icon: "sparkles") { model.showMainWindow(); model.goTab(7) }
                MailMenuBarItem(title: "Settings…", icon: "gearshape", key: "⌘,") { model.openSettings() }
                UpdateMenuItem { title in
                    MailMenuBarItem(title: title, icon: "arrow.down.circle") { model.updateFromMenu() }
                }
                MailMenuSeparator()
                MailMenuBarItem(title: "Quit MOSS Mail", icon: "power", key: "⌘Q") { NSApp.terminate(nil) }
            }
            .padding(.horizontal, 6)
        }
        .padding(.bottom, 6)
        .frame(width: 396)
        .background(MS.popBg)
    }
}

/// The four open statuses as tiles, then the topics that need you (new responses, replies owed, follow-ups).
private struct MailMenuBarTracked: View {
    @ObservedObject var tracking: TrackingCenter
    let open: (String) -> Void
    let openTracked: () -> Void

    var body: some View {
        let needs = tracking.needsYou
        VStack(alignment: .leading, spacing: 0) {
            MailMenuBarTiles(count: tracking.count, openTracked: openTracked)
            if !needs.isEmpty {
                MailMenuHead(text: "Needs you").padding(.horizontal, 6)
                VStack(spacing: 0) {
                    ForEach(needs.prefix(6), id: \.0.id) { row, s in
                        MailMenuBarTopic(row: row, status: s, from: tracking.state(row.id)?.responseFrom) { open(row.id) }
                    }
                }
                .padding(.horizontal, 6)
                if needs.count > 6 {
                    Button("\(needs.count - 6) more in Tracked", action: openTracked)
                        .buttonStyle(MSButtonStyle(kind: .link, small: true))
                        .padding(.horizontal, 10)
                }
            } else {
                MailMenuBarQuiet()
            }
        }
    }
}

private struct MailMenuBarQuiet: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark.circle").foregroundStyle(MS.ok)
            Text("Nothing needs you right now").foregroundStyle(MS.ink3)
        }
        .font(MS.small).padding(.horizontal, 14).padding(.vertical, 6)
    }
}

extension TrackingCenter {
    /// New responses, replies owed and follow-ups, in that order.
    var needsYou: [(ThreadRow, TrackStatus)] {
        newResponses.map { ($0, .newResponse) } + repliesOwed.map { ($0, .replyOwed) } + rows(.followUp).map { ($0, .followUp) }
    }
}

/// Several accounts: the counts of all of them, then what needs you, under its account. Accounts with nothing are left out.
private struct MailMenuBarAccounts: View {
    @EnvironmentObject private var hub: AccountHub
    /// The one on screen; the others come through the hub.
    @EnvironmentObject private var model: AppModel
    private static let most = 4

    var body: some View {
        let busy = hub.models.map { (model: $0, needs: $0.tracking.needsYou) }.filter { !$0.needs.isEmpty }
        VStack(alignment: .leading, spacing: 0) {
            MailMenuBarTiles(count: { s in hub.models.reduce(0) { $0 + $1.tracking.count(s) } }) { go(busy.first?.model ?? model) { $0.goTab(2) } }
            if busy.isEmpty { MailMenuBarQuiet() }
            ForEach(busy, id: \.model.id) { m, needs in
                let color = hub.color(of: m)
                HStack(spacing: 7) {
                    AccountTile(letter: m.accountLetter, color: color, size: 19)
                    Text(m.accountTitle).font(MS.font(13, .bold)).foregroundStyle(color.text).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 5).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(color.soft))
                .padding(.horizontal, 8).padding(.top, 5).padding(.bottom, 2)
                .accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(needs.prefix(Self.most), id: \.0.id) { row, s in
                        MailMenuBarTopic(row: row, status: s, from: m.tracking.state(row.id)?.responseFrom) { go(m) { $0.openThread(row.id) } }
                    }
                }
                .padding(.horizontal, 6)
                if needs.count > Self.most {
                    Button("\(needs.count - Self.most) more in \(m.accountTitle)") { go(m) { $0.goTab(2) } }
                        .buttonStyle(MSButtonStyle(kind: .link, small: true))
                        .padding(.horizontal, 10)
                }
            }
        }
    }

    private func go(_ m: AppModel, _ then: @escaping (AppModel) -> Void) {
        hub.openMainWindow?()
        hub.bring(m) { then(m) }
    }
}

/// One line for all accounts: when the last of them was updated, or which one has a problem.
private struct MailAccountsStatus: View {
    @EnvironmentObject private var hub: AccountHub
    @EnvironmentObject private var mail: MailController

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { ctx in
            let bad = hub.models.first { $0.mail.signInEnded } ?? hub.models.first { $0.mail.isStalled }
            HStack(spacing: 6) {
                Circle().fill(bad == nil ? MS.dot : MS.danger).frame(width: 7, height: 7)
                Text(bad.map { m in
                    "\(m.accountTitle): " + (m.mail.signInEnded ? "Google ended the sign-in" : "not updated for \(Format.span(ctx.date.timeIntervalSince(m.mail.stalledSince ?? ctx.date)))")
                } ?? all(ctx.date))
                    .font(MS.small).foregroundStyle(bad == nil ? MS.muted : MS.danger).lineLimit(1)
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                guard let bad else { hub.models.forEach { $0.mail.retryNow() }; return }
                hub.openMainWindow?()
                hub.bring(bad)
            }
            .help(bad == nil ? "Fetch now, in every account" : "Show this account")
        }
    }

    private func all(_ now: Date) -> String {
        let ready = hub.models.filter { !$0.setupUnfinished }
        guard ready.allSatisfy({ $0.mail.lastFetchAt != nil }), let last = ready.compactMap(\.mail.lastFetchAt).min() else { return "Updating…" }
        let ago = now.timeIntervalSince(last)
        return "All accounts updated " + (ago < 60 ? "just now" : "\(Format.span(ago)) ago")
    }
}

private struct MailMenuBarTiles: View {
    let count: (TrackStatus) -> Int
    let openTracked: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach([TrackStatus.newResponse, .replyOwed, .followUp, .waiting], id: \.self) { s in tile(s) }
        }
        .padding(.horizontal, 8).padding(.vertical, 6)
    }

    private func tile(_ s: TrackStatus) -> some View {
        let n = count(s)
        let c = MailStatus.colors(s)
        return Button(action: openTracked) {
            VStack(alignment: .leading, spacing: 1) {
                Text("\(n)").font(MS.font(20, .bold)).foregroundStyle(n > 0 ? c.fg : MS.faint).contentTransition(.numericText())
                Text(Self.short(s)).font(MS.font(11)).foregroundStyle(MS.ink3).lineLimit(1).minimumScaleFactor(0.8)
            }
            .padding(.horizontal, 8).padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(n > 0 ? (c.bg ?? MS.subtle) : MS.subtle))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(MailStatus.label(s)): \(n) · open Tracked")
    }

    private static func short(_ s: TrackStatus) -> String {
        switch s {
        case .newResponse: return "New response"
        case .replyOwed: return "Needs a reply"
        case .followUp: return "Follow up"
        case .waiting: return "Waiting"
        default: return MailStatus.label(s)
        }
    }
}

private struct MailMenuBarTopic: View {
    let row: ThreadRow
    let status: TrackStatus
    let from: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Avatar(name: from ?? row.lastFrom, email: row.lastFromEmail, size: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.subject.isEmpty ? "(no subject)" : row.subject).font(MS.font(13, .semibold)).foregroundStyle(MS.ink).lineLimit(1)
                    Text("\(from ?? row.lastFrom) · \(Format.when(row.lastDate))").font(MS.small).foregroundStyle(MS.muted).lineLimit(1)
                }
                Spacer(minLength: 6)
                StatusChip(status: status, label: status == .followUp ? "Follow up" : nil)
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(hovering ? MS.hover : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

private struct MailMenuBarItem: View {
    let title: String
    let icon: String
    var key: String?
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: icon).font(MS.font(12.5, .medium)).foregroundStyle(hovering ? .white : MS.ink3).frame(width: 16)
                Text(title).font(MS.body).foregroundStyle(hovering ? .white : MS.ink)
                Spacer()
                if let key { Text(key).font(MS.small).foregroundStyle(hovering ? Color.white.opacity(0.8) : MS.faint) }
            }
            .padding(.horizontal, 10).frame(height: 28)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovering ? MS.btn : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}
