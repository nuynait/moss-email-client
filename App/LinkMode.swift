import AppKit
import MossMailCore

/// `l` in a list: the topics that become one (DESIGN.md §31, §47). A card on top of the list names them, first the one `l`
/// was pressed on; `l` checks others, on this page, on another one or in all mail; `o` looks inside one, `↩` links, `esc`
/// cancels.
struct LinkMode: Equatable {
    /// The thread `l` was pressed on, or the group being edited.
    let anchor: String
    /// The group being edited: its threads are listed first, checked.
    let editing: String?
    /// Thread ids, and parent rows of other groups (all their threads join), in the order they were checked.
    private(set) var checked: [String]
    /// Everything that was checked at some time: it stays in the list on every page, so the keys can check it again.
    private(set) var seen: [String]
    /// Checked email that was only in Gmail, until it is on this Mac.
    var coming: [String: Coming] = [:]
    /// `↩` was pressed: it links as soon as the downloads are in.
    var waiting = false
    /// The row the keys were on before "All mail".
    var cursor: String?

    struct Coming: Equatable {
        let row: ThreadRow
        var failed: String?
    }

    init(anchor: String, editing: String?, checked: [String]) {
        self.anchor = anchor
        self.editing = editing
        self.checked = checked
        seen = checked
    }

    mutating func set(_ id: String, _ on: Bool) {
        waiting = false
        checked.removeAll { $0 == id }
        guard on else { return }
        checked.append(id)
        if !seen.contains(id) { seen.append(id) }
    }

    /// Checked and not on this Mac yet.
    var missing: [String] { checked.filter { coming[$0] != nil } }
}

struct LinkItem: Identifiable {
    /// Where the list shows it: under the group being edited, checked on another page, on this tab, in the results of all mail.
    enum Role { case child, elsewhere, other, found, foundInGmail }

    /// Only in Gmail.
    enum Far: Equatable { case there, coming, failed(String), gone }

    let row: ThreadRow
    let role: Role
    var far: Far?
    /// "Inbox", "Finished": where a result is.
    var place: String?
    var id: String { row.id }
}

/// The subtopic list of a parent topic (`o` on it).
struct GroupViewState: Equatable {
    var gid: String
    var row = 0
}

struct Question {
    let text: String
    let detail: String
    let noNotice: String
    let yes: () -> Void
    /// Runs on any other key, besides the notice.
    var no: (() -> Void)?

    init(text: String, detail: String, noNotice: String, yes: @escaping () -> Void, no: (() -> Void)? = nil) {
        self.text = text; self.detail = detail; self.noNotice = noNotice; self.yes = yes; self.no = no
    }
}

extension AppModel {
    // MARK: link mode

    func startLink(_ id: String) {
        guard mail.account != nil else { return }
        // A thread already in a group (from search) edits that group.
        if let g = ThreadGroup.isGroupId(id) ? groups.group(id) : groups.group(of: id) {
            link = LinkMode(anchor: g.id, editing: g.id, checked: groups.children(g.id).map(\.id))
        } else {
            link = LinkMode(anchor: id, editing: nil, checked: [])
        }
        mail.selectedId = linkItems().first?.id
    }

    /// The list in link mode: the topics of this page, or what a search of all mail found. The topic `l` was pressed on is
    /// only in the card.
    func linkItems() -> [LinkItem] {
        guard let link else { return [] }
        if linkInMail { return linkFound() }
        var out: [LinkItem] = [], shown: Set = [link.anchor]
        if let gid = link.editing { for k in groups.children(gid) where shown.insert(k.id).inserted { out.append(LinkItem(row: k, role: .child, place: place(k.id, labels: k.labelIds))) } }
        let here = mail.visibleRows, onPage = Set(here.map(\.id))
        for id in link.seen where !onPage.contains(id) && !shown.contains(id) {
            guard let r = linkRow(id) else { continue }
            shown.insert(id)
            out.append(LinkItem(row: r, role: .elsewhere, far: far(id), place: place(id, labels: r.labelIds)))
        }
        for r in here where !shown.contains(r.id) {
            out.append(LinkItem(row: r, role: .other, far: far(r.id) ?? (mail.filteredRow(r.id) != nil ? .there : nil)))
        }
        return out
    }

    func far(_ id: String) -> LinkItem.Far? { link?.coming[id].map { c in c.failed.map { .failed($0) } ?? .coming } }

    /// A checked topic's row, wherever it is.
    func linkRow(_ id: String) -> ThreadRow? {
        ThreadGroup.isGroupId(id) ? groups.parentRow(id) : link?.coming[id]?.row ?? groups.row(id)
    }

