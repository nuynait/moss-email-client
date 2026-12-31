import Foundation

/// The steps, in order. How to add one: DESIGN.md §45. In short: the next number, `DataFolderMarker.currentFormat` raised
/// with it, a check that says in words what is missing, an `up` that changes files only through `MigrationRun`, a guide for
/// an agent, and a test that runs it on a library as the older version left it. Never change a step that was released, and
/// never delete what can't be fetched from Gmail again.
public enum LibraryMigrations {
    public static let all: [LibraryMigration] = [notificationsPerAccount, clientPerAccount, accountNames]

    // MARK: 2

    /// The old names in settings.json, the new ones in account.json.
    private static let notificationNames = [("notifyTrackedReplies", "trackedReplies", true), ("notifyTrackedAfterSummary", "afterSummary", true),
                                            ("notifyThreadReplies", "threadReplies", false), ("notifyAllMail", "allMail", false)]

    /// With several accounts, each has its own notification settings. They were one set for the library.
    static let notificationsPerAccount = LibraryMigration(
        number: 2, name: "notifications-per-account", title: "Give every account its own notification settings", step: .background,
        optional: true,
        missing: { folder in
            try LibraryFiles.accounts(folder).compactMap { id in
                let path = "accounts/\(id)/account.json"
                let has = try LibraryFiles.json(folder, path)?["notifications"] as? [String: Any]
                return has == nil ? "\(path) has no notification settings" : nil
            }
        },
        up: { run in
            let file = LibrarySettings.fileName
            let settings = try LibraryFiles.json(run.folder, file)?["settings"] as? [String: Any] ?? [:]
            var values: [String: Any] = [:]
            for (old, new, standard) in notificationNames { values[new] = settings[old] as? Bool ?? standard }
            for id in LibraryFiles.accounts(run.folder) {
                try run.editJSON("accounts/\(id)/account.json") { if $0["notifications"] == nil { $0["notifications"] = values } }
            }
            guard notificationNames.contains(where: { settings[$0.0] != nil }) else { return }
            try run.editJSON(file) { all in
                all["settings"] = settings.filter { s in !notificationNames.contains { $0.0 == s.key } }
            }
        },
        guide: """
            Each account has its own notification settings. Until now they were one set for the whole library, in \
            `settings.json` under `settings`: `notifyTrackedReplies`, `notifyTrackedAfterSummary`, `notifyThreadReplies`, \
            `notifyAllMail` (true or false; a missing one means true, true, false, false in this order).

            Right is: every `accounts/<id>/account.json` has an object `notifications` with these four, and everything else \
            in the file is unchanged:

                "notifications" : { "trackedReplies" : true, "afterSummary" : true, "threadReplies" : false, "allMail" : false }

            The four old names are then removed from `settings.json`; that file must stay valid JSON.
            """)

    // MARK: 3

    /// (the account's own file, the one it had to share, the sign-in that needs it)
    private static func clients(_ id: String, _ account: [String: Any]?) -> [(own: String, shared: String, signIn: String)] {
        let auth = "accounts/\(id)/auth/"
        return [(auth + "client.json", "clients/\(account?["clientKind"] as? String ?? "workspace").json", auth + "sync.json"),
                (auth + "agent-client.json", "clients/agent.json", auth + "agent.json")]
    }

    /// The Google client files were one per kind for the whole library. A personal one works only for the Gmail account
    /// that made it, so a second personal account would have taken the place of the first one's.
    static let clientPerAccount = LibraryMigration(
        number: 3, name: "client-per-account", title: "Give every account its own Google client file", step: .background, optional: true,
        missing: { folder in
            try LibraryFiles.accounts(folder).flatMap { id in
                clients(id, try LibraryFiles.json(folder, "accounts/\(id)/account.json"))
                    .filter { LibraryFiles.has(folder, $0.signIn) && LibraryFiles.has(folder, $0.shared) && !LibraryFiles.has(folder, $0.own) }
                    .map { "\($0.own) is missing" }
            }
        },
        up: { run in
            for id in LibraryFiles.accounts(run.folder) {
                for c in clients(id, try LibraryFiles.json(run.folder, "accounts/\(id)/account.json"))
                where LibraryFiles.has(run.folder, c.signIn) && LibraryFiles.has(run.folder, c.shared) && !LibraryFiles.has(run.folder, c.own) {
                    try run.copySecret(c.shared, to: c.own)
                }
                // The next personal account makes its own. A Workspace's can be used again in the same organization.
                let personal = try LibraryFiles.json(run.folder, "accounts/\(id)/account.json")?["clientKind"] as? String == "personal"
                for c in personal ? clients(id, ["clientKind": "personal"]) : [] where LibraryFiles.has(run.folder, c.own) && LibraryFiles.has(run.folder, c.shared) {
                    try run.remove(c.shared)
                }
            }
        },
        guide: """
            Each account keeps the Google client files it signs in with. Until now they were one per kind for the whole \
            library: `clients/workspace.json`, `clients/personal.json` and `clients/agent.json` (the agents' one).

            Right is: every account that has `accounts/<id>/auth/sync.json` also has `accounts/<id>/auth/client.json`, a copy \
            of `clients/<clientKind>.json` (`clientKind` is in its `account.json`; without it: `workspace`). Every account \
            that has `auth/agent.json` also has `auth/agent-client.json`, a copy of `clients/agent.json`. The copies have the \
            permissions 600. For a personal account (`clientKind` is `personal`) the shared files are then deleted. These files hold secrets: copy them with `cp -p`, never print or read what is in them.
            """)

    // MARK: 4

    /// The app and the agents tell accounts apart by a name and a description that the person gives.
    static let accountNames = LibraryMigration(
        number: 4, name: "account-names", title: "Give every account a name and a description", step: .page("accountNames"),
        missing: { folder in
            try LibraryFiles.accounts(folder).flatMap { id -> [String] in
                let path = "accounts/\(id)/account.json"
                // Signed out, or removed with its mail kept: asked when it is added again.
                guard let a = try LibraryFiles.json(folder, path), a["removedAt"] == nil, LibraryFiles.has(folder, "accounts/\(id)/auth/sync.json") else { return [] }
                func empty(_ key: String) -> Bool { ((a[key] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                return [empty("name") ? "\(path) has no name" : nil, empty("description") ? "\(path) has no description" : nil].compactMap { $0 }
            }
        },
        up: { run in
            for id in LibraryFiles.accounts(run.folder) {
                guard let answer = run.answers[id] else { continue }
                try run.editJSON("accounts/\(id)/account.json") { a in
                    for key in ["name", "description", "color"] {
                        let text = (answer[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty { a[key] = text }
                    }
                }
            }
        },
        guide: """
            Each account has a name (short, for example `Work`) and a description (what the account is for, one or two \
            sentences; agents use it to pick the right account). Ask the person for both, don't make them up.

            Right is: every `accounts/<id>/account.json` has both as text that isn't empty, and everything else in the file \
            is unchanged. `email` in the same file says which account it is. `color` is optional, one of teal, purple, \
            bronze, sky, olive, slate, a different one for each account:

                "name" : "Work", "description" : "Juniper Coffee: customers, suppliers and the team", "color" : "teal"
            """)
}
