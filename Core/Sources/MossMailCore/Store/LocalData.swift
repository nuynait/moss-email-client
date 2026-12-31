import Foundation

/// What an account has on this Mac and nowhere else (DESIGN.md §43.9): Gmail has the mail, but not these.
public struct LocalOnly: Sendable, Equatable {
    public var drafts = 0
    /// Threads with a status, a follow-up date or a reply owed that the person set.
    public var followUps = 0
    public var summaries = 0
    public var linkedTopics = 0
    public var signatures = 0
    public var sessions = 0

    public init() {}

    /// "2 unsent drafts", "1 linked topic" …, only what there is.
    public var lines: [String] {
        func line(_ n: Int, _ one: String, _ many: String) -> String? { n == 0 ? nil : "\(n) \(n == 1 ? one : many)" }
        return [line(drafts, "unsent draft", "unsent drafts"),
                line(followUps, "follow-up date or status you set", "follow-up dates and statuses you set"),
                line(summaries, "topic summary", "topic summaries"),
                line(linkedTopics, "group of linked topics", "groups of linked topics"),
                line(signatures, "signature", "signatures"),
                line(sessions, "agent conversation", "agent conversations")].compactMap { $0 }
    }
}

extension DataFolder {
    public func localOnly(accountId: String) -> LocalOnly {
        let store = MailStore(folder: self, accountId: accountId), fm = FileManager.default
        var out = LocalOnly()
        out.drafts = DraftStore(folder: self, accountId: accountId).list().count
        for id in store.allThreadIds() {
            if let t = store.loadTracking(id), t.manual != nil || t.deferredUntil != nil || t.replyOwedAt != nil { out.followUps += 1 }
            if fm.fileExists(atPath: store.threadDir(id) + "/summary.json") || fm.fileExists(atPath: store.threadDir(id) + "/message-summaries.json") { out.summaries += 1 }
        }
        out.linkedTopics = store.loadGroups().count
        out.signatures = store.loadSignatures().signatures.count
        out.sessions = AgentSessionStore(folder: self).list().filter { $0.accountId == accountId }.count
        return out
    }

    /// Deletes everything of an account from the data folder: mail, drafts, sign-ins, its lines in the event log and
    /// the setup browser's profile (it can hold a Google sign-in). The caller has stopped everything that writes there,
    /// and clears the index. The folder is moved away first, so an interruption never leaves half an account.
    public func deleteAccount(_ accountId: String) throws {
        try requireReady()
        guard !accountId.isEmpty, !accountId.contains("/"), accountId != ".", accountId != ".." else { return }
        let fm = FileManager.default, paths = DataPaths(root: path)
        try DataPaths.makePrivate(paths.tmp)
        for (item, name) in [(accountPath(accountId), accountId), (paths.browserProfile, "browser")] where fm.fileExists(atPath: item) {
            try fm.moveItem(atPath: item, toPath: paths.tmp + "/\(Self.leftover)\(name)-\(UUID().uuidString.prefix(8))")
        }
        let log = path + "/" + DataLayout.eventsFile
        if let text = try? String(contentsOfFile: log, encoding: .utf8) {
            let mine = "\"account\":\"\(accountId)\""
            try write(Data(text.split(separator: "\n").filter { !$0.contains(mine) }.map { $0 + "\n" }.joined().utf8), to: log)
        }
        removeLeftovers()
    }

    private static let leftover = "deleted-"

    /// What an interrupted delete left behind; also run at launch.
    public func removeLeftovers() {
        guard check().isReady else { return }
        let tmp = DataPaths(root: path).tmp
        for name in (try? FileManager.default.contentsOfDirectory(atPath: tmp)) ?? [] where name.hasPrefix(Self.leftover) {
            try? FileManager.default.removeItem(atPath: tmp + "/" + name)
        }
    }
}

extension DataFolder {
    /// How much of the disk an account's folder takes. It reads every file's size, so it belongs off the main thread.
    public func accountSize(_ accountId: String) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let all = FileManager.default.enumerator(at: URL(fileURLWithPath: accountPath(accountId)), includingPropertiesForKeys: Array(keys)) else { return 0 }
        var sum: Int64 = 0
        for case let url as URL in all {
            if let v = try? url.resourceValues(forKeys: keys), v.isRegularFile == true { sum += Int64(v.totalFileAllocatedSize ?? 0) }
        }
        return sum
    }
}
