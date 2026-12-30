import XCTest
@testable import MossMailCore

final class ContactsTests: XCTestCase {
    private func msg(_ id: String, from: EmailAddress, to: [EmailAddress], cc: [EmailAddress] = [], days: Double, sent: Bool = false) -> StoredMessage {
        StoredMessage(id: id, threadId: "t", labelIds: sent ? [Gmail.SystemLabel.sent] : [],
                      date: Date().addingTimeInterval(-days * 86400), historyId: nil, snippet: "",
                      from: from, to: to, cc: cc, bcc: [], replyTo: [], subject: "s", messageIdHeader: nil,
                      inReplyTo: nil, references: nil, listUnsubscribe: nil, textBody: nil, htmlBody: nil,
                      attachments: [], sizeEstimate: nil)
    }

    func testRanksPeopleWrittenToAndMatchesNameOrAddress() {
        let me = EmailAddress(name: "Robin Hale", email: "robin@juniper.example")
        let andrew = EmailAddress(name: "Andrew Novak", email: "andrew@juniper.example")
        let andrea = EmailAddress(name: "Andrea Smith", email: "asmith@vendor.example")
        let quinn = EmailAddress(name: nil, email: "quinn.hart@juniper.example")
        let messages: [(thread: String, message: StoredMessage)] = [
            ("t1", msg("1", from: me, to: [andrew], cc: [quinn], days: 2, sent: true)),
            ("t1", msg("2", from: andrew, to: [me], days: 1)),
            ("t2", msg("3", from: andrea, to: [me], days: 200)),
        ]
        let book = ContactBook.build(messages: messages, me: me.email)
        XCTAssertNil(book.first { $0.email == "robin@juniper.example" })
        let andr = ContactBook.search(book, query: "andr")
        XCTAssertEqual(andr.map(\.email), ["andrew@juniper.example", "asmith@vendor.example"])
        XCTAssertEqual(andr[0].sentTo, 1)
        XCTAssertEqual(andr[0].received, 1)
        XCTAssertEqual(andr[0].name, "Andrew Novak")
        XCTAssertEqual(ContactBook.search(book, query: "quinn").map(\.email), ["quinn.hart@juniper.example"])
        XCTAssertEqual(ContactBook.search(book, query: "andrew novak").count, 1)
        XCTAssertEqual(ContactBook.search(book, query: "vendor.example").map(\.email), ["asmith@vendor.example"])
    }
}
