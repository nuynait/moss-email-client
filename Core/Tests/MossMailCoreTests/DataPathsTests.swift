import XCTest
@testable import MossMailCore

final class DataPathsTests: XCTestCase {
    func testLayoutAndSessionRoot() {
        let p = DataPaths(sessionWorkdir: "/tmp/data/sessions/s-1/work")
        XCTAssertEqual(p.root, "/tmp/data")
        XCTAssertEqual(p.client(.personal), "/tmp/data/clients/personal.json")
        XCTAssertEqual(p.downloads, "/tmp/data/tmp/downloads")
        XCTAssertEqual(p.browserProfile, "/tmp/data/browser/setup")
        XCTAssertEqual(p.browserSockets, "/tmp/data/tmp/ab")
        let long = DataPaths(root: "/tmp/" + String(repeating: "x", count: 90))
        XCTAssertTrue(long.browserSockets.hasSuffix("/.config/mossmail/ab"))
    }

    func testMovesOldClientsOnlyWhereMissing() throws {
        let fm = FileManager.default
        let base = NSTemporaryDirectory() + "dp-\(UUID().uuidString)"
        defer { try? fm.removeItem(atPath: base) }
        let old = base + "/old"
        try fm.createDirectory(atPath: old + "/clients", withIntermediateDirectories: true)
        try Data("{\"installed\":{}}".utf8).write(to: URL(fileURLWithPath: old + "/clients/workspace.json"))
        try Data("{\"installed\":{}}".utf8).write(to: URL(fileURLWithPath: old + "/clients/personal.json"))
        let p = DataPaths(root: base + "/data")
        try fm.createDirectory(atPath: p.clients, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: URL(fileURLWithPath: p.client(.personal)))

        let moved = p.moveOldClients(from: old)
        XCTAssertEqual(moved, [p.client(.workspace)])
        XCTAssertFalse(fm.fileExists(atPath: old + "/clients/workspace.json"))
        XCTAssertEqual(try String(contentsOfFile: p.client(.personal), encoding: .utf8), "keep")
        XCTAssertTrue(fm.fileExists(atPath: old + "/clients/personal.json"))
        let mode = try fm.attributesOfItem(atPath: p.client(.workspace))[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }
}
