import XCTest
@testable import MossMailCore

/// Layout kept from designed emails (cut down from Firebase's Crashlytics alert).
final class RichCardsTests: XCTestCase {
    let firebase = """
    <body style=background-color:#fff;>
    <div class=email-body style="border:1px solid #e0e0e0; background-color:#fff; max-width:600px;">
    <header><div style="text-align:left; padding-top:24px;">
    <div style="display:inline-block; vertical-align:middle;"><img src=https://x/firebase_128dp.png alt="Firebase logo" style="height:40px;"></div>
    <div style="color:rgba(0,0,0,.6); display:inline-block; font-size:30px;">Firebase</div>
    </div>
    <table style="border-spacing:0; width:100%;"><tbody><tr><td style="padding:24px;">
    <div><span style="font-size:14px; color:rgba(0,0,0,.6);">Campus Shop</span><span>•</span>
    <span><img src=https://x/platform_ios_grey@2x.png alt=iOS style="width:24px; height:24px;"></span>
    <span>com.example.campus.shop</span></div>
    <h1 style="font-size:20px; margin:0; font-weight:400;">Welcome to Crashlytics!</h1>
    </td><td style="text-align:right;"><img src=https://x/gear@2x.png alt="" style="height:24px; width:24px;"></td></tr></tbody></table>
    <div class=section-divider style="background-color:#e0e0e0; height:1px; width:92%;"></div>
    </header>
    <main><div style=padding-top:40px;>
    <table class=alert-card style="border-radius:8px; border:1px solid #e0e0e0; width:85%;"><tbody>
    <tr style=text-align:center><td style="background:#fff3e0; color:#c53929; padding:1.5em .75em;">
    <div style="text-align:center;"><img src=https://x/alert@2x.png alt="" width=60px height=60px></div>
    <h2 style="font-size:22px; font-weight:400; margin:0;">We've detected your first issue in <b>com.example.campus.shop</b>.</h2>
    <a href=https://console.firebase.google.com/x style="background:#c53929; color:#fff; border-radius:24px;">View issue details</a>
    </td></tr>
    <tr><td style="border-top:1px solid #e0e0e0; background:#fff; text-align:left;">
    <div style="font-weight:500;">[CampusShop-prod.debug.dylib] Log.swift</div>
    <div style="font-family:Courier,monospace; font-size:14px;">campus (0) - Push registration failed</div>
    </td></tr></tbody></table></div>
    <div style="padding:24px 24px 0;"><h2 style="font-size:20px; margin:0;">Next Steps:</h2></div>
    </main>
    <footer><div style="background-color:#fafafa; padding:24px;"><p style="text-align:center; margin:0;">Manage your <a href=https://x/alerts>Alert settings</a></p></div>
    <img src=https://x/google_footer@2x.png alt="Google LLC" style=width:100%;></footer>
    </div></body>
    """

    func testFirebaseAlert() {
        let doc = RichText.parse(firebase)
        let b = doc.blocks
        // The frame (a border round everything) is not a card; the logo sits in the heading line.
        XCTAssertEqual(b[0], .text([RichRun("\u{FFFC}", image: 0), RichRun(" "), RichRun("Firebase", large: true)]))
        XCTAssertEqual(b[1], .text([RichRun("Campus Shop• "), RichRun("\u{FFFC}", image: 1), RichRun(" com.example.campus.shop")]))
        XCTAssertEqual(b[2], .text([RichRun("Welcome to Crashlytics!", large: true)]))
        XCTAssertTrue(b.contains(.images([2])))  // the gear, alone on its line
        XCTAssertTrue(b.contains(.rule))          // the 1 px grey box
        guard let card = b.compactMap({ if case .card(let c) = $0 { return c }; return nil }).first else { return XCTFail("no card") }
        XCTAssertTrue(card.outlined)
        XCTAssertFalse(card.tinted)
        guard case .card(let alert) = card.blocks[0] else { return XCTFail("no tinted part: \(card.blocks)") }
        XCTAssertTrue(alert.tinted)
        XCTAssertTrue(alert.centered)
        XCTAssertTrue(alert.blocks.contains(.images([3])), "\(alert.blocks)")
        XCTAssertTrue(alert.blocks.contains(.text([RichRun("We've detected your first issue in ", large: true, accent: true),
                                                   RichRun("com.example.campus.shop", bold: true, large: true, accent: true),
                                                   RichRun(".", large: true, accent: true)])))
        XCTAssertTrue(alert.blocks.contains(.text([RichRun("View issue details", link: "https://console.firebase.google.com/x", button: true)])))
        XCTAssertTrue(card.blocks.contains(.text([RichRun("[CampusShop-prod.debug.dylib] Log.swift")])))
        XCTAssertTrue(b.contains(.text([RichRun("Next Steps:", bold: true, large: true)])))
        // A near-white footer box is not a card.
        XCTAssertTrue(b.contains(.text([RichRun("Manage your "), RichRun("Alert settings", link: "https://x/alerts")])))
        XCTAssertEqual(RichDocument.line(b[0]), " Firebase")
        // Images in order, also icons in lines and inside cards; icons by their tags' sizes.
        XCTAssertEqual(RichDocument.imageIndexes(b), [0, 1, 2, 3, 4])
        XCTAssertEqual(doc.images.map(\.isIcon), [true, true, true, false, false])
    }

    func testButtonCellAndPlainMailUnchanged() {
        // A coloured cell holding only a short link: a button, not a card.
        let doc = RichText.parse(##"<p>Hi Robin,</p><table><tr><td bgcolor="#1a73e8"><a href="https://x/go">Open the report</a></td></tr></table>"##)
        XCTAssertTrue(doc.blocks.contains(.text([RichRun("Open the report", link: "https://x/go", button: true)])))
        // Outlook's reply header (border-top only) and Gmail's quote (border-left) are no cards.
        let reply = RichText.parse(##"<p>Thanks</p><div style="border:none;border-top:solid #E1E1E1 1.0pt"><p><b>From:</b> Dave</p></div>"##)
        XCTAssertFalse(reply.blocks.contains { if case .card = $0 { return true }; return false })
    }

    /// A Gmail reply over a quoted Outlook email: Outlook's `p {margin:0}` (in the quote) keeps the quote's lines
    /// together but not the reply's paragraphs.
    func testQuotedStyleStaysInTheQuote() {
        let html = """
        <div dir="ltr"><p>Hi Dave,</p><p>Thanks for confirming the delivery.</p><p>Thank you,<br>Robin Hale</p></div>
        <div class="gmail_quote">On Tue, Dave wrote:<br><blockquote><style><!-- p {margin-top:0; margin-bottom:0} --></style>
        <p>Hello Amanda,</p><p>Tokenization was not enabled.</p></blockquote></div>
        """
        let b = RichText.parse(html).blocks
        XCTAssertEqual(Array(b.prefix(5)), [.text([RichRun("Hi Dave,")]), .blank, .text([RichRun("Thanks for confirming the delivery.")]),
                                           .blank, .text([RichRun("Thank you,")])])
        let hello = b.firstIndex(of: .text([RichRun("Hello Amanda,")]))!
        XCTAssertEqual(b[hello + 1], .text([RichRun("Tokenization was not enabled.")]))
    }
}
