import XCTest
@testable import MossMailCore

final class FindTests: XCTestCase {
    private func found(_ typed: String, _ text: String, wordStart: Bool = false) -> [String] {
        TextFinder(typed, wordStart: wordStart)?.ranges(in: text).map { String(text[$0]) } ?? []
    }

    func testCaseAccentsQuotesAndSpaces() {
        XCTAssertEqual(found("tasting", "Tasting, a TASTING, and tast ing"), ["Tasting", "TASTING"])
        XCTAssertEqual(found("cafe", "Café, CAFÉ and cafe\u{301} noir"), ["Café", "CAFÉ", "cafe\u{301}"])
        XCTAssertEqual(found("café", "a cafe"), ["cafe"])
        XCTAssertEqual(found("don't", "I don’t, you don't"), ["don’t", "don't"])
        XCTAssertEqual(found("10-12", "from 10–12 or 10-12"), ["10–12", "10-12"])
        XCTAssertEqual(found("release form", "the release\nform and the release \u{A0} form"), ["release\nform", "release \u{A0} form"])
        XCTAssertEqual(found("invoice", "in\u{AD}voice"), ["in\u{AD}voice"])
    }

    func testAnyPartAndWordBeginnings() {
        XCTAssertEqual(found("voice", "invoice, voice"), ["voice", "voice"])
        XCTAssertEqual(found("voice", "invoice, Voices", wordStart: true), ["Voice"])
        XCTAssertEqual(found("4471", "No. A4471, 4471-B", wordStart: true), ["4471"])
        XCTAssertEqual(found("茶叶", "我们的茶叶到了", wordStart: true), ["茶叶"])
        XCTAssertEqual(found("茶", "茶叶，好茶"), ["茶", "茶"])
        XCTAssertEqual(found("aa", "aaaa"), ["aa", "aa"])
    }

    func testNothingToFind() {
        XCTAssertNil(TextFinder(""))
        XCTAssertNil(TextFinder("  \n "))
        XCTAssertEqual(found("x", ""), [])
        XCTAssertEqual(found("longer than", "long"), [])
        // Bytes cut in the middle of a character (the index keeps the first 200,000).
        let cut: [UInt8] = Array("good t".utf8) + [0xC3]
        XCTAssertEqual(cut.withUnsafeBufferPointer { TextFinder("t")!.count(in: $0) }, 1)
    }

    func testSearchWordsAreWhatTheIndexFinds() {
        let w = TextFinder(search: "from:priya \"release form\" inv has:attachment -draft")!
        let text = "Priya sent the invoice and the release form, no draft. Reinvented."
        XCTAssertEqual(w.ranges(in: text).map { String(text[$0]) }, ["Priya", "inv", "release form"])
        XCTAssertNil(TextFinder(search: "has:attachment"))
        XCTAssertEqual(TextFinder(search: "in invoice")!.ranges(in: "invoice in").map(\.self).count, 2)
    }

    func testQuoteSplitter() {
        let reply = "Yes, Friday.\n\nOn Tue, 1 Dec 2026 at 09:12, Priya Raman <priya@harborfreight.example> wrote:\n> Is Friday fine?\n>\n> Priya"
        XCTAssertEqual(QuoteSplitter.split(reply).visible, "Yes, Friday.")
        XCTAssertEqual(QuoteSplitter.split(reply).hiddenMessages, 1)
        let wrapped = "Yes.\r\n\r\nOn Tue, 1 Dec 2026 at 09:12, Priya Raman\r\n<priya@harborfreight.example> wrote:\r\n> Is Friday fine?"
        XCTAssertEqual(QuoteSplitter.split(wrapped).visible, "Yes.")
        XCTAssertEqual(QuoteSplitter.split("a\n> b\nc").visible, "a\n> b\nc")
        XCTAssertEqual(QuoteSplitter.split("a\n\n> b\n\n> c\n").visible, "a")
        XCTAssertEqual(QuoteSplitter.split("> only").visible, "")
        XCTAssertEqual(QuoteSplitter.split("").visible, "")
        XCTAssertEqual(QuoteSplitter.split("On my way.\nwrote it down").hiddenMessages, 0)
        XCTAssertEqual(QuoteSplitter.split("Hi\n-----Original Message-----\nFrom: x").visible, "Hi")
    }

