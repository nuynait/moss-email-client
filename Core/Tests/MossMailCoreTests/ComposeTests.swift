import XCTest
@testable import MossMailCore

final class ComposeTests: XCTestCase {
    // MARK: Markdown-lite

    func testBlocks() {
        let text = """
        Hi team,

        Thanks for v3.
        Line two stays.

        - first item
        - second item
          continued
        > quoted
        ```json
        {"a": 1}

        ```
        Thanks!
        """
        XCTAssertEqual(MarkdownLite.blocks(text), [
            .paragraph(["Hi team,"]),
            .paragraph(["Thanks for v3.", "Line two stays."]),
            .list(["first item", "second item continued"]),
            .quote(["quoted"]),
            .code(language: "json", lines: ["{\"a\": 1}", ""]),
            .paragraph(["Thanks!"]),
        ])
    }

    func testHTMLEscapesAndStylesCode() {
        let html = MarkdownLite.html("Use `a<b` and see https://example.com/x?y=1&z=2.\n\n```\n<tag> & \"q\"\n```")
        XCTAssertTrue(html.contains("<code style=\"padding:1px 5px;"))
        XCTAssertTrue(html.contains(">a&lt;b</code>"))
        XCTAssertTrue(html.contains("<a href=\"https://example.com/x?y=1&amp;z=2\">"), html)
        XCTAssertTrue(html.contains("</a>.</p>"), "the trailing period is not part of the link")
        XCTAssertTrue(html.contains("<pre style=\"margin:12px 0;padding:12px 14px;background:#f6f8fa;"))
        XCTAssertTrue(html.contains("&lt;tag&gt; &amp; &quot;q&quot;"))
        XCTAssertFalse(html.contains("<tag>"))
    }

    func testUnmatchedBacktickStaysLiteral() {
        XCTAssertEqual(MarkdownLite.inline("a ` b"), "a ` b")
    }

    func testSummary() {
        let s = MarkdownLite.summary("One.\n\nBefore:\n\n```\ncode\n```\n\nThanks")
        XCTAssertEqual(s.paragraphs, 3)
        XCTAssertEqual(s.codeBlocks, 1)
        XCTAssertEqual(s.firstCode, ["code"])
        XCTAssertEqual(s.beforeCode, "Before:")
    }

    // MARK: wrap and join

    func testWrapThenJoinRoundTrips() {
        let para = "For the expired-card cases we still need test cards. Could you send them by Friday 11 Dec, so we can run the batch on Monday? This is the request as we logged it:"
        let text = "Hi Harbor team,\n\n" + para + "\n\n```json\n" + String(repeating: "x", count: 120) + "\n```\n\nThanks,\nRobin"
        let wrapped = DraftWrap.wrap(text, width: 72)
        for line in wrapped.components(separatedBy: "\n") where !line.hasPrefix("x") {
            XCTAssertLessThanOrEqual(DraftWrap.columns(line.trimmingCharacters(in: .whitespaces)), 72, line)
        }
        XCTAssertTrue(wrapped.contains(String(repeating: "x", count: 120)), "code is not wrapped")
        XCTAssertEqual(DraftWrap.join(wrapped, width: 72), text, "short lines the user typed stay")
    }

    func testListAndQuoteWrapKeepPrefixes() {
        let item = "- " + Array(repeating: "word", count: 30).joined(separator: " ")
        let quote = "> " + Array(repeating: "quoted", count: 20).joined(separator: " ")
        let text = item + "\n- second\n\n" + quote
        let wrapped = DraftWrap.wrap(text, width: 40)
        let lines = wrapped.components(separatedBy: "\n")
        XCTAssertTrue(lines[1].hasPrefix("  word"), "hanging indent under the marker")
        XCTAssertTrue(lines.filter { $0.hasPrefix("> ") }.count > 1, "quote prefix repeats")
        XCTAssertEqual(DraftWrap.join(wrapped, width: 40), text)
    }

