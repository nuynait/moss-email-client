import AppKit
import MossMailCore
import SwiftUI

// ⌘K, the command list (this is the Mail look's; App/TerminalPalette.swift draws the same list in the Terminal look): every action that makes sense on the screen it was opened from, the tabs, the
// app's settings, and topics whose subject or sender matches what is typed. It takes every key while open, as the
// help sheet does: typing filters, ↑ ↓ (⌃N ⌃P, tab) move, ↩ runs, esc or ⌘K closes. An action runs its key
// through AppModel.handle, so it does exactly what the key does.

@MainActor
final class MailPalette: ObservableObject {
    static let shared = MailPalette()

    enum Section: Int, CaseIterable {
        case actions, writing, mail, topics, go, app

        var title: String {
            switch self {
            case .actions: return "Actions"
            case .writing: return "Writing"
            case .mail: return "Mail"
            case .topics: return "Topics"
            case .go: return "Go to"
            case .app: return "MOSS Mail"
            }
        }
    }

    struct Command: Identifiable {
        let id: String
        let title: String
        let icon: String
        var key: String?
        let section: Section
        var keywords = ""
        var row: ThreadRow?
        var status: TrackStatus?
        /// All Accounts: whose topic it is.
        var account: AppModel?
        var checked = false
        let run: @MainActor () -> Void
    }

    struct Group: Identifiable {
        let section: Section
        let items: [Command]
        var id: Int { section.rawValue }
    }

    @Published var query = "" {
        didSet { if query != oldValue { selected = 0; refilter() } }
    }
    @Published var selected = 0
    @Published private(set) var groups: [Group] = []
    /// The topic the actions work on ("Actions · Friday tasting").
    @Published private(set) var context: String?

    private var all: [Command] = []
    private var topics: [ListRow] = []
    private weak var model: AppModel?

    var flat: [Command] { groups.flatMap(\.items) }

    /// AppModel.openPalette: the commands for the screen it is opened from.
    func reset(model: AppModel) {
        self.model = model
        context = nil
        all = commands(model)
        var seen = Set<String>()
        topics = (model.listed + model.hub.shown.flatMap { m in m.tracking.trackedRows.map { ListRow(m, $0, all: model.hub.inAll) } }).filter { seen.insert($0.id).inserted }
        if query.isEmpty { refilter() } else { query = "" }
        selected = 0
    }

    // MARK: keys

    /// Every key while the list is open (AppModel.handle sends them all here).
    func handle(_ e: NSEvent, model: AppModel) {
        let f = e.modifierFlags.intersection([.command, .option, .control, .shift])
        let c = (e.charactersIgnoringModifiers ?? "").lowercased()
        switch e.keyCode {
        case 53: model.paletteOpen = false; return
        case 36, 76: if flat.indices.contains(selected) { run(flat[selected]) }; return
        case 125: move(1); return
        case 126: move(-1); return
        case 48: move(f.contains(.shift) ? -1 : 1); return
        case 51:
            if f.contains(.command) || f.contains(.option) { query = "" } else if !query.isEmpty { query.removeLast() }
            return
        default: break
        }
        if f == [.command] {
            switch c {
            case "k": model.paletteOpen = false
            case "w": model.paletteOpen = false; NSApp.keyWindow?.performClose(nil)
            case "q": NSApp.terminate(nil)
            default: break
            }
            return
        }
        if f == [.control] {
            if c == "n" || c == "j" { move(1) }
            if c == "p" || c == "k" { move(-1) }
            if c == "u" { query = "" }
            return
        }
        if f.contains(.command) || f.contains(.control) { return }
        if let t = e.characters, let ch = t.unicodeScalars.first, ch.value >= 32, ch.value != 127, ch.value < 0xF700 {
            query += t
        }
    }

    func move(_ delta: Int) {
        let n = flat.count
        guard n > 0 else { return }
        selected = (selected + delta + n) % n
    }

    func run(_ c: Command) {
        model?.paletteOpen = false
        // A topic's title is mail.
        AppLog.info("command", c.section == .topics ? "a topic" : c.id.hasPrefix("library:") ? "another library" : c.title)
        c.run()
    }

    // MARK: filtering

