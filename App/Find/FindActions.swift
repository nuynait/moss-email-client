import AppKit
import MossMailCore

// What `⌘F`, `/` and the panel do on each screen (DESIGN.md §47).

/// The page that "This page" searches.
enum FindPlace {
    case list, topic, link, drafts, results
    case thread(ThreadViewModel)
    case draft(ComposeModel)
    /// Sessions, Settings: nothing to mark here.
    case none
}

/// "2 of 4 in Tracked".
struct FindSum: Equatable {
    var count = 0
    var current: Int?
    /// Everything was read; until then a missing match means nothing.
    var ready = false
}

extension AppModel {
    var findPlace: FindPlace {
        switch screen {
        case .thread: return threadVM.map { .thread($0) } ?? .none
        case .draft: return compose.map { .draft($0) } ?? .none
        case .tab(8): return .results
        case .tab(4): return .drafts
        case .tab(let n) where Self.mailbox(forTab: n) != nil: return groupView != nil ? .topic : (link != nil ? .link : .list)
        default: return .none
        }
    }

    private var canFind: Bool {
        if case .settings = screen { return false }
        return mail.accountState == .ready && !isPaused && !agentStep && !nameStep && !toolsStep && noDialog
    }

    /// What the page is called in "Find in …" and "4 in …". `title`: with a capital where the look writes it so.
    func findPlaceName(_ title: Bool) -> String {
        switch findPlace {
        case .thread: return "this thread"
        case .draft: return "your draft"
        case .topic: return "this topic"
        case .results: return "these results"
        case .none: return "this page"
        case .list, .link, .drafts: return title ? MailTabs.titles[currentTab - 1] : Self.tabNames[currentTab - 1]
        }
    }

    /// The page has a "This page" half (Sessions has none).
    var findHasPage: Bool {
        if case .results = findPlace, let b = find.back { if case .tab(7) = b.screen { return false } }
        if case .none = findPlace { return false }
        return true
    }
    var findSwitches: Bool { findHasPage }

    // MARK: open, switch, close

    /// `⌘F`, `/`, or a click on the search box.
    func openFind() {
        guard canFind else { return }
        if find.isOpen { find.focus(); return }
        switch findPlace {
        case .none: findInMail()
        case .results: find.open(.mail, home: .results, text: results.current?.query ?? "")
        case .thread: find.open(.page, home: .thread)
        case .draft:
            find.wasWriting = draftTextFocused
            find.open(.page, home: .draft)
        case .topic: find.open(.page, home: .topic)
        default: find.open(.page, home: .list)
        }
    }

    /// Tab, or a click on the other half.
    func switchFind() {
        guard find.isOpen else { return }
        if find.mode == .page { findInMail(); return }
        if linkInMail { leaveMailWhileLinking(close: false); return }
        if case .results = findPlace, find.back == nil {
            // Inside the results: other words than the search's, which are in every one of them.
            results.keep()
            find.set(.page, home: .results)
            find.text = ""
            find.focus()
            return
        }
        guard let back = find.back else { return }
        if case .tab(7) = back.screen { return }
        results.drop()
        find.back = nil
        find.set(.page, home: back.home)
        restore(back)
        compose?.start = .nowhere
        find.focus()
    }

    /// The words go to all mail: the Search tab comes up behind the panel, with what is on this Mac. While linking the results
    /// come into the link list; `inTab`: not even then.
    func findInMail(inTab: Bool = false) {
        if case .link = findPlace, !inTab { findInMailToLink(); return }
        let old = results.kept?.query ?? "", inResults = find.isOpen && find.home == .results
        if case .results = findPlace {
            find.set(.mail, home: .results)
            find.text = old
            find.focus()
            return
        }
        let words = find.isOpen && !inResults ? find.text : ""
        let back = PageFind.Back(model: self, screen: screen, thread: threadVM, compose: compose, topic: groupView, home: find.isOpen ? find.home : homeHere)
        leavingPane { [self] in
            if let c = compose {
                c.start = (find.isOpen ? find.wasWriting : draftTextFocused) ? .text(c.find.text?.selectedRange() ?? NSRange()) : .nowhere
                Task { await c.save() }
            }
            find.behind = nil
            if find.isOpen { find.set(.mail, home: .results); find.text = words } else { find.open(.mail, home: .results) }
            find.back = back
            if words.isEmpty { find.text = old }
            compose = nil
            groupView = nil
            screen = .tab(8)
            threadVM = nil
            find.focus()
        }
    }