    func testShortLineAfterAFullWrappedLineStays() {
        // The paragraph's last wrapped line is nearly full; "Thanks," was typed on its own line.
        let para = Array(repeating: "abcdefghi", count: 14).joined(separator: " ")
        let text = "Hi,\n\n" + para + "\nThanks,\nRobin"
        let wrapped = DraftWrap.wrap(text, width: 72)
        XCTAssertTrue(wrapped.components(separatedBy: "\n")[2].hasSuffix(" "), "a wrap break is marked")
        XCTAssertEqual(DraftWrap.join(wrapped, width: 72), text)
    }

    func testOnlyMarkedBreaksJoin() {
        // As Vim's gq leaves it (formatoptions+=w): soft breaks keep a trailing space, ↩ breaks don't.
        XCTAssertEqual(DraftWrap.join("one two \nthree\nfour", width: 10), "one two three\nfour")
        XCTAssertEqual(DraftWrap.join("- item one \n  goes on\n- item two", width: 10), "- item one goes on\n- item two")
        XCTAssertEqual(DraftWrap.join("> quoted \n> more", width: 10), "> quoted more")
        XCTAssertEqual(DraftWrap.join("```\ncode \nnext\n```", width: 10), "```\ncode \nnext\n```", "code untouched")
        XCTAssertEqual(DraftWrap.trimMarks("a \nb"), "a\nb")
    }

    func testStrayTrailingSpaceDoesNotJoinAfterVim() {
        let text = "Thanks, \nRobin"
        XCTAssertEqual(DraftWrap.join(DraftWrap.wrap(text, width: 72), width: 72), "Thanks,\nRobin")
    }

    func testJoinKeepsListItemsApart() {
        XCTAssertEqual(DraftWrap.join("- a\n- b", width: 72), "- a\n- b")
    }

    func testWrapCountsCJKAsTwoColumns() {
        let text = String(repeating: "中文 ", count: 30).trimmingCharacters(in: .whitespaces)
        for line in DraftWrap.wrap(text, width: 20).components(separatedBy: "\n") {
            XCTAssertLessThanOrEqual(DraftWrap.columns(line), 20)
        }
    }

    // MARK: MIME

    func testMimeAlternativeWithReplyQuote() throws {
        var q = StoredMessage(id: "m1", threadId: "t1", labelIds: [], date: Date(timeIntervalSince1970: 1_765_000_000),
                              snippet: "", from: EmailAddress(name: "Dave Smith", email: "dave@example.com"), to: [], cc: [],
                              bcc: [], replyTo: [], subject: "Firewall", messageIdHeader: "<m1@x>", textBody: "Original line",
                              htmlBody: "<html><body><p>Original line</p></body></html>", attachments: [])
        q.inReplyTo = nil
        let m = OutgoingMessage(from: EmailAddress(name: "Jérry", email: "me@example.com"),
                                to: [EmailAddress(name: "Dave Smith", email: "dave@example.com")],
                                bcc: [EmailAddress(name: nil, email: "hidden@example.com")],
                                subject: "Re: Firewall – rules", body: "Hi Dave,\n\n```\nport 443\n```",
                                inReplyTo: "<m1@x>", references: "<m1@x>", quoted: q,
                                attachments: [(filename: "hosts.txt", data: Data("a\nb".utf8))])
        let raw = String(decoding: MimeBuilder.build(m, boundarySeed: "S"), as: UTF8.self)
        XCTAssertTrue(raw.contains("From: =?UTF-8?B?"), "non-ASCII name is encoded")
        XCTAssertTrue(raw.contains("To: Dave Smith <dave@example.com>"))
        XCTAssertTrue(raw.contains("Bcc: hidden@example.com"))
        XCTAssertTrue(raw.contains("Subject: =?UTF-8?B?"))
        XCTAssertTrue(raw.contains("In-Reply-To: <m1@x>\r\nReferences: <m1@x>"))
        XCTAssertTrue(raw.contains("Content-Type: multipart/mixed; boundary=\"mix-S\""))
        XCTAssertTrue(raw.contains("Content-Type: multipart/alternative; boundary=\"alt-S\""))
        XCTAssertTrue(raw.contains("Content-Disposition: attachment; filename=\"hosts.txt\""))
        XCTAssertTrue(raw.hasSuffix("--mix-S--\r\n"))

        let plain = MimeBuilder.plainText(m)
        XCTAssertTrue(plain.hasPrefix("Hi Dave,\n\n```\nport 443\n```\n\nOn "))
        XCTAssertTrue(plain.contains("Dave Smith <dave@example.com> wrote:\n> Original line"))
        let html = MimeBuilder.htmlText(m)
        XCTAssertTrue(html.contains("<div class=\"gmail_quote\">"))
        XCTAssertTrue(html.contains("<blockquote class=\"gmail_quote\""))
        XCTAssertTrue(html.contains("<p>Original line</p></blockquote>"), "only the body of the quoted document")
    }

