import XCTest
@testable import MossMailCore

final class TrackingTests: XCTestCase {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/Toronto")!
        return c
    }()

    func date(_ y: Int, _ mo: Int, _ d: Int, _ h: Int = 9, _ mi: Int = 0) -> Date {
        cal.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
    }

    func message(_ id: String, from: String, at: Date, sent: Bool = false, unread: Bool = false) -> StoredMessage {
        var labels: [String] = []
        if sent { labels.append(Gmail.SystemLabel.sent) }
        if unread { labels.append(Gmail.SystemLabel.unread) }
        return StoredMessage(id: id, threadId: "t", labelIds: labels, date: at, historyId: nil, snippet: "",
                             from: EmailAddress(name: from, email: from.lowercased() + "@x.com"), to: [], cc: [], bcc: [],
                             replyTo: [], subject: "s", messageIdHeader: nil, inReplyTo: nil, references: nil,
                             listUnsubscribe: nil, textBody: nil, htmlBody: nil, attachments: [], sizeEstimate: nil)
    }

    func state(_ msgs: [StoredMessage], unread: Bool = false, record: TrackingRecord? = nil, now: Date) -> TrackingState {
        TrackingRules.state(facts: TrackingFacts(messages: msgs, me: "me@x.com"), unread: unread, record: record,
                            window: .nextBusinessDay, now: now, calendar: cal)
    }

    func testWaitingThenFollowUp() {
        // Friday 15:00 → follow up Monday 15:00.
        let sent = date(2026, 12, 11, 15)
        let msgs = [message("a", from: "Dave", at: date(2026, 12, 10)), message("b", from: "me", at: sent, sent: true)]
        let s1 = state(msgs, now: date(2026, 12, 13, 12))
        XCTAssertEqual(s1.status, .waiting)
        XCTAssertEqual(s1.followUpAt, date(2026, 12, 14, 15))
        XCTAssertEqual(state(msgs, now: date(2026, 12, 14, 15, 1)).status, .followUp)
    }

    func testResponseUnreadThenRead() {
        let msgs = [message("b", from: "me", at: date(2026, 12, 8), sent: true),
                    message("c", from: "Dave", at: date(2026, 12, 9), unread: true)]
        let s = state(msgs, unread: true, now: date(2026, 12, 9, 12))
        XCTAssertEqual(s.status, .newResponse)
        XCTAssertEqual(s.responseFrom, "Dave")
        XCTAssertEqual(state(msgs, unread: false, now: date(2026, 12, 9, 12)).status, .replyOwed)
    }

    func testDeferCoversTheResponseUntilANewerOne() {
        let msgs = [message("b", from: "me", at: date(2026, 12, 8), sent: true),
                    message("c", from: "Dave", at: date(2026, 12, 9))]
        let rec = TrackingRecord(threadId: "t", deferredAt: date(2026, 12, 9, 10), deferredUntil: date(2026, 12, 14))
        let s = state(msgs, record: rec, now: date(2026, 12, 10))
        XCTAssertEqual(s.status, .waiting)
        XCTAssertEqual(s.followUpAt, date(2026, 12, 14))
        XCTAssertEqual(state(msgs, record: rec, now: date(2026, 12, 14, 9, 1)).status, .followUp)
        let newer = msgs + [message("d", from: "Priya", at: date(2026, 12, 11), unread: true)]
        XCTAssertEqual(state(newer, unread: true, record: rec, now: date(2026, 12, 11, 12)).status, .newResponse)
    }

    func testNewEmailAfterDeferUsesTheReplyWindow() {
        let rec = TrackingRecord(threadId: "t", deferredAt: date(2026, 12, 8, 10), deferredUntil: date(2026, 12, 20))
        let msgs = [message("b", from: "me", at: date(2026, 12, 9, 11), sent: true)]
        XCTAssertEqual(state(msgs, record: rec, now: date(2026, 12, 9, 12)).followUpAt, date(2026, 12, 10, 11))
    }

    func testManualStaysUntilAuto() {
        let msgs = [message("b", from: "me", at: date(2026, 12, 8), sent: true)]
        let rec = TrackingRecord(threadId: "t", manual: .replyOwed)
        let s = state(msgs, record: rec, now: date(2026, 12, 8, 12))
        XCTAssertEqual(s.status, .replyOwed)
        XCTAssertEqual(s.auto, .waiting)
        XCTAssertTrue(s.setByHand)
    }

    func testPinHoldsUntilThePersonSends() {
        let msgs = [message("b", from: "me", at: date(2026, 12, 8), sent: true),
                    message("c", from: "Dave", at: date(2026, 12, 9), unread: true)]
        var rec = TrackingRecord(threadId: "t")
        // `p` on the unread response: Needs a reply without reading it.
        rec.replyOwedAt = date(2026, 12, 9, 10)
        let s = state(msgs, unread: true, record: rec, now: date(2026, 12, 9, 12))
        XCTAssertEqual(s.status, .replyOwed)
        XCTAssertEqual(s.auto, .newResponse)
        XCTAssertFalse(s.setByHand)
        // A response newer than the pin is new again.
        let later = msgs + [message("e", from: "Priya", at: date(2026, 12, 10), unread: true)]
        XCTAssertEqual(state(later, unread: true, record: rec, now: date(2026, 12, 10, 12)).status, .newResponse)
        XCTAssertEqual(state(later, unread: false, record: rec, now: date(2026, 12, 10, 12)).status, .replyOwed)
        let replied = later + [message("f", from: "me", at: date(2026, 12, 10, 13), sent: true)]
        XCTAssertEqual(state(replied, record: rec, now: date(2026, 12, 10, 14)).status, .waiting)
    }

    func testInboundOnlyThread() {
        let msgs = [message("a", from: "Dave", at: date(2026, 12, 8), unread: true)]
        XCTAssertEqual(state(msgs, unread: true, now: date(2026, 12, 8, 12)).status, .newResponse)
    }

    func testDeferParsing() {
        let now = date(2026, 12, 10, 14) // Thursday
        XCTAssertEqual(DeferDates.parse("3d", now: now, calendar: cal), date(2026, 12, 13))
        XCTAssertEqual(DeferDates.parse("2w", now: now, calendar: cal), date(2026, 12, 24))
        XCTAssertEqual(DeferDates.parse("5h", now: now, calendar: cal), date(2026, 12, 10, 19))
        XCTAssertEqual(DeferDates.parse("fri", now: now, calendar: cal), date(2026, 12, 11))
        XCTAssertEqual(DeferDates.parse("thu", now: now, calendar: cal), date(2026, 12, 17))
        XCTAssertEqual(DeferDates.parse("dec 18", now: now, calendar: cal), date(2026, 12, 18))
        XCTAssertEqual(DeferDates.parse("18 dec 15:30", now: now, calendar: cal), date(2026, 12, 18, 15, 30))
        XCTAssertEqual(DeferDates.parse("1/5", now: now, calendar: cal), date(2027, 1, 5))
        XCTAssertEqual(DeferDates.parse("tomorrow 3pm", now: now, calendar: cal), date(2026, 12, 11, 15))
        XCTAssertEqual(DeferDates.parse("16:00", now: now, calendar: cal), date(2026, 12, 10, 16))
        XCTAssertNil(DeferDates.parse("whenever", now: now, calendar: cal))
        XCTAssertNil(DeferDates.parse("feb 30", now: now, calendar: cal))
        let p = DeferDates.presets(now: now, calendar: cal)
        XCTAssertEqual(p.map(\.date), [date(2026, 12, 11), date(2026, 12, 12), date(2026, 12, 14), date(2026, 12, 17)])
    }

    func testSummaryFile() {
        let ok = #"{"headline":"Dave has no list","full":"Dave says ask Product Support."}"#.data(using: .utf8)!
        XCTAssertEqual(ThreadSummary.parseAgentFile(ok)?.headline, "Dave has no list")
        XCTAssertNil(ThreadSummary.parseAgentFile(#"{"headline":"x"#.data(using: .utf8)!))
    }

    func testOldNeedsReplyRecordsReadAsNeedsAReply() throws {
        let json = #"{"version":1,"threadId":"t","manual":"needs-reply","updatedAt":0,"updatedBy":"user"}"#
        let r = try JSONDecoder().decode(TrackingRecord.self, from: Data(json.utf8))
        XCTAssertEqual(r.manual, .replyOwed)
        XCTAssertEqual(r.manual?.tag, "NEEDS A REPLY")
    }


    func testFinishedStatusesNeverMoveByThemselves() {
        let msgs = [message("b", from: "me", at: date(2026, 12, 8), sent: true),
                    message("c", from: "Dave", at: date(2026, 12, 9), unread: true)]
        let rec = TrackingRecord(threadId: "t", manual: .done, updatedAt: date(2026, 12, 8, 12))
        let s = state(msgs, unread: true, record: rec, now: date(2026, 12, 9, 12))
        XCTAssertEqual(s.status, .done)
        XCTAssertEqual(s.auto, .newResponse)
        XCTAssertEqual(s.setAt, date(2026, 12, 8, 12))
        XCTAssertTrue(TrackStatus.cancelled.isFinished)
        XCTAssertFalse(TrackStatus.replyOwed.isFinished)
    }


    func testFromOthersListsEveryMessageNotByThePerson() {
        let msgs = [message("a", from: "Dave", at: date(2026, 12, 8)),
                    message("b", from: "me", at: date(2026, 12, 9), sent: true),
                    message("c", from: "Priya", at: date(2026, 12, 10))]
        let f = TrackingFacts(messages: msgs, me: "me@x.com")
        XCTAssertEqual(f.fromOthers.map(\.id), ["a", "c"])
    }

    func testMessageSummariesRoundTrip() throws {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("mossmail-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let folder = DataFolder(path: dir, fileSystem: FakeMounts())
        try folder.initialize(by: "test")
        let store = MailStore(folder: folder, accountId: "a")
        XCTAssertEqual(store.loadMessageSummaries("t"), [:])
        let one = MessageSummary(threadId: "t", messageId: "m1", headline: "Dave: yes", full: "Dave says yes.", automatic: true,
                                 sessionId: "s", agent: "codex", model: "x", createdAt: date(2026, 12, 10))
        let two = MessageSummary(threadId: "t", messageId: "m2", headline: "Priya: no", full: "Priya says no.", automatic: false,
                                 sessionId: "s", agent: "codex", model: "x", createdAt: date(2026, 12, 10))
        try store.saveMessageSummary(one)
        try store.saveMessageSummary(two)
        XCTAssertEqual(store.loadMessageSummaries("t"), ["m1": one, "m2": two])
    }

}