    private var homeHere: PageFind.Home {
        switch findPlace {
        case .thread: return .thread
        case .draft: return .draft
        case .topic: return .topic
        default: return .list
        }
    }

    private func restore(_ back: PageFind.Back) {
        // In All Accounts: the account whose page it was.
        if hub.inAll, let m = back.model, m !== self, m.placeIsAll { hub.all.take(m); m.restore(back); return }
        groupView = back.topic
        if let c = back.compose {
            // Sent or deleted meanwhile, by an agent: its list.
            guard c.store.load(c.record.draftId) != nil else { 
                c.close()
                if case .draft(_, let n, _) = back.screen { goTab(n) }
                mail.notice = "the draft is gone · it was sent or deleted"
                return
            }
            compose = c
            _ = c.syncFromDisk()
        }
        if let vm = back.thread { vm.load(from: mail); threadVM = vm }
        screen = back.screen
    }

    /// `esc` with the panel open. false: it is for what is under the panel.
    func escapeFind() -> Bool {
        guard find.isOpen else { return false }
        if find.mode == .mail { backFromMail(); return true }
        // An email or a topic opened from a list or from results: back there, with the search.
        if findIsInside { find.blur(); return false }
        closePageFind()
        return true
    }

    /// A draft that was being written in when the search began goes on, unless `↩` went to its matches.
    private func closePageFind() {
        let write = find.wasWriting && !find.entered
        find.close()
        if write, case .draft = screen { compose?.focusEditor() }
    }

    /// The page was opened from the one the search began on.
    var findIsInside: Bool {
        switch findPlace {
        case .thread: return find.home != .thread
        case .topic: return find.home != .topic
        case .draft: return find.home != .draft
        default: return false
        }
    }

    /// An email or a topic opened from the results is closed: the search is as it was.
    func searchIsBack() {
        guard find.behind != nil, case .tab(let n) = screen else { return }
        if n == 8 { find.comeBack(results.current?.query ?? "") }
        else if link != nil, groupView == nil { find.comeBack(linkResults.current?.query ?? "") }
    }

    /// `esc` on the results: where the person was before. The search stays in its tab.
    func backFromMail() {
        if linkInMail { leaveMailWhileLinking(close: true); return }
        let back = find.back, account = hub.inAll ? hub.all.returnTo : nil
        results.drop()
        find.close()
        if let back { restore(back) }
        // `⌘⇧F` came from an account.
        if let account { hub.show(account) }
    }

    /// The panel's ✕.
    func closeFindPanel() {
        guard find.mode == .mail else { closePageFind(); return }
        if linkInMail { backFromMail(); return }
        results.keep()
        find.hide()
    }

    /// Another tab: a search on the page before is over, and one of all mail stays in its tab.
    func leaveFind() {
        let draft = find.back?.compose ?? find.behind?.back?.compose
        results.drop()
        if link != nil { linkResults.drop() }
        find.close()
        if let draft { Task { await leave(draft); reloadDrafts() } }
    }

    // MARK: ↩ and the matches

    /// `↩` in the box; `gmail`: `⇧↩`.
    func enterFind(gmail: Bool) {
        let words = find.text.trimmingCharacters(in: .whitespaces)
        if find.mode == .mail {
            guard !words.isEmpty else { return }
            find.blur()
            find.typedWords = find.text
            panelResults.search(words, in: gmail ? .gmail : .mac)
            return
        }
        guard !words.isEmpty else { closePageFind(); return }
        find.blur()
        find.entered = true
        find.wasWriting = false
        switch findPlace {
        case .list, .topic, .link, .drafts, .results:
            find.list.whenReady { [weak self] in
                guard let self, self.find.isOpen, self.find.mode == .page else { return }
                // Nothing here: the cursor stays in the box, to change the words.
                guard self.find.list.found?.order.isEmpty == false else { self.find.entered = false; self.find.focus(); return }
                if !self.find.list.has(self.findRow) { self.stepFind(1) }
            }
        case .thread(let vm):
            vm.find.start { [weak self] in
                guard let self, self.find.isOpen, self.find.mode == .page else { return }
                self.find.entered = false
                self.find.focus()
            }
        case .draft(let c):
            if let f = find.finder { c.find.look(for: f) }
            if !c.find.start() { find.entered = false; find.focus() }
        case .none: break
        }
    }

