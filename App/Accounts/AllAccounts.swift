import AppKit
import Combine
import MossMailCore
import SwiftUI

// All Accounts (DESIGN.md §46): the mail of every account in one list.
//
// Every account is on the same tab, and one of them, the owner, is `hub.current`: the account of the row under the
// cursor, or of what is open. So a key or a button does in All Accounts exactly what it does in that account. Moving the
// cursor to another account's row makes that account the owner, together with its email beside the list.

/// A row of a list, with the account it is in. `id`: the thread; in All Accounts with its account in front.
struct ListRow: Identifiable {
    let model: AppModel
    let row: ThreadRow
    let id: String

    @MainActor
    init(_ model: AppModel, _ row: ThreadRow, all: Bool) {
        self.model = model
        self.row = row
        id = all ? model.rowKey(row.id) : row.id
    }
}

@MainActor
final class AllAccounts: ObservableObject {
    private unowned let hub: AccountHub
    /// The search on this page, and the panel over the results of every account.
    let find = PageFind()
    /// The row under the cursor. Apart from the rest, as an account's own selection is: a move redraws only the list.
    let cursor = ListSelection()
    @Published var scrollCommand = ScrollCommand(place: .center, tick: 0)
    /// The newest message of any account.
    @Published var notice: String?
    /// `⌘⇧F` came from this account: `esc` goes back to it.
    weak var returnTo: AppModel?
    /// A new email was begun over this account's open thread: closing it goes back there.
    var draftBack: (model: AppModel, thread: String)?
    /// Who was the owner when All Accounts was left.
    fileprivate(set) weak var lastOwner: AppModel?
    /// The cursor is on a row of this account, and its email isn't read yet: until then the one before stays on screen.
    private(set) weak var pending: AppModel?

    private var bag = Set<AnyCancellable>()
    private var watching: [ObjectIdentifier: AnyCancellable] = [:]

    init(hub: AccountHub) {
        self.hub = hub
        // 2:tracked has another order in each.
        hub.look.objectWillChange.sink { [weak self] _ in self?.cached = nil }.store(in: &bag)
        for change in [find.$text.map { _ in }.eraseToAnyPublisher(), find.$mode.map { _ in }.eraseToAnyPublisher(),
                       find.$isOpen.map { _ in }.eraseToAnyPublisher()] {
            change.sink { [weak self] _ in
                guard let self, self.hub.inAll, self.find.isOpen || self.find.list.found != nil else { return }
                self.hub.current.queueFind()
            }.store(in: &bag)
        }
    }

    /// A setup that isn't finished isn't in it.
    var models: [AppModel] { hub.models.filter { !$0.setupUnfinished } }
    var isPossible: Bool { hub.stage == .open && models.count > 1 }

    // MARK: the rows

    private var cached: [ListRow]?

    /// The list of every account in one, newest first; 3:waiting in the order of its follow-ups.
    var rows: [ListRow] {
        if let cached { return cached }
        let lists = models.map { m in m.mail.visibleRows.map { ListRow(m, $0, all: true) } }
        let tab = hub.current.currentTab, byStatus = tab == 2 && hub.look.groupsTracked
        let out = Self.merge(lists) { a, b in
            if tab == 3 { return a.model.tracking.waitingRank(a.row) <= b.model.tracking.waitingRank(b.row) }
            if byStatus {
                let i = a.model.tracking.statusRank(a.row), j = b.model.tracking.statusRank(b.row)
                if i != j { return i < j }
            }
            return a.row.lastDate >= b.row.lastDate
        }
        cached = out
        return out
    }

    /// Lists that are in order each, in one. `first`: a goes before b.
    static func merge<T>(_ lists: [[T]], first: (T, T) -> Bool) -> [T] {
        let lists = lists.filter { !$0.isEmpty }
        guard lists.count > 1 else { return lists.first ?? [] }
        var at = Array(repeating: 0, count: lists.count), out: [T] = []
        out.reserveCapacity(lists.reduce(0) { $0 + $1.count })
        while true {
            var best: Int?
            for i in lists.indices where at[i] < lists[i].count {
                if let b = best, first(lists[b][at[b]], lists[i][at[i]]) { continue }
                best = i
            }
            guard let b = best else { return out }
            out.append(lists[b][at[b]])
            at[b] += 1
        }
    }

