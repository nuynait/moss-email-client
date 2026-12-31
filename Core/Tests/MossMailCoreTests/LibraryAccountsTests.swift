import XCTest
@testable import MossMailCore

/// Several accounts in one library (DESIGN.md §46).
final class LibraryAccountsTests: XCTestCase {
    private var folder: DataFolder!

    override func setUpWithError() throws {
        folder = DataFolder(path: NSTemporaryDirectory() + "mm-accounts-\(UUID().uuidString)")
        try folder.initialize(by: "test")
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: folder.path) }

    @discardableResult
    private func add(_ email: String, _ name: String?, day: Double, signedIn: Bool = true, removed: Bool = false) throws -> AccountRecord {
        var a = AccountRecord(email: email, createdAt: Date(timeIntervalSince1970: day * 86_400))
        a.name = name
        a.removedAt = removed ? Date(timeIntervalSince1970: 0) : nil
        try MailStore(folder: folder, accountId: a.id).saveAccount(a)
        if signedIn { try TokenFile.save("x", email: email, scope: nil, folder: folder, accountId: a.id, kind: .sync) }
        return a
    }

    func testOrderAndRemoved() throws {
        let work = try add("robin@juniper.example", "Work", day: 1), home = try add("robin.hale@gmail.example", "Personal", day: 2)
        let club = try add("club@juniper.example", "Club", day: 3)
        try add("old@juniper.example", "Old", day: 0, removed: true)
        try add("out@juniper.example", nil, day: 0, signedIn: false)
        XCTAssertEqual(LibraryAccounts(folder, order: []).active, [work, home, club])
        let l = LibraryAccounts(folder, order: [home.id, "a-gone", work.id])
        XCTAssertEqual(l.active.map(\.title), ["Personal", "Work", "Club"], "a new one goes to the end")
        XCTAssertEqual(l.removed.map(\.email), ["old@juniper.example", "out@juniper.example"])
        XCTAssertEqual(LibraryAccounts(folder, order: [], signedInOnly: false).active.count, 4)
    }

    func testNewEmailChangesItsAccount() throws {
        let work = try add("robin@juniper.example", "Work", day: 1), home = try add("robin.hale@gmail.example", "Personal", day: 2)
        func sign(_ a: AccountRecord, _ text: String) throws {
            var s = SignatureSettings()
            s.signatures = [Signature(name: "Mine", text: text)]
            s.defaultId = s.signatures[0].id
            try MailStore(folder: folder, accountId: a.id).saveSignatures(s)
        }
        try sign(work, "Robin Hale\nJuniper Coffee")
        try sign(home, "Robin")
        let mine = DraftStore(folder: folder, accountId: work.id), theirs = DraftStore(folder: folder, accountId: home.id)
        func draft(_ kind: DraftRecord.Kind, _ body: String) throws -> String {
            let r = DraftRecord(kind: kind, from: work.email, to: ["clinic@elmstreet.example"], subject: "Check-up", createdBy: "claude")
            try mine.create(r, body: body)
            try mine.settle(r.draftId, keep: 5)
            try mine.setStatus(r.draftId, .sendRequested, requestedBy: "claude")
            return r.draftId
        }
        let id = try draft(.new, "Hello,\n\nCould I come later?\n\nRobin Hale\nJuniper Coffee")
        let moved = try mine.move(id, to: theirs, email: home.email)
        XCTAssertNil(mine.load(id))
        XCTAssertFalse(mine.has(id))
        XCTAssertEqual(theirs.load(id)?.rev, moved.rev)
        XCTAssertEqual(moved.from, home.email)
        XCTAssertEqual(moved.status, .sendRequested, "the question goes on")
        XCTAssertEqual(moved.sendRequestedBy, "claude")
        XCTAssertEqual(theirs.versions(id).count, 1)
        XCTAssertEqual(theirs.body(id).trimmingCharacters(in: .newlines), "Hello,\n\nCould I come later?\n\nRobin")
        // Without a signature nothing in the text changes, and nor does the revision.
        let plain = try draft(.new, "Hello")
        XCTAssertEqual(try mine.move(plain, to: theirs, email: home.email).rev, 1)
        XCTAssertEqual(theirs.body(plain), "Hello")
        // A reply belongs to the mail it answers.
        let reply = try draft(.reply, "Yes")
        XCTAssertThrowsError(try mine.move(reply, to: theirs, email: home.email))
        XCTAssertNotNil(mine.load(reply))
        XCTAssertThrowsError(try mine.move("d-gone", to: theirs, email: home.email))
    }

    func testFindingAnAccount() throws {
        let work = try add("robin@juniper.example", "Work", day: 1), home = try add("robin.hale@gmail.example", "Personal", day: 2)
        let l = LibraryAccounts(folder, order: [])
        for t in ["work", "Work ", "wo", "robin@juniper.example", work.id] { XCTAssertEqual(l.find(t), .one(work), t) }
        XCTAssertEqual(l.find("pers"), .one(home))
        XCTAssertEqual(l.find("robin"), .several([work, home]))
        XCTAssertEqual(l.find("bank"), .none)
        XCTAssertEqual(l.find(""), .none)
    }

    func testAPersonalClientMovesIntoItsAccountAndAWorkspaceOneStays() throws {
        let a = try add("robin@juniper.example", "Work", day: 1)
        let c = AccountClient(folder: folder, accountId: a.id)
        for kind in GoogleClientKind.allCases {
            try folder.write(Data(#"{"installed":{"client_id":"\#(kind.rawValue)"}}"#.utf8), to: DataPaths(root: folder.path).client(kind))
            try c.keep(kind)
            XCTAssertEqual(try c.load(kind).clientId, kind.rawValue)
            XCTAssertEqual(FileManager.default.fileExists(atPath: DataPaths(root: folder.path).client(kind)), kind == .workspace)
        }
    }

    func testAnAgentClientOfAnotherPersonalAccountIsNotUsed() throws {
        var a = try add("robin@juniper.example", "Work", day: 1)
        try folder.write(Data(#"{"installed":{"client_id":"g"}}"#.utf8), to: DataPaths(root: folder.path).agentClient)
        XCTAssertTrue(AgentGmail(folder: folder, accountId: a.id).hasClient)
        a.clientKind = .personal
        try MailStore(folder: folder, accountId: a.id).saveAccount(a)
        XCTAssertFalse(AgentGmail(folder: folder, accountId: a.id).hasClient)
    }

    func testTheOrderIsKeptInTheLibrary() throws {
        let domain = "mossmail-test-\(UUID().uuidString)", store = UserDefaults(suiteName: domain)!
        defer { store.removePersistentDomain(forName: domain) }
        store.set(["a-2", "a-1"], forKey: "accountOrder")
        LibrarySettings(store: store, domain: domain).follow(folder)
        store.removeObject(forKey: "accountOrder")
        store.set("/elsewhere", forKey: LibrarySettings.ownerKey)
        LibrarySettings(store: store, domain: domain).follow(folder)
        XCTAssertEqual(store.stringArray(forKey: "accountOrder"), ["a-2", "a-1"])
    }
}
