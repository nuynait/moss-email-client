import Foundation

/// Related threads linked into one parent topic (DESIGN.md §31). The parent is not an email: its title and
/// description are written by an agent, its status comes from its tracked threads. Stored only on this Mac
/// (`accounts/<account>/groups/<id>.json`); losing it loses the links, which are made again with `l`.
public struct ThreadGroup: Codable, Equatable, Sendable, Identifiable {
    public var version = 1
    /// `g-…`, never a Gmail thread id (those are hex), so list rows can carry it as their id.
    public var id: String
    public var threadIds: [String]
    public var createdAt: Date
    public var updatedAt: Date
    /// Written by the group's agent session; nil until the first summary.
    public var title: String?
    public var headline: String?
    public var full: String?
    /// The newest message of every thread when the summary was asked for (what it covers).
    public var coversMessageIds: [String]?
    public var coversDate: Date?
    public var summarizedAt: Date?
    public var sessionId: String?
    public var agent: String?
    public var model: String?

    public init(id: String = ThreadGroup.newId(), threadIds: [String], now: Date = Date()) {
        self.id = id
        self.threadIds = threadIds
        createdAt = now
        updatedAt = now
    }

    public static func isGroupId(_ id: String) -> Bool { id.hasPrefix("g-") }

    public static func newId(now: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd-HHmm"
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return "g-" + f.string(from: now) + "-" + String((0..<4).map { _ in chars.randomElement()! })
    }

    /// The agent's `.mossmail/summary.json` for a group: title, headline and full description, all non-empty.
    public static func parseAgentFile(_ data: Data) -> (title: String, headline: String, full: String)? {
        guard let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        func text(_ k: String) -> String? {
            let s = (obj[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return s?.isEmpty == false ? s : nil
        }
        guard let t = text("title"), let h = text("headline"), let f = text("full") else { return nil }
        func cut(_ s: String, _ n: Int) -> String {
            let one = s.replacingOccurrences(of: "\n", with: " ")
            return one.count > n ? String(one.prefix(n - 1)) + "…" : one
        }
        return (cut(t, 80), cut(h, 120), f)
    }
}

public enum ThreadGroups {
    /// The parent's status from its tracked threads (user rules 2026-12-10). While any thread is still open
    /// (waiting, follow-up, new response, needs a reply): any new response, else any that needs a reply, else any
    /// that needs a follow-up, else waiting. When all are finished: cancelled only if every one is cancelled,
    /// otherwise done. nil when none is tracked. The parent's status can't be set by hand.
    public static func combined(_ statuses: [TrackStatus]) -> TrackStatus? {
        for s in [TrackStatus.newResponse, .replyOwed, .followUp, .waiting] where statuses.contains(s) { return s }
        if statuses.isEmpty { return nil }
        return statuses.allSatisfy { $0 == .cancelled } ? .cancelled : .done
    }

    /// The result of `↩` in link mode.
    public struct LinkResult: Equatable, Sendable {
        /// Groups to write (the new or edited group, and others that lost threads to it).
        public var save: [ThreadGroup]
        /// Groups to delete (merged into the new one, or left with fewer than two threads).
        public var delete: [String]
        /// The group the links made, or nil when it dissolved.
        public var group: ThreadGroup?
    }

    /// Links `members` (thread ids) into one group. `editing` is the group `l` was pressed on (it keeps its id);
    /// a thread taken from another group leaves it, and a group left with one thread dissolves. Fewer than two
    /// members dissolves the edited group.
    public static func link(members: [String], editing: String?, groups: [ThreadGroup], now: Date = Date()) -> LinkResult {
        var seen = Set<String>()
        let members = members.filter { seen.insert($0).inserted }
        var save: [ThreadGroup] = []
        var delete: [String] = []
        for g in groups where g.id != editing {
            let left = g.threadIds.filter { !seen.contains($0) }
            if left.count == g.threadIds.count { continue }
            if left.count < 2 { delete.append(g.id) } else {
                var changed = g
                changed.threadIds = left
                changed.updatedAt = now
                save.append(changed)
            }
        }
        guard members.count >= 2 else {
            if let editing, groups.contains(where: { $0.id == editing }) { delete.append(editing) }
            return LinkResult(save: save, delete: delete, group: nil)
        }
        var group = groups.first { $0.id == editing } ?? ThreadGroup(threadIds: members, now: now)
        if group.threadIds != members {
            group.threadIds = members
            // A changed set of threads needs a new title and description.
            group.coversMessageIds = nil
        }
        group.updatedAt = now
        save.append(group)
        return LinkResult(save: save, delete: delete, group: group)
    }
}

extension MailStore {
    private var groupsDir: String { root + "/groups" }

    public func loadGroups() -> [ThreadGroup] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: groupsDir)) ?? []
        return names.filter { $0.hasSuffix(".json") }
            .compactMap { folder.readJSON(ThreadGroup.self, at: groupsDir + "/" + $0) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    public func saveGroup(_ group: ThreadGroup) throws {
        try folder.writeJSON(group, to: groupsDir + "/\(group.id).json")
    }

    public func deleteGroup(_ id: String) {
        try? FileManager.default.removeItem(atPath: groupsDir + "/\(id).json")
    }
}