    private var changeQueued = false

    /// An account's mail, status or drafts changed. The other accounts' changes redraw what shows all of them, once per
    /// turn of the run loop.
    func watch(_ models: [AppModel]) {
        for m in models where watching[ObjectIdentifier(m)] == nil {
            watching[ObjectIdentifier(m)] = m.objectWillChange.sink { [weak self, weak m] _ in
                guard let self else { return }
                self.cached = nil
                self.cachedDrafts = nil
                if self.hub.inAll, m !== self.hub.current { self.changed() }
            }
        }
        let alive = Set(models.map(ObjectIdentifier.init))
        for k in watching.keys where !alive.contains(k) { watching[k] = nil }
    }

    func changed() {
        guard !changeQueued else { return }
        changeQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.changeQueued = false
            self.cached = nil
            self.cachedDrafts = nil
            guard self.hub.inAll else { return }
            self.objectWillChange.send()
            self.check()
        }
    }

    private var checkQueued = false

    /// The rows of the account on screen changed: the window draws them anyway.
    func checkSoon() {
        guard !checkQueued else { return }
        checkQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.checkQueued = false
            self.cached = nil
            self.check()
        }
    }

    /// `j` `k` and `⌃D` `⌃U`: the keys that only move the cursor.
    static func moves(_ e: NSEvent) -> Bool {
        let flags = e.modifierFlags.intersection([.command, .option, .control, .shift]), chars = e.charactersIgnoringModifiers ?? ""
        return flags.isEmpty ? chars == "j" || chars == "k" : flags == [.control] && (chars == "d" || chars == "u")
    }

    /// What the rows are made of changed without a word (another tab, another order).
    func stale() { cached = nil; cachedDrafts = nil }

    // MARK: the cursor

    /// Where the cursor's row was, for the moment it is gone.
    private var place = 0
    private var placing = false

    private var onList: Bool { AppModel.mailbox(forTab: hub.current.currentTab) != nil }

    func move(_ by: Int) {
        let rows = rows
        guard !rows.isEmpty else { return }
        let i = rows.firstIndex { $0.id == cursor.id } ?? min(place, rows.count - 1)
        put(rows[max(0, min(rows.count - 1, i + by))])
    }

    func edge(last: Bool) { if let r = last ? rows.last : rows.first { put(r) } }

    /// The cursor goes to this row, and its account comes along with its email.
    func put(_ r: ListRow) {
        place = rows.firstIndex { $0.id == r.id } ?? place
        if cursor.id != r.id { cursor.id = r.id }
        placing = true
        r.model.mail.selectedId = r.row.id
        placing = false
        follow(r.model)
    }

    func put(id: String) { if let r = rows.first(where: { $0.id == id }) { put(r) } }

    /// An email, a topic or a draft is open: the window stays with it, wherever the cursor goes.
    private var pageIsOpen: Bool { if case .tab = hub.current.screen { return hub.current.groupView != nil }; return true }

    /// The list has the keys again: the window goes to the cursor's row.
    func pageClosed() {
        guard onList, let r = rows.first(where: { $0.id == cursor.id }), r.model !== hub.current else { return }
        put(r)
        settle()
    }

    private func follow(_ m: AppModel) {
        if m !== hub.current, pageIsOpen { return }
        if pending !== m { pending?.stopPeek() }
        pending = m === hub.current ? nil : m
        m.queuePeek()
    }

    /// Its email can be shown (or there is none to show): now the window is about this account.
    func arrived(_ m: AppModel) {
        guard pending === m else { return }
        pending = nil
        hub.give(m)
    }

    /// Before anything but another move: the keys are for the row under the cursor.
    func settle() {
        guard let m = pending else { return }
        pending = nil
        hub.give(m)
        m.showPeekNow()
    }

    func forgetPending() {
        pending?.stopPeek()
        pending = nil
    }

    /// An account chose a row itself: an undo, a closed email, the end of linking.
    func chose(_ id: String?, in m: AppModel) {
        guard hub.inAll, !placing, !m.isMoving else { return }
        if m.link != nil { cursor.objectWillChange.send(); return }
        guard let id, m.placeIsAll else { return }
        let key = m.rowKey(id)
        if cursor.id != key { cursor.id = key }
        if m !== hub.current { follow(m) }
    }

    /// Rows are about to go. true: the cursor is where it should be, on the next one that stays.
    func going(_ ids: Set<String>, of m: AppModel) -> Bool {
        guard hub.inAll else { return false }
        skip(Set(ids.map(m.rowKey)))
        return true
    }

    func skip(_ gone: Set<String>) {
        guard let key = cursor.id, gone.contains(key), let i = rows.firstIndex(where: { $0.id == key }) else { return }
        if let next = rows[(i + 1)...].first(where: { !gone.contains($0.id) }) ?? rows[..<i].last(where: { !gone.contains($0.id) }) { put(next) }
    }

    /// Another tab: the first row, its email with it.
    func start() {
        // While linking, the list is the one of the topic's account.
        guard hub.current.link == nil else { return }
        stale()
        place = 0
        if let r = rows.first { put(r) } else { clearCursor() }
        settle()
    }

    private func clearCursor() {
        forgetPending()
        cursor.id = nil
        hub.current.mail.selectedId = nil
    }

    /// The cursor is on a row that is there, and every account on the same tab.
    func check() {
        guard hub.inAll else { return }
        for m in models where !m.placeIsAll { m.changePlace(toAll: true); m.follow(tab: hub.current.currentTab) }
        guard models.count > 1 else { hub.show(models.first ?? hub.models[0]); return }
        checkDraft()
        checkSession()
        guard onList, hub.current.link == nil else { return }
        if let i = rows.firstIndex(where: { $0.id == cursor.id }) { place = i; return }
        // An open email or topic keeps its place even when its row is gone.
        guard case .tab = hub.current.screen, hub.current.groupView == nil else { return }
        if rows.isEmpty { clearCursor() } else { put(rows[min(place, rows.count - 1)]) }
    }

    // MARK: what is open

    /// This account's page opens (an email, a draft): what another account had open is closed first.
    func take(_ m: AppModel) {
        forgetPending()
        guard m !== hub.current else { return }
        hub.current.leavePage()
        hub.give(m)
    }

    /// The owner went to another tab, whichever way: the others go along.
    func tabMoved(_ m: AppModel) {
        guard hub.inAll, m === hub.current, !m.isMoving else { return }
        let n = m.currentTab
        if n != 8 { returnTo = nil }
        if case .tab = m.screen {} else { forgetPending() }
        for o in models where o !== m && (o.currentTab != n) { o.follow(tab: n) }
        stale()
    }

    // MARK: marked rows (`x`)

    var marked: Int { models.reduce(0) { $0 + $1.mail.marked.count } }

    /// The accounts with marked rows, in the order of the switcher.
    var markedModels: [AppModel] { models.filter { !$0.mail.marked.isEmpty } }

    // MARK: drafts

    private var cachedDrafts: [DraftSection]?

    /// 4:drafts of every account: the same sections, their topics by their newest draft. A card is one account's.
    var draftSections: [DraftSection] {
        if let cachedDrafts { return cachedDrafts }
        let out = [true, false].compactMap { agent -> DraftSection? in
            let groups = models.map { m -> [DraftGroup] in
                (m.draftSections.first { $0.agent == agent }?.groups ?? []).map { g in
                    var g = g
                    g.account = m.accountId
                    g.id = m.rowKey(g.id)
                    return g
                }
            }
            let one = Self.merge(groups) { ($0.drafts.first?.recency ?? .distantPast) >= ($1.drafts.first?.recency ?? .distantPast) }
            return one.isEmpty ? nil : DraftSection(agent: agent, groups: one)
        }
        cachedDrafts = out
        return out
    }

    /// Every draft with its account, as the page lists them.
    var drafts: [(model: AppModel, draft: DraftRecord)] {
        draftSections.flatMap(\.groups).flatMap { g in hub.model(g.account).map { m in g.drafts.map { (m, $0) } } ?? [] }
    }

    var draftRow: Int? {
        guard let m = hub.current, m.draftList.indices.contains(m.draftsRow) else { return nil }
        let id = m.draftList[m.draftsRow].draftId
        return drafts.firstIndex { $0.model === m && $0.draft.draftId == id }
    }

    func moveDraft(_ by: Int) {
        let all = drafts
        guard !all.isEmpty else { return }
        putDraft(all[max(0, min(all.count - 1, (draftRow ?? 0) + by))])
    }

    func putDraft(_ d: (model: AppModel, draft: DraftRecord)) {
        guard let i = d.model.draftList.firstIndex(where: { $0.draftId == d.draft.draftId }) else { return }
        d.model.draftsRow = i
        hub.give(d.model)
    }

    /// The cursor of 4:drafts is on a draft that is there.
    func checkDraft() {
        guard case .tab(4) = hub.current.screen, draftRow == nil, let first = drafts.first else { return }
        putDraft(first)
    }

    /// The same on 7:sessions.
    func checkSession() {
        guard case .tab(7) = hub.current.screen else { return }
        let all = hub.current.listedSessions, id = MailSessionCenter.shared.selectedId
        if let r = all.first(where: { $0.record.id == id }) ?? all.first { hub.give(r.model) }
    }
}

