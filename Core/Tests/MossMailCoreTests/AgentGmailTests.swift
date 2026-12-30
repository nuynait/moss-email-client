import XCTest
@testable import MossMailCore

final class AgentGmailTests: XCTestCase {
    func testPacificDayAndReset() {
        // 2026-12-11 02:30 Toronto = 2026-12-10 23:30 Pacific: still the 10th; resets at 03:00 Toronto.
        let iso = ISO8601DateFormatter()
        let t = iso.date(from: "2026-12-11T07:30:00Z")!
        XCTAssertEqual(AgentUsage.day(of: t), "2026-12-10")
        XCTAssertEqual(iso.string(from: AgentUsage.nextReset(after: t)), "2026-12-11T08:00:00Z")
        let after = iso.date(from: "2026-12-11T08:00:01Z")!
        XCTAssertEqual(AgentUsage.day(of: after), "2026-12-11")
    }

    func testUsageCounts() {
        var u = AgentUsage(day: "2026-12-11")
        XCTAssertEqual(AgentUsage.cost(of: "search_threads"), 10)
        XCTAssertEqual(AgentUsage.cost(of: "get_thread"), 1)
        u.used = 4_995
        XCTAssertFalse(u.limitReached)
        u.limitReachedAt = Date()
        XCTAssertTrue(u.limitReached)
    }

    func testReplyParsing() {
        let plain = #"{"jsonrpc":"2.0","id":3,"result":{"tools":[]}}"#
        XCTAssertNotNil(GmailMCPClient.message(in: plain, sse: false, id: 3)?["result"])
        let sse = "event: message\r\ndata: {\"jsonrpc\":\"2.0\",\"method\":\"notifications/progress\"}\r\n\r\nevent: message\r\ndata: {\"jsonrpc\":\"2.0\",\"id\":7,\"result\":{\"content\":[{\"type\":\"text\",\"text\":\"hi\"}]}}\r\n\r\n"
        let m = GmailMCPClient.message(in: sse, sse: true, id: 7)
        XCTAssertEqual(GmailMCPClient.text(of: m?["result"] as? [String: Any] ?? [:]), "hi")
    }

    func testDailyLimitFailure() {
        let f = GmailMCPClient.httpFailure(429, #"{"error":{"code":429,"message":"Quota exceeded for quota metric 'Requests' and limit 'Requests per day'"}}"#)
        XCTAssertEqual(f.kind, .dailyLimit)
        XCTAssertEqual(GmailMCPClient.httpFailure(429, "slow down").kind, .rateLimited)
    }
}