    /// `n` and `N`, or the arrows in the panel.
    func stepFind(_ by: Int) {
        switch findPlace {
        case .list, .topic, .link, .drafts, .results: if let id = find.list.next(from: findRow, by: by) { findRow = id }
        case .thread(let vm): vm.find.step(by)
        case .draft(let c): c.find.step(by)
        case .none: break
        }
    }

    var findSum: FindSum {
        switch findPlace {
        case .list, .topic, .link, .drafts, .results:
            guard let f = find.list.found else { return FindSum() }
            return FindSum(count: f.order.count, current: findRow.flatMap(f.order.firstIndex).map { $0 + 1 }, ready: f.ready)
        case .thread(let vm):
            guard let f = vm.find.found else { return FindSum() }
            return FindSum(count: f.places.count, current: vm.find.current.map { $0 + 1 }, ready: f.ready)
        case .draft(let c): return FindSum(count: c.find.count, current: c.find.current.map { $0 + 1 }, ready: true)
        case .none: return FindSum(ready: true)
        }
    }

    /// The row the keys are on.
    private var findRow: String? {
        get {
            switch findPlace {
            case .drafts:
                guard draftList.indices.contains(draftsRow) else { return nil }
                return hub.inAll ? rowKey(draftList[draftsRow].draftId) : draftList[draftsRow].draftId
            case .results: return results.selected?.text
            case .topic:
                guard let g = groupView else { return nil }
                let kids = groups.children(g.gid)
                return kids.indices.contains(g.row) ? kids[g.row].id : nil
            case .list: return cursorId
            default: return mail.selectedId
            }
        }
        set {
            guard let newValue else { return }
            switch findPlace {
            case .drafts where hub.inAll: if let d = hub.all.drafts.first(where: { $0.model.rowKey($0.draft.draftId) == newValue }) { hub.all.putDraft(d) }
            case .drafts: if let i = draftList.firstIndex(where: { $0.draftId == newValue }) { draftsRow = i }
            case .list where hub.inAll: hub.all.put(id: newValue)
            case .results: if let k = results.keys.first(where: { $0.text == newValue }) { results.select(k) }
            case .topic: if let g = groupView, let i = groups.children(g.gid).firstIndex(where: { $0.id == newValue }) { groupView?.row = i }
            default: mail.selectedId = newValue
            }
        }
    }

    // MARK: what is searched

    /// The words, the page or its rows changed: once per turn of the run loop.
    func queueFind() {
        if hub.inAll, self !== hub.current { if placeIsAll { hub.current.queueFind() }; return }
        guard !findQueued else { return }
        findQueued = true
        DispatchQueue.main.async { [weak self] in
            self?.findQueued = false
            self?.updateFind()
        }
    }

    private func updateFind() {
        // Only words that are new: what is found changes the page too, and must not start it again.
        let typed = find.isOpen && find.mode == .mail ? find.text : nil
        if typed != find.typedWords {
            find.typedWords = typed
            if let typed { panelResults.type(typed) }
        }
        guard let finder = find.finder else {
            find.list.clear()
            threadVM?.find.clear()
            // Beside results in the link list: the words of the search.
            if linkInMail, let words = linkResults.current?.finder, let vm = peekVM { vm.find.look(for: words, in: findPage(vm), keep: false) } else { peekVM?.find.clear() }
            compose?.find.clear()
            return
        }
        switch findPlace {
        case .list, .topic, .link, .drafts, .results:
            let (rows, places) = findRows()
            find.list.look(for: finder, in: rows, places: places)
            // The email beside the list shows its matches too; none of them is the current one.
            if let vm = peekVM { vm.find.look(for: finder, in: findPage(vm), keep: false) }
            // A topic opened with a search: its first match has the keys.
            let topic = findIsInside ? groupView?.gid : nil
            if topic != find.topic {
                find.topic = topic
                if topic != nil { find.list.whenReady { [weak self] in if let self, self.find.topic == topic, !self.find.list.has(self.findRow) { self.stepFind(1) } } }
            }
        case .thread(let vm):
            // The list beside an email opened from it keeps its marks.
            if find.home != .list { find.list.clear() }
            vm.find.look(for: finder, in: findPage(vm), go: find.home != .thread)
        case .draft(let c):
            if find.home != .list { find.list.clear() }
            c.find.look(for: finder, go: find.home != .draft)
        case .none:
            if find.home != .list { find.list.clear() }
        }
    }

