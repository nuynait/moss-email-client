import XCTest
@testable import MossMailCore

/// Resuming a stopped session and reading its screen (DESIGN.md §43.3).
final class AgentLifecycleTests: XCTestCase {
    let rule = String(repeating: "─", count: 60)
    let id = "00000000-1111-7222-8333-444444444444"

    // MARK: resume commands

    func testResumeCommands() {
        let c = AgentSessionRecord(kind: .thread, agent: .claude, model: "opus", effort: nil, title: "t", workdir: "/w")
        XCTAssertEqual(c.launchCommand(allowedTools: ["Bash(./wake-me:*)"], resume: id),
                       "exec claude --resume '\(id)' --model 'opus' --permission-mode acceptEdits --allowedTools 'Bash(./wake-me:*)' -- \"$(cat prompt.md)\"")
        XCTAssertEqual(c.launchCommand(resume: id, prompt: false), "exec claude --resume '\(id)' --model 'opus' --permission-mode acceptEdits")
        let x = AgentSessionRecord(kind: .thread, agent: .codex, model: "m", effort: "low", title: "t", workdir: "/w")
        XCTAssertEqual(x.launchCommand(resume: id),
                       "exec codex resume -c 'check_for_update_on_startup=false' --sandbox workspace-write -m 'm' -c 'model_reasoning_effort=low' -- '\(id)' \"$(cat prompt.md)\"")
        XCTAssertTrue(x.launchCommand(resume: id, prompt: false).hasSuffix("-- '\(id)'"))
        let a = AgentSessionRecord(kind: .thread, agent: .antigravity, model: "n", effort: "medium", title: "t", workdir: "/w")
        XCTAssertEqual(a.launchCommand(resume: id, prompt: false),
                       "exec agy --dangerously-skip-permissions --model 'n' --effort 'medium' --conversation '\(id)'")
    }

    func testABadIdNeverReachesTheShell() {
        let c = AgentSessionRecord(kind: .thread, agent: .codex, title: "t", workdir: "/w")
        XCTAssertFalse(c.launchCommand(resume: "x'; rm -rf ~; '").contains("rm -rf"))
        XCTAssertFalse(AgentConversation.isId("../../etc"))
    }

    // MARK: finding conversations

    func testFindsEachAgentsConversation() throws {
        let home = NSTemporaryDirectory() + "mm-conv-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: home) }
        let fm = FileManager.default
        let c = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let day = home + String(format: "/.codex/sessions/%04d/%02d/%02d", c.year!, c.month!, c.day!)
        try fm.createDirectory(atPath: day, withIntermediateDirectories: true)
        let work = "/data/sessions/s-1/work"
        let other = "00000000-1111-7222-8333-555555555555"
        try "{\"payload\":{\"cwd\":\"/elsewhere\"}}".write(toFile: day + "/rollout-2026-12-29T01-00-00-\(other).jsonl", atomically: true, encoding: .utf8)
        try "{\"payload\":{\"cwd\":\"\(work)\"}}".write(toFile: day + "/rollout-2026-12-29T02-00-00-\(id).jsonl", atomically: true, encoding: .utf8)
        var x = AgentSessionRecord(kind: .thread, agent: .codex, title: "t", workdir: work)
        XCTAssertEqual(AgentConversation.id(of: x, home: home), id)
        XCTAssertTrue(AgentConversation.exists(id, for: x, home: home))
        // Codex compresses old conversations: found by name once the id is saved.
        try fm.moveItem(atPath: day + "/rollout-2026-12-29T02-00-00-\(id).jsonl", toPath: day + "/rollout-2026-12-29T02-00-00-\(id).jsonl.zst")
        x.conversationId = id
        XCTAssertTrue(AgentConversation.exists(id, for: x, home: home))
        XCTAssertEqual(AgentConversation.codexFiles(id: id, since: Date(), home: home).count, 1)

        let agy = home + "/.gemini/antigravity-cli"
        try fm.createDirectory(atPath: agy + "/cache", withIntermediateDirectories: true)
        try fm.createDirectory(atPath: agy + "/conversations", withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: [work: id]).write(to: URL(fileURLWithPath: agy + "/cache/last_conversations.json"))
        let a = AgentSessionRecord(kind: .thread, agent: .antigravity, title: "t", workdir: work)
        XCTAssertEqual(AgentConversation.id(of: a, home: home), id)
        XCTAssertFalse(AgentConversation.exists(id, for: a, home: home))
        try Data().write(to: URL(fileURLWithPath: agy + "/conversations/\(id).db"))
        XCTAssertTrue(AgentConversation.exists(id, for: a, home: home))

        let cl = AgentSessionRecord(kind: .thread, agent: .claude, title: "t", workdir: "/My Disk/moss_mail/s-1/work")
        XCTAssertEqual(cl.claudeProjectFolder(home: "/h"), "/h/.claude/projects/-My-Disk-moss-mail-s-1-work")
        XCTAssertFalse(AgentConversation.exists(cl.conversationId!, for: cl, home: home))
    }