    // MARK: replies

    func testReplyAllRecipients() {
        let m = StoredMessage(id: "m2", threadId: "t1", labelIds: [], date: Date(), snippet: "",
                              from: EmailAddress(name: "Dave", email: "dave@example.com"),
                              to: [EmailAddress(name: nil, email: "me@example.com"), EmailAddress(name: "Priya", email: "priya@example.com")],
                              cc: [EmailAddress(name: nil, email: "ops@example.com"), EmailAddress(name: nil, email: "dave@example.com")],
                              bcc: [], replyTo: [], subject: "Re: Firewall", messageIdHeader: "<m2@x>", references: "<m1@x>",
                              attachments: [])
        let r = ReplyBuilder.reply(to: m, all: true, me: "ME@example.com")
        XCTAssertEqual(r.to, ["Dave <dave@example.com>"])
        XCTAssertEqual(r.cc, ["Priya <priya@example.com>", "ops@example.com"])
        XCTAssertEqual(r.subject, "Re: Firewall")
        XCTAssertEqual(r.inReplyTo, "<m2@x>")
        XCTAssertEqual(r.references, "<m1@x> <m2@x>")
        XCTAssertEqual(r.replyMode, "reply-all")
        let single = ReplyBuilder.reply(to: m, all: false, me: "me@example.com")
        XCTAssertEqual(single.cc, [])
        XCTAssertEqual(ReplyBuilder.forward(m, me: "me@example.com").subject, "Fwd: Re: Firewall")
    }

    func testSwitchReplyToReplyAllAndBack() {
        let m = StoredMessage(id: "m1", threadId: "t1", labelIds: [], date: Date(), snippet: "", from: EmailAddress(name: "Dave", email: "dave@example.com"),
                              to: [EmailAddress(name: "Me", email: "me@example.com"), EmailAddress(name: "Ann", email: "ann@example.com")],
                              cc: [EmailAddress(name: "Bo", email: "bo@example.com")], bcc: [], replyTo: [],
                              subject: "Plan", attachments: [])
        let reply = ReplyBuilder.reply(to: m, all: false, me: "me@example.com")
        // The user typed someone into Cc first; switching keeps them.
        let all = ReplyBuilder.switchAll(to: reply.to, cc: ["Kim <kim@example.com>"], message: m, me: "me@example.com", toAll: true)
        XCTAssertEqual(all.to, ["Dave <dave@example.com>"])
        XCTAssertEqual(Set(all.cc), ["Kim <kim@example.com>", "Ann <ann@example.com>", "Bo <bo@example.com>"])
        XCTAssertEqual(all.changed, 2)
        XCTAssertFalse(all.cc.contains { $0.contains("me@example.com") }, "never yourself")
        let back = ReplyBuilder.switchAll(to: all.to, cc: all.cc, message: m, me: "me@example.com", toAll: false)
        XCTAssertEqual(back.to, ["Dave <dave@example.com>"])
        XCTAssertEqual(back.cc, ["Kim <kim@example.com>"], "only what reply all added goes")
        XCTAssertEqual(back.changed, 2)
    }

