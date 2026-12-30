import Foundation

/// Today's use of Google's Gmail MCP quota (DESIGN.md §37): `<data>/accounts/<id>/agent-usage.json`.
///
/// Google's Standard Tier allows 5,000 requests per day per Cloud project for the Gmail MCP server (the app's
/// own mail sync uses the Gmail API, a separate product with its own quota). Most tools cost 1; composite tools
/// cost more (`search_threads` and `list_drafts` 10). The day resets at midnight Pacific time.
///
/// This counts only the calls MOSS Mail makes. Google's answer is final: when Google says the daily limit is
/// reached, `limitReachedAt` is set and the day counts as full until the reset, whatever the count says.
public struct AgentUsage: Codable, Sendable, Equatable {
    public static let dailyLimit = 5_000
    public static let costs: [String: Int] = ["search_threads": 10, "list_drafts": 10]
    public static func cost(of tool: String) -> Int { costs[tool] ?? 1 }

    /// The Pacific-time day this record is for (`yyyy-MM-dd`).
    public var day: String
    public var used: Int = 0
    public var calls: Int = 0
    public var byTool: [String: Int] = [:]
    public var limitReachedAt: Date?
    public var lastCallAt: Date?

    public init(day: String) { self.day = day }

    public var limitReached: Bool { limitReachedAt != nil || used >= Self.dailyLimit }

    // MARK: Day

    static let pacific = TimeZone(identifier: "America/Los_Angeles")!

    public static func day(of date: Date = Date()) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = pacific
        let c = cal.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    /// The next midnight in Pacific time after `date`.
    public static func nextReset(after date: Date = Date()) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = pacific
        let start = cal.startOfDay(for: date)
        return cal.date(byAdding: .day, value: 1, to: start)!
    }

    // MARK: File

    public static func path(folder: DataFolder, accountId: String) -> String {
        folder.accountPath(accountId) + "/agent-usage.json"
    }

    /// Today's record (a new one when the stored record is for an earlier day).
    public static func load(folder: DataFolder, accountId: String, now: Date = Date()) -> AgentUsage {
        let today = day(of: now)
        guard let u = folder.readJSON(AgentUsage.self, at: path(folder: folder, accountId: accountId)), u.day == today else {
            return AgentUsage(day: today)
        }
        return u
    }

    /// Changes today's record under a file lock, so the CLI and the app never lose each other's counts.
    @discardableResult
    public static func update(folder: DataFolder, accountId: String, now: Date = Date(),
                              _ change: (inout AgentUsage) -> Void) -> AgentUsage {
        let file = path(folder: folder, accountId: accountId)
        let lockPath = file + ".lock"
        try? FileManager.default.createDirectory(atPath: (file as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        let fd = open(lockPath, O_CREAT | O_RDWR, 0o600)
        if fd >= 0 { flock(fd, LOCK_EX) }
        defer { if fd >= 0 { flock(fd, LOCK_UN); close(fd) } }
        var u = load(folder: folder, accountId: accountId, now: now)
        change(&u)
        try? folder.writeJSON(u, to: file)
        return u
    }

    /// Counts one tool call that ran.
    @discardableResult
    public static func record(tool: String, folder: DataFolder, accountId: String, now: Date = Date()) -> AgentUsage {
        update(folder: folder, accountId: accountId, now: now) { u in
            let c = cost(of: tool)
            u.used += c
            u.calls += 1
            u.byTool[tool, default: 0] += c
            u.lastCallAt = now
        }
    }

    /// Google said the daily limit is reached.
    @discardableResult
    public static func markLimitReached(folder: DataFolder, accountId: String, now: Date = Date()) -> AgentUsage {
        update(folder: folder, accountId: accountId, now: now) { u in if u.limitReachedAt == nil { u.limitReachedAt = now } }
    }
}
