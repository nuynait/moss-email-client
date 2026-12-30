#if DEBUG
import AppKit
import MossMailCore
import SwiftUI

// Screenshot arguments for writing mail in the Mail look. They run only with `-previewOnly` (a copy of the data
// folder that can't reach Google and refuses to send), 1.5 s after mail is ready. Test drafts get fixed ids
// (`d-preview-…`) in the copy and are addressed to robin@juniper.example only; nothing is ever sent.
//
//   -mlReply first|<thread id>   a reply on that thread opens (-mlMode reply|all|forward, -mlAttach YES adds files)
//   -mlNew YES|empty             a new email opens (empty: no recipients, subject or text)
//   -mlDraftPicker YES           then ⌘O · -mlVersions YES then ⌘Y (-mlVersionRow n, -mlRollbackAsk YES, -mlCompare YES)
//   -mlConfirm YES               the open draft's "Ready to send?" · -mlAgentConfirm YES an agent's request (-mlAsSent YES;
//                                -mlAgentLong YES: a reply all with eleven people on Cc, a file and a long text)
//   -mlDelete YES                the open draft's delete question
//   -mlInterrupted YES           the open draft shows as an interrupted send
//   -mlWriting YES               the writing help pane beside the draft · -mlVim YES the text in Vim
//   -mlDrafts YES                4:drafts with the test drafts (-mlDraftsRow n) · -mlFromDrafts YES opens the draft from 4:drafts
//   -mlSending <seconds>         the send hold bar, nothing is sent · -mlSent YES the Sent toast
extension MailPreviewHooks {
    static func compose(_ model: AppModel) {
        let d = UserDefaults.standard
        let args = ["mlReply", "mlNew", "mlDrafts", "mlSending", "mlSent", "mlAgentConfirm"]
        guard args.contains(where: { d.object(forKey: $0) != nil }) else { return }
        guard model.mail.previewOnly, let store = model.mail.drafts, let me = model.mail.account?.email else { return }
        let seed = PreviewSeed(model: model, store: store, me: me)

        if d.bool(forKey: "mlDrafts") || d.bool(forKey: "mlAgentConfirm") || d.bool(forKey: "mlDraftPicker") { seed.all() }

        var opened: String?
        if let t = d.string(forKey: "mlReply") {
            let mode = d.string(forKey: "mlMode") ?? "reply"
            opened = seed.answer(thread: t == "first" ? seed.thread(0) : t, mode: mode, attach: d.bool(forKey: "mlAttach") || mode != "reply")
        } else if let n = d.string(forKey: "mlNew") {
            opened = n == "empty" ? seed.emptyNew() : seed.newEmail(attach: d.bool(forKey: "mlAttach"))
        }
        if let id = opened {
            if d.bool(forKey: "mlFromDrafts") { model.goTab(4) }
            model.openDraft(id)
        }

        if d.bool(forKey: "mlDrafts") {
            model.goTab(4)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                seed.showRequested()
                if let row = d.object(forKey: "mlDraftsRow") as? String, let n = Int(row) { model.draftsRow = n }
            }
        }

        let seconds = d.double(forKey: "mlSending")
        if seconds > 0 {
            MailComposePreview.shared.hold = SendController.Hold(
                draftId: opened ?? "d-preview-reply", subject: "Re: Release 26.9 status", recipients: "to 3 people · Sam Ortiz, Lee Park, Nina Shah",
                started: Date(), track: true, remaining: min(10, seconds))
        }
        if d.bool(forKey: "mlSent") {
            MailComposePreview.shared.stamp = SendController.Stamp(subject: "Re: SDK version 26.0 rollout", at: Date())
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            if let id = opened, d.bool(forKey: "mlInterrupted") {
                try? store.setStatus(id, .sendInterrupted)
                model.compose?.reloadFromDisk()
            }
            if d.bool(forKey: "mlWriting") { MailComposePreview.shared.writing = true }
            if d.bool(forKey: "mlVim") { model.compose?.openVim() }
            if d.bool(forKey: "mlDraftPicker") { model.openDraftPicker() }
            if d.bool(forKey: "mlVersions"), let c = model.compose { model.openVersions(draftId: c.record.draftId, readOnly: false) }
            if d.bool(forKey: "mlConfirm") { model.requestSend() }
            if d.bool(forKey: "mlAgentConfirm") {
                model.reviewAsSent = d.bool(forKey: "mlAsSent")
                seed.showAgentRequest()
            }
            if d.bool(forKey: "mlDelete"), let c = model.compose { model.deleteDraft = c.record }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                let row = d.integer(forKey: "mlVersionRow")
                if row > 0 { model.versionsView?.row = row; model.draftPicker?.row = row }
                if d.bool(forKey: "mlRollbackAsk"), let v = model.versionsView {
                    model.versionsView?.confirmRollback = v.rows[v.row].n
                }
                if d.bool(forKey: "mlCompare") { MailComposePreview.shared.compare = true }
            }
        }
    }
}

/// Test drafts for the preview copy. Every one is addressed to robin@juniper.example (with made-up display names), and
/// each keeps a fixed id so a second run reuses it.
@MainActor
private struct PreviewSeed {
    let model: AppModel
    let store: DraftStore
    let me: String

