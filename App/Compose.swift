import AppKit
import MossMailCore
import SwiftUI

/// One open draft (DESIGN.md §6.4, §39): header fields, the body in the plain editor (or in Vim after ⌘E), saved
/// as you type, settled as a version when you leave it or press ⌘S.
@MainActor
final class ComposeModel: ObservableObject {
    enum Field: Hashable { case to, cc, bcc, subject }

    @Published var record: DraftRecord
    @Published var to: String
    @Published var cc: String
    @Published var bcc: String
    @Published var subject: String
    @Published var showBcc: Bool
    /// The body in the plain editor (it edits this directly); Vim's text replaces it on `:w` / `:wq`.
    @Published var body: String
    /// The body as last written to the draft.
    private(set) var savedBody: String
    /// The plain editor's text differs from the saved draft.
    @Published private(set) var dirtyBody = false
    @Published var field: Field?
    @Published private(set) var dirtyHeaders = false
    @Published var saving = false
    @Published var lastSavedAt: Date?
    @Published var error: String?
    /// Vim, while open (⌘E until `:wq` / `:q!`): it has every key, the rest of the draft waits.
    @Published private(set) var vim: VimSession?
    @Published private(set) var vimMissing: String?
    /// Told when Vim opens or closes (the app disables everything else while it is open).
    var onVimChanged: ((Bool) -> Void)?
    /// The matches of a search in the text (DESIGN.md §47).
    let find = DraftFind()
    /// The account list of the From line is open, with this row under the cursor (AccountSending.swift).
    @Published var picking: Int?
    /// Where the cursor was when that list opened.
    var before: Start?
    /// Where the cursor goes when the draft's page comes up. `usual`: into the text, or To while it is empty.
    enum Start { case usual, nowhere, text(NSRange), field(Field) }
    var start = Start.usual
    /// Puts the cursor in the plain editor (set by the editor view).
    var focusText: (() -> Void)?
    /// ⌘⇧C: a code block at the cursor, or around the selected lines (set by the editor view).
    var insertCode: (() -> Void)?
    /// The newest kept version, and whether the draft has changed since it (the header's `v7 · editing`).
    @Published private(set) var latest: DraftVersion?
    var latestVersion: Int? { latest?.n }
    /// The other drafts listed with this one (`⌘O`): the topic's, or the other new emails.
    @Published var siblings = 0
    @Published var agentSiblings = 0
    /// Started by this open (`r`, `c`, `⌘N`): left untouched, it is removed on leaving rather than kept.
    var fresh = false
    private var initial: (to: String, cc: String, bcc: String, subject: String, body: String)
    private var autosaveTask: Task<Void, Never>?
    let quoted: StoredMessage?
    let store: DraftStore
    let settings: AppSettings

    init(record: DraftRecord, body: String, store: DraftStore, quoted: StoredMessage?, settings: AppSettings) {
        self.record = record
        to = record.to.joined(separator: ", ")
        cc = record.cc.joined(separator: ", ")
        bcc = record.bcc.joined(separator: ", ")
        subject = record.subject
        showBcc = !record.bcc.isEmpty
        self.body = body
        savedBody = body
        initial = ("", "", "", "", "")
        self.store = store
        self.quoted = quoted
        self.settings = settings
        initial = (record.to.joined(separator: ", "), record.cc.joined(separator: ", "), record.bcc.joined(separator: ", "),
                   record.subject, body)
        latest = store.latestVersion(record.draftId)
    }

    /// Nothing typed since this open started the draft.
    var untouchedFresh: Bool {
        fresh && to == initial.to && cc == initial.cc && bcc == initial.bcc && subject == initial.subject
            && body == initial.body && record.attachments.isEmpty
    }

