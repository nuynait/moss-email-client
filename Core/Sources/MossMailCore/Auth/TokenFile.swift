import Foundation

/// Google refresh tokens kept as files in the data folder, readable only by the Mac user (DESIGN.md §3):
///
///     <data>/accounts/<id>/auth/            0700
///     <data>/accounts/<id>/auth/sync.json   the app's own sign-in (mail sync, sending)          0600
///     <data>/accounts/<id>/auth/agent.json  the AI-agent sign-in for Google's Gmail MCP server  0600
///
/// Until 2026-12-11 the sync token was in the login Keychain. The Keychain asks for the password whenever a
/// differently signed copy of the app reads it (a test build after an installed one), so the token moved here.
/// The first launch after the move reads the Keychain once, writes the file and deletes the Keychain item.
public enum TokenFile {
    public enum Kind: String, Sendable { case sync, agent }

    public struct Stored: Codable, Sendable {
        public var refreshToken: String
        public var email: String
        public var scope: String?
        public var savedAt: Date
    }

    public static func dir(folder: DataFolder, accountId: String) -> String { folder.accountPath(accountId) + "/auth" }
    public static func path(folder: DataFolder, accountId: String, kind: Kind) -> String {
        dir(folder: folder, accountId: accountId) + "/\(kind.rawValue).json"
    }

    public static func load(folder: DataFolder, accountId: String, kind: Kind) -> Stored? {
        folder.readJSON(Stored.self, at: path(folder: folder, accountId: accountId, kind: kind))
    }

    public static func save(_ refreshToken: String, email: String, scope: String?, folder: DataFolder,
                            accountId: String, kind: Kind) throws {
        let d = dir(folder: folder, accountId: accountId)
        try folder.requireReady()
        try DataPaths.makePrivate(d)
        let file = path(folder: folder, accountId: accountId, kind: kind)
        let data = try JSONCoding.encoder.encode(Stored(refreshToken: refreshToken, email: email.lowercased(),
                                                        scope: scope, savedAt: Date()))
        try folder.write(data, to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file)
    }

    public static func delete(folder: DataFolder, accountId: String, kind: Kind) {
        try? folder.remove(path(folder: folder, accountId: accountId, kind: kind))
    }

    /// The sync token: the file, else the old Keychain item (moved into the file, then deleted from the Keychain).
    public static func loadSync(folder: DataFolder, record: AccountRecord) -> String? {
        if let s = load(folder: folder, accountId: record.id, kind: .sync) { return s.refreshToken }
        guard let old = TokenKeychain.load(for: record.email) else { return nil }
        do {
            try save(old, email: record.email, scope: nil, folder: folder, accountId: record.id, kind: .sync)
            TokenKeychain.delete(for: record.email)
        } catch {}
        return old
    }
}