// MARK: going there and back

extension AccountHub {
    /// `⌘0`, or its row in the switcher.
    func showAll(then: (() -> Void)? = nil) {
        guard stage == .open else { return }
        guard all.isPossible else {
            current.mail.notice = several ? "Finish the setup of your second account first. All Accounts is there then."
                : "You have only one account. All Accounts is there once you add a second one."
            return
        }
        if inAll { switcher = nil; then?(); return }
        current.leavingPane { [weak self] in
            self?.enterAll()
            then?()
        }
    }

    func enterAll() {
        switcher = nil
        let models = all.models
        guard models.count > 1 else { return }
        if let old = current {
            if old.isSettingsScreen { old.closeSettings() }
            old.leftScreen()
            last = old
        }
        inAll = true
        all.stale()
        for m in models { m.changePlace(toAll: true) }
        let owner = all.lastOwner.flatMap { o in models.first { $0 === o } } ?? models[0]
        let begun = all.lastOwner != nil
        current = owner
        owner.isOnScreen = true
        for m in models where m !== owner && m.currentTab != owner.currentTab { m.follow(tab: owner.currentTab) }
        for m in models { m.cameOnScreen(owner: m === owner) }
        if begun { all.check(); owner.showPeekNow() } else { all.start() }
        saveLast(Keys.allAccounts)
        AppLog.info("account", "all accounts on screen")
    }

