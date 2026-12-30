import XCTest
@testable import MossMailCore

final class SignaturesTests: XCTestCase {
    func testDefaultAndDraftBody() throws {
        var s = SignatureSettings()
        XCTAssertFalse(s.insertInNewDrafts)
        XCTAssertTrue(s.shareWithAgents)
        XCTAssertNil(s.defaultSignature)
        XCTAssertEqual(SignatureSettings.draftBody(with: nil), "")
        let work = Signature(id: "w", name: "Work", text: "Robin Hale\nJuniper\n")
        let short = Signature(id: "s", name: "Short", text: "Robin")
        s.signatures = [work, short]
        XCTAssertEqual(s.defaultSignature?.id, "w")
        s.defaultId = "s"
        XCTAssertEqual(s.defaultSignature?.id, "s")
        s.defaultId = "gone"
        XCTAssertEqual(s.defaultSignature?.id, "w")
        XCTAssertEqual(SignatureSettings.draftBody(with: work), "\n\nRobin Hale\nJuniper\n")
        XCTAssertEqual(SignatureSettings.draftBody(with: Signature(name: "Empty", text: "  \n")), "")
        let round = try JSONDecoder().decode(SignatureSettings.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(round, s)
    }

    func testSwapAtTheEnd() {
        var s = SignatureSettings()
        let work = Signature(id: "w", name: "Work", text: "Robin Hale\nHead of the Roastery\nhttps://juniper.example/")
        let short = Signature(id: "s", name: "Short", text: "Robin Hale")
        s.signatures = [work, short]
        let body = "Hi Dave,\n\nThe order is ready.\n\nThanks,\nRobin Hale\nHead of the Roastery\nhttps://juniper.example/\n"
        XCTAssertEqual(s.current(in: body)?.id, "w")
        let toShort = s.swap(in: body, to: short)
        XCTAssertEqual(toShort, "Hi Dave,\n\nThe order is ready.\n\nThanks,\nRobin Hale\n")
        XCTAssertEqual(s.current(in: toShort)?.id, "s")
        let none = s.swap(in: toShort, to: nil)
        XCTAssertEqual(none, "Hi Dave,\n\nThe order is ready.\n\nThanks,\n")
        XCTAssertNil(s.current(in: none))
        XCTAssertEqual(s.swap(in: none, to: work), body)
        XCTAssertEqual(s.following(work)?.id, "s")
        XCTAssertNil(s.following(short))
        XCTAssertEqual(s.following(nil)?.id, "w")
        // No sign-off and no signature: one blank line, then the signature.
        XCTAssertEqual(s.swap(in: "Done.", to: short), "Done.\n\nRobin Hale\n")
    }
}
