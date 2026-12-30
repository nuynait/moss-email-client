import XCTest
@testable import MossMailCore

final class AppLogTests: XCTestCase {
    var dir = ""

    override func setUpWithError() throws {
        dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("mossmail-log-\(UUID().uuidString)")
        try DataFolder(path: dir).initialize(by: "test")
    }

    override func tearDown() { try? FileManager.default.removeItem(atPath: dir) }

    private func text() -> String {
        AppLog.files(DataFolder(path: dir)).compactMap { try? String(contentsOfFile: $0, encoding: .utf8) }.joined()
    }

    func testLinesRepeatsAndDays() {
        let clock = TestClock()
        clock.now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 23, minute: 59, second: 50))!
        let log = AppLog { clock.now }
        // Before there is a folder, lines wait.
        log.write(.info, "app", "started")
        log.finish()
        XCTAssertEqual(text(), "")
        log.use(DataFolder(path: dir))
        for _ in 0..<4 { log.write(.error, "fetch", "no network") }
        log.write(.info, "fetch", "works again")
        clock.now += 20
        log.write(.info, "app", "next day")
        log.finish()
        XCTAssertEqual(AppLog.files(DataFolder(path: dir)).map { ($0 as NSString).lastPathComponent }, ["2026-12-29.log", "2026-12-30.log"])
        let off = AppLog.stamp(clock.now).suffix(6)
        XCTAssertNotNil(off.range(of: #"^[+-]\d\d:\d\d$"#, options: .regularExpression))
        XCTAssertEqual(text(), """
        2026-12-29 23:59:50.000\(off) info  app · started
        2026-12-29 23:59:50.000\(off) ERROR fetch · no network
        2026-12-29 23:59:50.000\(off) info  log · the line before came 3 more times
        2026-12-29 23:59:50.000\(off) info  fetch · works again
        2026-12-30 00:00:10.000\(off) info  app · next day

        """)
    }

    func testWaitsWhileTheFolderIsAway() throws {
        let log = AppLog()
        log.use(DataFolder(path: dir))
        log.write(.info, "app", "one")
        log.finish()
        // The disk goes: nothing is written, and no folder is made in its place.
        let away = dir + "-away"
        try FileManager.default.moveItem(atPath: dir, toPath: away)
        log.write(.warn, "folder", "gone")
        log.finish()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir))
        try FileManager.default.moveItem(atPath: away, toPath: dir)
        XCTAssertTrue(log.waiting().contains("folder · gone"))
        log.use(DataFolder(path: dir))
        log.finish()
        XCTAssertTrue(text().contains("folder · gone"))
        XCTAssertEqual(log.waiting(), "")
        // Told that the folder can't be used, it writes nothing there, whatever is at that place.
        log.hold()
        log.write(.info, "app", "two")
        log.finish()
        XCTAssertFalse(text().contains("two"))
        XCTAssertTrue(log.waiting().contains("app · two"))
    }

    func testADayStopsGrowing() throws {
        let clock = TestClock()
        clock.now = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 9))!
        let file = dir + "/logs/2026-12-29.log"
        try FileManager.default.createDirectory(atPath: dir + "/logs", withIntermediateDirectories: true)
        try Data(repeating: 0x0A, count: AppLog.dayLimit - 10).write(to: URL(fileURLWithPath: file))
        let log = AppLog { clock.now }
        log.use(DataFolder(path: dir))
        log.write(.info, "app", "one")
        log.write(.error, "app", "two")
        log.write(.info, "app", "three")
        log.finish()
        let new = text().trimmingCharacters(in: .newlines).split(separator: "\n").map { $0.dropFirst(30) }
        XCTAssertEqual(new, ["info  app · one", "ERROR app · two", "WARN  log · today's file is full: only warnings and errors from here"])
        // The next day has its own file.
        clock.now += 86_400
        log.write(.info, "app", "four")
        log.finish()
        XCTAssertTrue(text().contains("info  app · four"))
    }

    func testKeepsAWeek() throws {
        let logs = dir + "/logs"
        try FileManager.default.createDirectory(atPath: logs, withIntermediateDirectories: true)
        for d in ["2026-12-20", "2026-12-22", "2026-12-23", "2026-12-28"] { try Data("x\n".utf8).write(to: URL(fileURLWithPath: logs + "/\(d).log")) }
        try Data("mine".utf8).write(to: URL(fileURLWithPath: logs + "/notes.txt"))
        AppLog.removeOld(in: logs, now: Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 9))!)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: logs).sorted(), ["2026-12-23.log", "2026-12-28.log", "notes.txt"])
        // An export on a day the app hasn't written yet leaves the older ones out too.
        let later = Calendar.current.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 9))!
        XCTAssertEqual(AppLog.files(DataFolder(path: dir), now: later).map { ($0 as NSString).lastPathComponent }, ["2026-12-28.log"])
    }

    func testNothingPrivate() {
        let home = "/Users/robin"
        func c(_ s: String) -> String { AppLog.clean(s, home: home) }
        XCTAssertEqual(c("can't open /Users/robin/MossEmail/index.sqlite"), "can't open ~/MossEmail/index.sqlite")
        XCTAssertEqual(c(#"{"path":"\/Users\/robin\/x"}"#), #"{"path":"~\/x"}"#)
        XCTAssertEqual(c("no access for sam.lee+x@northwind.example today"), "no access for <address> today")
        XCTAssertEqual(c("Authorization: Bearer ya29.a0Af_x-1"), "Authorization: <secret>")
        XCTAssertEqual(c("refresh 1//0gAbc_d-9 refused"), "refresh <secret> refused")
        XCTAssertEqual(c(#""client_secret":"GOCSPX-abc""#).contains("abc"), false)
        XCTAssertEqual(c("GET https://gmail.googleapis.com/gmail/v1/users/me/messages?q=subject:pay failed"),
                       "GET https://gmail.googleapis.com/gmail/v1/users/me/messages?… failed")
        XCTAssertEqual(c("error code: -1009, status=503, thread 1a209217bd9d5297"), "error code: -1009, status=503, thread 1a209217bd9d5297")
        XCTAssertEqual(c("one\ntwo"), "one ⏎ two")
        // The person's files, by what they are called.
        XCTAssertEqual(c("The file “Offer Juniper 2027.pdf” couldn’t be opened."), "The file “….pdf” couldn’t be opened.")
        XCTAssertEqual(c("{NSFilePath=/Users/robin/Downloads/Offer for Omar.pdf, NSUnderlyingError=x}"), "{NSFilePath=~/Downloads/…, NSUnderlyingError=x}")
        XCTAssertEqual(c("no space at /Volumes/Robin's Disk/mail/index.sqlite"), "no space at /Volumes/<disk>/mail/index.sqlite")
        XCTAssertEqual(AppLog.clean("can't write /Volumes/Big/Mail/accounts/a-1/drafts/d-2/attachments/Offer.pdf", home: home, library: "/Volumes/Big/Mail"),
                       "can't write <library>/accounts/a-1/drafts/d-2/attachments/…")
        XCTAssertEqual(c("moved to /Users/omar/Applications and \\/Users\\/omar\\/x, /Users/Shared/y"), "moved to ~/Applications and ~\\/x, /Users/Shared/y")
        XCTAssertEqual(c("client 12345-abc9.apps.googleusercontent.com refused"), "client <client> refused")
    }

    func testRequests() {
        func call(_ path: String, _ method: String = "GET", byPerson: Bool = false) -> RequestLog.Call {
            var r = URLRequest(url: URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/\(path)")!)
            r.httpMethod = method
            return RequestLog.Call(r, units: 10, byPerson: byPerson)
        }
        XCTAssertEqual(call("threads?q=subject:pay%20raise&maxResults=30").path, "threads")
        XCTAssertEqual(call("messages/18c/attachments/ANGjdJ8w").path, "messages/18c/attachments/…")
        let log = RequestLog()
        log.note(call("history"), status: 200, bytes: 300, error: nil)
        log.note(call("history"), status: 0, bytes: 0, error: "offline")
        log.note(call("threads/18c/modify", "POST"), status: 200, bytes: 200, error: nil)
        let t = log.take()
        XCTAssertEqual([t.requests, t.failed, t.bytes, t.units], [3, 1, 500, 30])
        XCTAssertEqual(log.take(), RequestLog.Totals())
    }
}

final class LocalDataTests: XCTestCase {
    func testCountsAndDeletesOneAccount() throws {
        let dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("mossmail-out-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let df = DataFolder(path: dir), fm = FileManager.default
        try df.initialize(by: "test")
        let mine = AccountRecord(email: "robin@juniper.example"), other = AccountRecord(email: "sam@northwind.example")
        let index = try MailIndex(path: dir + "/" + MailIndex.fileName)
        for a in [mine, other] {
            let store = MailStore(folder: df, accountId: a.id)
            try store.saveAccount(a)
            try df.write(Data("{}".utf8), to: store.root + "/threads/t1/summary.json")
            try store.saveTracking(TrackingRecord(threadId: "t1", manual: .waiting))
            try store.saveTracking(TrackingRecord(threadId: "t2", notified: "x"))
            try df.write(Data("secret".utf8), to: store.root + "/auth/sync.json")
            try EventLog(folder: df).append(Event(type: "draft.created", account: a.id))
        }
        try df.write(Data("cookie".utf8), to: dir + "/browser/setup/Cookies")
        try df.write(Data("client".utf8), to: dir + "/clients/workspace.json")

        let local = df.localOnly(accountId: mine.id)
        XCTAssertEqual(local.lines, ["1 follow-up date or status you set", "1 topic summary"])

        try df.deleteAccount(mine.id)
        try index.removeAccount(mine.id)
        XCTAssertFalse(fm.fileExists(atPath: df.accountPath(mine.id)))
        XCTAssertFalse(fm.fileExists(atPath: dir + "/browser/setup"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir + "/tmp"), [])
        // The other account, the Google client files and the folder itself stay.
        XCTAssertTrue(fm.fileExists(atPath: df.accountPath(other.id) + "/auth/sync.json"))
        XCTAssertTrue(fm.fileExists(atPath: dir + "/clients/workspace.json"))
        XCTAssertEqual(EventLog(folder: df).read().map(\.account), [other.id])
        XCTAssertTrue(df.check().isReady)

        // Never the whole accounts folder.
        for bad in ["", ".", "..", "../clients"] { try df.deleteAccount(bad) }
        XCTAssertTrue(fm.fileExists(atPath: df.accountPath(other.id)))
        XCTAssertTrue(fm.fileExists(atPath: dir + "/clients/workspace.json"))
    }
}