    /// One account alone again.
    func leaveAll() {
        guard inAll else { return }
        all.forgetPending()
        all.returnTo = nil
        all.draftBack = nil
        all.lastOwner = current
        all.notice = nil
        inAll = false
    }

    /// The window is about this account now, in All Accounts.
    func give(_ m: AppModel) {
        guard inAll, let old = current, m !== old else { return }
        old.isOnScreen = false
        m.isOnScreen = true
        current = m
    }

    /// Something of this account comes on screen (an email from a notification, a draft that was called back): in All
    /// Accounts it opens there.
    func bring(_ m: AppModel, then: (() -> Void)? = nil) {
        guard inAll, m.placeIsAll else { show(m, then: then); return }
        guard m !== current else { all.forgetPending(); then?(); return }
        current.leavingPane { [weak self] in
            self?.all.take(m)
            then?()
        }
    }

    /// The same, for something this account has on the page that is on screen.
    func bringHere(_ m: AppModel, then: @escaping () -> Void) { if m === current { then() } else { bring(m, then: then) } }

    /// The accounts what is on screen is about.
    var shown: [AppModel] { inAll ? all.models : [current] }
}

// MARK: an account's two places

extension AppModel {
    /// Where one is in an account: in it alone, and in All Accounts. The one that isn't on screen is kept as it was left.
    struct Place {
        var screen = Screen.tab(1)
        var thread: ThreadViewModel?
        var compose: ComposeModel?
        var group: GroupViewState?
        var link: LinkMode?
        var mailbox = Mailbox.inbox
        var selected: String?
        var marked: Set<String> = []
        var filterTab = 1
        var lastListTab = 1
        var finished = TrackStatus.done
        var filtered = false
        var draftsRow = 0
    }

