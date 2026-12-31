import XCTest
@testable import MossMailCore

/// Updating a library after an app update (DESIGN.md §45): the real steps on a library as version 1.0.2 left it, and
/// made-up steps for everything that can go wrong.
final class LibraryUpdateTests: XCTestCase {
    private var folder: DataFolder!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        folder = DataFolder(path: NSTemporaryDirectory() + "mm-update-\(UUID().uuidString)")
        try folder.initialize(by: "test")
        try setFormat(1)
        try write("accounts/a-1/account.json", ["version": 1, "id": "a-1", "email": "robin@juniper.example", "mossLabelName": "tracked",
                                                "createdAt": "2026-12-01T09:00:00Z", "fromLater": ["x": 1]])
        try write("accounts/a-1/auth/sync.json", ["refreshToken": "x", "email": "robin@juniper.example", "savedAt": "2026-12-01T09:00:00Z"])
        try write("settings.json", ["version": 1, "settings": ["look": "terminal", "notifyTrackedReplies": true, "notifyTrackedAfterSummary": false,
                                                               "notifyThreadReplies": true, "notifyAllMail": false]])
    }

    override func tearDown() { try? fm.removeItem(atPath: folder.path) }

    private func setFormat(_ n: Int) throws {
        var m = DataFolderMarker(volumeUUID: "x", createdAt: Date(timeIntervalSince1970: 0), createdBy: "test")
        m.format = n
        try JSONCoding.encoder.encode(m).write(to: URL(fileURLWithPath: folder.markerPath))
    }

    private func write(_ path: String, _ json: [String: Any]) throws { try folder.write(LibraryFiles.data(json), to: folder.path + "/" + path) }
    private func read(_ path: String) -> [String: Any] { (try? LibraryFiles.json(folder, path)) ?? [:] }
    private var format: Int { if case .ready(let i) = folder.check() { return i.marker.format }; return -1 }
    private var leftovers: Bool { fm.fileExists(atPath: folder.path + "/migrations") }
    /// Every file in the library but the event log, to compare before and after.
    private func everything() -> [String: Data] {
        var out: [String: Data] = [:]
        for case let p as String in fm.enumerator(atPath: folder.path)! where !p.hasPrefix("logs") {
            if let d = fm.contents(atPath: folder.path + "/" + p) { out[p] = d }
        }
        return out
    }

    // MARK: the real steps

    func testTheStepsAreComplete() {
        XCTAssertEqual(LibraryMigrations.all.map(\.number), Array(2...DataFolderMarker.currentFormat), "one step per number, in order")
        XCTAssertEqual(Set(LibraryMigrations.all.map(\.name)).count, LibraryMigrations.all.count)
        for m in LibraryMigrations.all where m.agentCanHelp { XCTAssertGreaterThan(m.guide.count, 200, "\(m.name) needs a guide for an agent") }
    }

    func testANewLibraryHasNothingToDo() throws {
        let new = DataFolder(path: folder.path + "-new")
        defer { try? fm.removeItem(atPath: new.path) }
        let info = try new.initialize(by: "test")
        XCTAssertEqual(info.marker.format, DataFolderMarker.currentFormat)
        XCTAssertFalse(LibraryUpdater.needsRun(new, format: info.marker.format))
        XCTAssertNil(LibraryUpdater.blocked(new))
    }

    func testAnOldLibraryGetsItsNotificationsAndAsksForTheName() throws {
        let u = LibraryUpdater(folder: folder, appVersion: "2")
        XCTAssertTrue(LibraryUpdater.needsRun(folder, format: 1))
        XCTAssertNotNil(LibraryUpdater.blocked(folder))
        XCTAssertEqual(u.run(), .page(number: 4, name: "accountNames"))
        XCTAssertEqual(format, 3)
        XCTAssertFalse(leftovers)
        XCTAssertNil(LibraryUpdater.blocked(folder), "a page doesn't keep the command line tool away")

        let a = try XCTUnwrap(folder.readJSON(AccountRecord.self, at: folder.accountPath("a-1") + "/account.json"))
        XCTAssertEqual(a.email, "robin@juniper.example")
        XCTAssertTrue(a.notify.trackedReplies && a.notify.threadReplies)
        XCTAssertFalse(a.notify.afterSummary || a.notify.allMail)
        XCTAssertNotNil(read("accounts/a-1/account.json")["fromLater"], "what a step doesn't know stays")
        XCTAssertEqual(read("settings.json")["settings"] as? [String: String], ["look": "terminal"])

        // Half an answer: nothing is stored, the page asks again.
        guard case .failed(let f) = u.answer(4, ["a-1": ["name": "Work", "description": " "]]) else { return XCTFail() }
        XCTAssertTrue(f.restored && f.why.contains("no description"))
        XCTAssertNil(read("accounts/a-1/account.json")["name"])
        XCTAssertEqual(u.answer(4, ["a-1": ["name": " Work ", "description": "Juniper Coffee", "color": "purple"]]), .ready(failed: []))
        XCTAssertEqual(format, 4)
        let named = try XCTUnwrap(folder.readJSON(AccountRecord.self, at: folder.accountPath("a-1") + "/account.json"))
        XCTAssertEqual([named.name, named.description, named.color?.rawValue], ["Work", "Juniper Coffee", "purple"])
        XCTAssertFalse(leftovers)
    }

    func testALibraryThatNeverHadASettingGetsTheUsualNotifications() throws {
        try folder.remove(folder.path + "/settings.json")
        _ = LibraryUpdater(folder: folder, appVersion: "2").run()
        XCTAssertEqual(folder.readJSON(AccountRecord.self, at: folder.accountPath("a-1") + "/account.json")?.notifications, AccountNotifications())
        XCTAssertFalse(fm.fileExists(atPath: folder.path + "/settings.json"))
    }

    func testAnAccountThatWasSignedOutIsNotAskedForAName() throws {
        try folder.remove(folder.path + "/accounts/a-1/auth/sync.json")
        XCTAssertEqual(LibraryUpdater(folder: folder, appVersion: "2").run(), .ready(failed: []))
        let l = LibraryAccounts(folder, order: [])
        XCTAssertEqual(l.active, [])
        XCTAssertEqual(l.removed.map(\.email), ["robin@juniper.example"])
    }

    private func mode(_ path: String) -> Int? { (try? fm.attributesOfItem(atPath: folder.path + "/" + path))?[.posixPermissions] as? Int }

    func testEveryAccountGetsItsOwnGoogleClient() throws {
        var a = read("accounts/a-1/account.json")
        a["clientKind"] = "personal"
        try write("accounts/a-1/account.json", a)
        try write("accounts/a-1/auth/agent.json", ["refreshToken": "y"])
        try write("clients/personal.json", ["installed": ["client_id": "p"]])
        try write("clients/workspace.json", ["installed": ["client_id": "w"]])
        try write("clients/agent.json", ["installed": ["client_id": "g"]])
        _ = LibraryUpdater(folder: folder, appVersion: "2").run()
        XCTAssertEqual((read("accounts/a-1/auth/client.json")["installed"] as? [String: String])?["client_id"], "p")
        XCTAssertEqual((read("accounts/a-1/auth/agent-client.json")["installed"] as? [String: String])?["client_id"], "g")
        XCTAssertEqual(mode("accounts/a-1/auth/client.json"), 0o600)
        XCTAssertFalse(LibraryFiles.has(folder, "clients/personal.json"), "it works only for this account")
        XCTAssertFalse(LibraryFiles.has(folder, "clients/agent.json"))
        XCTAssertTrue(LibraryFiles.has(folder, "clients/workspace.json"))
        XCTAssertFalse(leftovers, "no copy of a secret stays")
    }

    func testAWorkspaceClientStaysForTheNextAccount() throws {
        try write("clients/workspace.json", ["installed": ["client_id": "w"]])
        _ = LibraryUpdater(folder: folder, appVersion: "2").run()
        XCTAssertTrue(LibraryFiles.has(folder, "clients/workspace.json") && LibraryFiles.has(folder, "accounts/a-1/auth/client.json"))
    }

    func testWithoutAccountsOrWithNamesThePageIsLeftOut() throws {
        try folder.remove(folder.path + "/accounts/a-1")
        XCTAssertEqual(LibraryUpdater(folder: folder, appVersion: "2").run(), .ready(failed: []))
        XCTAssertEqual(format, DataFolderMarker.currentFormat)
    }

    func testADamagedAccountStopsWithTheFileInTheReason() throws {
        try folder.write(Data("{ not json".utf8), to: folder.path + "/accounts/a-1/account.json")
        let before = everything()
        guard case .failed(let f) = LibraryUpdater(folder: folder, appVersion: "2").run() else { return XCTFail() }
        XCTAssertEqual(f.number, 4, "the optional ones don't stop it, the names do")
        XCTAssertTrue(f.why.contains("accounts/a-1/account.json"))
        XCTAssertEqual(everything()["accounts/a-1/account.json"], before["accounts/a-1/account.json"])
    }

    // MARK: made-up steps

    /// Sets `value` in v.json; `fails` says for which tries `up` throws after it has changed the file.
    private func step(_ n: Int, optional: Bool = false, fails: Counter = Counter(0), downFails: Counter = Counter(0)) -> LibraryMigration {
        LibraryMigration(number: n, name: "step-\(n)", title: "Step \(n)", step: .background, optional: optional,
                         missing: { f in (try LibraryFiles.json(f, "v\(n).json")?["value"] as? Int) == n ? [] : ["v\(n).json has no value \(n)"] },
                         up: { run in
                             try run.editJSON("v\(n).json") { $0["value"] = n }
                             try run.editJSON("new\(n).json") { $0["made"] = true }
                             if fails.use() { throw MigrationError("disk said no") }
                         },
                         down: { run in
                             if downFails.use() { throw MigrationError("still no") }
                             try run.putBack()
                         },
                         guide: "")
    }

    private func updater(_ steps: [LibraryMigration], app: String = "2") -> LibraryUpdater {
        LibraryUpdater(folder: folder, appVersion: app, steps: steps, target: steps.last!.number)
    }

    func testItFailsOnceAndWorksTheSecondTime() throws {
        try write("v2.json", ["value": 0, "mine": "kept"])
        XCTAssertEqual(updater([step(2, fails: Counter(1))]).run(), .ready(failed: []))
        XCTAssertEqual(format, 2)
        XCTAssertEqual(read("v2.json")["mine"] as? String, "kept")
        XCTAssertFalse(leftovers)
    }

    func testARequiredOneThatFailsTwiceLeavesEverythingAsItWas() throws {
        try write("v2.json", ["value": 0])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: folder.path + "/v2.json")
        let before = everything()
        let u = updater([step(2, fails: Counter(2)), step(3)])
        guard case .failed(let f) = u.run() else { return XCTFail() }
        XCTAssertTrue(f.restored)
        XCTAssertEqual(f.why, "disk said no")
        XCTAssertEqual(everything(), before, "also the file that `up` made is gone")
        XCTAssertEqual((try fm.attributesOfItem(atPath: folder.path + "/v2.json"))[.posixPermissions] as? Int, 0o600)
        XCTAssertFalse(leftovers, "the old values end with the attempt")
        // "Try Again".
        XCTAssertEqual(u.run(), .ready(failed: []))
        XCTAssertEqual(format, 3)
    }

    func testAnOptionalOneDoesNotStopTheNextAndWaitsForTheNextVersion() throws {
        let fails = Counter(2)
        let steps = [step(2, optional: true, fails: fails), step(3)]
        guard case .ready(let open) = updater(steps).run() else { return XCTFail() }
        XCTAssertEqual(open.map(\.number), [2])
        XCTAssertEqual(format, 3)
        XCTAssertNil(read("v2.json")["value"])
        XCTAssertEqual(read("v3.json")["value"] as? Int, 3)
        // The same version doesn't try again at every start.
        guard case .ready(let still) = updater(steps).run() else { return XCTFail() }
        XCTAssertEqual(still.map(\.number), [2])
        XCTAssertNil(read("v2.json")["value"])
        XCTAssertEqual(updater(steps, app: "3").run(), .ready(failed: []))
        XCTAssertEqual(read("v2.json")["value"] as? Int, 2)
        XCTAssertFalse(leftovers)
    }

    /// A damaged file can stop several steps: once it is repaired, the optional ones don't wait for the next version.
    func testAfterARepairTheOptionalOnesRunToo() throws {
        let steps = [step(2, optional: true, fails: Counter(2)), step(3)]
        _ = updater(steps).run()
        XCTAssertEqual(updater(steps).run(again: true), .ready(failed: []))
        XCTAssertEqual(read("v2.json")["value"] as? Int, 2)
        XCTAssertFalse(leftovers)
    }

    func testTryAgainOnAnOptionalOne() throws {
        let u = updater([step(2, optional: true, fails: Counter(3))])
        _ = u.run()
        XCTAssertTrue(u.tryAgain(2), "fails once more, then works")
        XCTAssertEqual(u.openFailures(), [])
        XCTAssertFalse(leftovers)
    }

    /// The Mac goes off while `up` runs: the files are half changed and the note that it started is there.
    private func interrupt(_ n: Int) throws {
        let run = MigrationRun(folder: folder, number: n, answers: [:])
        try folder.writeJSON(LibraryUpdater.Started(number: n, name: "step-\(n)", at: Date(), app: "2"), to: LibraryUpdater.dir(folder, n) + "/run.json")
        try run.editJSON("v\(n).json") { $0["value"] = "half" }
        try run.editJSON("made.json") { $0["x"] = 1 }
    }

    func testAfterACrashItIsPutBackAndRunsAgain() throws {
        try write("v2.json", ["value": 0, "mine": "kept"])
        try interrupt(2)
        XCTAssertEqual(read("v2.json")["value"] as? String, "half")
        XCTAssertEqual(updater([step(2)]).run(), .ready(failed: []))
        XCTAssertEqual(read("v2.json")["value"] as? Int, 2)
        XCTAssertEqual(read("v2.json")["mine"] as? String, "kept")
        XCTAssertFalse(fm.fileExists(atPath: folder.path + "/made.json"))
        XCTAssertFalse(leftovers)
    }

    func testACrashAfterTheNumberWasRaisedOnlyCleansUp() throws {
        try interrupt(2)
        try write("v2.json", ["value": 2])
        try setFormat(2)
        XCTAssertEqual(updater([step(2)]).run(), .ready(failed: []))
        XCTAssertEqual(read("v2.json")["value"] as? Int, 2)
        XCTAssertFalse(leftovers)
    }

    func testWhenPuttingBackFailsTooTheOldFilesStay() throws {
        try write("v2.json", ["value": 0])
        let u = updater([step(2, fails: Counter(1), downFails: Counter(2))])
        guard case .failed(let f) = u.run() else { return XCTFail() }
        XCTAssertFalse(f.restored, "the page must not say that everything is as before")
        XCTAssertTrue(f.why.contains("disk said no") && f.why.contains("still no"))
        XCTAssertTrue(fm.fileExists(atPath: folder.path + "/migrations/2/old/files/v2.json"))
        guard case .failed(let again) = u.run() else { return XCTFail() }
        XCTAssertFalse(again.restored)
        // The third time it works: put back, then done.
        XCTAssertEqual(u.run(), .ready(failed: []))
        XCTAssertEqual(read("v2.json")["value"] as? Int, 2)
        XCTAssertFalse(leftovers)
    }

    func testAnAgentsRepairIsCheckedAndItsOldFilesEndWithIt() throws {
        try write("v2.json", ["value": 0])
        let u = updater([step(2, fails: Counter(99)), step(3)])
        guard case .failed = u.run() else { return XCTFail() }
        try u.keepForAgent(2, "v2.json")
        XCTAssertEqual(try u.checkRepair(2), ["v2.json has no value 2"])
        try write("v2.json", ["value": 7])
        try u.keepForAgent(2, "v2.json")
        XCTAssertEqual(u.agentChanged(2), ["v2.json"])
        try u.undoAgent(2)
        XCTAssertEqual(read("v2.json")["value"] as? Int, 0, "the first state is what counts")
        XCTAssertFalse(leftovers)

        try u.keepForAgent(2, "v2.json")
        try write("v2.json", ["value": 2])
        XCTAssertEqual(try u.checkRepair(2), [])
        XCTAssertEqual(format, 2)
        XCTAssertFalse(leftovers)
        XCTAssertEqual(u.run(), .ready(failed: []))
        XCTAssertEqual(format, 3)
    }

    func testAnAgentsOldFilesOutliveATryAgain() throws {
        try write("v2.json", ["value": 0])
        let u = updater([step(2, fails: Counter(99))])
        _ = u.run()
        try u.keepForAgent(2, "v2.json")
        try write("v2.json", ["value": 5])
        guard case .failed = u.run() else { return XCTFail() }
        XCTAssertEqual(read("v2.json")["value"] as? Int, 5)
        XCTAssertEqual(u.agentChanged(2), ["v2.json"])
    }

    func testOnlyFilesOfTheLibraryAreKept() {
        let u = updater([step(2)])
        for bad in ["", "/etc/hosts", "../x", "a/../../x", "migrations/2/old/files.json", "a//b"] {
            XCTAssertThrowsError(try u.keepForAgent(2, bad), bad)
        }
    }

    func testABackupOfAnOldLibraryIsUpdatedLikeAnyOther() throws {
        let copy = folder.path + "-backup"
        defer { try? fm.removeItem(atPath: copy) }
        try LibraryBackup.copy(folder, to: copy)
        guard case .page(4, _) = LibraryUpdater(folder: DataFolder(path: copy), appVersion: "2").run() else { return XCTFail() }
        XCTAssertEqual(format, 1, "the original isn't touched")
    }

    func testAFreeColour() {
        XCTAssertEqual(AccountColor.free([]), .teal)
        XCTAssertEqual(AccountColor.free([.teal, .bronze]), .purple)
        XCTAssertEqual(AccountColor.free(AccountColor.allCases + [.teal]), .purple)
    }
}

/// How many times something still fails.
private final class Counter: @unchecked Sendable {
    private var left: Int
    init(_ n: Int) { left = n }
    func use() -> Bool { if left > 0 { left -= 1; return true }; return false }
}
