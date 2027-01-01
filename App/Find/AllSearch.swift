import MossMailCore

// The search of every account at once (`⌘⇧F`): the Search tab of All Accounts (DESIGN.md §46).

extension AccountHub {
    func makeGlobal() -> MailResults {
        let r = MailResults { [weak self] in self?.all.models ?? [] }
        r.onOpen = { [weak self] model, result in
            guard let self else { return }
            guard model !== self.current else { model.openResult(result); return }
            self.current.leavingPane {
                self.all.take(model)
                model.openResult(result)
            }
        }
        r.onClose = { [weak self] in self?.current.closedResults() }
        r.objectWillChange.sink { [weak self] _ in if let self, self.inAll { self.current.queueFind() } }.store(in: &globalSink)
        return r
    }

    /// From anywhere to that search, and `esc` comes back. With one account it is the search of all mail.
    func openGlobalSearch() {
        guard stage == .open, let m = current, m.mail.accountState == .ready, !m.agentStep, !m.nameStep else { return }
        if m.isSettingsScreen { m.closeSettings() }
        openMainWindow?()
        guard all.isPossible else { m.findInMail(inTab: true); return }
        if inAll { m.findInMail(inTab: true); return }
        let words = m.find.isOpen ? m.find.text : ""
        showAll { [weak self] in
            guard let self else { return }
            self.current.findInMail(inTab: true)
            if !words.isEmpty { self.all.find.text = words; self.all.find.focus() }
            self.all.returnTo = m
        }
    }
}
