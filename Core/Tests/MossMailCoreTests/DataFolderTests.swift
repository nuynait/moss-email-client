import XCTest
@testable import MossMailCore

/// The real file system, except that the volume UUID and writability are what the test says.
struct FakeMounts: FileSystemInspecting {
    var uuid: String? = "VOL-1"
    var writable: Bool = true
    let live = LiveFileSystem()

    func isDirectory(_ path: String) -> Bool { live.isDirectory(path) }
    func volumeUUID(_ path: String) -> String? { uuid }
    func freeBytes(_ path: String) -> Int64? { 1_000 }
    func isWritable(_ path: String) -> Bool { writable && live.isWritable(path) }
    func contentsOfDirectory(_ path: String) -> [String]? { live.contentsOfDirectory(path) }
    func readFile(_ path: String) -> Data? { live.readFile(path) }
}

final class DataFolderTests: XCTestCase {
    var dir: String!

    override func setUpWithError() throws {
        dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("mossmail-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: dir)
    }

    func problem(_ state: DataFolderState) -> DataFolderProblem? {
        if case .unavailable(_, let p) = state { return p }
        return nil
    }

    func testMissingPath() {
        let f = DataFolder(path: dir + "/nope", fileSystem: FakeMounts())
        XCTAssertEqual(problem(f.check()), .pathMissing)
    }

    func testPlainFolderWithoutMarker() {
        // Any folder works once initialized; until then it is "marker missing" (also what an unplugged disk's
        // empty mount point looks like).
        XCTAssertEqual(problem(DataFolder(path: dir).check()), .markerMissing)
    }

    func testInitializeCreatesMissingFolder() throws {
        let f = DataFolder(path: dir + "/MossEmail")
        try f.initialize(by: "test")
        XCTAssertTrue(f.check().isReady)
    }

    func testInitializeRefusesMissingParent() {
        let f = DataFolder(path: dir + "/a/b/MossEmail")
        XCTAssertThrowsError(try f.initialize(by: "test")) { error in
            XCTAssertEqual(error as? DataFolder.InitializeError, .notAllowed(.pathMissing))
        }
    }

    func testInitializeRefusesReadOnlyFolder() {
        // The locked, root-owned mount point an unplugged disk leaves behind.
        let f = DataFolder(path: dir, fileSystem: FakeMounts(writable: false))
        XCTAssertThrowsError(try f.initialize(by: "test")) { error in
            XCTAssertEqual(error as? DataFolder.InitializeError, .notAllowed(.notWritable))
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir), [], "nothing may be written")
    }

    func testInitializeThenReady() throws {
        let f = DataFolder(path: dir, fileSystem: FakeMounts())
        try FileManager.default.createDirectory(atPath: dir + "/.fseventsd", withIntermediateDirectories: false)
        let info = try f.initialize(by: "test")
        XCTAssertEqual(info.volumeUUID, "VOL-1")
        XCTAssertTrue(f.check().isReady)
        let names = Set(try FileManager.default.contentsOfDirectory(atPath: dir))
        XCTAssertEqual(names, [".fseventsd", ".moss-email-root.json", "accounts", "sessions", "events.jsonl"])
        XCTAssertThrowsError(try f.initialize(by: "test")) { error in
            XCTAssertEqual(error as? DataFolder.InitializeError, .alreadyInitialized)
        }
    }

    func testInitializeRefusesNonEmptyVolume() throws {
        FileManager.default.createFile(atPath: dir + "/someone-elses.txt", contents: Data())
        let f = DataFolder(path: dir, fileSystem: FakeMounts())
        XCTAssertThrowsError(try f.initialize(by: "test")) { error in
            XCTAssertEqual(error as? DataFolder.InitializeError, .notEmpty(["someone-elses.txt"]))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/.moss-email-root.json"))
    }

    func testCopiedFolderStillWorks() throws {
        try DataFolder(path: dir, fileSystem: FakeMounts(uuid: "VOL-1")).initialize(by: "test")
        XCTAssertTrue(DataFolder(path: dir, fileSystem: FakeMounts(uuid: "VOL-2")).check().isReady)
    }

    func testMarkerOfAnotherAppOrNewerFormat() throws {
        let f = DataFolder(path: dir, fileSystem: FakeMounts())
        try Data("{".utf8).write(to: URL(fileURLWithPath: f.markerPath))
        XCTAssertEqual(problem(f.check()), .markerInvalid("not readable JSON"))

        var m = DataFolderMarker(volumeUUID: "VOL-1", createdAt: Date(), createdBy: "x")
        m.format = 99
        try JSONCoding.encoder.encode(m).write(to: URL(fileURLWithPath: f.markerPath))
        XCTAssertEqual(problem(f.check()), .markerInvalid("format 99 is newer than this app"))

        m.format = 1; m.app = "something-else"
        try JSONCoding.encoder.encode(m).write(to: URL(fileURLWithPath: f.markerPath))
        XCTAssertEqual(problem(f.check()), .markerInvalid("made by something-else"))
    }

    func testNotWritable() throws {
        try DataFolder(path: dir, fileSystem: FakeMounts()).initialize(by: "test")
        let f = DataFolder(path: dir, fileSystem: FakeMounts(writable: false))
        XCTAssertEqual(problem(f.check()), .notWritable)
    }

    func testTildeExpansion() {
        XCTAssertEqual(DataFolder(path: "~/MossEmail").path, NSHomeDirectory() + "/MossEmail")
    }

    func testSettingsRoundTrip() {
        let store = UserDefaults(suiteName: "mossmail-test-\(UUID().uuidString)")!
        XCTAssertEqual(AppSettings.load(from: store), .defaults)
        var s = AppSettings.defaults
        s.replyWindow = .hours(24)
        s.dataFolderPath = "/Volumes/X"
        s.save(to: store)
        XCTAssertEqual(AppSettings.load(from: store), s)
    }
}