    static var agentId: String {
        UserDefaults.standard.bool(forKey: "mlAgentLong") ? "d-preview-agent-long" : "d-preview-agent"
    }
    static let robin = "robin@juniper.example"

    func person(_ name: String) -> String { "\(name) <\(Self.robin)>" }

    func thread(_ i: Int) -> String {
        // Threads only (a linked topic's row has no messages of its own).
        let rows = model.mail.visibleRows.filter { !ThreadGroup.isGroupId($0.id) && model.latestMessage($0.id) != nil }
        return rows.indices.contains(i) ? rows[i].id : (rows.first?.id ?? "")
    }

    func all() {
        _ = answer(thread: thread(0), mode: "reply", attach: false)
        _ = answer(thread: thread(0), mode: "forward", attach: true, age: 26 * 3600)
        _ = agentDraft()
        _ = newEmail(age: 4 * 86400)
    }

    /// A reply, reply all or forward on the thread, with versions (Claude's first draft, its shorter one, your edit).
    func answer(thread: String, mode: String, attach: Bool, age: TimeInterval = 0) -> String? {
        guard let m = model.latestMessage(thread) else { return nil }
        let id = "d-preview-" + (mode == "all" ? "replyall" : mode)
        if let r = store.load(id), r.threadId == thread {
            if r.status != .draft { try? store.setStatus(id, .draft) }   // an earlier -mlInterrupted run
            if attach, r.attachments.isEmpty { addFiles(id) }
            return id
        }
        try? store.delete(id, by: "user")
        var r = mode == "forward" ? ReplyBuilder.forward(m, me: me) : ReplyBuilder.reply(to: m, all: mode == "all", me: me)
        r.draftId = id
        switch mode {
        case "forward":
            r.to = [person("Maya Chen")]
            r.cc = []
        case "all":
            r.to = [person("Sam Ortiz")]
            r.cc = [person("Lee Park"), person("Nina Shah"), person("Omar Haddad")]
        default:
            r.to = [person("Sam Ortiz")]
            r.cc = [person("Lee Park"), person("Nina Shah")]
        }
        r.bcc = []
        let now = Date().addingTimeInterval(-age)
        let first = mode == "forward" ? "Maya, see the note below." : "Hi Sam,\n\nHere are the reader logs from Tuesday."
        let middle = mode == "forward"
            ? "Maya, see Sam's note below. Can you check the serial on the old pad before Monday?\n\nThanks,\nRobin"
            : "Hi Sam,\n\nAttached are the reader logs from Tuesday, 1–4 PM. The failures start at 2:14 PM, right after the update.\n\nBest,\nRobin"
        let final = mode == "forward" ? middle + "\n" : """
        Hi Sam,

        Attached are the reader logs from Tuesday, 1–4 PM. The failures start at 2:14 PM, right after the update:

        ```
        14:14:02 reader: firmware 3.2.1 -> 3.3.0
        14:14:09 txn 4411 declined (E-17)
        ```

        Lee, store 14's logs are in the second file.

        - reader 3 recovered after a restart
        - reader 5 still fails every swipe

        Best,
        Robin

        """
        do {
            try store.create(r, body: first)
            r = try store.save(r, body: first, by: "claude", now: now.addingTimeInterval(-12 * 60))
            try store.settle(id, keep: 50, now: now.addingTimeInterval(-12 * 60))
            r = try store.save(r, body: middle, by: "claude", now: now.addingTimeInterval(-8 * 60))
            try store.settle(id, keep: 50, now: now.addingTimeInterval(-8 * 60))
            r = try store.save(r, body: middle + "\n", by: "user", now: now.addingTimeInterval(-2 * 60))
            try store.settle(id, keep: 50, now: now.addingTimeInterval(-2 * 60))
            r = try store.save(r, body: final, by: "user", now: now)
        } catch {
            return nil
        }
        if attach { addFiles(id) }
        return id
    }

    /// An agent's reply-all on the second thread, asking to send (the request is shown only where asked).
    func agentDraft() -> String? {
        let id = Self.agentId
        if store.load(id) != nil { return id }
        let t = thread(1)
        guard let m = model.latestMessage(t) else { return nil }
        var r = ReplyBuilder.reply(to: m, all: true, me: me, createdBy: "claude")
        r.draftId = id
        let long = UserDefaults.standard.bool(forKey: "mlAgentLong")
        r.to = [person("Chris Wong")]
        r.cc = long
            ? ["Harbor Pay support", "Lee Park", "Nina Shah", "Omar Haddad", "Priya Raman", "Sam Ortiz", "Dana Kim",
               "Victor Lang", "Mia Torres", "Ken Adler", "Rosa Lindqvist"].map(person)
            : [person("Harbor Pay support")]
        let body = long ? Self.longBody : """
        Thanks Chris.

        For gift cards, do we need a separate terminal profile, or can the current one take both? Our debit sale and void tests passed on Tuesday:

        - debit sale $20.00 approved
        - void of the same sale approved

        If a separate profile is needed, could you send the setup steps?

        Best,
        Robin

        """
        do {
            try store.create(r, body: body)
            r = try store.save(r, body: body, by: "claude", now: Date().addingTimeInterval(-3600))
            try store.settle(id, keep: 50, now: Date().addingTimeInterval(-3600))
        } catch {
            return nil
        }
        if long { addFiles(id) }
        return id
    }

