import AppKit
import MossMailCore

// "All mail" while linking (DESIGN.md §31, §47): the results are in the link list, with check boxes. They have a search of their
// own, so the Search tab isn't touched.

extension AppModel {
    /// The link list shows results of all mail; also while one of them is looked into.
    var linkInMail: Bool {
        guard link != nil else { return false }
        if find.behind != nil { return true }
        if case .link = findPlace { return find.isOpen && find.mode == .mail }
        return false
    }

    /// What the panel searches with.
    var panelResults: MailResults { if case .link = findPlace { return linkResults }; return results }

    /// The results as rows of the link list. The threads of a linked topic are one row, as in every list, with the words where
    /// they were found.
    func linkFound() -> [LinkItem] {
        guard let link, let search = linkResults.current else { return [] }
        let narrow = look.isMail && look.showList
        var out: [LinkItem] = [], shown: Set = [link.anchor]
        for section in linkResults.sections {
            for r in section.shown {
                let gid = groups.groupOf[r.id].flatMap { $0 == link.editing ? nil : $0 }
                guard shown.insert(gid ?? r.id).inserted else { continue }
                let role: LinkItem.Role = search.place == .gmail && !r.wasOnMac ? .foundInGmail : .found
                let far: LinkItem.Far? = far(r.id) ?? {
                    switch r.state {
                    case .onThisMac, .downloaded: return nil
                    case .notDownloaded: return .there
                    case .downloading: return .coming
                    case .failed(let why): return .failed(why)
                    case .notFound: return .gone
                    }
                }()
                let parent = gid.flatMap(groups.parentRow)
                out.append(LinkItem(row: ThreadRow(found: r, in: parent, words: narrow ? search.finder?.near(r.snippet) : nil), role: role, far: far, place: far == nil ? place(of: r, in: .mac) : nil))
            }
        }
        return out
    }

    /// "All mail" in the panel, or Tab.
    func findInMailToLink() {
        let words = find.isOpen ? find.text : ""
        if !linkInMail { link?.cursor = mail.selectedId }
        if find.isOpen { find.set(.mail, home: .list) } else { find.open(.mail, home: .list) }
        find.text = words.isEmpty ? linkResults.kept?.query ?? "" : words
        find.focus()
        queueLink()
    }

    /// Back on the page's list, with every check. `close`: `esc`; otherwise the words stay, for this page.
    func leaveMailWhileLinking(close: Bool) {
        linkResults.drop()
        if close { find.close() } else { find.set(.page, home: .list); find.focus() }
        mail.selectedId = link?.cursor
        link?.cursor = nil
        mail.keepSelection()
    }

    /// The cursor is where the link list has it, though it isn't a row of the page.
    func linkHolds(_ id: String?) -> Bool {
        guard link != nil else { return false }
        return id.map { id in linkItems().contains { $0.id == id } } ?? linkInMail
    }

    /// Results came or changed: once per turn of the run loop.
    func queueLink() {
        guard !linkQueued else { return }
        linkQueued = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.linkQueued = false
            guard self.linkInMail, case .tab = self.screen, self.groupView == nil else { return }
            let items = self.linkItems()
            // While the words are typed the first result has the keys.
            let first = items.first?.id
            if self.find.hasCursor || !items.contains(where: { $0.id == self.mail.selectedId }), self.mail.selectedId != first { self.mail.selectedId = first }
            self.queuePeek()
            self.queueFind()
        }
    }

    // MARK: email that is only in Gmail

    func linkIsFar(_ id: String) -> Bool { link != nil && linkItems().first { $0.id == id }?.far != nil }

    func bring(_ item: LinkItem) {
        let id = item.id
        link?.coming[id] = LinkMode.Coming(row: item.row)
        if mail.filteredRow(id) != nil {
            mail.filtered.download(id, failed: { [weak self] in self?.arrived(id, failed: $0) }) { [weak self] in self?.arrived(id, failed: nil) }
            return
        }
        Task {
            switch await mail.gmailSearch.fetch(id) {
            case .failed(let why): arrived(id, failed: why)
            case .notFound: arrived(id, failed: "Gmail no longer has it")
            default:
                linkResults.arrived(id)
                arrived(id, failed: nil)
            }
        }
    }

    private func arrived(_ id: String, failed: String?) {
        // Linking was cancelled meanwhile: the email stays on this Mac.
        guard let l = link, l.coming[id] != nil else { return }
        if let failed {
            link?.coming[id]?.failed = failed
            if l.checked.contains(id) {
                link?.waiting = false
                mail.notice = "“\(subject(ofComing: id))” wasn't downloaded · \(failed)"
            }
            return
        }
        link?.coming[id] = nil
        mail.reloadRows()
        queuePeek()
        if l.waiting, link?.missing.isEmpty == true { finishLink() }
    }

    private func subject(ofComing id: String) -> String { link?.coming[id]?.row.subject ?? "" }
}

#if DEBUG
extension AppModel {
    /// Linking in a step test's `state` line.
    var linkState: String {
        guard let l = link else { return "" }
        let items = linkItems(), roles = Dictionary(grouping: items, by: { "\($0.role)" }).map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", ")
        return "link from=\(l.anchor) checked=\(l.checked.map { id in subject(id) + (far(id).map { "(\($0))" } ?? "") })\(l.waiting ? " waiting" : "")\(linkInMail ? " inMail" : "") items[\(roles)] at=“\(items.first { $0.id == mail.selectedId }?.row.subject ?? "-")”"
    }
}
#endif

extension TextFinder {
    /// The text from a few words before its first match, for a line that is too short for more.
    func near(_ text: String) -> String {
        guard let r = ranges(in: text).first, text.distance(from: text.startIndex, to: r.lowerBound) > 24 else { return text }
        let from = text.index(r.lowerBound, offsetBy: -16)
        let word = text[from..<r.lowerBound].firstIndex(of: " ").map { text.index(after: $0) } ?? r.lowerBound
        return "… " + text[word...]
    }
}

extension ThreadRow {
    /// A result as a list row; `parent`: the linked topic it belongs to.
    init(found r: MailResults.Result, in parent: ThreadRow?, words: String?) {
        self.init(id: parent?.id ?? r.id, subject: parent?.subject ?? r.subject, snippet: words ?? r.snippet, lastDate: parent?.lastDate ?? r.date,
                  lastFrom: r.from, lastFromEmail: r.fromEmail, participants: r.from, labelIds: parent?.labelIds ?? r.labels,
                  unread: parent?.unread ?? r.labels.contains(Gmail.SystemLabel.unread), messageCount: parent?.messageCount ?? r.messageCount,
                  hasAttachment: parent?.hasAttachment ?? false, origin: parent?.origin ?? .sync)
    }
}
