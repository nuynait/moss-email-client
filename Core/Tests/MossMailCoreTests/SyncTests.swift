import XCTest
@testable import MossMailCore

/// An in-memory Gmail: threads of messages with labels, a history log, and call counting.
final class FakeGmail: GmailAPI, @unchecked Sendable {
    private let lock = NSLock()
    var messages: [String: Gmail.Message] = [:]          // id → message
    var history: [Gmail.History] = []
    var historyId = 100
    var labelList: [Gmail.Label] = [Gmail.Label(id: "INBOX", name: "INBOX", type: "system")]
    var calls: [String] = []
    var historyTooOld = false
    var modifies: [(String, [String], [String])] = []
    var filterList: [Gmail.Filter] = []

    /// Whether a message is found by a search: `-(…)`, `(…)` and `{(…) (…)}` around `from:(address)`, and `-in:inbox`.
    static func found(_ m: Gmail.Message, by q: String) -> Bool {
        let p = MessageParser.parse(m)
        func froms(_ pattern: String) -> [String] {
            let re = try! NSRegularExpression(pattern: pattern)
            return re.matches(in: q, range: NSRange(q.startIndex..., in: q)).map { String(q[Range($0.range(at: 1), in: q)!]) }
        }
        let from = p.from?.email ?? ""
        if froms("-\\(from:\\(([^)]*)\\)\\)").contains(where: from.contains) { return false }
        if q.contains("-in:inbox"), (m.labelIds ?? []).contains("INBOX") { return false }
        if let id = q.split(separator: " ").first(where: { $0.hasPrefix("rfc822msgid:") }), p.messageIdHeader != "<\(id.dropFirst(12))>" { return false }
        if q.contains("Weekly"), !p.subject.contains("Weekly") { return false }
        let wanted = froms("(?<!-)\\(from:\\(([^)]*)\\)")
        return wanted.isEmpty || wanted.contains(where: from.contains)
    }

    func locked<T>(_ f: () throws -> T) rethrows -> T { lock.lock(); defer { lock.unlock() }; return try f() }

    static func message(id: String, thread: String, from: String, subject: String, body: String = "hello",
                        labels: [String] = ["INBOX"], date: Date = Date()) -> Gmail.Message {
        let headers = [Gmail.Header(name: "From", value: from), Gmail.Header(name: "To", value: "me@example.com"),
                       Gmail.Header(name: "Subject", value: subject), Gmail.Header(name: "Message-ID", value: "<\(id)@x>")]
        let part = Gmail.Part(partId: "0", mimeType: "text/plain", filename: "", headers: headers,
                              body: Gmail.Body(attachmentId: nil, size: body.count, data: Data(body.utf8).base64URLEncodedString()),
                              parts: nil)
        return Gmail.Message(id: id, threadId: thread, labelIds: labels, snippet: body, historyId: "1",
                             internalDate: String(Int(date.timeIntervalSince1970 * 1000)), payload: part, sizeEstimate: 100, raw: nil)
    }

    func add(_ m: Gmail.Message, record: Bool = true) {
        locked {
            messages[m.id] = m
            historyId += 1
            if record { history.append(Gmail.History(id: String(historyId), messagesAdded: [.init(message: m)])) }
        }
    }

    func threadIds(matching labels: [String], query: String?) -> [String] {
        var ids: [String] = []
        for m in messages.values.sorted(by: { $0.date > $1.date }) {
            if !labels.allSatisfy({ (m.labelIds ?? []).contains($0) }) { continue }
            if let q = query, !Self.found(m, by: q) { continue }
            if !ids.contains(m.threadId) { ids.append(m.threadId) }
        }
        return ids
    }

