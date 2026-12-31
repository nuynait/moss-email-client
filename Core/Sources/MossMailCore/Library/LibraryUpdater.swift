import Foundation

/// Brings a library to the app's format before the app uses it (DESIGN.md §45).
///
///     <data>/.moss-email-root.json       `format`: the last step that is done
///     <data>/migrations/<number>/        only while that step is unfinished: run.json (it started), old/ (what `down`
///                                        needs), agent/ (what an agent changed by hand)
///     <data>/migrations/failed.json      optional steps that didn't work, tried again by the next version of the app
///
/// For each missing step: write down that it started, `up` (which keeps every old file first), check, raise the number,
/// delete the old files. When `up` fails, `down` puts everything back and the old files are deleted too, so they are there
/// only while something is unfinished. After a crash in the middle, `down` runs at the next start.
public struct LibraryUpdater: Sendable {
    public static let folderName = "migrations"

    public struct Failure: Sendable, Equatable {
        public var number: Int
        public var title: String
        /// Why it stopped, in words for the person.
        public var why: String
        /// Everything is as it was before. False: putting back failed as well, and the old files are kept.
        public var restored: Bool
        public var agentCanHelp: Bool
        public var optional: Bool
    }

    public enum Outcome: Sendable, Equatable {
        /// The library is at the app's format. `failed`: optional steps that didn't work.
        case ready(failed: [Failure])
        /// Step `number` needs answers.
        case page(number: Int, name: String)
        case failed(Failure)
    }

    /// An optional step that failed.
    struct Open: Codable, Equatable { var number: Int; var why: String; var app: String; var at: Date }
    struct Started: Codable, Equatable { var number: Int; var name: String; var at: Date; var app: String }

    public let folder: DataFolder
    public let appVersion: String
    let steps: [LibraryMigration]
    /// The format the steps lead to. Tests use their own.
    let target: Int

    public init(folder: DataFolder, appVersion: String) {
        self.init(folder: folder, appVersion: appVersion, steps: LibraryMigrations.all, target: DataFolderMarker.currentFormat)
    }

    init(folder: DataFolder, appVersion: String, steps: [LibraryMigration], target: Int) {
        self.folder = folder
        self.appVersion = appVersion
        self.steps = steps
        self.target = target
    }

    static func dir(_ folder: DataFolder, _ number: Int) -> String { folder.path + "/\(folderName)/\(number)" }
    private var root: String { folder.path + "/" + Self.folderName }
    private var failedFile: String { root + "/failed.json" }
    private func startedFile(_ n: Int) -> String { Self.dir(folder, n) + "/run.json" }

    /// Two numbers and one look for a folder: all it costs when there is nothing to do.
    public static func needsRun(_ folder: DataFolder, format: Int) -> Bool {
        format < DataFolderMarker.currentFormat || FileManager.default.fileExists(atPath: folder.path + "/" + folderName)
    }

    /// Why nothing but the app may write to the library now, or nil. For the command line tool: a background step that is
    /// still to run (or stopped in the middle) changes data that others would read or write.
    public static func blocked(_ folder: DataFolder) -> String? {
        guard case .ready(let info) = folder.check(), needsRun(folder, format: info.marker.format) else { return nil }
        let waiting = LibraryMigrations.all.contains { $0.number > info.marker.format && $0.step == .background }
        let stopped = LibraryMigrations.all.contains { FileManager.default.fileExists(atPath: dir(folder, $0.number) + "/run.json") }
        return waiting || stopped ? "the library has to be updated first: open MOSS Mail" : nil
    }

    /// The Mac's errors as the sentence it has for people, ours as they are.
    static func words(_ error: Error) -> String {
        let e = error as NSError
        return [NSCocoaErrorDomain, NSPOSIXErrorDomain].contains(e.domain) ? e.localizedDescription : "\(error)"
    }

    // MARK: running

