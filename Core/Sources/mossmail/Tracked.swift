import Foundation
import MossMailCore

// Tracked threads for MOSS and other agents (DESIGN.md §37): the list with status, summary and messages from the
// local copy; fetching now and changing tracking through the running app.

let trackedUsage = """
  threads --tracked [--finished] [--messages] [--text] [--json]
                                      tracked threads with status and summary; --finished adds
                                      Done / Cancelled ones; --messages lists every message (--text with bodies)
  fetch [--wait <s>]                  ask the app to fetch from Gmail now and wait for it (default 90 s)
  track <thread-id>                   track a thread; the app downloads it first if needed
  untrack <thread-id>                 stop tracking (removes the tracking, done or cancelled label)
  mark <thread-id> done|cancelled|auto
                                      finish a tracked thread (it gets the done or cancelled label) or reopen it

"""

func messageJSON(_ m: StoredMessage, me: String, text: Bool) -> [String: Any] {
    let mine = m.isSent || m.from?.email.lowercased() == me.lowercased()
    var o: [String: Any] = ["messageId": m.id, "date": ISO8601DateFormatter().string(from: m.date), "from": address(m.from),
                            "to": m.to.map { address($0) }, "cc": m.cc.map { address($0) }, "fromMe": mine,
                            "unread": m.isUnread, "snippet": m.snippet, "attachments": m.attachments.map(\.filename)]
    if text { o["text"] = messageText(m) }
    return o
}

func runThreads(_ words: [String]) {
    requireFolder()
    let (_, opts, flags) = parseOptions(words)
    let account = resolveAccount(opts)
    let store = MailStore(folder: folder, accountId: account)
    guard let record = store.loadAccount() else { fail("mossmail: the account has not signed in yet", .notFound) }
    guard flags.contains("tracked") else { fail("usage: mossmail threads --tracked [--finished] [--messages] [--json]", .usage) }
    let rows: [ThreadRow]
    do {
        rows = try openIndex().list(account: account, mailbox: .moss, mossLabel: record.mossLabelId,
                                    finishedLabels: flags.contains("finished") ? record.finishedLabelIds : [], limit: 2000)
    } catch { fail("mossmail: \(error)", .conflict) }
    let window = settings.replyWindow
    let iso = ISO8601DateFormatter()
    var out: [[String: Any]] = []
    for r in rows {
        guard let thread = store.loadThread(r.id) else { continue }
        let messages = store.loadMessages(of: thread).filter { !$0.isDraft }.sorted { $0.date < $1.date }
        let rec = store.loadTracking(r.id)
        let state = TrackingRules.state(facts: TrackingFacts(messages: messages, me: record.email), unread: thread.unread,
                                        record: rec, window: window)
        let finished = record.finishedStatus(thread.labelIds)
        var o: [String: Any] = ["threadId": r.id, "subject": thread.subject, "messages": messages.count,
                                "lastDate": iso.string(from: thread.lastDate), "lastFrom": address(thread.lastFrom),
                                "unread": thread.unread,
                                "status": (finished ?? state.status).rawValue, "setByHand": state.setByHand || finished != nil]
        if let f = state.followUpAt { o["followUpAt"] = iso.string(from: f) }
        if let d = state.deferredUntil { o["deferredUntil"] = iso.string(from: d) }
        if let s = store.loadSummary(r.id) {
            o["summary"] = ["headline": s.headline, "full": s.full, "coversMessageId": s.coversMessageId,
                            "current": s.coversMessageId == messages.last?.id]
        }
        if flags.contains("messages") {
            o["messageList"] = messages.map { messageJSON($0, me: record.email, text: flags.contains("text")) }
        }
        out.append(o)
    }
    let sync = store.loadSync()
    if flags.contains("json") {
        var top: [String: Any] = ["source": "local", "count": out.count, "threads": out]
        if let at = sync.lastSuccessAt { top["lastFetchAt"] = iso.string(from: at) }
        printJSON(top)
        return
    }
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd HH:mm"
    for o in out {
        let last = (o["lastDate"] as? String).flatMap { iso.date(from: $0) }.map { df.string(from: $0) } ?? ""
        print("\(o["threadId"]!)  \(o["status"]!)  \(last)  \(o["subject"]!)  (\(o["messages"]!))")
    }
    if let at = sync.lastSuccessAt { print("local copy fetched \(df.string(from: at))") }
}