    /// The long agent reply (-mlAgentLong): made-up test results, long enough to scroll in the review.
    static let longBody = """
        Hi Chris,

        I tested both terminals today. The tap, insert and refund were all approved on each one, on version 4.2.1. \
        The logs for both terminals are attached.

        Lane 1 (terminal 1001), times in Pacific:

        - Tap, $6.99, 12:37 PM: approved, reference 100234
        - Insert, $2.65, 12:45 PM: approved, reference 100241
        - Refund of the insert, $2.65, 12:47 PM: approved, reference 100248

        Lane 2 (terminal 1002), times in Pacific:

        - Tap, $2.65, 1:20 PM: approved, reference 100302
        - Insert, $4.10, 1:24 PM: approved, reference 100309
        - Refund of the tap, $2.65, 1:31 PM: approved, reference 100315

        Two questions before we schedule the store rollout:

        1. Do we need a separate terminal profile for gift cards, or can the current one take both?
        2. Is there a cutoff time for the nightly batch that we should avoid when updating?

        If a separate profile is needed, could you send the setup steps? We can run the same tests again on the \
        new profile the same day.

        Best,
        Robin

        """

    func newEmail(age: TimeInterval = 0, attach: Bool = false) -> String? {
        let id = "d-preview-new"
        if let r = store.load(id) {
            if r.status != .draft { try? store.setStatus(id, .draft) }
            if attach, r.attachments.isEmpty { addFiles(id) }
            return id
        }
        var r = DraftRecord(draftId: id, kind: .new, from: me, to: [person("Jordan Kim")], subject: "Quarterly shop review — agenda",
                            createdBy: "user", now: Date().addingTimeInterval(-age))
        let body = """
        Hi Jordan,

        Looking forward to our quarterly shop review on Thursday. Here is what I'd like to cover:

        - Card readers and uptime (10 min)
        - The spring blend and what's next (15 min)
        - Store 14 swipe failures (10 min)
        - Budget for 2027 (10 min)

        Could you bring the latest uptime report? It will make the first part quick.

        Thanks,
        Robin

        """
        do {
            try store.create(r, body: body)
            r = try store.save(r, body: body, by: "user", now: Date().addingTimeInterval(-age))
            try store.settle(id, keep: 50, now: Date().addingTimeInterval(-age))
        } catch {
            return nil
        }
        if attach { addFiles(id) }
        return id
    }

    func emptyNew() -> String? {
        let id = "d-preview-empty"
        try? store.delete(id, by: "user")
        let r = DraftRecord(draftId: id, kind: .new, from: me, createdBy: "user")
        do { try store.create(r, body: "") } catch { return nil }
        return id
    }

    /// Two log files in the draft (made in the app's temporary folder, then attached as ⌘⇧A does).
    func addFiles(_ id: String) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("mm-preview", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard var r = store.load(id) else { return }
        for (name, kb) in [("reader-tue-1-4pm.log", 412), ("store14-tue.log", 388)] {
            let url = dir.appendingPathComponent(name)
            let line = "2026-12-15 14:14:09 txn declined E-17 reader firmware 3.3.0\n"
            try? String(repeating: line, count: kb * 1024 / line.utf8.count).write(to: url, atomically: true, encoding: .utf8)
            if let rel = try? store.attach(id, file: url) { r.attachments.append(rel) }
        }
        _ = try? store.save(r, body: nil, by: "user")
    }

    /// 4:drafts shows the agent's draft as SEND REQUESTED; on disk it is a draft again in the same turn, so no review
    /// opens by itself (the app looks for requests at launch and when it comes forward).
    func showRequested() {
        try? store.setStatus(Self.agentId, .sendRequested, requestedBy: "claude")
        model.reloadDrafts()
        try? store.setStatus(Self.agentId, .draft)
    }

    /// The agent's send request as checkSendRequests shows it (thread, quoted message, sizes), built here so the
    /// preview never asks to come forward and the draft on disk stays a plain draft.
    func showAgentRequest() {
        guard var r = store.load(Self.agentId) else { return }
        r.status = .sendRequested
        r.sendRequestedBy = "claude"
        var c = AppModel.SendConfirm(record: r, body: store.body(r.draftId), tracked: false, requestedBy: "claude")
        let row = r.threadId.flatMap { model.mail.thread($0)?.0 }
        c.tracked = row.map { model.mail.isTracked(labels: $0.labelIds) } ?? false
        c.track = c.tracked || model.mail.account?.trackSent == true
        c.threadSubject = row?.subject
        if let q = r.quotedMessageId, let t = r.threadId {
            c.quoted = MailStore(folder: model.mail.dataFolder, accountId: model.mail.account?.id ?? "").loadMessage(t, q)
        }
        c.attachments = MailEnvelope.sizes(r, store: store)
        model.confirm = c
    }
}
#endif