    /// Everything that is missing, in order. Stops at a page, or at a required step that fails twice. `again`: the person
    /// or an agent did something about a failure, so optional steps that failed may work now too.
    public func run(again: Bool = false) -> Outcome {
        guard case .ready(let info) = folder.check() else { return stopped("the library is not there") }
        if let bad = recover(info.marker.format) { return .failed(bad) }
        retryOptional(all: again)
        for m in steps where m.number > info.marker.format {
            do {
                if try m.missing(folder).isEmpty { try raise(to: m.number); clear(m.number); continue }
            } catch {
                if let bad = give(up: m, why: Self.words(error), restored: true) { return .failed(bad) }
                continue
            }
            if case .page(let name) = m.step { return .page(number: m.number, name: name) }
            if let bad = perform(m, answers: [:]) { return .failed(bad) }
        }
        cleanUp()
        return .ready(failed: openFailures())
    }

    /// The answers of a page. An error (nothing was changed) is for the page; otherwise what comes next.
    public func answer(_ number: Int, _ answers: [String: [String: String]]) -> Outcome {
        guard let m = steps.first(where: { $0.number == number }) else { return run() }
        if let bad = perform(m, answers: answers) { return .failed(bad) }
        return run()
    }

    /// `up` with its check, twice if it has to be. nil: done, or optional and noted.
    private func perform(_ m: LibraryMigration, answers: [String: [String: String]]) -> Failure? {
        var why = ""
        for attempt in 1...2 {
            let began = Date()
            do {
                try attemptUp(m, answers)
                AppLog.info("library", "update \(m.number) (\(m.name)) done in \(Int(Date().timeIntervalSince(began) * 1000)) ms")
                return nil
            } catch {
                why = Self.words(error)
                AppLog.error("library", "update \(m.number) (\(m.name)) failed, try \(attempt): \(why)")
                if let stuck = putBack(m) { return note(m, "\(why) · \(stuck)", restored: false) }
            }
        }
        return give(up: m, why: why, restored: true)
    }

    private func attemptUp(_ m: LibraryMigration, _ answers: [String: [String: String]]) throws {
        try folder.requireReady()
        try DataPaths.makePrivate(Self.dir(folder, m.number))
        try folder.writeJSON(Started(number: m.number, name: m.name, at: Date(), app: appVersion), to: startedFile(m.number))
        try m.up(MigrationRun(folder: folder, number: m.number, answers: answers))
        let left = try m.missing(folder)
        guard left.isEmpty else { throw MigrationError(left.joined(separator: " · ")) }
        try raise(to: m.number)
        clear(m.number)
    }

    /// `down`, and its check: nil when everything is as before. The old files stay only when that failed.
    private func putBack(_ m: LibraryMigration) -> String? {
        do {
            let run = MigrationRun(folder: folder, number: m.number, answers: [:])
            try m.down(run)
            clear(m.number, keepAgents: true)
            return nil
        } catch {
            AppLog.error("library", "update \(m.number) could not be put back: \(error)")
            return "putting back failed too: \(Self.words(error))"
        }
    }

    /// A step that was running when the app or the Mac stopped. Its number is already raised: only the old files are left.
    private func recover(_ format: Int) -> Failure? {
        for m in steps where FileManager.default.fileExists(atPath: startedFile(m.number)) {
            if m.number <= format, !openList().contains(where: { $0.number == m.number }) { clear(m.number); continue }
            AppLog.warn("library", "update \(m.number) (\(m.name)) was interrupted, putting back")
            if let stuck = putBack(m) { return note(m, stuck, restored: false) }
        }
        return nil
    }

    /// Over for now: optional steps are noted and the next ones go on, required ones stop here.
    private func give(up m: LibraryMigration, why: String, restored: Bool) -> Failure? {
        guard m.optional else { return note(m, why, restored: restored) }
        do {
            var all = openList().filter { $0.number != m.number }
            all.append(Open(number: m.number, why: why, app: appVersion, at: Date()))
            try folder.writeJSON(all.sorted { $0.number < $1.number }, to: failedFile)
            try raise(to: m.number)
            return nil
        } catch {
            return note(m, Self.words(error), restored: restored)
        }
    }