/// fetch / track / untrack / status: through the running app (exit 8 when it is not running).
func runAppOp(_ op: String, _ words: [String]) {
    requireFolder()
    let (pos, opts, _) = parseOptions(words)
    let account = resolveAccount(opts, pos)
    let by = opts["by"] ?? ProcessInfo.processInfo.environment["MOSSMAIL_BY"] ?? "agent"
    var req: [String: Any] = ["op": op == "mark" ? "status" : op, "by": by, "account": account]
    var timeout: TimeInterval = 120
    switch op {
    case "fetch":
        let wait = Double(opts["wait"] ?? "") ?? 90
        req["wait"] = wait
        timeout = wait + 30
    case "mark":
        guard pos.count >= 2, ["done", "cancelled", "auto"].contains(pos[1]) else {
            fail("usage: mossmail mark <thread-id> done|cancelled|auto", .usage)
        }
        req["threadId"] = pos[0]
        req["status"] = pos[1]
    default:
        guard let id = pos.first else { fail("usage: mossmail \(op) <thread-id>", .usage) }
        req["threadId"] = id
    }
    let answer = relay(req, timeout: timeout)
    if (answer["ok"] as? Bool) == true {
        print(answer["message"] as? String ?? "ok")
        exit(Exit.ok.rawValue)
    }
    let message = answer["error"] as? String ?? "failed"
    fail("mossmail: \(message)", answer["outcome"] as? String == "notFound" ? .notFound : .conflict)
}

let attachmentsUsage = """
  attachments <thread-id> [--message <id>] [--out <dir>] [--json]
                                      the thread's attachments as files: already saved ones from the data
                                      folder, the rest downloaded by the app; --out copies them there
  writing                             the user's own writing notes for emails (signature, tone), if any

"""

/// `mossmail attachments`: saved files straight from the data folder; missing ones through the app.
func runAttachments(_ words: [String]) {
    requireFolder()
    let (pos, opts, flags) = parseOptions(words)
    guard let id = pos.first else { fail("usage: mossmail attachments <thread-id> [--message <id>] [--out <dir>]", .usage) }
    let account = resolveAccount(opts, pos)
    let store = MailStore(folder: folder, accountId: account)
    guard let thread = store.loadThread(id) else { fail("mossmail: thread \(id) is not in the local copy", .notFound) }
    let messages = store.loadMessages(of: thread).filter { !$0.isDraft && (opts["message"] == nil || $0.id == opts["message"]) }
    var files: [[String: String]] = []
    var missing = false
    for m in messages {
        for a in m.attachments {
            let path = store.attachmentPath(id, m.id, a)
            if FileManager.default.fileExists(atPath: path) {
                files.append(["messageId": m.id, "filename": a.filename, "path": path])
            } else { missing = true }
        }
    }
    if missing {
        var req: [String: Any] = ["op": "attachments", "threadId": id, "account": account,
                                  "by": opts["by"] ?? ProcessInfo.processInfo.environment["MOSSMAIL_BY"] ?? "agent"]
        if let m = opts["message"] { req["messageId"] = m }
        let answer = relay(req, timeout: 300)
        guard (answer["ok"] as? Bool) == true, let got = answer["files"] as? [[String: String]] else {
            fail("mossmail: \(answer["error"] as? String ?? "download failed")", .conflict)
        }
        files = got
    }
    if let out = opts["out"].map({ ($0 as NSString).expandingTildeInPath }) {
        try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)
        files = files.map { f in
            var name = f["filename"]!.replacingOccurrences(of: "/", with: "_")
            var dest = out + "/" + name
            var n = 2
            while FileManager.default.fileExists(atPath: dest) {
                name = "\(n)-" + f["filename"]!.replacingOccurrences(of: "/", with: "_"); dest = out + "/" + name; n += 1
            }
            try? FileManager.default.copyItem(atPath: f["path"]!, toPath: dest)
            var g = f; g["path"] = dest; return g
        }
    }
    if flags.contains("json") { printJSON(["threadId": id, "files": files]); return }
    if files.isEmpty { print("no attachments") }
    for f in files { print("\(f["path"]!)") }
}

