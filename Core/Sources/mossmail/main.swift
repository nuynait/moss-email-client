import Foundation
import MossMailCore

// `mossmail`: how MOSS and agent sessions talk to the app (DESIGN.md §16).
// Exit codes: 0 ok, 2 usage, 3 data folder not found, 4 not found, 5 conflict, 6 declined, 7 still waiting,
// 8 app not running, 9 Google wants an approval, 10 Gmail MCP daily limit reached, 11 Google error.

enum Exit: Int32 {
    case ok = 0, usage = 2, dataFolderMissing = 3, notFound = 4, conflict = 5, declined = 6, waiting = 7
    case appNotRunning = 8, approvalNeeded = 9, dailyLimit = 10, google = 11
}

let usage = """
usage: mossmail <command> [options]

  status [--json]   data folder state and the signed-in account (exit 3 if the data folder is not usable)
  init              initialize the data folder (creates it if missing, writes the marker); refuses a non-empty folder
  version           print the version

  accounts [--json] every account: name, address, what it is for
  google-client workspace|personal|agent
                    check a client file of the library: its type, client id and project id, never its secret (waits up to 15 s
                    for the file)
  repair keep <step> <path> · repair check <step>
                    for an agent that repairs the library after an update of it failed

  filters [--json]  Gmail filters that skip the inbox, and whether their mail is on this Mac
\(localUsage)\(trackedUsage)\(contactsUsage)\(signaturesUsage)\(attachmentsUsage)\(draftUsage)\(gmailUsage)      common options: --account <name or address>  (needed only with several accounts, when no thread or draft says which)
                      --by <who>         (recorded in events.jsonl; default "cli", MOSS passes "moss")

"""

func printJSON(_ object: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    print(String(data: data, encoding: .utf8)!)
}

func fail(_ message: String, _ code: Exit) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code.rawValue)
}

/// `-dataFolderPath <library>` (another library than the app's) is read as a setting, so no command sees it as a word.
let args: [String] = {
    var words = Array(CommandLine.arguments.dropFirst())
    if let i = words.firstIndex(of: "-dataFolderPath") { words.removeSubrange(i..<min(i + 2, words.count)) }
    return words
}()
let settings = AppSettings.load()
let folder = settings.dataFolder
logThisCommand(args, folder: folder)

switch args.first {
case "status":
    let json = args.contains("--json")
    let state = folder.check()
    switch state {
    case .ready(let info):
        if json {
            printJSON(["dataFolder": ["path": info.path, "state": "ready", "volumeUUID": info.volumeUUID,
                                      "freeBytes": info.freeBytes ?? -1],
                       "accounts": accounts().map(accountJSON)])
        } else {
            let free = info.freeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "?"
            print("data folder: \(info.path) · ready · \(free) free")
            for a in accounts() { print("account:     \(a.isNamed ? "\(a.title) · " : "")\(a.email) · tracking label \(a.mossLabelName)") }
        }
        exit(Exit.ok.rawValue)
    case .unavailable(let path, let problem):
        if json {
            printJSON(["dataFolder": ["path": path, "state": "unavailable", "problem": problem.summary]])
            exit(Exit.dataFolderMissing.rawValue)
        }
        fail("data folder not found: \(path) (\(problem.summary))", .dataFolderMissing)
    }

case "init":
    do {
        let info = try folder.initialize(by: "mossmail init")
        print("initialized \(info.path)")
    } catch let error as DataFolder.InitializeError {
        if case .notAllowed(let p) = error, p != .notWritable { fail("data folder not found: \(folder.path) (\(p.summary))", .dataFolderMissing) }
        fail("mossmail init: \(error)", .conflict)
    } catch {
        fail("mossmail init: \(error)", .conflict)
    }

case "accounts":
    requireFolder()
    if args.contains("--json") { printJSON(["accounts": accounts().map(accountJSON)]) } else { print(accountLines(accounts())) }

case "google-client":
    runGoogleClient(Array(args.dropFirst()))

case "repair":
    runRepair(Array(args.dropFirst()))

case "filters":
    runFilters(Array(args.dropFirst()))

case "draft":
    runDraft(Array(args.dropFirst()))

case "send":
    runSend(Array(args.dropFirst()))

case "gmail":
    runGmail(Array(args.dropFirst()))

case "search":
    runSearch(Array(args.dropFirst()))

case "thread":
    runThread(Array(args.dropFirst()))

case "local":
    runLocalCheck(Array(args.dropFirst()))

case "launch":
    runLaunch()

case "signatures":
    runSignatures(Array(args.dropFirst()))

case "contacts":
    runContacts(Array(args.dropFirst()))

case "attachments":
    runAttachments(Array(args.dropFirst()))

case "writing":
    runWriting()

case "threads":
    runThreads(Array(args.dropFirst()))

case "fetch", "track", "untrack", "mark":
    runAppOp(args[0], Array(args.dropFirst()))

case "version", "--version":
    // The app's own: this program is in its Contents/Helpers.
    let contents = Bundle.main.executableURL?.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
    let info = contents.flatMap { NSDictionary(contentsOf: $0.appendingPathComponent("Info.plist")) }
    print("mossmail \(info?["CFBundleShortVersionString"] as? String ?? "(outside the app)")")

case nil, "help", "-h", "--help":
    print(usage, terminator: "")
    exit(args.isEmpty ? Exit.usage.rawValue : Exit.ok.rawValue)

default:
    fail("mossmail: unknown command '\(args[0])'\n\n" + usage, .usage)
}