    private func note(_ m: LibraryMigration, _ why: String, restored: Bool) -> Failure {
        Failure(number: m.number, title: m.title, why: why, restored: restored, agentCanHelp: m.agentCanHelp, optional: m.optional)
    }

    private func stopped(_ why: String) -> Outcome {
        .failed(Failure(number: 0, title: "Open the library", why: why, restored: true, agentCanHelp: false, optional: false))
    }

    // MARK: optional steps that failed

    /// Not at every start: only a newer version of the app may do better.
    private func retryOptional(all: Bool) {
        for o in openList() where all || o.app != appVersion { _ = tryAgain(o.number) }
    }

    /// Also "Try Again" in the note. True when it worked.
    @discardableResult
    public func tryAgain(_ number: Int) -> Bool {
        guard let m = steps.first(where: { $0.number == number }) else { forget(number); return true }
        if (try? m.missing(folder).isEmpty) == true { forget(number); clear(number); return true }
        if let bad = perform(m, answers: [:]) { AppLog.error("library", "update \(number): \(bad.why)"); return false }
        // perform notes a failure in the list again; when it worked, the entry is still the old one.
        guard (try? m.missing(folder).isEmpty) == true else { return false }
        forget(number)
        return true
    }

    private func openList() -> [Open] { folder.readJSON([Open].self, at: failedFile) ?? [] }

    private func forget(_ number: Int) {
        let left = openList().filter { $0.number != number }
        if left.isEmpty { try? folder.remove(failedFile) } else { try? folder.writeJSON(left, to: failedFile) }
        cleanUp()
    }

    public func openFailures() -> [Failure] {
        openList().compactMap { o in steps.first { $0.number == o.number }.map { note($0, o.why, restored: true) } }
    }

    // MARK: an agent's repair

    /// For the repairing agent: a file it is about to change is kept first (`mossmail repair keep`).
    public func keepForAgent(_ number: Int, _ path: String) throws {
        try folder.requireReady()
        try DataPaths.makePrivate(Self.dir(folder, number))
        try agentKept(number).keep(path)
    }

    private func agentKept(_ n: Int) -> KeptFiles { KeptFiles(folder: folder, dir: Self.dir(folder, n) + "/agent") }

    public func agentChanged(_ number: Int) -> [String] { agentKept(number).entries.map(\.path) }

    /// Everything the agent changed as it was before.
    public func undoAgent(_ number: Int) throws {
        try agentKept(number).putBack()
        try folder.remove(Self.dir(folder, number) + "/agent")
        // Unless `down` still needs the step's own old files.
        if !FileManager.default.fileExists(atPath: startedFile(number)) { clear(number) }
    }

    /// The step's own check, after an agent worked on it. Empty: it is right, the number is raised and the old files are
    /// deleted; `run()` says what comes next.
    public func checkRepair(_ number: Int) throws -> [String] {
        guard let m = steps.first(where: { $0.number == number }) else { return [] }
        let left = try m.missing(folder)
        guard left.isEmpty else { return left }
        guard case .ready(let info) = folder.check() else { throw MigrationError("the library is not there") }
        if info.marker.format < number { try raise(to: number) }
        clear(number)
        forget(number)
        AppLog.info("library", "update \(number) (\(m.name)) is right after an agent's repair")
        return []
    }

    // MARK: files

    private func raise(to number: Int) throws {
        guard case .ready(let info) = folder.check() else { throw MigrationError("the library is not there") }
        guard info.marker.format < number else { return }
        var marker = info.marker
        marker.format = number
        try folder.writeJSON(marker, to: folder.markerPath)
    }

    private func clear(_ number: Int, keepAgents: Bool = false) {
        let dir = Self.dir(folder, number), fm = FileManager.default
        if keepAgents, fm.fileExists(atPath: dir + "/agent") {
            try? folder.remove(dir + "/run.json")
            try? folder.remove(dir + "/old")
        } else {
            try? folder.remove(dir)
        }
        cleanUp()
    }

    /// No folder is left when nothing is open, so the next start has nothing to look at.
    private func cleanUp() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        if names.allSatisfy({ $0 == ".DS_Store" }) { try? folder.remove(root) }
    }
}