/// `mossmail writing`: `<data>/writing.md`, the user's own notes for emails agents write.
func runWriting() {
    requireFolder()
    let path = folder.path + "/writing.md"
    guard let text = try? String(contentsOfFile: path, encoding: .utf8), !text.isEmpty else {
        print("(no writing notes; the user can keep them in \(path))"); return
    }
    print(text, terminator: text.hasSuffix("\n") ? "" : "\n")
}

let contactsUsage = """
  contacts <name or address> [--max N] [--json]
                                      people in the local copy matching every word (name word starts, or any
                                      part of the address), best first: how often the user wrote to them,
                                      they wrote, last email

"""

/// `mossmail contacts`: for "add Andrew to the Cc".
func runContacts(_ words: [String]) {
    requireFolder()
    let (pos, opts, flags) = parseOptions(words)
    let account = resolveAccount(opts, pos)
    let store = MailStore(folder: folder, accountId: account)
    guard let record = store.loadAccount() else { fail("mossmail: the account has not signed in yet", .notFound) }
    var all: [(thread: String, message: StoredMessage)] = []
    for id in store.allThreadIds() {
        guard let t = store.loadThread(id) else { continue }
        for m in store.loadMessages(of: t) { all.append((id, m)) }
    }
    let found = ContactBook.search(ContactBook.build(messages: all, me: record.email), query: pos.joined(separator: " "))
    let shown = Array(found.prefix(Int(opts["max"] ?? "") ?? 10))
    let iso = ISO8601DateFormatter()
    if flags.contains("json") {
        printJSON(["query": pos.joined(separator: " "), "count": found.count, "contacts": shown.map { c in
            ["email": c.email, "name": c.name, "address": c.name.isEmpty ? c.email : "\(c.name) <\(c.email)>",
             "sentTo": c.sentTo, "received": c.received, "threads": c.threads, "lastDate": iso.string(from: c.lastDate)] as [String: Any]
        }])
        return
    }
    if shown.isEmpty { print("no contact matches"); exit(Exit.notFound.rawValue) }
    let df = DateFormatter(); df.dateFormat = "yyyy-MM-dd"
    for c in shown {
        print("\(c.name.isEmpty ? c.email : "\(c.name) <\(c.email)>")  · you wrote \(c.sentTo) · they wrote \(c.received) · last \(df.string(from: c.lastDate))")
    }
    if found.count > shown.count { print("… \(found.count - shown.count) more (--max)") }
}

let signaturesUsage = """
  signatures [--json]                 the account's signatures (name, text, which is the default), when the user
                                      shares them with agents (Settings → Accounts → Signatures); exit 4 when not shared

"""

/// `mossmail signatures`: for the Gmail skill to sign emails the way the user does.
func runSignatures(_ words: [String]) {
    requireFolder()
    let (_, opts, flags) = parseOptions(words)
    let account = resolveAccount(opts)
    let store = MailStore(folder: folder, accountId: account)
    let s = store.loadSignatures()
    guard s.shareWithAgents else {
        if flags.contains("json") { printJSON(["shared": false, "signatures": []]) }
        else { print("the user does not share signatures with agents (MOSS Mail → Settings → Accounts → Signatures)") }
        exit(Exit.notFound.rawValue)
    }
    let def = s.defaultSignature?.id
    if flags.contains("json") {
        printJSON(["shared": true, "defaultId": def ?? NSNull(),
                   "signatures": s.signatures.map { ["id": $0.id, "name": $0.name, "text": $0.text, "default": $0.id == def] as [String: Any] }])
        return
    }
    if s.signatures.isEmpty { print("no signatures set (MOSS Mail → Settings → Accounts → Signatures)"); return }
    for sig in s.signatures {
        print("── \(sig.name)\(sig.id == def ? "  (default)" : "")  [\(sig.id)]")
        print(sig.text)
        print("")
    }
}