// MARK: options, accounts, filters

/// `--key value` options and positional words.
func parseOptions(_ words: [String]) -> (positional: [String], options: [String: String], flags: Set<String>) {
    var pos: [String] = []
    var opts: [String: String] = [:]
    var flags: Set<String> = []
    var i = 0
    while i < words.count {
        let w = words[i]
        if w.hasPrefix("--") {
            let key = String(w.dropFirst(2))
            if i + 1 < words.count, !words[i + 1].hasPrefix("--") { opts[key] = words[i + 1]; i += 2; continue }
            flags.insert(key)
        } else {
            pos.append(w)
        }
        i += 1
    }
    return (pos, opts, flags)
}

/// The account a command is about: the one named with --account, else the one that has the thread or draft in `ids`, else
/// the one of the agent session this runs in, else the only one.
func resolveAccount(_ options: [String: String], _ ids: [String] = []) -> String {
    let all = LibraryAccounts(folder, order: accountOrder, signedInOnly: false)
    if let text = options["account"] {
        switch all.find(text) {
        case .one(let a): return a.id
        case .several(let some): fail("mossmail: \"\(text)\" could be several accounts:\n" + accountLines(some), .usage)
        case .none: fail("mossmail: no account \"\(text)\"\n" + accountLines(all.active), .notFound)
        }
    }
    if all.active.count == 1 { return all.active[0].id }
    if all.active.isEmpty { fail("mossmail: no account yet; sign in in MOSS Mail first", .usage) }
    for id in ids + [options["thread"]].compactMap({ $0 }) where !id.isEmpty && !id.contains("/") {
        if let a = all.active.first(where: { a in
            MailStore(folder: folder, accountId: a.id).loadThread(id) != nil || DraftStore(folder: folder, accountId: a.id).has(id)
        }) { return a.id }
    }
    if let id = ProcessInfo.processInfo.environment["MOSSMAIL_ACCOUNT"], all.active.contains(where: { $0.id == id }) { return id }
    fail("mossmail: several accounts; pass --account <name>:\n" + accountLines(all.active), .usage)
}

/// The person's order, from the library's settings.
var accountOrder: [String] { UserDefaults(suiteName: AppSettings.domain)?.stringArray(forKey: "accountOrder") ?? [] }

func requireFolder() {
    if case .unavailable(let path, let problem) = folder.check() {
        fail("data folder not found: \(path) (\(problem.summary))", .dataFolderMissing)
    }
    if let why = LibraryUpdater.blocked(folder) { fail("mossmail: \(why)", .conflict) }
}

/// The accounts in the app, as `status` and `accounts` list them. An agent picks the one that fits by name and
/// description, and one with its own Gmail tool checks that both are the same account (skill gmail).
func accounts() -> [AccountRecord] { LibraryAccounts(folder, order: accountOrder, signedInOnly: false).active }

func accountJSON(_ a: AccountRecord) -> [String: Any] {
    ["id": a.id, "email": a.email, "name": a.name ?? "", "description": a.description ?? "", "trackingLabel": a.mossLabelName]
}

func accountLines(_ all: [AccountRecord]) -> String {
    all.map { "  \($0.title) · \($0.email)" + (($0.description ?? "").isEmpty ? "" : " · \($0.description!)") }.joined(separator: "\n")
}

