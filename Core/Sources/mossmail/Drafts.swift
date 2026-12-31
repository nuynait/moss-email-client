import Foundation
import MossMailCore

// `mossmail draft …` and `mossmail send` (DESIGN.md §16, §23.4). Drafts are the app's own (local, on the thread);
// nothing reaches Gmail until the user presses ↩ on the app's send review.

let draftUsage = """
  draft create --thread <id> [--reply | --reply-all | --forward] [--message <id>] (--body-file <f> | --body -)
               [--to <a,b>] [--cc <a,b>] [--bcc <a,b>] [--subject <s>] [--attach <file>]…
                    a reply (reply-all by default) to the thread's newest message, or a forward; recipients
                    and subject come from the message unless given
  draft create --to <a,b> --subject <s> (--body-file <f> | --body -) [--cc …] [--bcc …] [--attach <file>]…
                    a new email
  draft update <draftId> [--body-file <f> | --body -] [--to …] [--cc …] [--bcc …] [--subject …]
               [--attach <file>]… [--rev <n>]   (--rev: refuse with exit 5 if someone saved since)
  draft show <draftId> | --thread <id>  [--json]      (--thread: the thread's newest draft)
  draft list [--thread <id>] [--json]       newest first; agent drafts the user changed say "the user edited"
  draft versions <draftId> [--json]          the kept versions, newest first (each create/update is one)
  draft version <draftId> <n> [--json]       one version's recipients, subject and text
  draft rollback <draftId> <n>               the draft goes back to v<n>; the text before is kept as a version
  draft status <draftId>        draft · send-requested · sending · sent <gmail message id> · deleted, then who
                                changed it and how the last send request ended (e.g. "· taken back … to edit")
  draft delete <draftId>
  send <draftId> [--timeout <seconds>] [--no-wait]
                    asks the app to send: the app comes forward with the whole email for review; only the
                    user's ↩ sends. Waits for the answer (default 600 s) and prints sent <id>, declined
                    (exit 6) or waiting (exit 7, still on screen). If the user takes it back to edit, it says
                    "returned for editing" and keeps waiting: sent <id> with what the user changed, deleted,
                    or "still a draft" (exit 7) when time runs out
      draft options: --by <who> (default "agent"; shown in the app and recorded in events.jsonl)

"""

/// Every value of a repeatable option (`--attach a --attach b`).
func allValues(_ key: String, in words: [String]) -> [String] {
    var out: [String] = []
    var i = 0
    while i < words.count {
        if words[i] == "--" + key, i + 1 < words.count { out.append(words[i + 1]); i += 2; continue }
        i += 1
    }
    return out
}

func readBody(_ opts: [String: String]) -> String? {
    if let f = opts["body-file"] {
        guard let s = try? String(contentsOfFile: (f as NSString).expandingTildeInPath, encoding: .utf8) else {
            fail("mossmail: cannot read \(f)", .notFound)
        }
        return s
    }
    if opts["body"] == "-" {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        return String(decoding: data, as: UTF8.self)
    }
    if let b = opts["body"] { return b }
    return nil
}

func addresses(_ s: String?) -> [String]? {
    s.map { EmailAddress.parseList($0).map(\.headerValue) }
}

func draftJSON(_ r: DraftRecord, body: String?, store: DraftStore) -> [String: Any] {
    var o: [String: Any] = ["draftId": r.draftId, "kind": r.kind.rawValue, "mode": r.modeLabel, "from": r.from, "to": r.to,
                            "cc": r.cc, "bcc": r.bcc, "subject": r.subject, "rev": r.rev, "status": r.status.rawValue,
                            "createdBy": r.createdBy, "lastEditedBy": r.lastEditedBy,
                            "byAgent": r.byAgent, "youEdited": r.youEdited,
                            "attachments": r.attachments.map { ($0 as NSString).lastPathComponent },
                            "updatedAt": ISO8601DateFormatter().string(from: r.updatedAt)]
    if let v = store.latestVersion(r.draftId) { o["latestVersion"] = v.n }
    if let t = r.threadId { o["threadId"] = t }
    if let q = r.quotedMessageId { o["quotedMessageId"] = q }
    if let d = r.declined { o["declined"] = d }
    if let at = r.declinedAt { o["declinedAt"] = ISO8601DateFormatter().string(from: at) }
    if let body { o["body"] = body }
    return o
}