    /// Changes are written about a second after typing stops (and always on leaving, ⌘S, ⌘↩).
    private func scheduleAutosave() {
        autosaveTask?.cancel()
        autosaveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled, let self else { return }
            await self.save()
        }
    }

    /// Leaving the draft or ⌘S: saved, then settled as the next version (none when nothing changed since the last).
    @discardableResult
    func settle() async -> DraftVersion? {
        autosaveTask?.cancel()
        guard await save() else { return nil }
        let v = try? store.settle(record.draftId, keep: settings.keepVersions)
        latest = store.latestVersion(record.draftId)
        return v
    }

    /// The draft as stored differs from its newest version (being edited since).
    var editedSinceVersion: Bool {
        guard let latest else { return true }
        return !latest.matches(currentRecord, body: body)
    }

    private var currentRecord: DraftRecord {
        var r = record
        r.to = Self.split(to)
        r.cc = Self.split(cc)
        r.bcc = Self.split(bcc)
        r.subject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        return r
    }

    /// Takes the stored draft (after a rollback, or an agent's edit while it is open).
    func reloadFromDisk() {
        guard let r = store.load(record.draftId) else { return }
        autosaveTask?.cancel()
        record = r
        to = r.to.joined(separator: ", ")
        cc = r.cc.joined(separator: ", ")
        bcc = r.bcc.joined(separator: ", ")
        subject = r.subject
        let text = store.body(r.draftId)
        body = text
        savedBody = text
        dirtyBody = false
        dirtyHeaders = false
        if vim != nil { Task { try? await vim?.replace(with: text, wrap: settings.wrapOnOpen) } }
        latest = store.latestVersion(r.draftId)
    }

    /// Someone else (an agent through mossmail) saved the draft while it is open. Nothing unsaved here: their
    /// version is shown. Unsaved typing here: it is kept and saved over theirs (theirs stays as a version).
    /// Returns the notice to show, nil when nothing changed.
    func syncFromDisk() -> String? {
        guard let disk = store.load(record.draftId), disk.rev > record.rev else { return nil }
        let who = disk.lastEditedBy == "user" ? "you" : disk.lastEditedBy
        if dirtyBody || dirtyHeaders {
            latest = store.latestVersion(record.draftId)
            record.rev = disk.rev
            scheduleAutosave()
            return "\(who) changed this draft while you typed · your text is kept · theirs is a version (⌘Y)"
        }
        reloadFromDisk()
        return "updated by \(who)" + (latestVersion.map { " · v\($0)" } ?? "")
    }

    /// ⌘E: the body opens in Vim (hard-wrapped at the wrap width). `:w` writes it to the draft, `:wq` writes and
    /// closes, `:q!` closes and drops what wasn't written; the plain editor then has the body again.
    func openVim() {
        guard vim == nil else { vim?.focusEditor?(); return }
        do {
            let session = try VimSession(text: body, width: settings.wrapWidth,
                                         wrapOnOpen: settings.wrapOnOpen, joinOnSave: settings.joinOnSave)
            // Vim writes its buffer to disk just before it signals, so the text is read at once (no round trip).
            session.onSave = { [weak self, weak session] in
                guard let self, let text = session?.savedText() else { return }
                self.body = text
                self.bodyChanged()
                Task { await self.save() }
            }
            session.onQuit = { [weak self] in self?.closeVim() }
            vimMissing = nil
            field = nil
            vim = session
            onVimChanged?(true)
            AppLog.info("drafts", "\(record.draftId) in Vim")
        } catch {
            vimMissing = "Vim did not start: \(error)"
            AppLog.error("drafts", "Vim did not start: \(error)")
        }
    }

    /// Vim's `:wq` / `:q!`: back to the plain editor.
    func closeVim() {
        guard let v = vim else { return }
        v.close()
        vim = nil
        onVimChanged?(false)
        DispatchQueue.main.async { [weak self] in self?.focusText?() }
    }

    func headersChanged() {
        dirtyHeaders = true
        scheduleAutosave()
    }

    func bodyChanged() {
        dirtyBody = body != savedBody
        if dirtyBody { scheduleAutosave() }
    }

    func focusEditor() {
        field = nil
        if let vim { vim.focusEditor?() } else { focusText?() }
    }

    /// The draft's text view, new with every time its page comes up.
    func attach(_ text: NSTextView) {
        if case .text(let r) = start {
            let n = (text.string as NSString).length
            text.setSelectedRange(NSRange(location: min(r.location, n), length: min(r.length, n - min(r.location, n))))
        }
        find.attach(text)
    }

    var startsInText: Bool {
        switch start {
        case .usual: return record.kind == .reply || !record.toAddresses.isEmpty
        case .text: return true
        case .nowhere, .field: return false
        }
    }

    var startField: Field? {
        switch start {
        case .usual: return record.toAddresses.isEmpty && record.kind != .reply ? .to : nil
        case .field(let f): return f
        case .nowhere, .text: return nil
        }
    }

    /// The body as it should be stored. While Vim is open, what it last wrote (`:w`) counts; its unwritten
    /// changes are kept only by `:wq`.
    func currentBody() async -> String { body }

    /// Writes `draft.md` and `draft.json` (a new revision) when anything changed.
    @discardableResult
    func save(force: Bool = false) async -> Bool {
        let text = await currentBody()
        var r = record
        r.to = Self.split(to)
        r.cc = Self.split(cc)
        r.bcc = Self.split(bcc)
        r.subject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let changed = text != savedBody || r.to != record.to || r.cc != record.cc || r.bcc != record.bcc || r.subject != record.subject
        guard changed || force else { dirtyHeaders = false; return true }
        saving = true
        defer { saving = false }
        do {
            record = try store.save(r, body: text, by: "user")
            savedBody = text
            dirtyBody = body != savedBody
            dirtyHeaders = false
            lastSavedAt = Date()
            error = nil
            return true
        } catch {
            self.error = "not saved: \(error)"
            AppLog.error("drafts", "\(record.draftId) not saved: \(error)")
            return false
        }
    }

    /// Recipients typed as `a@x, Name <b@y>` → one entry each.
    static func split(_ field: String) -> [String] {
        EmailAddress.parseList(field.replacingOccurrences(of: ";", with: ",")).map(\.headerValue)
    }

    var isEmpty: Bool {
        Self.split(to).isEmpty && Self.split(cc).isEmpty && subject.trimmingCharacters(in: .whitespaces).isEmpty
            && body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && record.attachments.isEmpty
    }

    func attach() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        guard panel.runModal() == .OK else { return }
        Task {
            await save()
            do {
                var r = record
                for url in panel.urls { r.attachments.append(try store.attach(r.draftId, file: url)) }
                record = try store.save(r, body: nil, by: "user")
            } catch {
                self.error = "not attached: \(error)"
                AppLog.error("drafts", "\(record.draftId) not attached: \(error)")
            }
        }
    }

    func removeLastAttachment() {
        guard let last = record.attachments.last else { return }
        var r = record
        r.attachments.removeLast()
        try? FileManager.default.removeItem(atPath: store.dir(r.draftId) + "/" + last)
        if let saved = try? store.save(r, body: nil, by: "user") { record = saved }
    }

    func close() {
        autosaveTask?.cancel()
        vim?.close()
        if vim != nil { vim = nil; onVimChanged?(false) }
    }
}