    /// What an open email shows, for its search.
    private func findPage(_ vm: ThreadViewModel) -> ThreadFind.Page {
        let id = vm.threadId, me = mail.account?.email.lowercased() ?? "", phase = summaries.phase(id)
        return ThreadFind.Page(subject: vm.thread?.subject ?? "", topic: phase == .writing || phase == .queued ? "" : summaries.summary(id)?.full ?? "",
                               emails: vm.messages.map { m in
            ThreadFind.Page.Email(message: m, sender: !me.isEmpty && m.from?.email.lowercased() == me ? "You" : m.from?.display ?? "",
                                  summary: summaries.messageSummary(thread: id, message: m.id)?.full ?? "")
        })
    }

    private func findRows() -> ([ListFind.Row], [ListFind.Place]) {
        let here = mail.index.flatMap { i in mail.account.map { [ListFind.Place(index: i, account: $0.id)] } } ?? []
        switch findPlace {
        case .drafts:
            if hub.inAll { return (hub.all.drafts.map { d in d.model.findRow(for: d.draft, id: d.model.rowKey(d.draft.draftId)) }, []) }
            return (draftList.map { findRow(for: $0, id: $0.draftId) }, [])
        case .list where hub.inAll:
            let models = hub.all.models
            return (hub.all.rows.map { r in
                var row = r.model.findRow(for: r.row)
                row.id = r.id
                row.account = models.firstIndex { $0 === r.model } ?? 0
                return row
            }, models.map { m in m.mail.index.flatMap { i in m.accountId.map { ListFind.Place(index: i, account: $0) } } }.compactMap { $0 })
        case .results:
            let sections = results.sections
            var models: [AppModel] = []
            var rows: [ListFind.Row] = []
            for s in sections {
                let at = models.firstIndex { $0 === s.model } ?? { models.append(s.model); return models.count - 1 }()
                rows += s.shown.map { r in
                    ListFind.Row(id: MailResults.Key(account: s.account, id: r.id).text, texts: [r.subject, r.from, r.snippet], opening: r.snippet,
                                 threads: r.state == .onThisMac || r.state == .downloaded ? [r.id] : [], account: at)
                }
            }
            return (rows, models.compactMap { m in m.mail.index.flatMap { i in m.accountId.map { ListFind.Place(index: i, account: $0) } } })
        case .topic: return (groups.children(groupView?.gid ?? "").map(findRow(for:)), here)
        case .link: return (linkItems().map { findRow(for: $0.row) }, here)
        default: return (mail.visibleRows.map(findRow(for:)), here)
        }
    }

    private func findRow(for d: DraftRecord, id: String) -> ListFind.Row {
        ListFind.Row(id: id, texts: [d.subject, d.to.joined(separator: ", ")], opening: firstLine(of: d), body: mail.drafts?.body(d.draftId))
    }

    private func findRow(for r: ThreadRow) -> ListFind.Row {
        let summary = summaries.summary(r.id)?.headline
        return ListFind.Row(id: r.id, texts: [r.subject, r.shownFrom(me: mail.account?.email ?? ""), summary ?? r.snippet], opening: summary == nil ? r.snippet : nil,
                            threads: ThreadGroup.isGroupId(r.id) ? groups.group(r.id)?.threadIds ?? [] : [r.id])
    }

    // MARK: keys

    /// The keys of the search. nil: not one of them, the page's own keys go on.
    func findKeys(chars: String, keyCode: UInt16, flags: NSEvent.ModifierFlags, isReturn: Bool, inText: Bool, inEditor: Bool) -> Bool? {
        guard find.isOpen else {
            guard chars == "/", flags.isEmpty, !inText, !inEditor, canFind else { return nil }
            openFind()
            return true
        }
        let plain = flags.subtracting(.shift).isEmpty, isEscape = keyCode == 53, isTab = keyCode == 48
        if find.hasCursor {
            // The input method's own ↩, Tab and esc.
            if find.composing { return false }
            if isTab, plain { switchFind(); return true }
            if isReturn, plain { enterFind(gmail: flags == .shift); return true }
            if isEscape { find.blur(); if !escapeFind() { return nil }; return true }
            return false
        }
        guard !inText, !inEditor, !goPending, !zPending else { return nil }
        if isTab, plain { switchFind(); return true }
        if isEscape { return escapeFind() ? true : nil }
        if chars == "/", flags.isEmpty { find.focus(); return true }
        if find.mode == .page, find.entered, chars == "n" || chars == "N", plain { stepFind(chars == "n" ? 1 : -1); return true }
        return nil
    }

