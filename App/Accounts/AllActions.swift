import AppKit
import MossMailCore

// What acts on several rows, or on every account, at once: marked rows, undo, fetching. In one account it is that account.

/// The marked rows of one account, in the order of its list.
struct MarkedPart {
    let model: AppModel
    let ids: [String]
}

extension [MarkedPart] {
    var total: Int { reduce(0) { $0 + $1.ids.count } }
}

extension AppModel {
    var markedCount: Int { hub.inAll ? hub.all.marked : mail.marked.count }

    var markedParts: [MarkedPart] {
        hub.shown.filter { !$0.mail.marked.isEmpty }.map { MarkedPart(model: $0, ids: $0.markedInOrder) }
    }

    func clearMarks() { for m in hub.shown where !m.mail.marked.isEmpty { m.mail.marked = [] } }

    func isMarked(_ r: ListRow) -> Bool { r.model.mail.marked.contains(r.row.id) }

    func toggleMark(_ r: ListRow) {
        if isMarked(r) { r.model.mail.marked.remove(r.row.id) } else { r.model.mail.marked.insert(r.row.id) }
    }

    func markRead() { for p in markedParts { for id in p.ids { p.model.mail.setUnread(false, id) } } }

    /// `u`: the newest thing that can be undone. What one key did in several accounts comes back in all of them.
    func undoLast() {
        guard let last = hub.shown.compactMap(\.mail.lastUndo).max(by: { $0.number < $1.number }) else { mail.undo(); return }
        let parts = hub.models.filter { $0.mail.lastUndo?.number == last.number }
        let total = parts.reduce(0) { $0 + ($1.mail.lastUndo?.items.count ?? 0) }
        for m in parts { m.mail.undo(quiet: m !== (parts.contains { $0 === self } ? self : parts[0]), saying: parts.count > 1 ? "\(total) threads" : nil) }
    }

    /// `⌘R`: new mail now, in every account on screen. One whose sign-in Google ended is signed in again.
    func fetchNow() {
        guard hub.inAll else { mail.retryNow(); mail.notice = "fetching now"; return }
        let ended = hub.shown.first { $0.mail.signInEnded && $0.mail.showsBanner }
        for m in hub.shown where !m.mail.signInEnded { m.mail.retryNow() }
        if let ended { ended.mail.signInAgain() } else { mail.notice = "fetching now" }
    }

    /// `f` on 6:all mail: the mail that Gmail filters keep off this Mac.
    func toggleFilteredMail() {
        let can = hub.shown.filter { $0.mail.filters.set.gmailQuery != nil }
        guard !can.isEmpty else { mail.filtered.toggle(); return }
        let on = !can.contains { $0.mail.filtered.on }
        for m in can where m.mail.filtered.on != on { m.mail.filtered.toggle() }
    }

    var showsFilteredMail: Bool { hub.shown.contains { $0.mail.filtered.on } }
    var hasFilteredMail: Bool { hub.shown.contains { $0.mail.filters.set.gmailQuery != nil } }

    func moveDraftRow(_ by: Int) {
        if hub.inAll { hub.all.moveDraft(by) } else { draftsRow = max(0, min(draftList.count - 1, draftsRow + by)) }
    }

    /// The Drafts tab's page: this account's drafts, or everyone's.
    var listedDraftSections: [DraftSection] { hub.inAll ? hub.all.draftSections : draftSections }
    var listedDrafts: [(model: AppModel, draft: DraftRecord)] { hub.inAll ? hub.all.drafts : draftList.map { (self, $0) } }
    var listedSent: [(model: AppModel, record: SentRecord)] {
        guard hub.inAll else { return sentList.map { (self, $0) } }
        return AllAccounts.merge(hub.all.models.map { m in m.sentList.map { (model: m, record: $0) } }) { $0.record.sentAt >= $1.record.sentAt }
    }

    /// The draft under the cursor, as its row is named.
    var draftCursor: String? {
        guard draftList.indices.contains(draftsRow) else { return nil }
        return hub.inAll ? rowKey(draftList[draftsRow].draftId) : draftList[draftsRow].draftId
    }

    /// A click or a menu on a draft, which may be another account's than the one under the cursor.
    func onDraft(_ d: DraftRecord, _ go: @escaping () -> Void) {
        hub.bringHere(self) { [self] in
            if let i = draftList.firstIndex(where: { $0.draftId == d.draftId }) { draftsRow = i }
            go()
        }
    }

    // MARK: 7:sessions

    var listedSessions: [(model: AppModel, record: AgentSessionRecord)] {
        guard hub.inAll else { return mailSessionList.map { (self, $0) } }
        return hub.all.models.flatMap { m in m.mailSessionList.map { (model: m, record: $0) } }.sorted { $0.record.createdAt > $1.record.createdAt }
    }

    /// Its account comes along, so that every button and key is for that session.
    func onSession(_ r: AgentSessionRecord, _ go: @escaping () -> Void = {}) {
        guard let m = listedSessions.first(where: { $0.record.id == r.id })?.model else { return }
        hub.bringHere(m) {
            if MailSessionCenter.shared.selectedId != r.id { MailSessionCenter.shared.selectedId = r.id }
            go()
        }
    }
}