    /// The threads that become one topic.
    private func linkThreads(_ l: LinkMode) -> [String] {
        let kids = l.editing.flatMap { groups.group($0)?.threadIds } ?? []
        // The ones that stay keep their order, so a list that is as before counts as unchanged.
        return (l.editing == nil ? [l.anchor] : kids.filter(l.checked.contains))
            + l.checked.filter { !kids.contains($0) }.flatMap { ThreadGroup.isGroupId($0) ? groups.group($0)?.threadIds ?? [] : [$0] }
    }

    /// Too few are left for a topic: `↩` takes it apart.
    var linkTakesApart: Bool { link.map { $0.editing != nil && linkThreads($0).count < 2 } ?? false }

    /// What the button and the hint of `↩` say.
    func linkTitle(_ words: (Int) -> String) -> String {
        guard let l = link else { return "Link" }
        if l.editing != nil { return linkTakesApart ? "Unlink" : "Save" }
        return l.checked.isEmpty ? "Link" : words(l.checked.count + 1)
    }

    func handleLink(_ l: LinkMode, chars: String, shift: Bool, isReturn: Bool) -> Bool {
        func move(_ d: Int) {
            let items = linkItems()
            guard !items.isEmpty else { return }
            let i = items.firstIndex { $0.id == mail.selectedId } ?? (d > 0 ? -1 : 0)
            mail.selectedId = items[max(0, min(items.count - 1, i + d))].id
        }
        if let n = Int(chars), (1...9).contains(n), n != 4, n != 7, n != 8 { goTab(n); return true }
        if isReturn {
            // The held key that searched, or that marked the matches, doesn't link too.
            if shift, linkInMail { enterGmail(linkResults.current?.query ?? find.text) } else { finishLink() }
            return true
        }
        switch (chars.lowercased(), shift) {
        case ("j", false): move(1)
        case ("k", false): move(-1)
        case ("g", true): selectEdge(last: true)
        case ("l", false), (" ", false): if let id = mail.selectedId { toggleLink(id) }
        case ("o", false): if let id = mail.selectedId { lookInside(id) }
        case (".", false) where linkInMail: linkResults.stop()
        default:
            mail.notice = "linking · l check · o look · ↩ link · esc \(linkInMail ? "back" : "cancel")"
        }
        return true
    }

    /// `l`, or a click on a row. An email that is only in Gmail downloads as it is checked.
    func toggleLink(_ id: String) {
        guard let l = link else { return }
        if id == l.anchor { mail.notice = "this is the topic you are linking from · it can't link to itself"; return }
        if l.checked.contains(id) { link?.set(id, false); return }
        let item = linkItems().first { $0.id == id }
        if item?.far == .gone { mail.notice = "Gmail no longer has this email"; return }
        link?.set(id, true)
        if let item, let far = item.far, far != .coming { bring(item) }
    }

    /// `l` inside a topic that was looked into: it is checked, and the list is back.
    func toggleLinkInside(_ id: String) {
        toggleLink(id)
        if case .thread = screen { closeThread() } else if let g = groupView { groupView = nil; mail.selectedId = g.gid }
    }

    /// `o`, or Look Inside.
    func lookInside(_ id: String) {
        if linkItems().first(where: { $0.id == id })?.far != nil { mail.notice = "this email is only in Gmail · l checks and downloads it"; return }
        let search = linkInMail ? linkResults.current : nil
        openThread(id)
        guard let search else { return }
        // Its words are marked inside, and `esc` comes back to the results.
        if case .thread(id, _) = screen {} else if groupView?.gid != id { return }
        linkResults.keep()
        find.follow(search.query, finder: search.finder)
    }