    private func refilter() {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        var out: [Group] = []
        for s in Section.allCases {
            var items: [Command]
            if s == .topics {
                items = q.count < 2 ? [] : topicMatches(q)
            } else {
                let base = all.filter { $0.section == s }
                items = q.isEmpty ? base : base.compactMap { c in Self.score(c.title + " " + c.keywords, q).map { (c, $0) } }
                    .sorted { $0.1 < $1.1 }.map(\.0)
            }
            if !items.isEmpty { out.append(Group(section: s, items: items)) }
        }
        // Typing puts the best match first: the group with the best score moves up.
        if !q.isEmpty {
            out.sort { a, b in
                let sa = a.items.first.flatMap { Self.score($0.title + " " + $0.keywords, q) } ?? 9
                let sb = b.items.first.flatMap { Self.score($0.title + " " + $0.keywords, q) } ?? 9
                return sa == sb ? a.section.rawValue < b.section.rawValue : sa < sb
            }
        }
        groups = out
        if selected >= flat.count { selected = 0 }
    }

    /// 0 starts with the text, 1 a word does, 2 contains it, 3 has every word; nil no match.
    static func score(_ text: String, _ q: String) -> Int? {
        let t = text.lowercased()
        if t.hasPrefix(q) { return 0 }
        if t.contains(" " + q) { return 1 }
        if t.contains(q) { return 2 }
        let words = q.split(separator: " ")
        if words.count > 1, words.allSatisfy({ t.contains($0) }) { return 3 }
        return nil
    }

    private func topicMatches(_ q: String) -> [Command] {
        guard let model else { return [] }
        var scored: [(ListRow, Int)] = []
        for r in topics {
            if let s = Self.score(r.row.subject, q) ?? Self.score(r.row.lastFrom, q).map({ $0 + 1 }) { scored.append((r, s)) }
            if scored.count > 400 { break }
        }
        return scored.sorted { $0.1 == $1.1 ? $0.0.row.lastDate > $1.0.row.lastDate : $0.1 < $1.1 }.prefix(6).map { l, _ in
            let r = l.row, owner = l.model
            return Command(id: "topic:" + l.id, title: r.subject.isEmpty ? "(no subject)" : r.subject, icon: "envelope", section: .topics,
                    row: r, status: owner.tracking.state(r.id)?.status, account: model.hub.inAll ? owner : nil) { [weak owner] in
                guard let owner else { return }
                owner.hub.bringHere(owner) { owner.openThread(r.id) }
            }
        }
    }

    // MARK: the commands

