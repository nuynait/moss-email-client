import Foundation
import MossMailCore

// The local copy (DESIGN.md §37): what the app has already downloaded, read straight from the data folder. Free,
// instant, and works without the app running. Agents look here first and go to Google only when this misses.

let localUsage = """
  search <query> [--max N] [--json]   search the local copy (from: to: subject: label: has:attachment before: after:)
  thread <thread-id> [--json]         a stored thread with every message's text
  local <thread-id> [<thread-id>…]    which of these Gmail thread ids are in the local copy (JSON)

"""

func openIndex() -> MailIndex {
    do { return try MailIndex(path: folder.path + "/" + MailIndex.fileName) }
    catch { fail("mossmail: the local index could not be opened: \(error)", .dataFolderMissing) }
}

func labelNames(_ account: AccountRecord?) -> [String: String] {
    guard let a = account else { return [:] }
    var map: [String: String] = [:]
    if let id = a.mossLabelId { map[a.mossLabelName.lowercased()] = id }
    if let id = a.doneLabelId { map[a.doneName.lowercased()] = id }
    if let id = a.cancelledLabelId { map[a.cancelledName.lowercased()] = id }
    return map
}

func address(_ a: EmailAddress?) -> String {
    guard let a else { return "" }
    return a.name.map { "\($0) <\(a.email)>" } ?? a.email
}

func rowJSON(_ r: ThreadRow, account: AccountRecord?) -> [String: Any] {
    ["threadId": r.id, "subject": r.subject, "snippet": r.snippet, "lastFrom": r.lastFrom, "lastFromEmail": r.lastFromEmail,
     "lastDate": ISO8601DateFormatter().string(from: r.lastDate), "messages": r.messageCount, "unread": r.unread,
     "hasAttachment": r.hasAttachment, "tracked": account?.isTracked(r.labelIds) ?? false, "local": true]
}

func messageText(_ m: StoredMessage) -> String {
    if let t = m.textBody, !t.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return t }
    if let h = m.htmlBody { return MessageParser.plainText(fromHTML: h) }
    return m.snippet
}

func runSearch(_ words: [String]) {
    requireFolder()
    let (pos, opts, flags) = parseOptions(words)
    let account = resolveAccount(opts, pos)
    let query = pos.joined(separator: " ")
    guard !query.isEmpty else { fail("usage: mossmail search <query> [--max N] [--json]", .usage) }
    let record = MailStore(folder: folder, accountId: account).loadAccount()
    let max = Int(opts["max"] ?? "") ?? 25
    let rows: [ThreadRow]
    do { rows = try openIndex().search(account: account, query: query, labelIds: labelNames(record), limit: max) }
    catch { fail("mossmail: search failed: \(error)", .conflict) }
    if flags.contains("json") {
        printJSON(["query": query, "source": "local", "count": rows.count, "threads": rows.map { rowJSON($0, account: record) }])
        return
    }
    if rows.isEmpty { print("nothing in the local copy for: \(query)"); return }
    let df = DateFormatter()
    df.dateFormat = "yyyy-MM-dd"
    for r in rows {
        print("\(r.id)  \(df.string(from: r.lastDate))  \(r.lastFrom)  ·  \(r.subject)  (\(r.messageCount))")
    }
}

func runThread(_ words: [String]) {
    requireFolder()
    let (pos, opts, flags) = parseOptions(words)
    let account = resolveAccount(opts, pos)
    guard let id = pos.first else { fail("usage: mossmail thread <thread-id> [--json]", .usage) }
    let store = MailStore(folder: folder, accountId: account)
    guard let thread = store.loadThread(id) else {
        fail("mossmail: thread \(id) is not in the local copy (mossmail gmail thread \(id) reads it from Google)", .notFound)
    }
    let record = store.loadAccount()
    let messages = store.loadMessages(of: thread).filter { !$0.isDraft }.sorted { $0.date < $1.date }
    let iso = ISO8601DateFormatter()
    if flags.contains("json") {
        printJSON(["threadId": thread.id, "subject": thread.subject, "source": "local",
                   "tracked": record?.isTracked(thread.labelIds) ?? false,
                   "messages": messages.map { m in
                       ["messageId": m.id, "date": iso.string(from: m.date), "from": address(m.from),
                        "to": m.to.map { address($0) }, "cc": m.cc.map { address($0) }, "subject": m.subject,
                        "text": messageText(m), "attachments": m.attachments.map(\.filename)] as [String: Any]
                   }])
        return
    }
    print("\(thread.subject)  ·  \(thread.id)  ·  \(messages.count) messages")
    for m in messages {
        print("\n── \(iso.string(from: m.date)) · \(address(m.from))")
        if !m.to.isEmpty { print("To: " + m.to.map { address($0) }.joined(separator: ", ")) }
        if !m.cc.isEmpty { print("Cc: " + m.cc.map { address($0) }.joined(separator: ", ")) }
        if !m.attachments.isEmpty { print("Attachments: " + m.attachments.map(\.filename).joined(separator: ", ")) }
        print("")
        print(messageText(m))
    }
}

func runLocalCheck(_ words: [String]) {
    requireFolder()
    let (pos, opts, _) = parseOptions(words)
    let account = resolveAccount(opts, pos)
    let index = openIndex()
    printJSON(["local": pos.filter { index.contains(account: account, threadId: $0) },
               "missing": pos.filter { !index.contains(account: account, threadId: $0) }])
}
