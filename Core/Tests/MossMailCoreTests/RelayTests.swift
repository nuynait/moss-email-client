import XCTest
@testable import MossMailCore

final class RelayTests: XCTestCase {
    /// An agent that cancels while the app is still working: the app answers into a closed connection. That must be a
    /// failed write, not the end of the process (it closed MOSS Mail once).
    func testAClientThatLeftDoesNotEndTheApp() throws {
        let path = "/tmp/mm-relay-\(UUID().uuidString.prefix(8)).sock"
        let answered = expectation(description: "answered into the closed connection")
        let server = RelayServer(path: path) { line in
            if String(decoding: line, as: UTF8.self).contains("slow") {
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                answered.fulfill()
                return Data(repeating: 0x61, count: 400_000)
            }
            return Data(#"{"ok": true}"#.utf8)
        }
        try server.start()
        defer { server.stop() }
        XCTAssertThrowsError(try Relay.send(["op": "slow"], path: path, timeout: 1))
        wait(for: [answered], timeout: 5)
        Thread.sleep(forTimeInterval: 0.2)
        XCTAssertEqual(try Relay.send(["op": "quick"], path: path, timeout: 2)["ok"] as? Bool, true)
    }
}
