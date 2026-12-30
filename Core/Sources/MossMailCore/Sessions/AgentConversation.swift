import Foundation

/// Finds the conversation an agent keeps for one of the app's sessions, so the session can be stopped and resumed later
/// (DESIGN.md §43.3). Claude takes an id the app picks; Codex and Antigravity make their own, found by the session's
/// working folder, which no other conversation uses.
public enum AgentConversation {
    /// The id for a session: the saved one, or the one the agent recorded for its folder.
    public static func id(of r: AgentSessionRecord, home: String = NSHomeDirectory()) -> String? {
        switch r.agent {
        case .claude: return r.conversationId
        case .codex: return r.conversationId ?? codexRollouts(for: r, home: home).first?.id
        case .antigravity:
            // Always the folder's latest: `/clear` in the pane starts another conversation in the same folder.
            return lastAntigravity(r, home: home) ?? r.conversationId
        }
    }

    /// Whether the agent still has the conversation. Agents delete old ones by themselves (Claude after 30 days).
    public static func exists(_ id: String, for r: AgentSessionRecord, home: String = NSHomeDirectory()) -> Bool {
        guard isId(id) else { return false }
        let fm = FileManager.default
        switch r.agent {
        case .claude: return fm.fileExists(atPath: r.claudeProjectFolder(home: home) + "/\(id).jsonl")
        case .codex: return !codexFiles(id: id, since: r.createdAt, home: home).isEmpty
        case .antigravity:
            let base = home + "/.gemini/antigravity-cli/conversations/" + id
            return fm.fileExists(atPath: base + ".db") || fm.fileExists(atPath: base + ".pb")
        }
    }

    /// Ids go into a shell command and into file names: hex digits and dashes only.
    public static func isId(_ s: String) -> Bool {
        s.count >= 8 && s.count <= 64 && s.allSatisfy { $0.isASCII && ($0.isHexDigit || $0 == "-") }
    }

    /// Every Codex file of a conversation. Codex compresses older ones (`.jsonl.zst`), so only the name counts.
    public static func codexFiles(id: String, since: Date, home: String = NSHomeDirectory()) -> [String] {
        guard isId(id) else { return [] }
        return codexDays(since: since, home: home).flatMap { day in
            names(day).filter { $0.hasPrefix("rollout-") && $0.contains(id) }.map { day + "/" + $0 }
        }
    }

    /// Codex conversations of a session's folder, newest first. Only the days since the session began are read, and
    /// only the first part of each file (its first line names the folder).
    static func codexRollouts(for r: AgentSessionRecord, home: String) -> [(id: String, path: String)] {
        let folder = "\"cwd\":\"" + r.realWorkdir.replacingOccurrences(of: "\"", with: "\\\"") + "\""
        var found: [(String, String)] = []
        for day in codexDays(since: r.createdAt, home: home).reversed() {
            for name in names(day).sorted(by: >) where name.hasPrefix("rollout-") && name.hasSuffix(".jsonl") {
                let path = day + "/" + name
                guard let h = FileHandle(forReadingAtPath: path) else { continue }
                defer { try? h.close() }
                guard String(decoding: h.readData(ofLength: 8192), as: UTF8.self).contains(folder) else { continue }
                let id = String(name.dropLast(6).suffix(36))
                if isId(id) { found.append((id, path)) }
            }
        }
        return found
    }

    /// `~/.codex/sessions/2026/12/29`, from the day the session was made until today.
    private static func codexDays(since: Date, home: String) -> [String] {
        let root = home + "/.codex/sessions"
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        var day = cal.startOfDay(for: since.addingTimeInterval(-86_400))
        let end = Date().addingTimeInterval(86_400)
        var out: [String] = []
        while day <= end, out.count < 400 {
            let c = cal.dateComponents([.year, .month, .day], from: day)
            let path = root + String(format: "/%04d/%02d/%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
            if FileManager.default.fileExists(atPath: path) { out.append(path) }
            day = cal.date(byAdding: .day, value: 1, to: day) ?? end.addingTimeInterval(1)
        }
        return out
    }

    private static func names(_ dir: String) -> [String] { (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] }

    static func lastAntigravity(_ r: AgentSessionRecord, home: String) -> String? {
        guard let data = FileManager.default.contents(atPath: home + "/.gemini/antigravity-cli/cache/last_conversations.json"),
              let map = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = (map[r.workdir] ?? map[r.realWorkdir]) as? String, isId(id) else { return nil }
        return id
    }
}
