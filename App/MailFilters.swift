import AppKit
import MossMailCore
import SwiftUI

/// The account's Gmail filters that skip the inbox, and which of them the app follows (DESIGN.md §43.5): Settings →
/// Mail filters, the setup step, and cleaning up.
@MainActor
final class MailFilterCenter: ObservableObject {
    @Published private(set) var set = MailFilterSet()
    @Published private(set) var reading = false
    @Published private(set) var problem: String?
    /// The row the keys are on in Settings → Mail filters.
    @Published var row = 0
    @Published private(set) var job: CleanUp?
    /// The Mail look marks the row the keys are on once a key was used there.
    @Published var keysUsed = false

    /// Taking the mail of one ticked filter, or of all of them, off this Mac.
    struct CleanUp: Equatable {
        enum Phase: Equatable {
            case looking, removing
            /// Waits for the person: how many threads would go.
            case ask(Int)
            case done(Int)
            case failed(String)
        }
        /// Nil: every ticked filter.
        var filter: MailFilter?
        var phase: Phase = .looking
        var fraction: Double = 0
    }

    private weak var mail: MailController?
    private var engine: SyncEngine?
    private var store: MailFilterStore?
    private var task: Task<Void, Never>?
    private var found: [String] = []
    /// Gmail's filter page was opened from here: a filter made there is read when the app is back in front.
    private var visitedGmail = false

    func attach(_ mail: MailController, engine: SyncEngine) {
        self.mail = mail
        self.engine = engine
        store = engine.filters
        reload()
    }

    func detach() {
        cancel()
        engine = nil
        store = nil
        set = MailFilterSet()
    }

    /// What the sync engine read last (it reads Gmail's filters by itself every 15 minutes).
    func reload() {
        guard let new = store?.load(), new != set else { return }
        let first = set.readAt == nil
        let added = new.filters.filter { f in !set.filters.contains { $0.id == f.id } }
        set = new
        row = min(row, max(0, new.filters.count - 1))
        if !first, let f = added.first {
            mail?.notice = added.count == 1 ? "new Gmail filter that skips the inbox, skip download is on: \(f.title)" : "\(added.count) new Gmail filters that skip the inbox, skip download is on"
        }
    }

    /// Reads Gmail's filters now (the pane opens, the setup step, back from Gmail).
    func refresh() {
        guard let engine, !reading else { return }
        reading = true
        problem = nil
        Task {
            let before = set.readAt
            _ = await engine.refreshFilters(now: true)
            reload()
            reading = false
            if set.readAt == before { problem = "Gmail can't be asked right now" }
        }
    }

    func appBecameActive() {
        guard visitedGmail else { return }
        visitedGmail = false
        refresh()
    }

    func tick(_ id: String, _ on: Bool) {
        change { $0.tick(id, on) }
        guard set.on, let f = set.filters.first(where: { $0.id == id }) else { return }
        // In the setup step the row itself says it.
        if mail?.accountState == .filtersStep { return }
        mail?.notice = on ? "skip download on: new mail \(f.title) isn't downloaded" : "skip download off: new mail \(f.title) downloads from now on"
    }

    /// The switch for all: every filter keeps its own setting.
    func follow(_ on: Bool) {
        change { $0.on = on }
        if mail?.accountState == .filtersStep { return }
        mail?.notice = on ? "skip download is on for your filters" : "skip download off: all new mail downloads from now on"
    }

    private func change(_ edit: (inout MailFilterSet) -> Void) {
        guard let store else { return }
        do { set = try store.change(by: "user", edit) } catch { mail?.failed("filters", "\(error)") }
        mail?.filtered.filtersChanged()
    }

    // MARK: Gmail's own pages

    /// Gmail's list of filters.
    func openGmailFilters() { openGmail("settings/filters") }

    /// Gmail's "create filter" page with the sender filled in. The app itself never changes a filter.
    func openNewFilter(from sender: String) {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        openGmail("create-filter/from=" + (sender.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""))
        mail?.notice = "Gmail opened · choose “Skip the Inbox” there, and MOSS Mail skips the download too"
    }

    private func openGmail(_ page: String) {
        guard let email = mail?.account?.email,
              let account = email.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=#"))),
              let url = URL(string: "https://mail.google.com/mail/?authuser=\(account)#\(page)") else { return }
        visitedGmail = true
        if mail?.previewOnly == true { mail?.notice = "preview: would open \(url.absoluteString)" } else { NSWorkspace.shared.open(url) }
    }

    // MARK: cleaning up

    var canCleanUp: Bool { job == nil || !isBusy }
    var isBusy: Bool {
        switch job?.phase {
        case .looking, .removing, .ask: return true
        default: return false
        }
    }