    func profile() async throws -> Gmail.Profile {
        locked { calls.append("profile"); return Gmail.Profile(emailAddress: "me@example.com", historyId: String(historyId)) }
    }
    func labels() async throws -> [Gmail.Label] { locked { labelList } }
    func filters() async throws -> [Gmail.Filter] { locked { calls.append("filters"); return filterList } }
    func listMessages(query: String, pageToken: String?) async throws -> Gmail.MessageList {
        locked {
            calls.append("messages:\(query)")
            let found = messages.values.filter { Self.found($0, by: query) }
            return Gmail.MessageList(messages: found.map { Gmail.MessageRef(id: $0.id, threadId: $0.threadId) }, nextPageToken: nil)
        }
    }
    func createLabel(name: String) async throws -> Gmail.Label {
        locked { let l = Gmail.Label(id: "Label_9", name: name, type: "user"); labelList.append(l); return l }
    }
    func renameLabel(id: String, name: String) async throws -> Gmail.Label {
        locked {
            guard let i = labelList.firstIndex(where: { $0.id == id }) else { return Gmail.Label(id: id, name: name) }
            labelList[i].name = name
            return labelList[i]
        }
    }
    func listThreads(query: String?, labelIds: [String], pageToken: String?, maxResults: Int, priority: RateBudget.Priority) async throws -> Gmail.ThreadList {
        locked {
            calls.append("list:\(labelIds.joined(separator: ",")):\(query ?? "")")
            return Gmail.ThreadList(threads: threadIds(matching: labelIds, query: query).map { Gmail.ThreadRef(id: $0, snippet: nil, historyId: nil) },
                                    nextPageToken: nil, resultSizeEstimate: nil)
        }
    }
    func thread(id: String, format: GmailFormat, priority: RateBudget.Priority) async throws -> Gmail.Thread {
        try locked {
            calls.append("thread:\(format.rawValue):\(id)")
            let msgs = messages.values.filter { $0.threadId == id }.sorted { $0.date < $1.date }
            if msgs.isEmpty { throw GmailError.notFound }
            return Gmail.Thread(id: id, historyId: String(historyId), messages: msgs)
        }
    }
    func message(id: String, format: GmailFormat, priority: RateBudget.Priority) async throws -> Gmail.Message {
        try locked {
            calls.append("message:\(id)")
            guard let m = messages[id] else { throw GmailError.notFound }
            return m
        }
    }
    func history(startHistoryId: String, pageToken: String?) async throws -> Gmail.HistoryList {
        try locked {
            calls.append("history:\(startHistoryId)")
            if historyTooOld { throw GmailError.notFound }
            let start = Int(startHistoryId) ?? 0
            return Gmail.HistoryList(history: history.filter { (Int($0.id) ?? 0) > start }, nextPageToken: nil,
                                     historyId: String(historyId))
        }
    }
    func modifyThread(id: String, add: [String], remove: [String]) async throws {
        locked {
            modifies.append((id, add, remove))
            for (k, var m) in messages where m.threadId == id {
                var l = (m.labelIds ?? []).filter { !remove.contains($0) }
                l += add.filter { !l.contains($0) }
                m.labelIds = l
                messages[k] = m
            }
        }
    }
    func attachment(messageId: String, attachmentId: String) async throws -> Data { Data("file".utf8) }
    var sent: [Data] = []
    func send(raw: Data, threadId: String?) async throws -> Gmail.MessageRef {
        locked {
            sent.append(raw)
            return Gmail.MessageRef(id: "sent-\(sent.count)", threadId: threadId ?? "new-\(sent.count)")
        }
    }
}

final class SyncTests: XCTestCase {
    var dir: String!
    var folder: DataFolder!

