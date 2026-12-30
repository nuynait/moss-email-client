import XCTest
@testable import MossMailCore

final class ThreadGroupsTests: XCTestCase {
    func testCombinedStatusOrder() {
        XCTAssertEqual(ThreadGroups.combined([.waiting, .followUp, .replyOwed]), .replyOwed)
        XCTAssertEqual(ThreadGroups.combined([.replyOwed, .newResponse]), .newResponse)
        XCTAssertEqual(ThreadGroups.combined([.waiting, .followUp]), .followUp)
        XCTAssertEqual(ThreadGroups.combined([.waiting, .waiting]), .waiting)
        XCTAssertNil(ThreadGroups.combined([]))
        // Finished threads count only when nothing is open.
        XCTAssertEqual(ThreadGroups.combined([.done, .waiting]), .waiting)
        XCTAssertEqual(ThreadGroups.combined([.cancelled, .done, .cancelled]), .done)
        XCTAssertEqual(ThreadGroups.combined([.cancelled, .cancelled]), .cancelled)
    }

    func testNewGroupFromThreads() {
        let r = ThreadGroups.link(members: ["a", "b", "a"], editing: nil, groups: [])
        XCTAssertEqual(r.group?.threadIds, ["a", "b"])
        XCTAssertTrue(ThreadGroup.isGroupId(r.group!.id))
        XCTAssertEqual(r.save.count, 1)
        XCTAssertEqual(r.delete, [])
    }

    func testOneThreadIsNoGroup() {
        XCTAssertNil(ThreadGroups.link(members: ["a"], editing: nil, groups: []).group)
    }

    func testEditKeepsIdAndAsksForANewTitle() {
        var g = ThreadGroup(id: "g-1", threadIds: ["a", "b"])
        g.title = "Gift card voids"
        g.coversMessageIds = ["m1"]
        let r = ThreadGroups.link(members: ["a", "b", "c"], editing: "g-1", groups: [g])
        XCTAssertEqual(r.group?.id, "g-1")
        XCTAssertEqual(r.group?.threadIds, ["a", "b", "c"])
        XCTAssertNil(r.group?.coversMessageIds)
        XCTAssertEqual(r.group?.title, "Gift card voids")
    }

    func testUncheckingDownToOneDissolves() {
        let g = ThreadGroup(id: "g-1", threadIds: ["a", "b"])
        let r = ThreadGroups.link(members: ["a"], editing: "g-1", groups: [g])
        XCTAssertNil(r.group)
        XCTAssertEqual(r.delete, ["g-1"])
    }

    func testThreadsLeaveTheirOldGroup() {
        let other = ThreadGroup(id: "g-2", threadIds: ["c", "d", "e"])
        let small = ThreadGroup(id: "g-3", threadIds: ["f", "g"])
        // c moves over; g-3 merges in whole (both its threads were checked through its parent row).
        let r = ThreadGroups.link(members: ["a", "c", "f", "g"], editing: nil, groups: [other, small])
        XCTAssertEqual(r.delete, ["g-3"])
        XCTAssertEqual(r.save.first { $0.id == "g-2" }?.threadIds, ["d", "e"])
        XCTAssertEqual(r.group?.threadIds, ["a", "c", "f", "g"])
    }

    func testLeavingOneThreadBehindDissolvesThatGroup() {
        let other = ThreadGroup(id: "g-2", threadIds: ["c", "d"])
        let r = ThreadGroups.link(members: ["a", "c"], editing: nil, groups: [other])
        XCTAssertEqual(r.delete, ["g-2"])
    }

    func testAgentFile() {
        let ok = ThreadGroup.parseAgentFile(Data(#"{"title":"Harbor Pay gift card voids","headline":"Two support cases","full":"Long."}"#.utf8))
        XCTAssertEqual(ok?.title, "Harbor Pay gift card voids")
        XCTAssertNil(ThreadGroup.parseAgentFile(Data(#"{"headline":"x","full":"y"}"#.utf8)))
    }
}