/// `mossmail repair …` (DESIGN.md §45): what the repairing agent uses.
func runRepair(_ words: [String]) {
    if case .unavailable(let path, let problem) = folder.check() { fail("data folder not found: \(path) (\(problem.summary))", .dataFolderMissing) }
    let u = LibraryUpdater(folder: folder, appVersion: "mossmail")
    guard words.count >= 2, let step = Int(words[1]), LibraryMigrations.all.contains(where: { $0.number == step }) else {
        fail("usage: mossmail repair keep <step> <path in the library> | mossmail repair check <step>", .usage)
    }
    do {
        switch words[0] {
        case "keep" where words.count == 3:
            let inside = folder.path + "/", path = words[2].hasPrefix(inside) ? String(words[2].dropFirst(inside.count)) : words[2]
            try u.keepForAgent(step, path)
            print("kept \(path) · you can change it now")
        case "check":
            let left = try LibraryMigrations.all.first { $0.number == step }!.missing(folder)
            if !left.isEmpty { fail("still missing:\n" + left.map { "  " + $0 }.joined(separator: "\n"), .conflict) }
            print("everything is right · MOSS Mail opens by itself in a moment")
        default: fail("usage: mossmail repair keep <step> <path in the library> | mossmail repair check <step>", .usage)
        }
    } catch { fail("mossmail repair: \(error)", .conflict) }
}

/// `mossmail google-client`: for the agent that sets up a Google client. It needs no Python on the Mac, and the file with
/// the secret is never printed.
func runGoogleClient(_ words: [String]) {
    if case .unavailable(let path, let problem) = folder.check() { fail("data folder not found: \(path) (\(problem.summary))", .dataFolderMissing) }
    let paths = DataPaths(root: folder.path)
    let file: String
    switch words {
    case ["workspace"], ["personal"]: file = paths.client(GoogleClientKind(rawValue: words[0])!)
    case ["agent"]: file = paths.agentClient
    default: fail("usage: mossmail google-client workspace|personal|agent", .usage)
    }
    // The app moves the browser's download here within a few seconds.
    let end = Date().addingTimeInterval(15)
    while !FileManager.default.fileExists(atPath: file), Date() < end { Thread.sleep(forTimeInterval: 0.25) }
    guard FileManager.default.fileExists(atPath: file) else { fail("no client file yet: \(file)", .notFound) }
    do {
        let c = try OAuthClientConfig.load(path: file)
        guard OAuthClientConfig.isDesktopClient(path: file) else {
            fail("wrong type: web \(c.clientId)\nMOSS Mail needs a client of the type Desktop app", .conflict)
        }
        print("type:       Desktop app (installed)\nclient id:  \(c.clientId)\nproject id: \(c.projectId ?? "not in the file")")
    } catch { fail("mossmail google-client: \(AuthError.badClient(file))", .conflict) }
}

/// `mossmail filters`: which mail is not on this Mac because the person's own Gmail filters keep it out of the inbox.
/// Read only: "Skip download" is the person's switch, in Settings → Mail filters.
func runFilters(_ words: [String]) {
    requireFolder()
    let (pos, opts, flags) = parseOptions(words)
    guard pos.isEmpty || pos == ["list"] else { fail("mossmail filters: unknown subcommand '\(pos[0])'\n\n" + usage, .usage) }
    let set = MailFilterStore(folder: folder, accountId: resolveAccount(opts, pos)).load()
    if flags.contains("json") {
        printJSON(["on": set.on, "readAt": set.readAt.map { ISO8601DateFormatter().string(from: $0) } ?? NSNull(),
                   "filters": set.filters.map { f in
                       ["matches": f.title, "gmailSearch": f.gmailQuery, "labels": f.labelNames,
                        "downloaded": !(set.on && set.isTicked(f))] as [String: Any]
                   }])
        return
    }
    if set.filters.isEmpty { print("no Gmail filter skips the inbox: all mail downloads"); return }
    if !set.on { print("skip download is off for all filters: all mail downloads") }
    for f in set.filters {
        let label = f.labelNames.isEmpty ? "" : " · label \(f.labelNames.joined(separator: ", "))"
        print("\(set.on && set.isTicked(f) ? "not downloaded" : "downloaded    ")  \(f.title)\(label)")
    }
}