    /// Looks for the stored threads first; `confirm()` then removes them.
    func cleanUp(_ filter: MailFilter?) {
        guard let engine, !isBusy else { return }
        let chosen = filter.map { [$0] } ?? set.filters.filter(set.isTicked)
        guard !chosen.isEmpty else { return }
        job = CleanUp(filter: filter)
        task = Task { [weak self] in
            do {
                let ids = try await engine.storedMatches(of: chosen) { n, total in
                    Task { @MainActor in self?.progress(.looking, n, total) }
                }
                guard let self, !Task.isCancelled else { return }
                self.found = ids
                self.job?.phase = ids.isEmpty ? .done(0) : .ask(ids.count)
            } catch is CancellationError {
            } catch { self?.job?.phase = .failed("\(error)"); AppLog.shared.write(.error, "filters", "clean-up failed: \(error)") }
        }
    }

    func confirm() {
        guard let engine, case .ask = job?.phase else { return }
        let ids = found
        job?.phase = .removing
        job?.fraction = 0
        task = Task { [weak self] in
            do {
                let n = try await engine.removeStored(ids) { n, total in
                    Task { @MainActor in self?.progress(.removing, n, total) }
                }
                self?.job?.phase = .done(n)
            } catch is CancellationError {
            } catch { self?.job?.phase = .failed("\(error)"); AppLog.shared.write(.error, "filters", "clean-up failed: \(error)") }
            self?.mail?.reloadRows()
        }
    }

    /// Stops it, or puts its result away. What was removed so far stays removed.
    func cancel() {
        task?.cancel()
        task = nil
        found = []
        job = nil
    }

    private func progress(_ phase: CleanUp.Phase, _ n: Int, _ total: Int) {
        guard job?.phase == phase else { return }
        let f = total == 0 ? 1 : Double(n) / Double(total)
        if abs(f - (job?.fraction ?? 0)) >= 0.01 { job?.fraction = f }
    }

    // MARK: words both looks use

    var readLine: String {
        if reading { return "Reading your Gmail filters…" }
        if let problem { return problem }
        guard let at = set.readAt else { return "Not read from Gmail yet" }
        return Date().timeIntervalSince(at) < 60 ? "Read from Gmail just now" : "Read from Gmail \(Format.span(Date().timeIntervalSince(at))) ago"
    }

    static func threads(_ n: Int) -> String { n == 1 ? "1 thread" : "\(n.formatted()) threads" }

    static func words(_ job: CleanUp) -> String {
        let what = job.filter.map { "mail \($0.title)" } ?? "the mail of all filters with skip download on"
        switch job.phase {
        case .looking: return "Looking for \(what) on this Mac…"
        case .ask(let n): return "Remove \(threads(n)) from this Mac?"
        case .removing: return "Removing…"
        case .done(0): return "Nothing to clean up: none of it is on this Mac"
        case .done(let n): return "Removed \(threads(n)). They are still in Gmail."
        case .failed(let why): return "Clean-up stopped: \(why)"
        }
    }

    // MARK: keys (Settings → Mail filters, both looks)

    /// `j` `k` move, `␣` skip download on / off, `a` the switch for all, `c` / `⇧C` clean up, `o` opens Gmail, `r` reads again.
    func handleKey(_ chars: String, isReturn: Bool = false) -> Bool {
        if case .ask = job?.phase {
            if chars == "y" || isReturn { confirm() } else { cancel(); mail?.notice = "nothing was removed" }
            return true
        }
        if ["j", "k", " ", "c"].contains(chars), !keysUsed { keysUsed = true }
        let selected = set.filters.indices.contains(row) ? set.filters[row] : nil
        switch chars {
        case "j": row = min(max(0, set.filters.count - 1), row + 1)
        case "k": row = max(0, row - 1)
        case " ": if set.on, let f = selected { tick(f.id, !set.isTicked(f)) }
        case "a": if !set.filters.isEmpty { follow(!set.on) }
        case "c": if set.on, let f = selected, set.isTicked(f) { cleanUp(f) } else if selected != nil { mail?.notice = "turn on skip download for this filter first" }
        case "C": cleanUp(nil)
        case "o": openGmailFilters()
        case "r": refresh()
        case ".": if isBusy { cancel(); mail?.notice = "clean-up stopped" }
        default: return false
        }
        return true
    }
}

/// `f` in 6:all mail: the mail filters keep off this Mac, shown live from Gmail between the stored rows. Only the part
/// of the list on screen is asked for; nothing is stored, and it is off again at the next launch.
@MainActor
final class FilteredMail: ObservableObject {
    enum Download: Equatable { case running, failed(String) }

    @Published private(set) var on = false
    @Published private(set) var loading = false
    @Published private(set) var problem: String?
    @Published private(set) var downloads: [String: Download] = [:]
    /// Bumped when rows came in, so the list can keep its place.
    @Published private(set) var arrivals = 0

    private(set) var rows: [ThreadRow] = []
    private var asked = AskedDates()
    private var wanted: (from: Date, to: Date)?
    private var task: Task<Void, Never>?
    private var pausedUntil = Date.distantPast
    private weak var mail: MailController?
    private var engine: SyncEngine?