    func testReplyToOwnMessageGoesToItsRecipients() {
        let m = StoredMessage(id: "m3", threadId: "t1", labelIds: ["SENT"], date: Date(), snippet: "",
                              from: EmailAddress(name: nil, email: "me@example.com"),
                              to: [EmailAddress(name: "Dave", email: "dave@example.com")], cc: [], bcc: [], replyTo: [],
                              subject: "Firewall", attachments: [])
        XCTAssertEqual(ReplyBuilder.reply(to: m, all: false, me: "me@example.com").to, ["Dave <dave@example.com>"])
    }
}

final class DraftStoreTests: XCTestCase {
    var dir: String!
    var folder: DataFolder!

    override func setUpWithError() throws {
        dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("mossmail-drafts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        folder = DataFolder(path: dir, fileSystem: FakeMounts())
        try folder.initialize(by: "test")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    func testCreateSaveSendLifecycle() throws {
        let store = DraftStore(folder: folder, accountId: "a-1")
        let r = DraftRecord(kind: .new, from: "me@example.com", to: ["dave@example.com"], subject: "Hi", createdBy: "user")
        try store.create(r, body: "Hello")
        XCTAssertEqual(store.list().map(\.draftId), [r.draftId])
        let saved = try store.save(r, body: "Hello again", by: "moss")
        XCTAssertEqual(saved.rev, 2)
        XCTAssertEqual(saved.lastEditedBy, "moss")
        XCTAssertEqual(store.body(r.draftId), "Hello again")

        try store.setStatus(r.draftId, .sending)
        XCTAssertEqual(store.markInterruptedSends(), [r.draftId])
        XCTAssertEqual(store.load(r.draftId)?.status, .sendInterrupted)

        try store.recordSent(saved, body: "Hello again", gmailMessageId: "g1", threadId: "t9")
        XCTAssertNil(store.load(r.draftId), "the draft folder is removed after a send")
        XCTAssertEqual(store.sentRecord(r.draftId)?.gmailMessageId, "g1")
        XCTAssertEqual(store.sent(since: Date().addingTimeInterval(-60)).count, 1)
        let types = EventLog(folder: folder).read().map(\.type)
        XCTAssertEqual(types, ["draft.created", "draft.updated", "draft.sent"])
    }

    /// `e` on an agent's send review takes it back to edit; the CLI reports what the user changed and sent.
    func testDeclinedToEditThenSentReportsTheChanges() throws {
        let store = DraftStore(folder: folder, accountId: "a-1")
        let r = DraftRecord(kind: .reply, threadId: "t1", replyMode: "reply-all", from: "me@example.com",
                            to: ["carter@example.com"], cc: ["chris@example.com"], subject: "Re: Invoice", createdBy: "claude")
        try store.create(r, body: "Thanks")
        try store.setStatus(r.draftId, .sendRequested, requestedBy: "claude")
        let asked = try XCTUnwrap(store.load(r.draftId))
        XCTAssertEqual(SendReport.sent(SentRecord(draftId: r.draftId, threadId: "t1", gmailMessageId: "g0", sentAt: Date(),
                                                  to: asked.to, cc: asked.cc, bcc: [], subject: asked.subject,
                                                  createdBy: "claude", lastEditedBy: "claude", rev: asked.rev,
                                                  bodySHA256: sha256Hex(Data("Thanks".utf8)), firstLine: "Thanks"),
                                       asked: asked, askedBody: "Thanks", lastBody: "Thanks"),
                       ["sent g0"], "sent as asked: the plain answer")

        try store.setStatus(r.draftId, .draft, declined: "edit")
        var now = try XCTUnwrap(store.load(r.draftId))
        XCTAssertEqual(now.declined, "edit")
        XCTAssertNotNil(now.declinedAt)
        XCTAssertNil(now.sendRequestedBy)
        XCTAssertTrue(SendReport.statusDetail(now).contains("taken back from the send review to edit"))
        XCTAssertTrue(SendReport.stillEditing(now, asked: asked, askedBody: "Thanks", body: "Thanks").contains("Nothing in it has changed yet."))

        now.cc = []
        now = try store.save(now, body: "Thanks, Carter.", by: "user")
        XCTAssertTrue(SendReport.statusDetail(now).contains("edited by the user after claude"))
        let still = SendReport.stillEditing(now, asked: asked, askedBody: "Thanks", body: "Thanks, Carter.")
        XCTAssertTrue(still[0].hasPrefix("still a draft"))
        XCTAssertTrue(still.contains("Cc was: chris@example.com"))
        XCTAssertTrue(still.contains("Cc now: (none)"))

        try store.recordSent(now, body: "Thanks, Carter.", gmailMessageId: "g1", threadId: "t1")
        let s = try XCTUnwrap(store.sentRecord(r.draftId))
        let lines = SendReport.sent(s, asked: asked, askedBody: "Thanks", lastBody: "Thanks, Carter.")
        XCTAssertEqual(lines[0], "sent g1 · the user edited it before sending (rev 1 → 2)")
        XCTAssertTrue(lines.contains("Thanks, Carter."))
        XCTAssertTrue(SendReport.sentDetail(s).contains("the user edited it before sending"))
        let unknown = SendReport.sent(s, asked: asked, askedBody: "Thanks", lastBody: "Thanks")
        XCTAssertTrue(unknown.last!.contains("mossmail thread t1"), "text not seen before the send: point at the thread")
    }

    func testNewSendRequestClearsTheDecline() throws {
        let store = DraftStore(folder: folder, accountId: "a-1")
        let r = DraftRecord(kind: .new, from: "me@example.com", to: ["a@example.com"], subject: "Hi", createdBy: "claude")
        try store.create(r, body: "x")
        try store.setStatus(r.draftId, .sendRequested, requestedBy: "claude")
        try store.setStatus(r.draftId, .draft, declined: "no")
        XCTAssertEqual(store.load(r.draftId)?.declined, "no")
        XCTAssertTrue(SendReport.statusDetail(store.load(r.draftId)!).contains("send declined"))
        try store.setStatus(r.draftId, .sendRequested, requestedBy: "claude")
        XCTAssertNil(store.load(r.draftId)?.declined)
        XCTAssertNil(store.load(r.draftId)?.declinedAt)
    }

    func testVersionsSettleRollbackAndPrune() throws {
        let store = DraftStore(folder: folder, accountId: "a-1")
        let r = DraftRecord(kind: .new, from: "me@example.com", to: ["dave@example.com"], subject: "Hi", createdBy: "claude")
        try store.create(r, body: "one")
        XCTAssertEqual(try store.settle(r.draftId, keep: 50)?.n, 1)
        XCTAssertNil(try store.settle(r.draftId, keep: 50), "nothing changed: no new version")
        var cur = try store.save(store.load(r.draftId)!, body: "two", by: "user")
        XCTAssertTrue(cur.youEdited)
        XCTAssertEqual(try store.settle(r.draftId, keep: 50)?.by, "user")
        cur = try store.save(cur, body: "three", by: "user")   // being edited, not settled yet

        let (back, v) = try store.rollback(r.draftId, to: 1, by: "user", keep: 50)
        XCTAssertEqual(store.body(r.draftId), "one")
        XCTAssertEqual(back.lastEditedBy, "user")
        XCTAssertEqual(v.n, 4)
        XCTAssertEqual(v.kind, .rollback)
        XCTAssertEqual(v.rollbackOf, 1)
        XCTAssertEqual(store.versions(r.draftId).map(\.n), [4, 3, 2, 1])
        XCTAssertEqual(store.version(r.draftId, 3)?.body, "three", "the text before the rollback is kept")
        XCTAssertThrowsError(try store.rollback(r.draftId, to: 1, by: "user", keep: 50), "same as now")

        _ = try store.save(store.load(r.draftId)!, body: "agent again", by: "claude")
        XCTAssertFalse(store.load(r.draftId)!.youEdited, "an agent's edit clears you edited")
        for i in 0..<5 {
            _ = try store.save(store.load(r.draftId)!, body: "edit \(i)", by: "user")
            try store.settle(r.draftId, keep: 3)
        }
        XCTAssertEqual(store.versions(r.draftId).map(\.n), [9, 8, 7], "only the newest 3 are kept")
        XCTAssertThrowsError(try store.rollback(r.draftId, to: 1, by: "user", keep: 3))

        try store.recordSent(store.load(r.draftId)!, body: "edit 4", gmailMessageId: "g", threadId: nil)
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.versionsDir(r.draftId)), "sending removes the versions")
    }

