import XCTest
@testable import MossMailCore

final class RichTextTests: XCTestCase {
    let notice = """
    <html><head><style>p{margin:0}</style></head><body>
    <p>Hello Team,</p>
    <p>The legacy URLs are <b>expected</b> to be decommissioned.</p>
    <p><b><u>Portal URLs</u></b></p>
    <table border="1"><tr><th>Legacy URL</th><th>New URL</th></tr>
    <tr><td><a href="http://old.example.com">http://old.example.com</a></td><td><a href="https://new.example.com/">https://new.example.com/</a></td></tr></table>
    <p><b>Access</b></p>
    <ul><li>Credentials stay.<li>Roles stay.</li></ul>
    Please move before the date.
    <table><tr><td><b>Amandeep</b><br>Integration Manager</td><td><img src="cid:a@x" width="16" height="16"><img src="cid:b@x" width="16" height="16"></td></tr></table>
    <img src="https://t.example.com/p.gif" width="1" height="1">
    </body></html>
    """

    func testParagraphsBoldUnderlineTableAndList() {
        let doc = RichText.parse(notice)
        let b = doc.blocks
        XCTAssertEqual(b.first, .text([RichRun("Hello Team,")]))
        XCTAssertTrue(b.contains(.text([RichRun("The legacy URLs are "), RichRun("expected", bold: true), RichRun(" to be decommissioned.")])))
        XCTAssertTrue(b.contains(.text([RichRun("Portal URLs", bold: true, underline: true)])))
        guard case .table(let rows, let header)? = b.first(where: { if case .table = $0 { return true }; return false }) else {
            return XCTFail("no table")
        }
        XCTAssertTrue(header)
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0][0], [RichRun("Legacy URL", bold: true)])
        XCTAssertEqual(rows[1][1], [RichRun("https://new.example.com/", link: "https://new.example.com/")])
        XCTAssertTrue(b.contains(.bullet(level: 0, marker: "•", runs: [RichRun("Credentials stay.")])))
        XCTAssertTrue(b.contains(.bullet(level: 0, marker: "•", runs: [RichRun("Roles stay.")])))
        XCTAssertTrue(b.contains(.text([RichRun("Please move before the date.")])))
        // The signature's layout table is lines, its icons one row; the tracking pixel is gone.
        XCTAssertTrue(b.contains(.text([RichRun("Amandeep", bold: true)])))
        XCTAssertTrue(b.contains(.images([0, 1])))
        XCTAssertEqual(doc.images.count, 2)
        XCTAssertNil(doc.quoteStart)
    }

    func testOutlookTableWithCellBordersIsData() {
        // Outlook: border=0 on the table, the grid drawn on each cell (later cells drop the shared left/top line).
        let html = """
        <p class=MsoNormal>Please perform the transaction:</p>
        <table class=MsoNormalTable border=0 cellspacing=0 cellpadding=0 style="border-collapse:collapse">
        <tr><td style="border:solid windowtext 1.0pt;background:#729FCF"><p class=MsoNormal><b>Sr. No.</b></p></td>
        <td style="border:solid windowtext 1.0pt;border-left:none"><p class=MsoNormal><b>Serial No.</b></p></td></tr>
        <tr><td style="border:solid windowtext 1.0pt;border-top:none"><p class=MsoNormal>1</p></td>
        <td style="border-top:none;border-left:none;border-bottom:solid windowtext 1.0pt"><p class=MsoNormal>54465939</p></td></tr>
        </table>
        """
        let b = RichText.parse(html).blocks
        guard case .table(let rows, _)? = b.first(where: { if case .table = $0 { return true }; return false }) else {
            return XCTFail("no table: \(b)")
        }
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0][1], [RichRun("Serial No.", bold: true)])
        XCTAssertEqual(rows[1][1], [RichRun("54465939")])
    }

    func testBorderedButtonsAndPicturesStayLayout() {
        // One row of two outlined buttons: buttons, not a table.
        let buttons = RichText.parse(#"<table border="0"><tr><td style="border:1px solid #3e63dd"><a href="https://a.example/">Accept</a></td><td style="border:1px solid #3e63dd"><a href="https://b.example/">Decline</a></td></tr></table>"#)
        XCTAssertFalse(buttons.blocks.contains { if case .table = $0 { return true }; return false })
        // Bordered cells with pictures, two rows: layout (pictures inside a data table's cells would be lost).
        let pictures = RichText.parse(#"<table border="0"><tr><td style="border:1px solid #ddd"><img src="cid:a" width="80" height="80" alt="a"></td><td style="border:1px solid #ddd"><img src="cid:b" width="80" height="80" alt="b"></td></tr><tr><td style="border:1px solid #ddd">One</td><td style="border:1px solid #ddd">Two</td></tr></table>"#)
        XCTAssertFalse(pictures.blocks.contains { if case .table = $0 { return true }; return false })
        XCTAssertEqual(pictures.images.count, 2)
    }

    func testNumberedAndNestedLists() {
        let doc = RichText.parse("<ol><li>One</li><li>Two<ul><li>Inner</li></ul></li></ol>")
        XCTAssertEqual(doc.blocks, [.bullet(level: 0, marker: "1.", runs: [RichRun("One")]),
                                    .bullet(level: 0, marker: "2.", runs: [RichRun("Two")]),
                                    .bullet(level: 1, marker: "◦", runs: [RichRun("Inner")])])
    }

    func testGmailQuoteIsCut() {
        let doc = RichText.parse(#"<div>Sounds good.</div><div class="gmail_quote"><div>On Mon, Dave wrote:</div><blockquote>old</blockquote></div>"#)
        XCTAssertEqual(doc.visibleBlocks, [.text([RichRun("Sounds good.")])])
        XCTAssertEqual(doc.quotedMessages, 1)
    }

    func testOutlookReplyHeaderIsCut() {
        let html = """
        <p class=MsoNormal>Thanks, will do.</p><p class=MsoNormal>&nbsp;</p>
        <div style="border:none;border-top:solid #E1E1E1 1.0pt"><p class=MsoNormal><b>From:</b> Dave</p>
        <p class=MsoNormal><b>Sent:</b> Monday</p><p class=MsoNormal><b>Subject:</b> Re: x</p></div><p>old text</p>
        """
        let doc = RichText.parse(html)
        XCTAssertEqual(doc.visibleBlocks, [.text([RichRun("Thanks, will do.")])])
        XCTAssertEqual(doc.quotedMessages, 1)
    }

    func testStyleAttributesAndBlankParagraphs() {
        let doc = RichText.parse(#"<p><span style="font-weight: 700">Bold</span> and <span style="text-decoration: underline">under</span></p><p>&nbsp;</p><p>&#8203;</p><p>Next</p>"#)
        XCTAssertEqual(doc.blocks, [.text([RichRun("Bold", bold: true), RichRun(" and "), RichRun("under", underline: true)]),
                                    .blank, .text([RichRun("Next")])])
    }

    func testSignatureUnderscoresAreNotAQuote() {
        let doc = RichText.parse("<p>Please move.</p><p>____________________________________</p><p><b>Thanks and Regards,</b></p>")
        XCTAssertNil(doc.quoteStart)
        let outlook = RichText.parse("<p>Ok.</p><p>________________________________</p><p><b>From:</b> Dave</p><p><b>Sent:</b> Mon</p>")
        XCTAssertEqual(outlook.visibleBlocks, [.text([RichRun("Ok.")])])
    }


    func testOutlookParagraphsAreLines() {
        let desktop = RichText.parse("<p class=MsoNormal>Hi Dave,</p><p class=MsoNormal>&nbsp;</p><p class=MsoNormal>Line one</p><p class=MsoNormal>Line two</p>")
        XCTAssertEqual(desktop.blocks, [.text([RichRun("Hi Dave,")]), .blank, .text([RichRun("Line one")]), .text([RichRun("Line two")])])
        let web = RichText.parse("<style>P {margin-top:0;margin-bottom:0;}</style><p>A</p><p>B</p><p><br></p><p>C</p>")
        XCTAssertEqual(web.blocks, [.text([RichRun("A")]), .text([RichRun("B")]), .blank, .text([RichRun("C")])])
        // Ordinary paragraphs keep their space.
        XCTAssertEqual(RichText.parse("<p>A</p><p>B</p>").blocks, [.text([RichRun("A")]), .blank, .text([RichRun("B")])])
    }

    func testOutlookWebDivsWithIndentAndInlineLink() {
        let html = #"<div>TransIT URL : <a href="https://g.example.com/s">\#nhttps://g.example.com/s</a>&nbsp;&nbsp;</div><div>&nbsp; &nbsp; &nbsp; Port : 443</div>"#
        XCTAssertEqual(RichText.parse(html).blocks, [.text([RichRun("TransIT URL : "), RichRun("https://g.example.com/s", link: "https://g.example.com/s")]),
                                                    .text([RichRun("Port : 443")])])
    }


    func testDecodeEntities() {
        XCTAssertEqual(MessageParser.decodeEntities("Tom &amp; Jerry&#39;s &lt;b&gt; &quot;x&quot;&nbsp;y"), "Tom & Jerry's <b> \"x\" y")
        XCTAssertEqual(MessageParser.decodeEntities("&#8364;5 &#9999999; AT&T & co; a&b;c"), "€5 &#9999999; AT&T & co; a&b;c")
        XCTAssertEqual(MessageParser.decodeEntities("&amp;lt; stays one step"), "&lt; stays one step")
        XCTAssertEqual(MessageParser.decodeEntities("no entities"), "no entities")
        XCTAssertEqual(MessageParser.decodeEntities("ends &amp"), "ends &amp")
        // Preheader padding: a joiner right after each `;`.
        XCTAssertEqual(MessageParser.decodeEntities("this&#160;\u{200C}&#160;\u{200C}x"), "this\u{00A0}\u{200C}\u{00A0}\u{200C}x")
    }

    func testPreBecomesOneCodeBlock() {
        let html = "<p>Run this:</p><pre style=\"x\"><code>let a = 1\n    if a {\n\n    }</code></pre><p>Thanks</p>"
        let blocks = RichText.parse(html).blocks.filter { $0 != .blank }
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(blocks[1], .code(["let a = 1", "    if a {", "", "    }"]), "indentation and blank lines stay")
    }
}