/// The 10 s send hold, the send, and the sent stamp (DESIGN.md §23.3, §23.10).
@MainActor
final class SendController: ObservableObject {
    struct Hold: Equatable {
        var draftId: String
        var subject: String
        var recipients: String
        var started: Date
        /// The tracking label choice from the confirm (nil: leave the thread's tracking as it is).
        var track: Bool?
        /// Seconds of hold left; it stops counting while the data folder is missing.
        var remaining: Double
        /// Gmail has been asked to send it: too late to undo, and a second "send now" must not send it twice.
        var leaving = false
    }

    struct Stamp: Equatable {
        var subject: String
        var at: Date
    }

    static let holdSeconds = 10.0
    @Published private(set) var hold: Hold?
    @Published private(set) var stamp: Stamp?
    private var task: Task<Void, Never>?
    private unowned let mail: MailController
    /// Opens a draft in the draft view (undo, or a failed send).
    var reopen: ((String) -> Void)?
    /// Called with true when a ⌘Q waiting on the hold may finish.
    var quitAfterSend: ((Bool) -> Void)?

    init(mail: MailController) { self.mail = mail }

    /// An email waits in its hold or is on its way.
    var isHolding: Bool { hold != nil }
    /// It still waits: `u` calls it back, ⌘⇧↩ sends it now.
    var canUndo: Bool { hold.map { !$0.leaving } ?? false }