    /// `↩` in link mode: one group of the checked topics. The threads' own sessions, and those of groups merged
    /// in, are deleted; one new session writes the parent's title and description.
    func finishLink() {
        guard let l = link else { return }
        if l.editing == nil, l.checked.isEmpty { mail.notice = "check at least one related topic with l (or esc to cancel)"; return }
        if let id = l.missing.first(where: { l.coming[$0]?.failed != nil }), let r = l.coming[id]?.row {
            mail.notice = "“\(r.subject)” wasn't downloaded · uncheck it, or check it again to try once more"
            return
        }
        guard l.missing.isEmpty else { link?.waiting = true; return }
        let members = linkThreads(l)
        if let gid = l.editing, groups.group(gid)?.threadIds == members {
            endLink()
            mail.notice = "nothing changed"
            return
        }
        let result = ThreadGroups.link(members: members, editing: l.editing, groups: Array(groups.groups.values))
        // Sessions of every linked thread, of the edited group and of groups merged in.
        var owners = Set(members)
        if let e = l.editing { owners.insert(e) }
        owners.formUnion(result.delete)
        if let gid = l.editing, result.group == nil { owners.insert(gid) }
        let sessions = mail.sessions
        sessions.reload()
        let old = sessions.sessions.filter { $0.kind == .thread && $0.threadId.map(owners.contains) == true }
        summaries.cancel(Array(owners))
        old.forEach(sessions.delete)
        groups.apply(result)
        tracking.refresh()
        endLink()
        if let g = result.group {
            summaries.request(g.id, choice: nil)
            for other in result.save where other.id != g.id { summaries.request(other.id, choice: nil) }
            mail.selectedId = g.id
            let removed = old.isEmpty ? "" : " · \(old.count) old session\(old.count == 1 ? "" : "s") removed"
            mail.notice = "linked \(g.threadIds.count) topics\(removed) · an agent is writing the topic's title"
        } else {
            mail.selectedId = members.first ?? l.checked.first
            mail.notice = "the topic is unlinked · its threads are back on their own"
        }
        mail.keepSelection()
    }

    /// `esc`, or Cancel.
    func cancelLink() {
        guard let l = link else { return }
        endLink()
        if let id = mail.selectedId, !mail.visibleRows.contains(where: { $0.id == id }) { mail.selectedId = l.anchor }
        mail.keepSelection()
        mail.notice = "linking cancelled · nothing changed"
    }

    /// The list is the page's again; its search of all mail goes.
    private func endLink() {
        let inMail = linkInMail
        link = nil
        if inMail { find.close() }
        linkResults.close()
        // The list of every account is back, with the cursor where linking left it.
        hub.all.chose(mail.selectedId, in: self)
    }

    // MARK: subtopic list

    func openGroup(_ gid: String) {
        guard groups.group(gid) != nil else { mail.notice = "this topic is gone"; return }
        if case .tab = screen {} else { screen = .tab(lastListTab) }
        groupView = GroupViewState(gid: gid)
    }

    func handleGroupView(_ g: GroupViewState, chars: String, shift: Bool, isReturn: Bool) -> Bool {
        let kids = groups.children(g.gid)
        let i = max(0, min(kids.count - 1, g.row))
        let id = kids.indices.contains(i) ? kids[i].id : nil
        func move(_ d: Int) { groupView?.row = max(0, min(kids.count - 1, i + d)) }
        if let n = Int(chars), (1...9).contains(n) { goTab(n); return true }
        if isReturn { if let id { openThread(id) }; return true }
        switch (chars.lowercased(), shift) {
        case ("j", false): move(1)
        case ("k", false): move(-1)
        case ("g", false): goPending = true
        case ("g", true): groupView?.row = max(0, kids.count - 1)
        case ("o", false): if let id { openThread(id) }
        case ("l", true): if let id { toggleTracked(id) }
        case ("t", false): if let id { openStatusPicker(id) }
        case ("d", false): if let id { openDeferPicker(id) }
        case ("e", false): if let id { archiveTracked(id) }
        case ("s", true): summarize(g.gid)
        case ("i", true): markTopicRead(g.gid)
        case ("l", false):
            // While linking it is one of the topics that can be checked.
            if link != nil { toggleLinkInside(g.gid); return true }
            groupView = nil
            startLink(g.gid)
        case ("u", false): undoLast()
        default: return false
        }
        return true
    }

    // MARK: tracking a parent

    /// `L` on a parent: none tracked → track all; all tracked → untrack all; some → ask, then track all.
    func toggleGroupTracked(_ gid: String) {
        let kids = groups.children(gid)
        let tracked = kids.filter(mail.isTracked)
        if tracked.count == kids.count {
            for k in kids { tracking.forget(k.id); mail.toggleMoss(k.id) }
            mail.notice = "no longer tracked · all \(kids.count) threads of this topic"
        } else if tracked.isEmpty {
            for k in kids { mail.toggleMoss(k.id) }
            mail.notice = "tracked · all \(kids.count) threads of this topic"
        } else {
            let untracked = kids.filter { !mail.isTracked($0) }
            question = Question(text: "Track every thread of this topic?",
                                detail: "\(tracked.count) of \(kids.count) are tracked · y tracks the other \(untracked.count)",
                                noNotice: "tracking unchanged") { [weak self] in
                guard let self else { return }
                for k in untracked { self.mail.toggleMoss(k.id) }
                self.mail.notice = "tracked · all \(kids.count) threads of this topic"
            }
        }
    }
}