    override func setUpWithError() throws {
        dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("mossmail-sync-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: false)
        folder = DataFolder(path: dir, fileSystem: FakeMounts())
        try folder.initialize(by: "test")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    func engine(_ api: FakeGmail, readOnly: Bool = false, trackSent: Bool? = nil) throws -> SyncEngine {
        var account = AccountRecord(email: "me@example.com", mossLabelId: "Label_9")
        account.trackSent = trackSent
        let index = try MailIndex(path: dir + "/" + MailIndex.fileName)
        return SyncEngine(api: api, folder: folder, account: account, index: index, readOnly: readOnly)
    }

    /// A Gmail filter that skips the inbox.
    static func filter(_ id: String, from: String? = nil, query: String? = nil, label: String? = nil) -> Gmail.Filter {
        Gmail.Filter(id: id, criteria: .init(from: from, query: query),
                     action: .init(addLabelIds: label.map { [$0] }, removeLabelIds: ["INBOX"]))
    }

    /// The data folder went away: closing the index stops every holder (the engine, search) from using the file,
    /// and a new index on the same file opens and sees the rows.
    func testClosedIndexRefusesAndReopens() throws {
        let path = dir + "/" + MailIndex.fileName
        let old = try MailIndex(path: path)
        let t = StoredThread.make(id: "t1", historyId: nil, messages: [], origin: .sync, account: "a")
        try old.upsert(account: "a", thread: t, messages: [])
        old.close()
        old.close()
        XCTAssertThrowsError(try old.remove(account: "a", threadId: "t2")) { error in
            XCTAssertEqual("\(error)", "index: closed (the data folder went away)")
        }
        XCTAssertFalse(old.contains(account: "a", threadId: "t1"))
        let fresh = try MailIndex(path: path)
        XCTAssertTrue(fresh.contains(account: "a", threadId: "t1"))
        XCTAssertTrue(MailIndex.IndexError.closed.isAccessProblem)
        XCTAssertTrue(MailIndex.IndexError.sqlite("disk I/O error", code: 3850).isAccessProblem, "SQLITE_IOERR_LOCK")
        XCTAssertTrue(MailIndex.IndexError.sqlite("unable to open database file", code: 14).isAccessProblem)
        XCTAssertFalse(MailIndex.IndexError.sqlite("database disk image is malformed", code: 11).isAccessProblem)
        XCTAssertThrowsError(try MailIndex(path: dir + "/no-such-folder/" + MailIndex.fileName)) { error in
            XCTAssertTrue((error as? MailIndex.IndexError)?.isAccessProblem == true, "\(error)")
        }
    }

    func testFirstSyncLeavesFilteredMailOut() async throws {
        let api = FakeGmail()
        api.filterList = [Self.filter("f1", from: "errors@juniper.example")]
        api.add(FakeGmail.message(id: "m1", thread: "t1", from: "Dave <dave@x.com>", subject: "Firewall"), record: false)
        api.add(FakeGmail.message(id: "m2", thread: "t2", from: "errors@juniper.example", subject: "Error", labels: []), record: false)
        api.add(FakeGmail.message(id: "m3", thread: "t3", from: "Ann <ann@x.com>", subject: "Old", labels: []), record: false)
        api.add(FakeGmail.message(id: "m4", thread: "t4", from: "errors@juniper.example", subject: "Moved to the inbox"), record: false)
        let e = try engine(api)
        try await e.fetch()
        let index = e.index
        XCTAssertTrue(index.contains(account: e.accountId, threadId: "t1"), "inbox downloads first")
        XCTAssertTrue(index.contains(account: e.accountId, threadId: "t4"), "mail in the inbox downloads, filter or not")
        XCTAssertFalse(index.contains(account: e.accountId, threadId: "t3"), "backfill not yet")
        let done = try await e.backfill(pages: 5)
        XCTAssertTrue(done)
        XCTAssertTrue(index.contains(account: e.accountId, threadId: "t3"))
        XCTAssertFalse(index.contains(account: e.accountId, threadId: "t2"), "a ticked filter's mail is not downloaded")
        XCTAssertFalse(api.calls.contains("thread:full:t2"), "excluded in the search, so it costs nothing")
        XCTAssertTrue(api.calls.contains { $0.contains("-(from:(errors@juniper.example))") })
    }

    func testIncrementalFollowsTheFilters() async throws {
        let api = FakeGmail()
        api.labelList.append(Gmail.Label(id: "L_s", name: "sentry", type: "user"))
        api.filterList = [Self.filter("f1", from: "noreply@md.getsentry.com", label: "L_s"), Self.filter("f2", from: "robot@x.com")]
        api.add(FakeGmail.message(id: "m1", thread: "t1", from: "dave@x.com", subject: "Hi"), record: false)
        let e = try engine(api)
        try await e.fetch()
        // A reply on a known thread, and two new threads that filters keep out of the inbox.
        api.add(FakeGmail.message(id: "m2", thread: "t1", from: "dave@x.com", subject: "Re: Hi"))
        api.add(FakeGmail.message(id: "ts", thread: "ts", from: "noreply@md.getsentry.com", subject: "Issue", labels: ["L_s"]))
        api.add(FakeGmail.message(id: "r1", thread: "tr", from: "robot@x.com", subject: "Beep", labels: []))
        let added = try await e.fetch()
        XCTAssertEqual(added, 1)
        XCTAssertEqual(e.store.loadThread("t1")?.messageCount, 2)
        XCTAssertNil(e.store.loadThread("ts"))
        XCTAssertNil(e.store.loadThread("tr"))
        XCTAssertEqual(api.calls.filter { $0.hasSuffix(":ts") }, [], "known by its label: no call at all")
        XCTAssertEqual(api.calls.filter { $0.hasSuffix(":tr") }, ["thread:metadata:tr"], "one header check")
        // A person writes into it (lands in the inbox): the whole thread downloads.
        api.add(FakeGmail.message(id: "s3", thread: "ts", from: "ann@x.com", subject: "Re: Issue", labels: ["INBOX"]))
        try await e.fetch()
        XCTAssertEqual(e.store.loadThread("ts")?.messageCount, 2)
        // The tick comes off: new mail downloads from then on.
        try e.filters.change(by: "test") { $0.tick("f2", false) }
        api.add(FakeGmail.message(id: "r2", thread: "tr2", from: "robot@x.com", subject: "Boop", labels: []))
        try await e.fetch()
        XCTAssertNotNil(e.store.loadThread("tr2"))
        XCTAssertNil(e.store.loadThread("tr"), "older mail stays in Gmail")
    }

    /// Words only Gmail can look for: Gmail is asked about that one message.
    func testAFilterOnlyGmailCanJudge() async throws {
        let api = FakeGmail()
        api.filterList = [Self.filter("f1", query: "Weekly list:x")]
        let e = try engine(api)
        try await e.fetch()
        api.add(FakeGmail.message(id: "w", thread: "w", from: "news@x.com", subject: "Weekly news", labels: []))
        api.add(FakeGmail.message(id: "v", thread: "v", from: "news@x.com", subject: "Other", labels: []))
        try await e.fetch()
        XCTAssertNil(e.store.loadThread("w"))
        XCTAssertNotNil(e.store.loadThread("v"))
        XCTAssertTrue(api.calls.contains("messages:rfc822msgid:w@x ((Weekly list:x))"))
    }

    func testCleaningUpAndLivePreviews() async throws {
        let api = FakeGmail()
        for (id, from, labels) in [("a", "robot@x.com", []), ("b", "robot@x.com", ["Label_9"]), ("c", "robot@x.com", ["INBOX"]),
                                   ("d", "ann@x.com", []), ("e", "robot@x.com", [])] as [(String, String, [String])] {
            api.add(FakeGmail.message(id: id, thread: id, from: from, subject: id, labels: labels), record: false)
        }
        api.add(FakeGmail.message(id: "e2", thread: "e", from: "ann@x.com", subject: "Re: e", labels: []), record: false)
        let e = try engine(api)
        try await e.fetch()
        try await e.backfill(pages: 5)
        XCTAssertEqual(e.index.threadCount(account: e.accountId), 5)
        api.filterList = [Self.filter("f1", from: "robot@x.com")]
        let set = await e.refreshFilters(now: true)
        let ids = try await e.storedMatches(of: set.active) { _, _ in }
        XCTAssertEqual(ids, ["a"], "not the tracked one, the inbox one, or the one a person wrote in")
        let removed = try await e.removeStored(ids) { _, _ in }
        XCTAssertEqual(removed, 1)
        XCTAssertNil(e.store.loadThread("a"))
        // It shows as a preview again, and nothing of it is stored.
        let start = Date().addingTimeInterval(-86400 * 30)
        let page = try await e.filteredPage(since: start, until: nil)
        XCTAssertEqual(page.reaches, start, "nothing more to ask for")
        XCTAssertEqual(page.rows.map(\.id), ["a"])
        XCTAssertEqual(page.rows.first?.origin, .filtered)
        XCTAssertFalse(e.index.contains(account: e.accountId, threadId: "a"))
        // Downloaded by hand: it stays when the filter is cleaned up again.
        try await e.download("a", origin: .search, priority: .user)
        let again = try await e.storedMatches(of: set.active) { _, _ in }
        XCTAssertEqual(again, [])
    }

    /// Settings → Account → Track sent emails on: mail sent from Gmail web or the phone is tracked.
    func testSentMailGetsMossLabel() async throws {
        let api = FakeGmail()
        let e = try engine(api, trackSent: true)
        try await e.fetch()
        api.add(FakeGmail.message(id: "o1", thread: "to", from: "me@example.com", subject: "Question", labels: ["SENT"],
                                  date: Date().addingTimeInterval(5)))
        try await e.fetch()
        XCTAssertEqual(api.modifies.first?.0, "to")
        XCTAssertEqual(api.modifies.first?.1, ["Label_9"])
        XCTAssertTrue(e.store.loadThread("to")?.has(label: "Label_9") ?? false)
        let inbox = try e.index.list(account: e.accountId, mailbox: .inbox, mossLabel: "Label_9")
        XCTAssertTrue(inbox.isEmpty, "the inbox is Gmail's inbox only")
        let tracked = try e.index.list(account: e.accountId, mailbox: .moss, mossLabel: "Label_9")
        XCTAssertEqual(tracked.map(\.id), ["to"], "a sent, tracked thread shows in the tracked tab")
    }

    /// Track sent emails off (the default): sent mail is left untracked.
    func testSentMailUntrackedByDefault() async throws {
        let api = FakeGmail()
        let e = try engine(api)
        try await e.fetch()
        api.add(FakeGmail.message(id: "o1", thread: "to", from: "me@example.com", subject: "Question", labels: ["SENT"],
                                  date: Date().addingTimeInterval(5)))
        try await e.fetch()
        XCTAssertTrue(api.modifies.isEmpty)
        XCTAssertFalse(e.store.loadThread("to")?.has(label: "Label_9") ?? true)
    }

    func testReadOnlyChangesNothingInGmail() async throws {
        let api = FakeGmail()
        let e = try engine(api, readOnly: true, trackSent: true)
        try await e.fetch()
        api.add(FakeGmail.message(id: "o1", thread: "to", from: "me@example.com", subject: "Q", labels: ["SENT"],
                                  date: Date().addingTimeInterval(5)))
        try await e.fetch()
        XCTAssertTrue(api.modifies.isEmpty)
    }

    func testArchiveRemovesInboxAndMoss() async throws {
        let api = FakeGmail()
        api.add(FakeGmail.message(id: "m1", thread: "t1", from: "dave@x.com", subject: "Hi", labels: ["INBOX", "Label_9"]), record: false)
        let e = try engine(api)
        try await e.fetch()
        try await e.changeLabels(threadId: "t1", add: [], remove: ["INBOX", "Label_9"])
        let rows = try e.index.list(account: e.accountId, mailbox: .inbox, mossLabel: "Label_9")
        XCTAssertTrue(rows.isEmpty)
        XCTAssertEqual(api.modifies.first?.2, ["INBOX", "Label_9"])
    }

    func testLocalChangeFirstThenGmail() async throws {
        let api = FakeGmail()
        api.add(FakeGmail.message(id: "m1", thread: "t1", from: "dave@x.com", subject: "Hi", labels: ["INBOX"]), record: false)
        api.add(FakeGmail.message(id: "m2", thread: "t2", from: "ann@x.com", subject: "Yo", labels: ["INBOX"]), record: false)
        let e = try engine(api)
        try await e.fetch()
        // A batch archive: both leave the inbox here before Gmail hears of either.
        try await e.changeLabelsLocally(threadId: "t1", add: [], remove: ["INBOX"])
        try await e.changeLabelsLocally(threadId: "t2", add: [], remove: ["INBOX"])
        XCTAssertTrue(try e.index.list(account: e.accountId, mailbox: .inbox, mossLabel: "Label_9").isEmpty)
        XCTAssertTrue(api.modifies.isEmpty)
        try await e.pushLabels(threadId: "t1", add: [], remove: ["INBOX"])
        try await e.pushLabels(threadId: "t2", add: [], remove: ["INBOX"])
        XCTAssertEqual(api.modifies.map(\.0).sorted(), ["t1", "t2"])
    }

    func testHistoryTooOldRelists() async throws {
        let api = FakeGmail()
        let e = try engine(api)
        try await e.fetch()
        api.historyTooOld = true
        api.add(FakeGmail.message(id: "m5", thread: "t5", from: "x@y.com", subject: "Missed"), record: false)
        try await e.fetch()
        XCTAssertTrue(e.index.contains(account: e.accountId, threadId: "t5"))
    }

    func testLocalSearch() async throws {
        let api = FakeGmail()
        api.add(FakeGmail.message(id: "m1", thread: "t1", from: "Dave Smith <dave@x.com>", subject: "Firewall rules",
                                  body: "please send the grinder manual"), record: false)
        api.add(FakeGmail.message(id: "m2", thread: "t2", from: "Ann <ann@x.com>", subject: "Lunch", body: "tacos?"), record: false)
        let e = try engine(api)
        try await e.fetch()
        let id = e.accountId
        XCTAssertEqual(try e.index.search(account: id, query: "grinder", labelIds: [:]).map(\.id), ["t1"])
        XCTAssertEqual(try e.index.search(account: id, query: "from:dave", labelIds: [:]).map(\.id), ["t1"])
        XCTAssertEqual(try e.index.search(account: id, query: "subject:lunch", labelIds: [:]).map(\.id), ["t2"])
        XCTAssertEqual(try e.index.search(account: id, query: "fire", labelIds: [:]).map(\.id), ["t1"], "prefix match while typing")
        XCTAssertEqual(try e.index.search(account: id, query: "label:inbox tacos", labelIds: [:]).map(\.id), ["t2"])
    }

    func testWritesRefusedWhenFolderMissing() async throws {
        let api = FakeGmail()
        let account = AccountRecord(email: "me@example.com", mossLabelId: "Label_9")
        let gone = DataFolder(path: dir + "/unplugged", fileSystem: FakeMounts())
        let index = try MailIndex(path: dir + "/" + MailIndex.fileName)
        let e = SyncEngine(api: api, folder: gone, account: account, index: index, readOnly: false)
        do { try await e.fetch(); XCTFail("must refuse") } catch is DataFolderUnavailable {}
        XCTAssertTrue(api.calls.isEmpty, "no Gmail call without a data folder")
    }
}

final class ParsingTests: XCTestCase {
    func testAddressParsing() {
        let list = EmailAddress.parseList("\"Smith, Dave\" <Dave@X.com>, ann@y.com, Bo <bo@z.com>")
        XCTAssertEqual(list.map(\.email), ["dave@x.com", "ann@y.com", "bo@z.com"])
        XCTAssertEqual(list[0].name, "Smith, Dave")
        XCTAssertEqual(list[1].display, "ann")
    }

    func testMultipartParsing() {
        let html = Gmail.Part(partId: "0.1", mimeType: "text/html", filename: "", headers: [Gmail.Header(name: "Content-Type", value: "text/html; charset=utf-8")],
                              body: Gmail.Body(attachmentId: nil, size: 10, data: Data("<p>Hi &amp; bye</p>".utf8).base64URLEncodedString()), parts: nil)
        let text = Gmail.Part(partId: "0.0", mimeType: "text/plain", filename: "", headers: nil,
                              body: Gmail.Body(attachmentId: nil, size: 5, data: Data("Hi & bye".utf8).base64URLEncodedString()), parts: nil)
        let alt = Gmail.Part(partId: "0", mimeType: "multipart/alternative", filename: "", headers: nil, body: nil, parts: [text, html])
        let att = Gmail.Part(partId: "1", mimeType: "application/pdf", filename: "hosts.pdf", headers: nil,
                             body: Gmail.Body(attachmentId: "A1", size: 2048, data: nil), parts: nil)
        let root = Gmail.Part(partId: "", mimeType: "multipart/mixed", filename: "", headers: [Gmail.Header(name: "Subject", value: "S")], body: nil, parts: [alt, att])
        let m = MessageParser.parse(Gmail.Message(id: "1", threadId: "t", labelIds: [], snippet: "Hi &amp; bye", historyId: nil,
                                                  internalDate: "0", payload: root, sizeEstimate: nil, raw: nil))
        XCTAssertEqual(m.textBody, "Hi & bye")
        XCTAssertEqual(m.htmlBody, "<p>Hi &amp; bye</p>")
        XCTAssertEqual(m.attachments.map(\.filename), ["hosts.pdf"])
        XCTAssertEqual(m.snippet, "Hi & bye")
        XCTAssertEqual(MessageParser.plainText(fromHTML: "<p>a</p><p>b &lt;c&gt;</p>"), "a\nb <c>")
    }

    func testRateBudgetCircuit() async {
        let clock = TestClock()
        let budget = RateBudget(unitsPerMinute: 100, maxInFlight: 2, now: { clock.now })
        await budget.acquire(cost: 10, priority: .user)
        await budget.finish(.rateLimited(retryAfter: 30, reason: "429"))
        let snap = await budget.snapshot
        XCTAssertNotNil(snap.pausedUntil)
        XCTAssertGreaterThanOrEqual(snap.pausedUntil!.timeIntervalSince(clock.now), 29)
        // After the pause one probe goes; success closes the circuit.
        clock.now = clock.now.addingTimeInterval(400)
        await budget.acquire(cost: 1, priority: .user)
        await budget.finish(.ok)
        let after = await budget.snapshot
        XCTAssertNil(after.pausedUntil)
    }
}

final class TestClock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_000_000)
}

