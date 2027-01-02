import XCTest
@testable import MossMailCore

final class AgentSessionTests: XCTestCase {
    var dir: String!
    var folder: DataFolder!

    override func setUpWithError() throws {
        dir = (NSTemporaryDirectory() as NSString).appendingPathComponent("mossmail-sessions-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: false)
        folder = DataFolder(path: dir, fileSystem: FakeMounts())
        try folder.initialize(by: "test")
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(atPath: dir) }

    func testCreateListDelete() throws {
        let store = AgentSessionStore(folder: folder)
        let id = AgentSessionRecord.newId()
        XCTAssertTrue(id.hasPrefix("s-"))
        let r = AgentSessionRecord(id: id, kind: .googleSetup, title: "setup", workdir: store.workdir(id))
        try store.create(r)
        XCTAssertEqual(store.list().map(\.id), [id])
        XCTAssertEqual(store.load(id)?.tmuxSession, "mm-" + id)
        XCTAssertTrue(FileManager.default.fileExists(atPath: r.workdir))
        XCTAssertTrue(r.claudeProjectFolder.hasSuffix("-sessions-" + id + "-work"))
        try store.delete(r)
        XCTAssertEqual(store.list(), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.directory(id)))
        let types = EventLog(folder: folder).read().map(\.type)
        XCTAssertEqual(types, ["session.created", "session.deleted"])
    }

    func testWritesRefusedWithoutDataFolder() {
        let gone = DataFolder(path: dir + "/unplugged", fileSystem: FakeMounts())
        let store = AgentSessionStore(folder: gone)
        let r = AgentSessionRecord(kind: .app, title: "x", workdir: store.workdir("s-x"))
        XCTAssertThrowsError(try store.create(r))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/unplugged"))
    }
}

final class LaunchCommandTests: XCTestCase {
    func testClaudePromptComesAfterDoubleDash() {
        var r = AgentSessionRecord(kind: .googleSetup, agent: .claude, model: "opus", effort: "high", title: "t", workdir: "/w")
        XCTAssertTrue(AgentConversation.isId(r.conversationId ?? ""))
        r.conversationId = "00000000-1111-4222-8333-444444444444"
        XCTAssertEqual(r.launchCommand(allowedTools: ["Bash(./agent-browser:*)"]),
                       "exec claude --session-id '00000000-1111-4222-8333-444444444444' --model 'opus' --effort 'high' --allowedTools 'Bash(./agent-browser:*)' -- \"$(cat prompt.md)\"")
    }

    func testCodexAndAntigravity() {
        let setup = AgentSessionRecord(kind: .googleSetup, agent: .codex, model: "m", effort: nil, title: "t", workdir: "/w")
        let cmd = setup.launchCommand()
        XCTAssertTrue(cmd.contains("--sandbox workspace-write"), cmd)
        XCTAssertTrue(cmd.contains("sandbox_workspace_write.network_access=true"), cmd)
        XCTAssertTrue(cmd.contains("\"/tmp/ab\""), cmd)
        XCTAssertFalse(cmd.contains("danger-full-access"), cmd)
        let c = AgentSessionRecord(kind: .app, agent: .codex, model: "gpt-6.2-astra", effort: "xhigh", title: "t", workdir: "/w")
        XCTAssertEqual(c.launchCommand(), "exec codex -c 'check_for_update_on_startup=false' -m 'gpt-6.2-astra' -c 'model_reasoning_effort=xhigh' -- \"$(cat prompt.md)\"")
        let a = AgentSessionRecord(kind: .app, agent: .antigravity, model: "gemini-4-neon", effort: "medium", title: "t", workdir: "/w")
        XCTAssertEqual(a.launchCommand(),
                       "exec agy --dangerously-skip-permissions --model 'gemini-4-neon' --effort 'medium' --prompt-interactive \"$(cat prompt.md)\"")
    }

    func testThreadSessionsWriteInTheirFolderWithoutPrompts() {
        var c = AgentSessionRecord(kind: .thread, agent: .claude, model: "sonnet", effort: "low", title: "t", workdir: "/w")
        c.conversationId = nil  // a record from before ids were saved
        XCTAssertEqual(c.launchCommand(),
                       "exec claude --model 'sonnet' --effort 'low' --permission-mode acceptEdits -- \"$(cat prompt.md)\"")
        let x = AgentSessionRecord(kind: .thread, agent: .codex, model: "m", effort: nil, title: "t", workdir: "/w")
        XCTAssertEqual(x.launchCommand(), "exec codex -c 'check_for_update_on_startup=false' --sandbox workspace-write -m 'm' -- \"$(cat prompt.md)\"")
    }
}