    func start(draftId: String, track: Bool? = nil) {
        guard hold == nil, let drafts = mail.drafts, let r = drafts.load(draftId) else { return }
        try? drafts.setStatus(draftId, .sending)
        let names = (r.toAddresses + r.ccAddresses + r.bccAddresses).map(\.display)
        hold = Hold(draftId: draftId, subject: r.subject.isEmpty ? "(no subject)" : r.subject,
                    recipients: "to \(names.count) \(names.count == 1 ? "person" : "people") · " + names.prefix(3).joined(separator: ", "),
                    started: Date(), track: track, remaining: Self.holdSeconds)
        AppLog.info("send", "\(draftId) waits \(Int(Self.holdSeconds)) s before it goes out")
        task = Task { [weak self] in await self?.countDown() }
    }

    private func countDown() async {
        while !Task.isCancelled, let h = hold, h.remaining > 0 {
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard !Task.isCancelled else { return }
            // Nothing is sent that cannot be recorded: the hold pauses while the data folder is away.
            if mail.folder.state.isReady { hold?.remaining = max(0, h.remaining - 0.1) }
        }
        guard !Task.isCancelled else { return }
        await sendHeld()
    }

    /// `u` during the hold: back to the draft.
    func cancel() {
        guard let h = hold, !h.leaving else { return }
        task?.cancel()
        task = nil
        hold = nil
        AppLog.info("send", "\(h.draftId) called back in time")
        try? mail.drafts?.setStatus(h.draftId, .draft)
        reopen?(h.draftId)
        quitAfterSend?(false)
        quitAfterSend = nil
    }

    #if DEBUG
    /// UI tests (`sendok`): the hold ends the way a send Gmail accepted ends, without sending anything.
    func endHoldAsSentForTest() {
        guard let h = hold else { return }
        task?.cancel()
        task = nil
        hold = nil
        stamp = Stamp(subject: h.subject, at: Date())
    }
    #endif

    /// ⌘⇧↩ and "Send now", and ⌘Q during a hold: "send now and quit".
    func sendNow() {
        guard canUndo else { return }
        task?.cancel()
        task = Task { [weak self] in await self?.sendHeld() }
    }

    private func sendHeld() async {
        guard let h = hold, !h.leaving else { return }
        hold?.leaving = true
        do {
            _ = try await mail.send(draftId: h.draftId, track: h.track)
            hold = nil
            stamp = Stamp(subject: h.subject, at: Date())
            if !mail.windowInFront() {
                Notifier.post(from: mail.accountId, id: "sent-\(h.draftId)", title: "Sent", body: h.subject)
            }
            quitAfterSend?(true)
            quitAfterSend = nil
            Task {
                try? await Task.sleep(nanoseconds: 2_400_000_000)
                if stamp?.at == stamp?.at { stamp = nil }
            }
        } catch {
            hold = nil
            try? mail.drafts?.setStatus(h.draftId, .draft)
            mail.notice = "not sent: \(error) · the draft is kept"
            AppLog.shared.write(.error, "send", "not sent: \(error)")
            Notifier.post(from: mail.accountId, id: "send-failed-\(h.draftId)", title: "Not sent", body: "\(h.subject): \(error)")
            reopen?(h.draftId)
            quitAfterSend?(false)
            quitAfterSend = nil
        }
    }
}