    // MARK: the screen

    func testClaudeScreens() {
        let box = [rule, "❯\u{00A0}", rule, "  work [Sonnet 5.5] ctx:13% 1M", "  ⏵⏵ accept edits on (shift+tab to cycle) · ← 4 agents"]
        XCTAssertEqual(AgentScreen.state(["✻ Cogitated for 4s · done 8:32 PM"] + box, agent: .claude), .idle)
        XCTAssertEqual(AgentScreen.state(["✻ Cogitating… (4s · esc to interrupt)"] + box, agent: .claude), .working)
        XCTAssertEqual(AgentScreen.state(["✶ Reading thread.md…"] + box, agent: .claude), .working)
        XCTAssertEqual(AgentScreen.state(["", "  "], agent: .claude), .starting)
        let ask = [rule, " Bash command", "   rm x", " Do you want to proceed?", " ❯ 1. Yes", "   2. No", " Esc to cancel · Tab to amend"]
        XCTAssertEqual(AgentScreen.state(ask, agent: .claude), .needsYou)
        XCTAssertEqual(AgentScreen.state([rule, "❯\u{00A0}1. Yes", "  2. No", rule, "Enter to select · ↑/↓ to navigate · Esc to cancel"], agent: .claude), .needsYou)
    }

    func testCodexScreens() {
        let foot = ["", "  GPT-6-Sol medium · Context 8% used · ~/work", "  ← for agents · ? for shortcuts"]
        XCTAssertEqual(AgentScreen.state(["  Worked for 27s • 9:52 PM", "› Ask Codex to do anything"] + foot, agent: .codex), .idle)
        XCTAssertEqual(AgentScreen.state(["• Working (1m 12s • esc to interrupt)", "", "› Ask Codex to do anything"] + foot, agent: .codex), .working)
        XCTAssertEqual(AgentScreen.state(["  Would you like to run the following command?", "› 1. Yes, proceed (y)", "  2. No (esc)", "",
                                          "  Press enter to confirm or esc to cancel"], agent: .codex), .needsYou)
    }

    func testAntigravityScreens() {
        let box = [rule, ">", rule]
        XCTAssertEqual(AgentScreen.state(box + ["? for shortcuts        auto · Gemini 4 Neon · medium"], agent: .antigravity), .idle)
        XCTAssertEqual(AgentScreen.state(["⣽  Generating..."] + box + ["esc to cancel      auto · Gemini 4 Neon · medium"], agent: .antigravity), .working)
        XCTAssertEqual(AgentScreen.state([rule, "Question 1/1: Which?", "> 1. apple", "  2. pear", "  ↑/↓ Navigate · enter Select", "esc to cancel"],
                                         agent: .antigravity), .needsYou)
        let panel = box + ["  ● Agent(research: x) · Generating · 21s", rule, "? for shortcuts    auto · Gemini 4 Neon · high · 2 subagent(s)"]
        XCTAssertEqual(AgentScreen.state(panel, agent: .antigravity), .working)
    }

    func testUnsentText() {
        let claude = [rule, "❯\u{00A0}please also check", "  the second mail", rule, "  work [Sonnet 5.5]"]
        XCTAssertEqual(AgentScreen.unsent(claude, faint: { _ in false }, agent: .claude), "please also check\nthe second mail")
        XCTAssertNil(AgentScreen.unsent([rule, "❯\u{00A0}", rule], faint: { _ in false }, agent: .claude))
        let codex = ["› Ask Codex to do anything", "", "  GPT-6-Sol medium · Context 8% used"]
        XCTAssertNil(AgentScreen.unsent(codex, faint: { _ in true }, agent: .codex))
        XCTAssertEqual(AgentScreen.unsent(["› hello", "", "  GPT-6-Sol medium · Context 8% used"], faint: { _ in false }, agent: .codex), "hello")
        XCTAssertNil(AgentScreen.unsent([rule, "> Auto mode: edits auto-approved (shift+tab to cycle)", rule], faint: { _ in false }, agent: .antigravity))
    }
}
