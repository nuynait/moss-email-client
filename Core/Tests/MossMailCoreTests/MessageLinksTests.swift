import XCTest
@testable import MossMailCore

final class MessageLinksTests: XCTestCase {
    func testAddressesInTextAndLabelsFromHTML() {
        let text = """
        Register your account

        Link not working? Use this:
        https://admin.example.com/register-user?registrationKey=abc-123
        Write to help@example.com or see www.example.org.
        """
        let html = """
        <a href="https://admin.example.com/register-user?registrationKey=abc-123&amp;x=1" class="b"><span>Register
        your account</span></a> <a href="javascript:alert(1)">Bad link</a>
        """
        let links = MessageLinks.find(in: text, html: html)
        let ns = text as NSString
        let shown = links.map { ns.substring(with: NSRange(location: $0.location, length: $0.length)) }
        XCTAssertEqual(shown, ["Register your account",
                               "https://admin.example.com/register-user?registrationKey=abc-123",
                               "help@example.com", "www.example.org"])
        XCTAssertEqual(links[0].url.absoluteString, "https://admin.example.com/register-user?registrationKey=abc-123&x=1")
        XCTAssertEqual(links[2].url.scheme, "mailto")
        XCTAssertFalse(links.contains { $0.url.scheme == "javascript" })
    }

    func testNoLinksInPlainWords() {
        XCTAssertTrue(MessageLinks.find(in: "Thanks, see you tomorrow.").isEmpty)
    }
}

final class FullTextTests: XCTestCase {
    func testImagesAndHistoryKept() {
        let html = """
        <p>Thanks!</p><img src="cid:logo@x" alt="Acme logo"><img src="https://t.example.com/open.gif" width="1" height="1">
        <img src="https://cdn.example.com/sig/photo.png?v=2">
        <div>---------- Forwarded message ---------<br>From: A</div><blockquote>Original text</blockquote>
        """
        let full = MessageParser.fullText(fromHTML: html)
        XCTAssertTrue(full.contains("[image: Acme logo]"), full)
        XCTAssertTrue(full.contains("[image: photo.png]"), full)
        XCTAssertFalse(full.contains("open.gif"), full)
        XCTAssertTrue(full.contains("Forwarded message"), full)
        XCTAssertTrue(full.contains("Original text"), full)
        XCTAssertEqual(MessageParser.imageNames(inHTML: html), ["Acme logo", "photo.png"])
    }

    func testImageSlots() {
        let html = #"<p>Hi</p><img src="cid:logo@x" alt="Logo" width="120" height="40"><img src="https://t.x/p.gif" width="1" height="1"><p>Bye <img src="https://cdn.x/a.png"></p>"#
        let r = MessageParser.textWithImages(fromHTML: html)
        XCTAssertEqual(r.images.map(\.src), ["cid:logo@x", "https://cdn.x/a.png"])
        XCTAssertEqual(r.images[0].width, 120)
        XCTAssertEqual(r.text, "Hi\n\u{FFFC}0\u{FFFC}Bye \u{FFFC}1\u{FFFC}")
    }

    func testOutlookBlankParagraphsCollapse() {
        let html = "<p>Thank you</p><p>&nbsp;</p><p>\u{00A0}</p><div>\u{200B}</div><p>&nbsp;</p><br><br><p>Get Outlook</p>"
        XCTAssertEqual(MessageParser.fullText(fromHTML: html), "Thank you\n\nGet Outlook")
    }
}