    private func commands(_ m: AppModel) -> [Command] {
        var out: [Command] = []
        /// A command that is a key: it runs the key, and shows it.
        func key(_ title: String, _ icon: String, _ spec: String, _ s: Section, _ keywords: String = "") {
            out.append(Command(id: "\(s.rawValue):\(spec):\(title)", title: title, icon: icon, key: MailKeys.shown(spec), section: s,
                               keywords: keywords) { [weak m] in if let m { MailKeys.press(m, spec) } })
        }
        func act(_ id: String, _ title: String, _ icon: String, key: String? = nil, _ s: Section, _ keywords: String = "",
                 checked: Bool = false, _ run: @escaping @MainActor () -> Void) {
            out.append(Command(id: id, title: title, icon: icon, key: key, section: s, keywords: keywords, checked: checked, run: run))
        }

        let ready = m.mail.accountState == .ready && !m.isPaused && !m.nameStep
        if m.canShowFiltered {
            key(m.filteredShown ? "Hide filtered-out mail" : "Show filtered-out mail", "line.3.horizontal.decrease.circle", "f", .actions,
                "gmail filter robots not downloaded skipped")
        }
        if m.send.canUndo {
            key("Undo the send", "arrow.uturn.backward", "u", .actions, "cancel stop back draft")
            key("Send now", "paperplane", "⌘⇧↩", .actions, "without waiting")
        }
        if ready {
            switch m.screen {
            case .thread(let id, _):
                context = m.subject(id)
                messageActions(m, id: id, inThread: true, key: key)
            case .tab(let n) where AppModel.mailbox(forTab: n) != nil && m.link == nil && m.groupView == nil:
                if m.markedCount > 0 {
                    context = "\(m.markedCount) selected"
                    key("Archive the selected", "archivebox", "e", .actions, "done")
                    key("Summarize the selected", "sparkle", "S", .actions, "agent summary ai")
                    key("Link the selected into one topic", "link", "l", .actions, "group merge")
                    key("Clear the selection", "xmark.circle", "⎋", .actions, "deselect")
                } else if let id = m.mail.selectedId, let r = m.mail.filteredRow(id) {
                    context = r.subject
                    key("Download", "arrow.down.circle", "↩", .actions, "open read get")
                    key("Download and track", "bookmark", "L", .actions, "label follow")
                    key("Make a Gmail filter for this sender…", "line.3.horizontal.decrease.circle", "E", .actions, "exclude stop block skip")
                } else if let id = m.mail.selectedId {
                    context = m.subject(id)
                    key("Open", "arrow.up.right.square", "↩", .actions, "read")
                    if !ThreadGroup.isGroupId(id) { messageActions(m, id: id, inThread: false, key: key) }
                    else {
                        key("Archive the topic", "archivebox", "e", .actions, "done")
                        key(m.isTracked(id) ? "Stop tracking" : "Track", m.isTracked(id) ? "bookmark.slash" : "bookmark", "L", .actions, "label follow")
                        if m.isTracked(id) { key("Defer…", "clock", "d", .actions, "snooze later wait") }
                        key("Summarize the topic", "sparkle", "S", .actions, "agent summary ai")
                        key("Mark the whole topic as read", "envelope.open", "I", .actions, "seen")
                    }
                    key("Select", "checkmark.circle", "x", .actions, "mark check")
                }
            case .draft:
                key("Send", "paperplane", "⌘↩", .writing, "email mail")
                key("Save a version", "square.and.arrow.down", "⌘s", .writing, "keep")
                key("Versions", "clock.arrow.circlepath", "⌘y", .writing, "history restore")
                key("Drafts on this topic", "tray.full", "⌘o", .writing, "other")
                key("New draft on this topic", "square.and.pencil", "⌘n", .writing)
                key("Reply to all", "arrowshape.turn.up.left.2", "⌘⇧R", .writing, "recipients everyone toggle")
                key("Attach a file", "paperclip", "⌘⇧A", .writing, "attachment")
                key("Show Bcc", "person.2", "⌘⇧B", .writing, "blind copy")
                key("Insert a code block", "chevron.left.forwardslash.chevron.right", "⌘⇧C", .writing, "snippet")
                key("Edit in Vim", "terminal", "⌘e", .writing, "editor")
                key("Delete the draft", "trash", "⌘⌫", .writing, "discard remove")
                key("Close the draft", "xmark", "⎋", .writing, "back")
            default: break
            }
            switch m.screen {
            case .tab, .thread:
                key("New email", "square.and.pencil", "c", .mail, "compose write message")
                act("find", "Search this page", "doc.text.magnifyingglass", key: "⌘F", .mail, "find words here") { [weak m] in m?.openFind() }
                act("findMail", "Search all mail", "magnifyingglass", key: "⌘F ⇥", .mail, "find gmail online server everywhere") { [weak m] in m?.findInMail() }
                key("Undo", "arrow.uturn.backward", "u", .mail, "back revert")
                if m.hub.several {
                    act("global", "Search all accounts", "globe", key: "⌘⇧F", .mail, "global find every account") { [weak m] in m?.hub.openGlobalSearch() }
                }
                act("fetch", "Fetch mail now", "arrow.clockwise", key: "⌘R", .mail, "refresh sync update") { [weak m] in
                    m?.fetchNow()
                }
                let current: Int? = { if case .tab(let n) = m.screen { return n } else { return nil } }()
                for (i, t) in MailTabs.titles.enumerated() where i + 1 != current {
                    key(t, Self.tabIcon(i + 1), "\(i + 1)", .go, "tab")
                }
            default: break
            }
        }
        if m.hub.several {
            if m.hub.all.isPossible, !m.hub.inAll {
                act("account:all", "Go to All Accounts", "person.2.crop.square.stack", key: "⌘0", .go, "switch every one list mixed") { [weak m] in m?.hub.showAll() }
            }
            for (i, a) in m.hub.models.enumerated() where m.hub.inAll || a !== m {
                act("account:\(i)", "Go to the account \(a.accountTitle)", "person.crop.circle", key: i < 9 ? "⌘\(i + 1)" : nil, .go, "switch \(a.mail.account?.email ?? "")") { [weak m, weak a] in
                    if let m, let a { m.hub.show(a) }
                }
            }
        }
        if let f = m.hub.update.notes.first {
            act("noteAgain", "Try the library update again", "arrow.clockwise", .app, "failed part migration") { [weak m] in m?.hub.update.tryNoteAgain() }
            if f.agentCanHelp { act("noteAgent", "Ask an agent to fix the library update…", "sparkle", .app, "repair failed migration") { [weak m] in m?.hub.update.askAgentAboutNote() } }
            act("noteClose", "Close the note about the library update", "xmark.circle", .app, "hide") { [weak m] in m?.hub.update.closeNote() }
        }
        act("addAccount", "Add account…", "plus.circle", .app, "another gmail workspace sign in") { [weak m] in m?.hub.add() }
        act("settings", "Settings…", "gearshape", key: "⌘,", .app, "preferences options account") { [weak m] in m?.openSettings() }
        act("help", "Keyboard shortcuts", "keyboard", key: "?", .app, "help keys") { [weak m] in m?.openHelp() }
        act("diagnostics", "Export diagnostics…", "stethoscope", .app, "logs log zip bug crash problem environment version support") { [weak m] in m?.openDiagnostics() }
        act("report", "Report a problem…", "exclamationmark.bubble", .app, "bug issue github crash feedback help support") { Diagnostics.report() }
        act("openLibrary", "Open library…", "folder", .app, "data folder switch another restore backup") { [weak m] in m?.openLibrary() }
        act("newLibrary", "New library…", "folder.badge.plus", .app, "data folder create empty") { [weak m] in m?.newLibrary() }
        act("backUpLibrary", "Back up library…", "externaldrive.badge.timemachine", .app, "data folder backup copy save export") { [weak m] in m?.backUpLibrary() }
        for path in m.otherLibraries {
            act("library:\(path)", "Open library: \(path)", "folder", .app, "recent data folder switch") { [weak m] in m?.openRecentLibrary(path) }
        }
        if m.look.isMail {
            act("list", m.look.showList ? "Hide the topic list" : "Show the topic list", "sidebar.left", key: "⌃⌘S", .app, "sidebar split") { [weak m] in
                guard let m else { return }
                withAnimation(MS.spring) { m.look.showList.toggle() }
            }
            act("fade", "Fade the side without the keys", "rectangle.lefthalf.inset.filled", .app, "dim focus split list thread",
                checked: m.look.dimInactiveSide) { [weak m] in
                m?.look.dimInactiveSide.toggle()
            }
            for a in AppAppearance.allCases {
                act("appearance:\(a.rawValue)", "Appearance: \(a.title)", a == .dark ? "moon" : (a == .light ? "sun.max" : "circle.lefthalf.filled"),
                    .app, "theme dark light mode color", checked: m.look.appearance == a) { [weak m] in m?.look.appearance = a }
            }
            act("terminal", "Switch to the Terminal look", "terminal", .app, "keyboard classic") { [weak m] in m?.switchLook(to: .terminal) }
        } else {
            act("mailLook", "Switch to the Mail look", "envelope", .app, "friendly buttons light") { [weak m] in m?.switchLook(to: .mail) }
        }
        return out
    }