final class FinishedLabelTests: XCTestCase {
    func testTrackingLabelOfANewAccount() async throws {
        // Nothing there yet: `tracked` is made.
        let empty = FakeGmail()
        var a = AccountRecord(email: "me@example.com")
        try await SyncEngine.ensureTrackingLabel(api: empty, for: &a, isNew: true, readOnly: false)
        XCTAssertEqual(a.mossLabelName, "tracked")
        XCTAssertEqual(empty.labelList.last?.name, "tracked")
        XCTAssertEqual(a.mossLabelId, empty.labelList.last?.id)

        // The first version's labels are there and `tracked` isn't: they go on being used.
        let old = FakeGmail()
        old.labelList += [Gmail.Label(id: "M1", name: "moss", type: "user"), Gmail.Label(id: "M2", name: "moss-done", type: "user")]
        var b = AccountRecord(email: "me@example.com")
        try await SyncEngine.ensureTrackingLabel(api: old, for: &b, isNew: true, readOnly: false)
        XCTAssertEqual([b.mossLabelName, b.mossLabelId, b.doneLabelId], ["moss", "M1", "M2"])
        XCTAssertNil(b.cancelledLabelId)

        // A lone `moss` label is somebody's own label: left alone.
        let own = FakeGmail()
        own.labelList += [Gmail.Label(id: "M1", name: "moss", type: "user")]
        var c = AccountRecord(email: "me@example.com")
        try await SyncEngine.ensureTrackingLabel(api: own, for: &c, isNew: true, readOnly: false)
        XCTAssertEqual(c.mossLabelName, "tracked")

        // `tracked` with its done label, from another Mac: both found, nothing made.
        let again = FakeGmail()
        again.labelList += [Gmail.Label(id: "T1", name: "Tracked", type: "user"), Gmail.Label(id: "T2", name: "tracked-done", type: "user"),
                            Gmail.Label(id: "M1", name: "moss", type: "user"), Gmail.Label(id: "M2", name: "moss-done", type: "user")]
        var d = AccountRecord(email: "me@example.com")
        try await SyncEngine.ensureTrackingLabel(api: again, for: &d, isNew: true, readOnly: false)
        XCTAssertEqual([d.mossLabelId, d.doneLabelId], ["T1", "T2"])
        XCTAssertEqual(again.labelList.count, 5)

        // An account set up before keeps the name in its record, and read-only makes nothing.
        let known = FakeGmail()
        var e = AccountRecord(email: "me@example.com", mossLabelName: "follow")
        try await SyncEngine.ensureTrackingLabel(api: known, for: &e, isNew: false, readOnly: true)
        XCTAssertNil(e.mossLabelId)
        XCTAssertEqual(known.labelList.count, 1)
    }

    func testAccountLabels() {
        var a = AccountRecord(email: "me@example.com", mossLabelId: "L1", mossLabelName: "moss")
        XCTAssertEqual(a.doneName, "moss-done")
        XCTAssertEqual(a.cancelledName, "moss-cancelled")
        XCTAssertEqual(a.label(for: .done), nil)
        a.doneLabelId = "L2"; a.cancelledLabelId = "L3"
        XCTAssertEqual(a.label(for: .done), "L2")
        XCTAssertEqual(a.label(for: .cancelled), "L3")
        XCTAssertEqual(a.label(for: .waiting), "L1")
        XCTAssertEqual(a.label(for: nil), "L1")
        XCTAssertTrue(a.isTracked(["INBOX", "L3"]))
        XCTAssertFalse(a.isTracked(["INBOX"]))
        XCTAssertEqual(a.finishedStatus(["L2"]), .done)
        XCTAssertEqual(a.finishedStatus(["L3", "INBOX"]), .cancelled)
        XCTAssertNil(a.finishedStatus(["L1", "L2"]))
        XCTAssertNil(a.finishedStatus(["INBOX"]))
    }
}