    func testResumePicksTheNewestOwnDraft() throws {
        let store = DraftStore(folder: folder, accountId: "a-1")
        let t0 = Date(timeIntervalSince1970: 1_765_000_000)
        let mine = DraftRecord(kind: .reply, threadId: "t1", replyMode: "reply", from: "me", createdBy: "user", now: t0)
        let fwd = DraftRecord(kind: .forward, threadId: "t1", replyMode: "forward", from: "me", createdBy: "user", now: t0.addingTimeInterval(10))
        let agent = DraftRecord(kind: .reply, threadId: "t1", replyMode: "reply-all", from: "me", createdBy: "claude", now: t0.addingTimeInterval(20))
        let new = DraftRecord(kind: .new, from: "me", createdBy: "user", now: t0)
        for d in [mine, fwd, agent, new] { try store.create(d, body: "x") }
        XCTAssertEqual(store.drafts(forThread: "t1").map(\.draftId), [agent.draftId, fwd.draftId, mine.draftId])
        XCTAssertEqual(store.resume(thread: "t1")?.draftId, mine.draftId, "an agent's draft never opened by the user waits")
        XCTAssertEqual(store.resume(thread: "t1", mode: "forward")?.draftId, fwd.draftId)
        XCTAssertNil(store.resume(thread: "t1", mode: "reply-all"), "a reply draft is not a reply-all draft")
        XCTAssertEqual(store.resume(thread: nil)?.draftId, new.draftId)
        store.markOpened(agent.draftId, now: t0.addingTimeInterval(30))
        XCTAssertEqual(store.resume(thread: "t1", mode: "reply-all")?.draftId, agent.draftId, "once opened it counts")
        XCTAssertEqual(store.resume(thread: "t1")?.draftId, mine.draftId, "r still opens the reply draft")
        XCTAssertEqual(store.load(mine.draftId)?.rev, 1, "opening is not an edit")
    }

    func testSendThroughEngine() async throws {
        let gmail = FakeGmail()
        let account = AccountRecord(email: "me@example.com", mossLabelId: "Label_moss")
        let index = try MailIndex(path: dir + "/" + MailIndex.fileName)
        let engine = SyncEngine(api: gmail, folder: folder, account: account, index: index, readOnly: false)
        let store = DraftStore(folder: folder, accountId: account.id)
        let r = DraftRecord(kind: .new, from: account.email, to: ["dave@example.com"], subject: "Hi", createdBy: "user")
        try store.create(r, body: "Hello")
        let ref = try await engine.send(draftId: r.draftId)
        XCTAssertEqual(gmail.sent.count, 1)
        XCTAssertTrue(String(decoding: gmail.sent[0], as: UTF8.self).contains("To: dave@example.com"))
        XCTAssertEqual(store.sentRecord(r.draftId)?.gmailMessageId, ref.id)

        let empty = DraftRecord(kind: .new, from: account.email, createdBy: "user")
        try store.create(empty, body: "x")
        do {
            _ = try await engine.send(draftId: empty.draftId)
            XCTFail("a draft without recipients is not sent")
        } catch DraftError.noRecipients {}
    }
}