    /// Reply, archive, track, status, defer … for a thread (open, or the row under the cursor).
    private func messageActions(_ m: AppModel, id: String, inThread: Bool, key: (String, String, String, Section, String) -> Void) {
        let tracked = m.isTracked(id)
        key("Reply", "arrowshape.turn.up.left", "r", .actions, "answer respond")
        key("Reply all", "arrowshape.turn.up.left.2", "R", .actions, "answer everyone")
        if inThread { key("Forward", "arrowshape.turn.up.right", "F", .actions, "send on") }
        key("Archive", "archivebox", "e", .actions, "done remove inbox")
        key(tracked ? "Stop tracking" : "Track", tracked ? "bookmark.slash" : "bookmark", "L", .actions, "label follow")
        if tracked {
            key("Change status…", "flag", "t", .actions, "done cancelled waiting reply automatic")
            key("Defer…", "clock", "d", .actions, "snooze later wait remind")
        }
        key(inThread ? "Summarize the message" : "Summarize the topic", "sparkle", "S", .actions, "agent summary ai")
        key("Mark as unread", "envelope.badge", "U", .actions, "new")
        if !inThread { key("Mark as read", "envelope.open", "I", .actions, "seen") }
        if inThread {
            key("Show the whole message", "doc.text", "v", .actions, "full quoted history")
            key("Show images", "photo", "m", .actions, "pictures inline")
            key("View as web page", "globe", "h", .actions, "html original")
            key("Open or close the message", "rectangle.expand.vertical", "o", .actions, "expand collapse")
        }
        key("Make a Gmail filter for this sender…", "line.3.horizontal.decrease.circle", "E", .actions, "exclude stop block skip fetch rule")
        if inThread { key("Back to the list", "chevron.left", "⎋", .actions, "close") }
    }

    static func tabIcon(_ n: Int) -> String {
        ["tray", "bookmark", "hourglass", "doc.text", "paperplane", "tray.2", "sparkles", "magnifyingglass", "checkmark.circle"][max(0, min(8, n - 1))]
    }
}