    // MARK: results

    /// `↩` on a result: its email opens with the words marked, and `esc` comes back to the results.
    func openResult(_ r: MailResults.Result) {
        let s = results.current
        openThread(r.id)
        guard case .thread(let id, _) = screen, id == r.id, let s else { return }
        find.follow(s.query, finder: s.finder)
    }

    func closedResults() {
        guard case .tab(8) = screen else { return }
        if find.back != nil { backFromMail() } else { goTab(lastListTab) }
    }

    /// The keys of the Search tab. nil: the shared ones go on.
    func handleResults(chars: String, keyCode: UInt16, isReturn: Bool, shift: Bool) -> Bool? {
        if let n = Int(chars), (1...9).contains(n) { goTab(n); return true }
        if chars == "f" {
            if !results.toggleFiltered() { mail.notice = "no Gmail filter has skip download on" }
            return true
        }
        // The panel's "All of Gmail ⇧↩", also with the cursor out of the box.
        if isReturn, shift { if let s = results.current { find.blur(); results.search(s.query, in: .gmail) }; return true }
        let at = results.position
        guard let r = results.handle(chars: chars, keyCode: keyCode, isReturn: isReturn) else { return nil }
        if results.position != at, find.isOpen, find.mode == .mail { find.text = results.current?.query ?? "" }
        return r
    }
}

extension MailResults.Key {
    var text: String { account + "/" + id }
}

extension ThreadRow {
    /// Who wrote last, as a row shows it.
    func shownFrom(me: String) -> String {
        if !me.isEmpty, lastFromEmail.lowercased() == me.lowercased() { return "You" }
        return lastFrom.isEmpty ? participants : lastFrom
    }
}

#if DEBUG
extension AppModel {
    /// The search in a step test's `state` line.
    var findState: String {
        let draft = compose.map { c in
            let t = c.find.text, at = t?.selectedRange().location ?? -1, s = (t?.string ?? "") as NSString
            return " draft@\(accountTitle)=\(c.find.current.map { "\($0 + 1)/" } ?? "")\(c.find.count) cursor=\(at)“\(at < 0 ? "" : s.substring(with: NSRange(location: at, length: min(12, s.length - at))))” field=\(c.field.map { "\($0)" } ?? "-") picking=\(c.picking ?? -1)"
        } ?? ""
        let ask = confirm.map { c in " ask=\(c.record.subject) picking=\(c.picking ?? -1) find=\(sendFind.box.isOpen ? "“\(sendFind.box.text)”\(sendFind.box.entered ? "↩" : "") \(sendFind.sum.current ?? 0)/\(sendFind.count)" : "-")" } ?? ""
        return pageFindState + draft + ask
    }

    private var pageFindState: String {
        guard find.isOpen else { return "find=- results=\(results.current.map { "“\($0.query)” \($0.place) \($0.count)" } ?? "-")" }
        let s = findSum
        return "find=\(find.mode)“\(find.text)”\(find.entered ? "↩" : "")\(find.focused ? "|" : "") \(s.current.map { "\($0)/" } ?? "")\(s.count)\(s.ready ? "" : "…") home=\(find.home)"
            + " results=\(results.current.map { "“\($0.query)” \($0.place) \($0.count)\($0.running ? "…" : "") at \($0.selected?.id ?? "-") of \(results.history.count)" } ?? "-")"
            + (threadVM.map { vm in
                let p = vm.find.place, clip = vm.scroller.scrollView?.contentView.bounds ?? .zero
                return " at=\(p.map { "\($0.part)#\($0.nth) of \(vm.messages.firstIndex { m in m.id == p?.message } ?? -1)" } ?? "-") jumps=\(vm.find.arrived)/\(vm.find.jump) open=\(vm.open ?? -1)\(vm.full ? " whole" : "")\(vm.showHTML ? " web" : "") y=\(Int(clip.minY)) of \(Int(vm.scroller.scrollView?.documentView?.frame.height ?? 0)) \(FindAnchor.Spot.where)"
            } ?? "")
    }
}
#endif

extension AppModel {
    /// Where `esc` goes from an open email.
    var threadBack: String {
        if link != nil { return "Back to linking" }
        guard let n = threadVM?.returnTab else { return "Back to the list" }
        return n == 8 ? "Back to the results" : "Back to the list"
    }

    /// What `↩` does while linking.
    var linkHint: String {
        linkTitle { "Link \($0) topics" }
    }
}
