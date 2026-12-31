import Foundation

/// The accounts of a library (DESIGN.md §46): each has its folder `accounts/<id>/`.
public struct LibraryAccounts: Sendable, Equatable {
    /// In the person's order (Settings → Accounts); new ones at the end.
    public var active: [AccountRecord] = []
    /// Taken out of the app while their mail stayed on this Mac, or signed out by an older version.
    public var removed: [AccountRecord] = []

    public init() {}

    /// `signedInOnly` false: a copied library without its sign-ins (screenshots, tests) has its accounts too.
    public init(_ folder: DataFolder, order: [String], signedInOnly: Bool = true) {
        let records = LibraryFiles.accounts(folder).compactMap { MailStore(folder: folder, accountId: $0).loadAccount() }
        let here = { (r: AccountRecord) in
            !r.isRemoved && (!signedInOnly || FileManager.default.fileExists(atPath: TokenFile.path(folder: folder, accountId: r.id, kind: .sync)))
        }
        active = Self.sort(records.filter(here), by: order)
        removed = records.filter { !here($0) }.sorted { $0.email < $1.email }
    }

    /// Unknown ones follow in the order they were added.
    public static func sort(_ records: [AccountRecord], by order: [String]) -> [AccountRecord] {
        let place = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return records.sorted { a, b in
            let (x, y) = (place[a.id] ?? .max, place[b.id] ?? .max)
            return x != y ? x < y : (a.createdAt, a.id) < (b.createdAt, b.id)
        }
    }

    public enum Match: Equatable { case one(AccountRecord), none, several([AccountRecord]) }

    /// What a person or an agent writes for an account: its address, its name, its id, or the clear beginning of one.
    public func find(_ text: String) -> Match {
        let t = text.trimmingCharacters(in: .whitespaces).lowercased()
        guard !t.isEmpty else { return .none }
        if let a = active.first(where: { $0.id == t || $0.email == t }) { return .one(a) }
        for same in [{ (a: AccountRecord) in (a.name ?? "").lowercased() == t },
                     { (a: AccountRecord) in (a.name ?? "").lowercased().hasPrefix(t) || a.email.hasPrefix(t) }] {
            let found = active.filter(same)
            if found.count == 1 { return .one(found[0]) }
            if found.count > 1 { return .several(found) }
        }
        return .none
    }
}

/// The Google client files of one account (DESIGN.md §46). A file somebody just made or was given waits in `clients/`
/// until the sign-in with it worked; then the account keeps its own copy.
public struct AccountClient: Sendable {
    public let folder: DataFolder
    public let accountId: String

    public init(folder: DataFolder, accountId: String) {
        self.folder = folder
        self.accountId = accountId
    }

    public var path: String { TokenFile.dir(folder: folder, accountId: accountId) + "/client.json" }
    public var agentPath: String { TokenFile.dir(folder: folder, accountId: accountId) + "/agent-client.json" }

    /// Its own file, else the waiting one or the one built into the app.
    public func resolved(_ kind: GoogleClientKind) -> String? {
        FileManager.default.fileExists(atPath: path) ? path : kind.resolvedPath
    }

    public func load(_ kind: GoogleClientKind) throws -> OAuthClientConfig { try OAuthClientConfig.load(path: resolved(kind) ?? kind.path) }

    /// After a sign-in with the waiting file. A personal client works only for the Gmail account that made it, so it
    /// moves; a Workspace's stays for the next account of the same organization.
    public func keep(_ kind: GoogleClientKind) throws {
        let waiting = DataPaths(root: folder.path).client(kind), fm = FileManager.default
        guard let data = fm.contents(atPath: waiting) else { return }
        try DataPaths.makePrivate(TokenFile.dir(folder: folder, accountId: accountId))
        try folder.write(data, to: path)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        if kind == .personal { try folder.remove(waiting) }
    }
}
