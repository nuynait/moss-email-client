import XCTest
@testable import MossMailCore

/// Libraries (DESIGN.md §44): their settings, backups, moved sessions and drafts that were sent after the backup.
final class LibraryTests: XCTestCase {
    private var dir = "", domain = ""
    private var store: UserDefaults!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        dir = NSTemporaryDirectory() + "mm-library-\(UUID().uuidString)"
        try fm.createDirectory(atPath: dir, withIntermediateDirectories: true)
        domain = "mossmail-test-\(UUID().uuidString)"
        store = UserDefaults(suiteName: domain)
    }

    override func tearDownWithError() throws {
        store.removePersistentDomain(forName: domain)
        try? fm.removeItem(atPath: dir)
    }

    private func library(_ name: String) throws -> DataFolder {
        let f = DataFolder(path: dir + "/" + name)
        try f.initialize(by: "test")
        return f
    }

    private func saved(_ f: DataFolder) -> [String: Any]? { LibrarySettings.read(f.path + "/" + LibrarySettings.fileName) }

    // MARK: settings

    func testTheFirstLibraryTakesThisMacsSettings() throws {
        let a = try library("a")
        store.set("terminal", forKey: "look")
        store.set(true, forKey: "vimEditing")
        store.set("opus", forKey: "agentModel-claude")
        store.set(Date(timeIntervalSince1970: 1_780_000_000), forKey: "messageSummariesSince")
        store.set("~/a", forKey: "dataFolderPath")
        store.set(["/opt/tools"], forKey: "agentFolders")
        XCTAssertFalse(LibrarySettings(store: store, domain: domain).follow(a))
        let s = try XCTUnwrap(saved(a))
        XCTAssertEqual(s["look"] as? String, "terminal")
        XCTAssertEqual(s["vimEditing"] as? Bool, true)
        XCTAssertEqual(s["agentModel-claude"] as? String, "opus")
        XCTAssertNotNil(s["messageSummariesSince"] as? String)
        // About the Mac, not the library.
        XCTAssertNil(s["dataFolderPath"])
        XCTAssertNil(s["agentFolders"])
        XCTAssertEqual(store.string(forKey: "look"), "terminal")
    }

    func testEachLibraryHasItsOwnSettings() throws {
        let a = try library("a"), b = try library("b")
        store.set("terminal", forKey: "look")
        store.set(Date(timeIntervalSince1970: 1_780_000_000), forKey: "messageSummariesSince")
        store.set(true, forKey: "rulesStepDone-a-1")
        LibrarySettings(store: store, domain: domain).follow(a)

        // The next launch opens another, new library: it starts without settings.
        let second = LibrarySettings(store: store, domain: domain)
        XCTAssertTrue(second.follow(b))
        XCTAssertNil(store.object(forKey: "look"))
        XCTAssertNil(store.object(forKey: "rulesStepDone-a-1"))
        store.set("mail", forKey: "look")
        second.keep(in: b)
        XCTAssertEqual(saved(b)?["look"] as? String, "mail")
        XCTAssertEqual(saved(a)?["look"] as? String, "terminal")

        // And back.
        XCTAssertTrue(LibrarySettings(store: store, domain: domain).follow(a))
        XCTAssertEqual(store.string(forKey: "look"), "terminal")
        XCTAssertEqual(store.object(forKey: "messageSummariesSince") as? Date, Date(timeIntervalSince1970: 1_780_000_000))
        XCTAssertTrue(store.bool(forKey: "rulesStepDone-a-1"))
    }

    func testSettingsOfALibraryFromAnotherMacWin() throws {
        let a = try library("a")
        try a.write(Data(#"{"version":2,"settings":{"look":"mail","fromLater":5}}"#.utf8), to: a.path + "/settings.json")
        store.set("terminal", forKey: "look")
        let s = LibrarySettings(store: store, domain: domain)
        XCTAssertTrue(s.follow(a))
        XCTAssertEqual(store.string(forKey: "look"), "mail")
        XCTAssertNil(store.object(forKey: "fromLater"))
        // A setting this version doesn't know stays in the file.
        store.set("dark", forKey: "appearance")
        s.keep(in: a)
        XCTAssertEqual(saved(a)?["fromLater"] as? Int, 5)
        XCTAssertEqual(saved(a)?["appearance"] as? String, "dark")
    }

    func testChangesMadeWhileTheDiskIsAwayAreKept() throws {
        let a = try library("a")
        store.set("terminal", forKey: "look")
        LibrarySettings(store: store, domain: domain).follow(a)
        try fm.moveItem(atPath: a.path, toPath: dir + "/away")
        let s = LibrarySettings(store: store, domain: domain)
        XCTAssertFalse(s.follow(a))
        XCTAssertEqual(store.string(forKey: "look"), "terminal", "the copy on the Mac is there without the disk")
        store.set("mail", forKey: "look")
        s.keep(in: a)
        XCTAssertFalse(fm.fileExists(atPath: a.path), "nothing is made at the path")
        try fm.moveItem(atPath: dir + "/away", toPath: a.path)
        // Also when the app was started again in between.
        LibrarySettings(store: store, domain: domain).follow(a)
        XCTAssertEqual(saved(a)?["look"] as? String, "mail")
        XCTAssertEqual(store.string(forKey: "look"), "mail")
        XCTAssertFalse(store.bool(forKey: "settingsUnsaved"))
    }

    func testAFileThatCantBeReadKeepsTheMacsCopy() throws {
        let a = try library("a")
        store.set("terminal", forKey: "look")
        LibrarySettings(store: store, domain: domain).follow(a)
        try Data("{".utf8).write(to: URL(fileURLWithPath: a.path + "/settings.json"))
        LibrarySettings(store: store, domain: domain).follow(a)
        XCTAssertEqual(store.string(forKey: "look"), "terminal")
        XCTAssertEqual(saved(a)?["look"] as? String, "terminal")
    }

    /// A damaged settings file is put aside, not written over.
    func testADamagedSettingsFileIsKept() throws {
        let a = try library("a"), b = try library("b")
        LibrarySettings(store: store, domain: domain).follow(a)
        let damaged = Data(#"{ "settings" : { "look" : "mail", "#.utf8)
        try b.write(damaged, to: b.path + "/settings.json")
        let s = LibrarySettings(store: store, domain: domain)
        s.follow(b)
        store.set("terminal", forKey: "look")
        s.keep(in: b)
        XCTAssertEqual(saved(b)?["look"] as? String, "terminal")
        XCTAssertEqual(fm.contents(atPath: b.path + "/settings.damaged.json"), damaged)
    }

    func testRecentLibraries() {
        for p in ["~/a", "~/b", "~/a"] { RecentLibraries.note(p, in: store) }
        XCTAssertEqual(RecentLibraries.list(store), ["~/a", "~/b"])
        RecentLibraries.forget("~/a", in: store)
        XCTAssertEqual(RecentLibraries.list(store), ["~/b"])
        for i in 0..<12 { RecentLibraries.note("~/\(i)", in: store) }
        XCTAssertEqual(RecentLibraries.list(store).count, 8)
        XCTAssertEqual(RecentLibraries.list(store).first, "~/11")
    }

    // MARK: backup

    private func filled(_ name: String) throws -> DataFolder {
        let a = try library(name)
        try a.write(Data("one".utf8), to: a.path + "/accounts/a-1/threads/t1/thread.json")
        try a.write(Data("secret".utf8), to: a.path + "/accounts/a-1/auth/sync.json")
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: a.path + "/accounts/a-1/auth/sync.json")
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: a.path + "/accounts/a-1/auth")
        try a.write(Data("later".utf8), to: a.path + "/tmp/downloads/x")
        try fm.createSymbolicLink(atPath: a.path + "/sessions/link", withDestinationPath: "nowhere")
        return a
    }

    func testABackupOpensLikeALibrary() throws {
        let a = try filled("a"), to = dir + "/Backup of a"
        let index = try MailIndex(path: a.path + "/index.sqlite")
        let m = StoredMessage(id: "m", threadId: "t1", labelIds: ["INBOX"], date: Date(), snippet: "", from: nil, to: [], cc: [], bcc: [],
                              replyTo: [], subject: "Harbor plan", textBody: "tides", attachments: [])
        try index.upsert(account: "a-1", thread: .make(id: "t1", historyId: nil, messages: [m], origin: .sync, account: "a-1"), messages: [m])
        var seen: [Int64] = []
        // The index is open and has rows that are only in its log.
        let r = try LibraryBackup.copy(a, to: to) { done, _ in seen.append(done); return true }
        XCTAssertEqual(seen, seen.sorted())
        XCTAssertGreaterThan(r.files, 4)
        let b = DataFolder(path: to)
        XCTAssertTrue(b.check().isReady)
        XCTAssertEqual(try String(contentsOfFile: to + "/accounts/a-1/threads/t1/thread.json", encoding: .utf8), "one")
        XCTAssertEqual(try fm.destinationOfSymbolicLink(atPath: to + "/sessions/link"), "nowhere")
        XCTAssertFalse(fm.fileExists(atPath: to + "/tmp"))
        func mode(_ p: String) throws -> Int? { try fm.attributesOfItem(atPath: to + p)[.posixPermissions] as? Int }
        XCTAssertEqual(try mode(""), 0o700)
        XCTAssertEqual(try mode("/accounts/a-1/auth/sync.json"), 0o600)
        XCTAssertEqual(try mode("/accounts/a-1/auth"), 0o700)
        let copy = try MailIndex(path: to + "/index.sqlite")
        XCTAssertEqual(try copy.search(account: "a-1", query: "tides", labelIds: [:]).map(\.id), ["t1"])
        XCTAssertEqual(try index.list(account: "a-1", mailbox: .inbox, mossLabel: nil).count, 1, "the open index still works")
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir).sorted(), ["Backup of a", "a"])
    }

    func testABackupNeverReplacesAnything() throws {
        let a = try filled("a")
        try fm.createDirectory(atPath: dir + "/b", withIntermediateDirectories: false)
        XCTAssertThrowsError(try LibraryBackup.copy(a, to: dir + "/b")) { XCTAssertEqual($0 as? LibraryBackup.Failure, .exists) }
        XCTAssertThrowsError(try LibraryBackup.copy(a, to: a.path + "/backup")) { XCTAssertEqual($0 as? LibraryBackup.Failure, .inside) }
    }

    func testACancelledBackupLeavesNothing() throws {
        let a = try filled("a")
        XCTAssertThrowsError(try LibraryBackup.copy(a, to: dir + "/b") { done, _ in done == 0 }) { XCTAssertEqual($0 as? LibraryBackup.Failure, .cancelled) }
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir), ["a"])
        // A file that can't be read stops it too.
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: a.path + "/accounts/a-1/threads/t1/thread.json")
        XCTAssertThrowsError(try LibraryBackup.copy(a, to: dir + "/b"))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: dir), ["a"])
    }

    // MARK: sessions

    func testSessionsWorkInTheMovedLibrary() throws {
        let a = try library("a"), home = dir + "/home"
        let s = AgentSessionStore(folder: a)
        let claude = AgentSessionRecord(id: "s-1", kind: .thread, agent: .claude, title: "t", workdir: s.workdir("s-1"))
        var codex = AgentSessionRecord(id: "s-2", kind: .thread, agent: .codex, title: "t", workdir: s.workdir("s-2"))
        codex.conversationId = "00000000-1111-7222-8333-444444444444"
        try s.create(claude); try s.create(codex)
        let id = try XCTUnwrap(claude.conversationId)
        let old = claude.claudeProjectFolder(home: home)
        try fm.createDirectory(atPath: old, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: URL(fileURLWithPath: old + "/\(id).jsonl"))
        s.followMove(home: home)
        XCTAssertEqual(s.load("s-2")?.conversationId, codex.conversationId, "nothing moved")

        try fm.moveItem(atPath: a.path, toPath: dir + "/moved")
        let t = AgentSessionStore(folder: DataFolder(path: dir + "/moved"))
        t.followMove(home: home)
        let now = try XCTUnwrap(t.load("s-1"))
        XCTAssertEqual(now.workdir, dir + "/moved/sessions/s-1/work")
        XCTAssertTrue(AgentConversation.exists(id, for: now, home: home))
        XCTAssertTrue(fm.fileExists(atPath: old), "the original of a copied library keeps its own")
        XCTAssertNil(t.load("s-2")?.conversationId)
    }

    // MARK: drafts that were sent after the backup

    func testDraftsSentAfterTheBackupAreSettled() throws {
        let a = try library("a"), account = "a-1"
        let index = try MailIndex(path: a.path + "/index.sqlite")
        let drafts = DraftStore(folder: a, accountId: account), mail = MailStore(folder: a, accountId: account)
        let t0 = Date(timeIntervalSince1970: 1_780_000_000), later = t0.addingTimeInterval(3600)
        let priya = "Priya Raman <priya@harbor.example>"
        func draft(_ id: String, _ body: String, files: [String] = []) throws {
            var r = DraftRecord(draftId: id, kind: .reply, threadId: "t1", from: "robin@juniper.example", to: [priya], subject: "Re: Harbor plan", createdBy: "user")
            r.updatedAt = t0
            r.attachments = files
            try drafts.create(r, body: body)
        }
        func message(_ id: String, _ text: String, at: Date = later, to: String = "PRIYA@harbor.example") -> StoredMessage {
            StoredMessage(id: id, threadId: "t1", labelIds: ["SENT"], date: at, snippet: "", from: EmailAddress(name: nil, email: "robin@juniper.example"),
                          to: [EmailAddress(name: nil, email: to)], cc: [], bcc: [], replyTo: [], subject: "Re: Harbor plan", textBody: text, attachments: [])
        }
        let quote = "\r\n\r\nOn Mon, Dec 28, 2026 at 9:00 AM Priya Raman <priya@harbor.example> wrote:\r\n> Which pier?"
        try draft("d-sent", "Pier 4 works.\n\nRobin")
        try draft("d-longer", "Pier 4 works")
        try draft("d-other", "Pier 5 is free too.")
        try draft("d-before", "See you there.")
        try draft("d-elsewhere", "Not for Priya.")
        try draft("d-file", "The plan is attached.", files: ["attachments/plan.pdf"])
        try draft("d-open", "Being written.")
        let messages = [message("m1", "Pier 4 works.\r\n\r\nRobin" + quote), message("m2", "See you there." + quote, at: t0.addingTimeInterval(-60)),
                        message("m3", "Not for Priya.", to: "omar@harbor.example"), message("m4", "The plan is attached."), message("m5", "Being written.")]
        try mail.save(thread: .make(id: "t1", historyId: nil, messages: messages, origin: .sync, account: account), messages: messages)
        try index.upsert(account: account, thread: .make(id: "t1", historyId: nil, messages: messages, origin: .sync, account: account), messages: messages)

        XCTAssertEqual(try drafts.settleAlreadySent(in: index, except: ["d-open"]), 1)
        XCTAssertNil(drafts.load("d-sent"))
        XCTAssertEqual(drafts.sentRecord("d-sent")?.gmailMessageId, "m1")
        XCTAssertEqual(drafts.sentRecord("d-sent")?.sentAt, later)
        XCTAssertEqual(Set(drafts.list().map(\.draftId)), ["d-longer", "d-other", "d-before", "d-elsewhere", "d-file", "d-open"])
        XCTAssertEqual(try drafts.settleAlreadySent(in: index, except: ["d-open"]), 0)
    }
}