    func attach(_ mail: MailController, engine: SyncEngine) {
        self.mail = mail
        self.engine = engine
    }

    func detach() {
        engine = nil
        clear()
        on = false
    }

    private func clear() {
        task?.cancel()
        task = nil
        rows = []
        asked = AskedDates()
        if loading { loading = false }
        problem = nil
        downloads = [:]
    }

    func toggle() {
        guard let mail else { return }
        guard mail.filters.set.gmailQuery != nil else {
            mail.notice = "no Gmail filter has skip download on"
            return
        }
        on.toggle()
        clear()
        mail.mergeFiltered()
        if on { ask() }
    }

    /// Another tick: what is shown may no longer be right.
    func filtersChanged() {
        guard on else { return }
        let keep = wanted
        clear()
        if mail?.filters.set.gmailQuery == nil { on = false }
        mail?.mergeFiltered()
        wanted = keep
        if on { ask() }
    }

    /// New mail may have come for the top of the list (⌘R, the tab shown again).
    func refresh() {
        guard on else { return }
        asked = AskedDates()
        pausedUntil = .distantPast
        ask()
    }

    /// The dates of the rows on screen; `nil` at an end of the list: everything beyond it too.
    func showing(newest: Date?, oldest: Date?) {
        // 90 days is what the app keeps, so that is how far the previews reach.
        let floor = Date().addingTimeInterval(-Double(SyncEngine.backfillDays) * 86400)
        wanted = (oldest.map { max($0, floor) } ?? floor, newest ?? .distantFuture)
        if on { ask() }
    }

    private func ask() {
        guard task == nil, let engine, let w = wanted, Date() > pausedUntil, let gap = asked.gap(from: w.from, to: w.to) else { return }
        loading = true
        task = Task { [weak self] in
            // A list still scrolling asks once it rests.
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard let self, !Task.isCancelled else { return }
            let now = self.wanted.flatMap { self.asked.gap(from: $0.from, to: $0.to) } ?? gap
            do {
                let page = try await engine.filteredPage(since: now.from, until: now.to == .distantFuture ? nil : now.to)
                guard !Task.isCancelled else { return }
                self.asked.add(from: page.reaches, to: now.to)
                self.problem = nil
                self.add(page.rows)
            } catch {
                guard !Task.isCancelled else { return }
                AppLog.warn("filters", "the skipped mail isn't listed: \(error)")
                self.problem = (error as? GmailError).map { "\($0)" } ?? "Gmail can't be asked right now"
                self.pausedUntil = Date().addingTimeInterval(10)
            }
            self.task = nil
            // The list may show other dates now; when nothing is missing the line goes out.
            self.ask()
            if self.task == nil { self.loading = false }
        }
    }

    /// The list is at its top: rows slide in from above. Further down they go in without any motion, so the mail being
    /// read stays where it is.
    var atTop: Bool { wanted?.to == .distantFuture }

    private func add(_ new: [ThreadRow]) {
        let fresh = new.filter { n in !rows.contains { $0.id == n.id } }
        guard !fresh.isEmpty else { return }
        rows = (rows + fresh).sorted { $0.lastDate > $1.lastDate }
        var t = Transaction()
        t.disablesAnimations = !atTop
        withTransaction(t) {
            mail?.mergeFiltered()
            arrivals += 1
        }
    }

    /// The stored rows with the live ones between them, by date. A thread that is stored by now shows its stored row.
    func merged(_ stored: [ThreadRow]) -> [ThreadRow] {
        guard on, !rows.isEmpty else { return stored }
        let have = Set(stored.map(\.id))
        rows.removeAll { have.contains($0.id) }
        var out: [ThreadRow] = []
        out.reserveCapacity(stored.count + rows.count)
        var live = rows[...]
        for s in stored {
            while let l = live.first, l.lastDate > s.lastDate { out.append(l); live = live.dropFirst() }
            out.append(s)
        }
        return out + live
    }

    func row(_ id: String) -> ThreadRow? { on ? rows.first { $0.id == id } : nil }

    /// `↩` on a row that is only in Gmail: the whole thread comes to this Mac and stays, later replies too.
    func download(_ id: String, failed: ((String) -> Void)? = nil, then: @escaping () -> Void = {}) {
        guard let engine, downloads[id] != .running else { return }
        downloads[id] = .running
        Task { [weak self] in
            do {
                let n = try await engine.download(id, origin: .search, priority: .user)
                guard let self else { return }
                self.downloads[id] = n > 0 ? nil : .failed("it is no longer in Gmail")
                if n > 0 { self.rows.removeAll { $0.id == id } }
                self.mail?.reloadRows()
                if n > 0 { then() } else { failed?("it is no longer in Gmail") }
            } catch {
                self?.downloads[id] = .failed("\(error)")
                failed?("\(error)")
                AppLog.error("fetch", "thread \(id) not downloaded: \(error)")
            }
        }
    }
}
