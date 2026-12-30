import XCTest
@testable import MossMailCore

final class ImageTagTests: XCTestCase {
    /// Tags as Firebase and Outlook send them.
    func testSizesFromStyleAndPxAttributes() {
        let html = """
        <img src=https://www.gstatic.com/a/firebase_128dp.png alt="Firebase logo" style="margin:auto; height:40px; max-height:40px; min-height:40px;">
        <img src=https://www.gstatic.com/a/platform_ios_grey@2x.png alt=iOS style="width:24px; height:24px; margin-left:0;">
        <img src=https://www.gstatic.com/a/alert@2x.png alt="" aria-hidden=true width=60px height=60px>
        <img src=https://www.gstatic.com/a/google_footer@2x.png alt="Google LLC" style=width:100%;>
        <img width="154" height="54" style="width: 154px; height: 54px;" src="cid:b2a2bb56">
        """
        let images = MessageParser.textWithImages(fromHTML: html).images
        XCTAssertEqual(images.map(\.src).first, "https://www.gstatic.com/a/firebase_128dp.png")
        XCTAssertEqual(images.map(\.width), [nil, 24, 60, nil, 154])
        XCTAssertEqual(images.map(\.height), [40, 24, 60, nil, 54])
        XCTAssertEqual(MessageParser.remoteImageCount(in: html), 4)
        // The formatted text view reads the same sizes.
        let rich = RichText.parse(html).images
        XCTAssertEqual(rich.map(\.width), [nil, 24, 60, nil, 154])
        XCTAssertEqual(rich.map(\.height), [40, 24, 60, nil, 54])
    }

    func testContentIdsReplaced() {
        let html = #"<p>Carter</p><img size="771" src="cid:8992286d-fb31"><img src='cid:abc' width=10><img src="cid:missing">"#
        XCTAssertEqual(MessageParser.contentIds(in: html), ["8992286d-fb31", "abc", "missing"])
        let out = MessageParser.replacingContentIds(in: html, with: ["8992286d-fb31": "data:image/png;base64,AAA", "abc": "data:image/png;base64,BBB"])
        XCTAssertEqual(out, #"<p>Carter</p><img size="771" src="data:image/png;base64,AAA"><img src="data:image/png;base64,BBB" width=10><img src="cid:missing">"#)
        XCTAssertEqual(MessageParser.remoteImageCount(in: html), 0)
    }
}