func printDraft(_ r: DraftRecord, body: String, store: DraftStore, json: Bool) {
    if json { printJSON(draftJSON(r, body: body, store: store)); return }
    let v = store.latestVersion(r.draftId).map { " · v\($0.n)" } ?? ""
    print("draft \(r.draftId) · \(r.modeLabel) · rev \(r.rev)\(v) · \(r.status.rawValue) · \(tagLine(r))")
    switch r.declined {
    case "edit": print("NOTE: the user took this back from the send review\(r.declinedAt.map { " at " + SendReport.clock($0) } ?? "") to edit it. It has not been sent.")
    case "no": print("NOTE: the user declined sending this\(r.declinedAt.map { " at " + SendReport.clock($0) } ?? ""). It has not been sent.")
    default: break
    }
    print("Last saved: \(SendReport.clock(r.updatedAt)) by \(r.lastEditedBy)")
    if r.youEdited {
        print("NOTE: the user edited this draft in MOSS Mail after \(r.createdBy)'s last change. Their text below is current;")
        print("      keep their edits unless they ask otherwise (mossmail draft versions \(r.draftId) shows what changed).")
    }
    print("From: \(r.from)")
    print("To: \(r.to.joined(separator: ", "))")
    if !r.cc.isEmpty { print("Cc: \(r.cc.joined(separator: ", "))") }
    if !r.bcc.isEmpty { print("Bcc: \(r.bcc.joined(separator: ", "))") }
    print("Subject: \(r.subject)")
    if let t = r.threadId { print("Thread: \(t)") }
    if !r.attachments.isEmpty { print("Attachments: " + r.attachments.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")) }
    print("")
    print(body)
}

/// `made by claude · the user edited`, `yours`, `yours · claude edited`.
func tagLine(_ r: DraftRecord) -> String {
    if r.youEdited { return "made by \(r.createdBy) · the user edited" }
    if r.byAgent { return "made by \(r.createdBy)" }
    if r.agentEdited { return "the user's · \(r.lastEditedBy) edited" }
    return "the user's"
}

func versionJSON(_ v: DraftVersion, body: Bool) -> [String: Any] {
    var o: [String: Any] = ["n": v.n, "kind": v.kind.rawValue, "by": v.by, "at": ISO8601DateFormatter().string(from: v.at),
                            "to": v.to, "cc": v.cc, "bcc": v.bcc, "subject": v.subject, "words": v.words,
                            "attachments": v.attachments.map { ($0 as NSString).lastPathComponent }]
    if let r = v.rollbackOf { o["rollbackOf"] = r }
    if body { o["body"] = v.body } else { o["firstLine"] = v.firstLine }
    return o
}

func runDraft(_ words: [String]) {
    requireFolder()
    let (pos, opts, flags) = parseOptions(words)
    let account = resolveAccount(opts, pos)
    let store = DraftStore(folder: folder, accountId: account)
    let mail = MailStore(folder: folder, accountId: account)
    let by = opts["by"] ?? "agent"
    let json = flags.contains("json")
    let keep = AppSettings.load().keepVersions
    switch pos.first {
    case "create":
        guard let me = mail.loadAccount()?.email else { fail("mossmail: the account has not signed in yet", .notFound) }
        guard let body = readBody(opts) else { fail("mossmail draft create: give --body-file <f> or --body -", .usage) }
        var record: DraftRecord
        if let tid = opts["thread"] {
            guard let thread = mail.loadThread(tid) else { fail("mossmail: thread \(tid) is not stored (mossmail search --gmail finds and downloads it)", .notFound) }
            let messages = mail.loadMessages(of: thread).filter { !$0.isDraft }.sorted { $0.date < $1.date }
            let target = opts["message"].flatMap { id in messages.first { $0.id == id } } ?? messages.last
            guard let m = target else { fail("mossmail: no message in thread \(tid)", .notFound) }
            record = flags.contains("forward") ? ReplyBuilder.forward(m, me: me, createdBy: by)
                : ReplyBuilder.reply(to: m, all: !flags.contains("reply"), me: me, createdBy: by)
        } else {
            guard opts["to"] != nil else { fail("mossmail draft create: a new email needs --to (or --thread for a reply)", .usage) }
            record = DraftRecord(kind: .new, from: me, createdBy: by)
        }
        if let v = addresses(opts["to"]) { record.to = v }
        if let v = addresses(opts["cc"]) { record.cc = v }
        if let v = addresses(opts["bcc"]) { record.bcc = v }
        if let s = opts["subject"] { record.subject = s }
        do {
            try store.create(record, body: body)
            for f in allValues("attach", in: words) {
                let rel = try store.attach(record.draftId, file: URL(fileURLWithPath: (f as NSString).expandingTildeInPath))
                record.attachments.append(rel)
            }
            if !record.attachments.isEmpty { record = try store.save(record, body: nil, by: by) }
            try store.settle(record.draftId, keep: keep)
        } catch { fail("mossmail draft create: \(error)", .conflict) }
        AppSignal.post()
        if json { printJSON(draftJSON(record, body: nil, store: store)) } else { print("created \(record.draftId) · \(record.modeLabel) · rev \(record.rev)") }

    case "update":
        guard pos.count > 1, var r = store.load(pos[1]) else { fail("mossmail: draft not found: \(pos.dropFirst().first ?? "")", .notFound) }
        if let want = opts["rev"].flatMap(Int.init), want != r.rev {
            fail("mossmail: draft \(r.draftId) is at rev \(r.rev) (someone saved since rev \(want)) · read it again with draft show", .conflict)
        }
        if r.status != .draft { fail("mossmail: draft \(r.draftId) is \(r.status.rawValue); it can't change now", .conflict) }
        // What is there now (the user's edits, if any) is kept as a version first; this edit is the next one.
        try? store.settle(r.draftId, keep: keep)
        if let v = addresses(opts["to"]) { r.to = v }
        if let v = addresses(opts["cc"]) { r.cc = v }
        if let v = addresses(opts["bcc"]) { r.bcc = v }
        if let s = opts["subject"] { r.subject = s }
        do {
            for f in allValues("attach", in: words) {
                r.attachments.append(try store.attach(r.draftId, file: URL(fileURLWithPath: (f as NSString).expandingTildeInPath)))
            }
            r = try store.save(r, body: readBody(opts), by: by)
            try store.settle(r.draftId, keep: keep)
        } catch { fail("mossmail draft update: \(error)", .conflict) }
        AppSignal.post()
        print("updated \(r.draftId) · rev \(r.rev)" + (store.latestVersion(r.draftId).map { " · v\($0.n)" } ?? ""))

    case "show":
        let r = opts["thread"].flatMap(store.draft(forThread:)) ?? (pos.count > 1 ? store.load(pos[1]) : nil)
        guard let r else { fail("mossmail: draft not found", .notFound) }
        printDraft(r, body: store.body(r.draftId), store: store, json: json)

    case "list":
        let all = opts["thread"].map { store.drafts(forThread: $0) } ?? store.list()
        if json { printJSON(["drafts": all.map { draftJSON($0, body: nil, store: store) }]); return }
        if all.isEmpty { print("no drafts") }
        for r in all {
            print("\(r.draftId)  \(r.status.rawValue.padding(toLength: 14, withPad: " ", startingAt: 0))  \(r.modeLabel.padding(toLength: 10, withPad: " ", startingAt: 0))  \(r.subject)  [\(tagLine(r))]")
        }

    case "versions":
        guard pos.count > 1, let r = store.load(pos[1]) else { fail("mossmail: draft not found: \(pos.dropFirst().first ?? "")", .notFound) }
        let vs = store.versions(r.draftId)
        if json { printJSON(["draftId": r.draftId, "keep": keep, "versions": vs.map { versionJSON($0, body: false) }]); return }
        if vs.isEmpty { print("no versions yet") }
        let now = store.latestVersion(r.draftId)?.matches(r, body: store.body(r.draftId)) == true
        if !now { print("now   (not settled yet: the user is editing it)  by \(r.lastEditedBy)") }
        let f = ISO8601DateFormatter()
        for v in vs {
            let what = v.kind == .rollback ? "rollback to v\(v.rollbackOf ?? 0)" : "edit"
            print("v\(v.n)".padding(toLength: 6, withPad: " ", startingAt: 0) + "\(f.string(from: v.at))  by \(v.by.padding(toLength: 8, withPad: " ", startingAt: 0))  \(what.padding(toLength: 16, withPad: " ", startingAt: 0))  \(v.words) words  \(v.firstLine.prefix(60))")
        }
        print("(the newest \(keep) are kept; sending or deleting the draft removes them all)")

    case "version":
        guard pos.count > 2, store.load(pos[1]) != nil, let n = Int(pos[2].trimmingCharacters(in: CharacterSet(charactersIn: "v"))) else {
            fail("usage: mossmail draft version <draftId> <n>", .usage)
        }
        guard let v = store.version(pos[1], n) else { fail("mossmail: v\(n) is not kept", .notFound) }
        if json { printJSON(versionJSON(v, body: true)); return }
        print("v\(v.n) · \(v.kind == .rollback ? "rollback to v\(v.rollbackOf ?? 0)" : "edit") · by \(v.by) · \(ISO8601DateFormatter().string(from: v.at))")
        print("To: \(v.to.joined(separator: ", "))")
        if !v.cc.isEmpty { print("Cc: \(v.cc.joined(separator: ", "))") }
        if !v.bcc.isEmpty { print("Bcc: \(v.bcc.joined(separator: ", "))") }
        print("Subject: \(v.subject)")
        print("")
        print(v.body)

    case "rollback":
        guard pos.count > 2, let n = Int(pos[2].trimmingCharacters(in: CharacterSet(charactersIn: "v"))) else {
            fail("usage: mossmail draft rollback <draftId> <n>", .usage)
        }
        do {
            let (r, v) = try store.rollback(pos[1], to: n, by: by, keep: keep)
            AppSignal.post()
            print("rolled back \(r.draftId) to v\(n) · now v\(v.n) · rev \(r.rev)")
        } catch { fail("mossmail draft rollback: \(error)", .conflict) }

    case "status":
        guard pos.count > 1 else { fail(draftUsage, .usage) }
        let state = draftState(pos[1], store: store)
        switch state {
        case .sent: print(state.text + (store.sentRecord(pos[1]).map(SendReport.sentDetail) ?? ""))
        case .deleted: print(state.text)
        default: print(state.text + (store.load(pos[1]).map(SendReport.statusDetail) ?? ""))
        }

    case "delete":
        guard pos.count > 1, store.load(pos[1]) != nil else { fail("mossmail: draft not found", .notFound) }
        do { try store.delete(pos[1], by: by) } catch { fail("mossmail draft delete: \(error)", .conflict) }
        AppSignal.post()
        print("deleted \(pos[1])")

    default:
        fail("usage:\n" + draftUsage, .usage)
    }
}

enum DraftState: Equatable {
    case draft, requested, sending, sent(String), deleted
    var text: String {
        switch self {
        case .draft: return "draft"
        case .requested: return "send-requested"
        case .sending: return "sending"
        case .sent(let id): return "sent \(id)"
        case .deleted: return "deleted"
        }
    }
}

func draftState(_ id: String, store: DraftStore) -> DraftState {
    if let s = store.sentRecord(id) { return .sent(s.gmailMessageId) }
    guard let r = store.load(id) else { return .deleted }
    switch r.status {
    case .draft: return .draft
    case .sendRequested: return .requested
    case .sending, .sendInterrupted: return .sending
    }
}

func runSend(_ words: [String]) {
    requireFolder()
    let (pos, opts, flags) = parseOptions(words)
    guard let id = pos.first else { fail("usage: mossmail send <draftId> [--timeout <seconds>] [--no-wait]", .usage) }
    let account = resolveAccount(opts, pos)
    var store = DraftStore(folder: folder, accountId: account)
    guard let r = store.load(id) else {
        if let s = store.sentRecord(id) { print("sent \(s.gmailMessageId)"); exit(Exit.ok.rawValue) }
        fail("mossmail: draft not found: \(id)", .notFound)
    }
    guard r.recipientCount > 0 else { fail("mossmail: draft \(id) has no recipients", .usage) }
    if r.status == .draft {
        do { try store.setStatus(id, .sendRequested, requestedBy: opts["by"] ?? "agent") }
        catch { fail("mossmail send: \(error)", .conflict) }
    }
    AppSignal.post()
    if !flags.contains("no-open") {
        // Brings the app forward (or starts it; at launch it finds the request).
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        p.arguments = ["-b", AppSignal.bundleId]
        try? p.run()
        p.waitUntilExit()
    }
    if flags.contains("no-wait") { print("send-requested"); exit(Exit.ok.rawValue) }
    let timeout = opts["timeout"].flatMap(Double.init) ?? 600
    let start = Date()
    // The email as the agent asked to send it, and as last read: what the user changed is reported against it.
    let asked = store.load(id) ?? r
    let askedBody = store.body(id)
    var last: DraftRecord? = asked
    var lastBody: String? = askedBody
    var editing = false
    print("waiting for the user to review the email in MOSS Mail…")
    while Date().timeIntervalSince(start) < timeout {
        var state = draftState(id, store: store)
        if state == .deleted, let moved = accounts().first(where: { DraftStore(folder: folder, accountId: $0.id).has(id) }) {
            // The user picked another account for it.
            store = DraftStore(folder: folder, accountId: moved.id)
            state = draftState(id, store: store)
            print("the user changed the account: it goes out from \(moved.title) (\(moved.email))")
        }
        if case .sent = state {} else if case .deleted = state {} else { last = store.load(id); lastBody = last.map { store.body($0.draftId) } }
        switch state {
        case .sent(let gid):
            guard let s = store.sentRecord(id) else { print("sent \(gid)"); exit(Exit.ok.rawValue) }
            for line in SendReport.sent(s, asked: asked, askedBody: askedBody, lastBody: lastBody) { print(line) }
            exit(Exit.ok.rawValue)
        case .deleted:
            print(editing ? "deleted · the user deleted it after taking it back to edit" : "deleted")
            exit(Exit.notFound.rawValue)
        case .draft:
            // `esc` on the review is a no; `e` takes it back to edit, and the user may still send it.
            guard last?.declined == "edit" else { print("declined"); exit(6) }
            if !editing {
                editing = true
                let left = Int(timeout - Date().timeIntervalSince(start))
                print("returned for editing · the user is changing it in MOSS Mail; waiting up to \(left) s more for them to send it")
            }
            Thread.sleep(forTimeInterval: 1)
        case .requested, .sending: Thread.sleep(forTimeInterval: 1)
        }
    }
    if editing {
        for line in SendReport.stillEditing(store.load(id), asked: asked, askedBody: askedBody, body: store.load(id).map { store.body($0.draftId) }) { print(line) }
        exit(7)
    }
    print("waiting (the review is still in MOSS Mail · mossmail draft status \(id))")
    exit(7)
}
