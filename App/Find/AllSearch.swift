import MossMailCore

// The search of every account at once (`⌘⇧F`).

extension AccountHub {
    func makeGlobal() -> MailResults {
        let r = MailResults { [weak self] in self?.models.filter { !$0.setupUnfinished } ?? [] }
        r.onOpen = { [weak self] model, result in
            guard let from = self?.current else { return }
            if from === model { from.openResult(result) } else { model.openFound(result, from: from) }
        }
        r.onClose = { [weak self] in
            self?.globalOpen = false
            self?.current.closedResults()
        }
        r.objectWillChange.sink { [weak self] _ in self?.current?.queueFind() }.store(in: &globalSink)
        return r
    }

    /// With one account it is the search of all mail.
    func openGlobalSearch() {
        guard stage == .open, let m = current, m.mail.accountState == .ready, !m.agentStep, !m.nameStep else { return }
        if m.isSettingsScreen { m.closeSettings() }
        openMainWindow?()
        if several, !globalOpen { globalOpen = true }
        m.findInMail(inTab: true)
    }
}

extension AppModel {
    /// A thread opened from the search of every account: `esc` goes back there, in the account the person came from.
    struct FoundFrom {
        let thread: String
        weak var model: AppModel?
        let lastListTab: Int
    }

    func cameFromGlobal(_ thread: String) -> Bool { hub.globalOpen && foundFrom?.thread == thread }

    func openFound(_ r: MailResults.Result, from: AppModel) {
        leavingPane {
            let back = FoundFrom(thread: r.id, model: from, lastListTab: self.lastListTab)
            from.results.keep()
            from.find.close()
            self.hub.show(self)
            self.screen = .tab(8)
            self.openResult(r)
            guard case .thread = self.screen else { return }
            self.foundFrom = back
        }
    }

    /// Closing such a thread. false: it is a normal one.
    func backToGlobal(_ thread: String, tab: Int) -> Bool {
        guard cameFromGlobal(thread), let back = foundFrom else { return false }
        foundFrom = nil
        find.close()
        lastListTab = back.lastListTab
        let from = back.model.flatMap { m in hub.models.first { $0 === m } } ?? self
        screen = .tab(from === self ? 8 : back.lastListTab)
        if from !== self { from.goTab(8); hub.show(from) }
        return true
    }
}