    func rowKey(_ id: String) -> String { (accountId ?? "") + "/" + id }

    /// The cursor's row in the list on screen, as `ListRow.id` has it.
    var cursorId: String? { hub.inAll && link == nil ? hub.all.cursor.id : mail.selectedId }

    /// The rows of the list on screen.
    var listed: [ListRow] { hub.inAll ? hub.all.rows : mail.visibleRows.map { ListRow(self, $0, all: false) } }

    func moveCursor(_ by: Int) { if hub.inAll { hub.all.move(by) } else { mail.moveSelection(by) } }

    /// Drafts with a page of their own, also one that waits in the other place or behind a search.
    var openDrafts: [ComposeModel] {
        var out: [ComposeModel] = []
        let behind = [ownFind, hub.all.find].flatMap { [$0.back, $0.behind?.back] }.map { b in b?.model === self ? b?.compose : nil }
        for c in [compose, aside?.compose] + behind {
            if let c, !out.contains(where: { $0 === c }) { out.append(c) }
        }
        return out
    }

    /// All Accounts, or this account alone, comes on screen.
    func changePlace(toAll: Bool) {
        guard placeIsAll != toAll else { return }
        let next = aside ?? Place()
        aside = Place(screen: screen, thread: threadVM, compose: compose, group: groupView, link: link, mailbox: mail.mailbox, selected: mail.selectedId,
                      marked: mail.marked, filterTab: filterTab, lastListTab: lastListTab, finished: finishedKind, filtered: mail.filtered.on, draftsRow: draftsRow)
        isMoving = true
        placeIsAll = toAll
        stopPeek()
        if let c = compose { Task { await c.save() } }
        lastListTab = next.lastListTab
        finishedKind = next.finished
        filterTab = next.filterTab
        mail.rowFilter = rowFilter(forTab: next.filterTab)
        link = next.link
        groupView = next.group.flatMap { groups.group($0.gid) != nil ? $0 : nil }
        threadVM = next.thread
        compose = next.compose
        screen = next.screen
        mail.marked = next.marked
        if mail.filtered.on != next.filtered { mail.filtered.toggle() }
        mail.selectedId = next.selected
        draftsRow = min(next.draftsRow, max(0, draftList.count - 1))
        mail.go(to: next.mailbox)
        isMoving = false
        // Sent, deleted or gone in the meantime.
        if let c = compose {
            if c.store.load(c.record.draftId) == nil { c.close(); compose = nil; screen = .tab(currentTab) } else { _ = c.syncFromDisk() }
        }
        if let vm = threadVM { vm.load(from: mail); if vm.thread == nil { threadVM = nil; screen = .tab(currentTab) } }
        if case .thread = screen, threadVM == nil { screen = .tab(currentTab) }
        if case .draft = screen, compose == nil { screen = .tab(currentTab) }
    }

    /// All Accounts is on another tab now, and this account goes along.
    func follow(tab n: Int) {
        if Self.mailbox(forTab: n) != nil { lastListTab = n }
        mail.marked = []
        threadVM = nil
        groupView = nil
        link = nil
        screen = .tab(n)
        showList(ofTab: n)
    }

    /// Another account's page opens in All Accounts: this one is back on its list.
    func leavePage() {
        if let c = compose { compose = nil; Task { await leave(c); reloadDrafts() } }
        threadVM = nil
        groupView = nil
        if link != nil { cancelLink() }
        if case .tab = screen {} else { screen = .tab(currentTab) }
    }

    /// A draft has one page: the one it had in the other place is closed.
    func closeAside(draft id: String) {
        guard let c = aside?.compose, c.record.draftId == id else { return }
        let tab = aside?.lastListTab ?? 1
        aside?.compose = nil
        aside?.screen = .tab(tab)
        Task { await c.save(); c.close() }
    }
}