    func testARepeatInAQuoteIsNotCounted() {
        let f = TextFinder("tasting")!
        let first = "The tasting is on Friday.\nBring the tasting cups."
        let second = "See you at the tasting.\n\nOn Tue, Omar about the tasting <omar@x.example> wrote:\n> The tasting is on\n> Friday.\n> Bring the tasting cups."
        XCTAssertEqual(ThreadMatches.count(f, bodies: [first, second].map { Array($0.utf8) }), 3)
        // Quoted from an email that isn't in the thread: counted, and once.
        XCTAssertEqual(ThreadMatches.count(f, bodies: [second, second.replacingOccurrences(of: "See you at the", with: "No")].map { Array($0.utf8) }), 1 + 1 + 2)
        let parts = [ThreadMatches.Parts(visible: ["Yes"], quoted: ["the tasting room\nold tasting"]),
                     ThreadMatches.Parts(visible: ["the tasting room"], quoted: ["old tasting"])]
        XCTAssertEqual(ThreadMatches.find(f, in: parts), [.init(visible: 0, quoted: [1]), .init(visible: 1, quoted: [])])
        // Two on one line both count; empty texts are fine.
        XCTAssertEqual(ThreadMatches.find(f, in: [.init(visible: [""], quoted: ["tasting, tasting", ""])]), [.init(visible: 0, quoted: [0, 1])])
    }

    func testInsideTheIndex() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let index = try MailIndex(path: dir + "/index.sqlite")
        func message(_ id: String, _ thread: String, _ body: String) -> StoredMessage {
            StoredMessage(id: id, threadId: thread, labelIds: [], date: Date(), snippet: "", from: nil, to: [], cc: [], bcc: [],
                          replyTo: [], subject: "Tasting", textBody: body, attachments: [])
        }
        func add(_ thread: String, _ bodies: [String]) throws {
            let ms = bodies.enumerated().map { message("\(thread)-\($0)", thread, $1) }
            let t = StoredThread(id: thread, subject: "Tasting", snippet: "", messageIds: ms.map(\.id), labelIds: [], participants: [],
                                 lastDate: Date(), unread: false, hasAttachment: false, origin: .sync, updatedAt: Date())
            try index.upsert(account: "a", thread: t, messages: ms)
        }
        try add("t1", ["The tasting, a tasting.", "Fine.\n\n> The tasting, a tasting."])
        try add("t2", ["Nothing here."])
        try add("t3", ["Tasting."])
        XCTAssertEqual(try index.inside(account: "a", finder: TextFinder("tasting")!), ["t1": 2, "t3": 1])
        XCTAssertEqual(try index.inside(account: "b", finder: TextFinder("tasting")!), [:])
        XCTAssertEqual(try index.inside(account: "a", finder: TextFinder("tasting")!, stop: { true }), [:])

        // What a result shows: the passage of the newest email with the words.
        try add("t4", ["Hi Robin,\n\nWe have the hall. Does Wednesday work\nfor the tasting? Felix would join.", "Yes!\n\n> Does Wednesday work"])
        XCTAssertEqual(try index.passages(account: "a", query: "tasting")["t4"]?.text, "Does Wednesday work for the tasting? Felix would join.")
        XCTAssertEqual(try index.passages(account: "a", query: "tast").keys.sorted(), ["t1", "t3", "t4"])
        XCTAssertEqual(try index.passages(account: "a", query: "has:attachment"), [:])
        XCTAssertEqual(MailIndex.Passage.name("Priya Raman priya@harborfreight.example"), "Priya Raman")
        XCTAssertEqual(MailIndex.Passage.name("priya@harborfreight.example"), "priya@harborfreight.example")
    }

    func testAPassageBeginsAtAWord() {
        let text = String(repeating: "word ", count: 40) + "naïve tasting " + String(repeating: "more ", count: 90)
        var t = text
        let at = text.utf8.distance(from: text.startIndex, to: text.range(of: "tasting")!.lowerBound)
        let p = t.withUTF8 { MailIndex.Passage.around(at, in: $0) }
        XCTAssertTrue(p.hasPrefix("… word "), p)
        XCTAssertTrue(p.contains("naïve tasting more"))
    }

    func testTheTextsOfADocument() {
        let doc = RichText.parse("<p>Hi <b>Robin</b></p><ul><li>one</li><li>two</li></ul><table border=1><tr><th>Bag</th><th>Price</th></tr><tr><td>A</td><td>12</td></tr></table>")
        XCTAssertEqual(RichDocument.texts(doc.blocks[...]), ["Hi Robin", "one", "two", "Bag", "Price", "A", "12"])
    }
}
