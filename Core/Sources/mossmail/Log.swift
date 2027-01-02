import Darwin
import Foundation
import MossMailCore

// Each command leaves one line in the app's log (DESIGN.md §43.9): which command, with which options, how it ended
// and how long it took. Never what was given to it: a search, an id, a name, a file.

nonisolated(unsafe) private var startedAt = Date()
nonisolated(unsafe) private var endedWith: Int32 = 0

/// Every exit of this program goes through here, so the line can name the code.
func exit(_ code: Int32) -> Never {
    endedWith = code
    Darwin.exit(code)
}

func logThisCommand(_ args: [String], folder: DataFolder) {
    let commands: Set = ["status", "init", "google-client", "filters", "draft", "send", "gmail", "search", "thread", "threads", "local", "launch",
                         "signatures", "contacts", "attachments", "writing", "fetch", "track", "untrack", "mark"]
    guard let first = args.first, commands.contains(first) else { return }
    let second: Set = ["create", "update", "show", "list", "versions", "version", "rollback", "status", "delete", "search", "thread", "call",
                       "tools", "usage", "signin"]
    words = [first] + (["draft", "gmail"].contains(first) ? args.dropFirst().prefix(1).filter(second.contains) : [])
        + args.dropFirst().filter { $0.range(of: #"^--[a-z][a-z-]{1,20}$"#, options: .regularExpression) != nil }
    place = folder
    startedAt = Date()
    atexit { writeLine() }
}

nonisolated(unsafe) private var words: [String] = []
nonisolated(unsafe) private var place: DataFolder?

private func writeLine() {
    guard let place, place.check().isReady else { return }
    let end = endedWith == 0 ? "ok" : Exit(rawValue: endedWith).map { "\($0)" } ?? "exit \(endedWith)"
    AppLog.shared.write(endedWith == 0 || endedWith == Exit.waiting.rawValue ? .info : .warn, "mossmail",
                        "\(words.joined(separator: " ")) · \(end) · \(AppLog.took(since: startedAt))")
    AppLog.shared.use(place)
    AppLog.shared.finish()
}