// MARK: view

struct MailPaletteView: View {
    @ObservedObject var palette: MailPalette
    @State private var hovered: String?

    private let rowHeight: CGFloat = 32
    private let headHeight: CGFloat = 26

    var body: some View {
        let groups = palette.groups
        let height = groups.reduce(CGFloat(12)) { $0 + headHeight + CGFloat($1.items.count) * rowHeight }
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").font(MS.font(16, .medium)).foregroundStyle(MS.muted)
                HStack(spacing: 1) {
                    if palette.query.isEmpty {
                        RoundedRectangle(cornerRadius: 1).fill(MS.btn).frame(width: 1.5, height: 19)
                        Text("Type a command, a tab or a topic").foregroundStyle(MS.faint).padding(.leading, 2)
                    } else {
                        Text(palette.query).foregroundStyle(MS.ink)
                        RoundedRectangle(cornerRadius: 1).fill(MS.btn).frame(width: 1.5, height: 19)
                    }
                }
                .font(MS.font(16)).lineLimit(1)
                Spacer(minLength: 8)
                Kbd("esc")
            }
            .padding(.horizontal, 16).frame(height: 52)
            Rectangle().fill(MS.line).frame(height: 1)
            if groups.isEmpty {
                VStack(spacing: 6) {
                    Text("No command matches “\(palette.query)”").font(MS.body).foregroundStyle(MS.muted)
                    Text("⌫ deletes · esc closes").font(MS.small).foregroundStyle(MS.faint)
                }
                .frame(maxWidth: .infinity).frame(height: 96)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(Array(groups.enumerated()), id: \.element.id) { gi, g in
                                let start = groups[..<gi].reduce(0) { $0 + $1.items.count }
                                head(g)
                                ForEach(Array(g.items.enumerated()), id: \.element.id) { i, c in
                                    row(c, on: start + i == palette.selected).id(c.id)
                                }
                            }
                        }
                        .padding(6)
                    }
                    .frame(height: min(height, 430))
                    .onChange(of: palette.selected) { _, i in
                        let f = palette.flat
                        if f.indices.contains(i) { proxy.scrollTo(f[i].id) }
                    }
                }
            }
        }
        .animation(MS.quick, value: palette.selected)
    }

    private func head(_ g: MailPalette.Group) -> some View {
        HStack(spacing: 4) {
            Text(g.section.title.uppercased())
            if g.section == .actions || g.section == .writing, let c = palette.context {
                Text("· " + c).lineLimit(1).textCase(nil)
            }
        }
        .font(MS.font(11, .semibold)).kerning(0.3).foregroundStyle(MS.muted)
        .padding(.horizontal, 10).frame(height: headHeight, alignment: .bottomLeading).padding(.bottom, 0)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ c: MailPalette.Command, on: Bool) -> some View {
        Button { palette.run(c) } label: {
            HStack(spacing: 10) {
                if let r = c.row {
                    Avatar(name: r.lastFrom, email: r.lastFromEmail, size: 22)
                } else {
                    Image(systemName: c.icon).font(MS.font(13, .medium)).foregroundStyle(on ? .white : MS.ink3).frame(width: 22)
                }
                Text(c.title).font(MS.font(13, on ? .medium : .regular)).foregroundStyle(on ? .white : MS.ink).lineLimit(1)
                if let r = c.row {
                    Text(r.lastFrom).font(MS.small).foregroundStyle(on ? Color.white.opacity(0.75) : MS.muted).lineLimit(1)
                }
                if c.checked {
                    Image(systemName: "checkmark").font(MS.font(11, .bold)).foregroundStyle(on ? .white : MS.accent)
                }
                Spacer(minLength: 8)
                if let a = c.account {
                    let color = a.hub.color(of: a)
                    AccountTile(letter: a.accountLetter, color: color, size: 16)
                    Text(a.accountTitle).font(MS.font(12, .semibold)).foregroundStyle(on ? .white : color.text).lineLimit(1).fixedSize()
                }
                if let s = c.status { StatusChip(status: s) }
                if let k = c.key {
                    Text(k).font(MS.font(12)).foregroundStyle(on ? Color.white.opacity(0.8) : MS.faint)
                }
            }
            .padding(.horizontal, 10).frame(height: rowHeight)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(on ? MS.btn : (hovered == c.id ? MS.hover : .clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 ? c.id : (hovered == c.id ? nil : hovered) }
    }
}
