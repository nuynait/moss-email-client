import AppKit
import MossMailCore

/// `l` in a list: marking related topics (DESIGN.md §31). The topic `l` was pressed on stays on top (it can't link
/// to itself); `l` checks others, `o` looks inside one, `↩` links, `esc` cancels.
struct LinkMode: Equatable {
    /// The thread `l` was pressed on, or the group being edited.
    var anchor: String
    /// The group being edited: its threads are listed under it, checked.
    var editing: String?
    /// Checked rows: thread ids, and parent rows of other groups (all their threads join).
    var checked: Set<String>
}

struct LinkItem: Identifiable {
    enum Role { case anchor, child, other }
    let row: ThreadRow
    let role: Role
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
            link = LinkMode(anchor: g.id, editing: g.id, checked: Set(g.threadIds))
            mail.selectedId = groups.children(g.id).first?.id ?? g.id
            mail.notice = "linking · this topic's threads are checked · l unchecks one or checks others · ↩ saves"
        } else {
            link = LinkMode(anchor: id, editing: nil, checked: [])
            mail.selectedId = linkItems().first { $0.role != .anchor }?.id ?? id
            mail.notice = "linking · l checks related topics · o looks inside one · ↩ links · esc cancels"
        }
    }

    /// The list in link mode: the anchor (and, when editing, its threads), then everything else on the tab.
    func linkItems() -> [LinkItem] {
        guard let link else { return [] }
        var out: [LinkItem] = []
        var shown = Set<String>()
        if let gid = link.editing {
            if let p = groups.parentRow(gid) { out.append(LinkItem(row: p, role: .anchor)); shown.insert(gid) }
            for k in groups.children(gid) { out.append(LinkItem(row: k, role: .child)); shown.insert(k.id) }
        } else if let r = mail.anyRow(link.anchor) {
            out.append(LinkItem(row: r, role: .anchor))
            shown.insert(r.id)
        }
        for r in mail.visibleRows where !shown.contains(r.id) {
            out.append(LinkItem(row: r, role: .other))
        }
        return out
    }

    func handleLink(_ l: LinkMode, chars: String, shift: Bool, isReturn: Bool) -> Bool {
        let items = linkItems()
        func move(_ d: Int) {
            guard !items.isEmpty else { return }
            let i = items.firstIndex { $0.id == mail.selectedId } ?? 0
            mail.selectedId = items[max(0, min(items.count - 1, i + d))].id
        }
        if let n = Int(chars), (1...9).contains(n), n != 4, n != 7, n != 8 { goTab(n); return true }
        if isReturn { finishLink(); return true }
        switch (chars.lowercased(), shift) {
        case ("j", false): move(1)
        case ("k", false): move(-1)
        case ("g", true): mail.selectedId = items.last?.id
        case ("l", false), (" ", false):
            guard let id = mail.selectedId, let item = items.first(where: { $0.id == id }) else { return true }
            if item.role == .anchor { mail.notice = "this is the topic you are linking from · it can't link to itself"; return true }
            if link?.checked.contains(id) == true { link?.checked.remove(id) } else { link?.checked.insert(id) }
        case ("o", false): if let id = mail.selectedId { openThread(id) }
        case ("/", false): if mail.searchActive { mail.searchFocusTick += 1 } else { mail.searchFocusOnAppear = true; mail.searchActive = true }
        default:
            mail.notice = "linking · l check · o look · ↩ link · esc cancel"
        }
        return true
    }

    /// `↩` in link mode: one group of the checked topics. The threads' own sessions, and those of groups merged
    /// in, are deleted; one new session writes the parent's title and description.
    func finishLink() {
        guard let l = link else { return }
        var members: [String] = []
        if let gid = l.editing {
            members = (groups.group(gid)?.threadIds ?? []).filter { l.checked.contains($0) }
        } else {
            members = [l.anchor]
        }
        let editingKids = Set(l.editing.flatMap { groups.group($0)?.threadIds } ?? [])
        for id in l.checked where !editingKids.contains(id) {
            if ThreadGroup.isGroupId(id) { members += groups.group(id)?.threadIds ?? [] } else { members.append(id) }
        }
        if l.editing == nil && members.count < 2 { mail.notice = "check at least one related topic with l (or esc to cancel)"; return }
        if let gid = l.editing, groups.group(gid)?.threadIds == members {
            link = nil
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
        link = nil
        if let g = result.group {
            summaries.request(g.id, choice: nil)
            for other in result.save where other.id != g.id { summaries.request(other.id, choice: nil) }
            mail.selectedId = g.id
            let removed = old.isEmpty ? "" : " · \(old.count) old session\(old.count == 1 ? "" : "s") removed"
            mail.notice = "linked \(g.threadIds.count) topics\(removed) · an agent is writing the topic's title"
        } else {
            mail.selectedId = members.first
            mail.notice = "the topic is unlinked · its threads are back on their own"
        }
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
            groupView = nil
            startLink(g.gid)
        case ("u", false): mail.undo()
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
