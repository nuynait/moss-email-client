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

  filters [--json]  Gmail filters that skip the inbox, and whether their mail is on this Mac
\(localUsage)\(trackedUsage)\(contactsUsage)\(signaturesUsage)\(attachmentsUsage)\(draftUsage)\(gmailUsage)      common options: --account <email>  (needed only when no account or several exist)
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

let args = Array(CommandLine.arguments.dropFirst())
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
                       "accounts": accounts().map { ["id": $0.id, "email": $0.email, "trackingLabel": $0.mossLabelName] }])
        } else {
            let free = info.freeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "?"
            print("data folder: \(info.path) · ready · \(free) free")
            for a in accounts() { print("account:     \(a.email) · tracking label \(a.mossLabelName)") }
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

/// The account the command is about: `--account`, else the only one in the data folder.
func resolveAccount(_ options: [String: String]) -> String {
    if let a = options["account"] { return a.contains("@") ? AccountRecord.id(for: a) : a }
    let ids = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path + "/accounts")) ?? []).filter { $0.hasPrefix("a-") }
    if ids.count == 1 { return ids[0] }
    fail(ids.isEmpty ? "mossmail: no account yet; pass --account <your gmail address>"
                     : "mossmail: several accounts; pass --account <email>", .usage)
}

func requireFolder() {
    if case .unavailable(let path, let problem) = folder.check() {
        fail("data folder not found: \(path) (\(problem.summary))", .dataFolderMissing)
    }
}

/// The accounts in the data folder, as `status` lists them: an agent with its own Gmail tool checks that both are the
/// same account (skill gmail).
func accounts() -> [AccountRecord] {
    let root = folder.path + "/accounts"
    let ids = ((try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []).filter { $0.hasPrefix("a-") }.sorted()
    return ids.compactMap { MailStore(folder: folder, accountId: $0).loadAccount() }
}

/// `mossmail filters`: which mail is not on this Mac because the person's own Gmail filters keep it out of the inbox.
/// Read only: "Skip download" is the person's switch, in Settings → Mail filters.
func runFilters(_ words: [String]) {
    requireFolder()
    let (pos, opts, flags) = parseOptions(words)
    guard pos.isEmpty || pos == ["list"] else { fail("mossmail filters: unknown subcommand '\(pos[0])'\n\n" + usage, .usage) }
    let set = MailFilterStore(folder: folder, accountId: resolveAccount(opts)).load()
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
