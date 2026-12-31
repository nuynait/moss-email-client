import Foundation

/// One step that brings a library from format `number - 1` to `number` (DESIGN.md §45, which also says how to add one).
///
/// The number belongs to the library (`format` in its marker), not to the app or the Mac: an old backup opened later gets
/// the steps it is missing, in order. A library that is at the app's number never comes here.
public struct LibraryMigration: Sendable, Identifiable {
    public enum Step: Sendable, Equatable {
        /// Runs by itself when the library is opened. The mail is loaded after it.
        case background
        /// Waits for answers on a page with this name. The mail is loaded behind it, and new mail keeps coming in.
        case page(String)
    }

    public let number: Int
    /// Short and fit for a file name.
    public let name: String
    /// What it does, for the person who reads that it stopped: "Give every account its own notification settings".
    public let title: String
    public let step: Step
    /// The app works without it: when it fails, the app opens and shows a small note.
    public let optional: Bool
    /// False: an agent can't do this one by hand, so the page offers only the report.
    public let agentCanHelp: Bool
    /// What is still missing, one line each, for the person and for the agent. Empty: nothing to do. This one check says
    /// whether the step is needed, whether it worked, and whether an agent's repair is right.
    public let missing: @Sendable (DataFolder) throws -> [String]
    /// Every file it changes goes through `MigrationRun`, which keeps the old values first.
    public let up: @Sendable (MigrationRun) throws -> Void
    /// Puts everything back as it was, also after half an `up`. Usually `run.putBack()`.
    public let down: @Sendable (MigrationRun) throws -> Void
    /// For an agent that does this step by hand, without the app: what the data must look like, with an example.
    public let guide: String

    public var id: Int { number }

    public init(number: Int, name: String, title: String, step: Step, optional: Bool = false, agentCanHelp: Bool = true,
                missing: @escaping @Sendable (DataFolder) throws -> [String],
                up: @escaping @Sendable (MigrationRun) throws -> Void,
                down: @escaping @Sendable (MigrationRun) throws -> Void = { try $0.putBack() },
                guide: String) {
        self.number = number
        self.name = name
        self.title = title
        self.step = step
        self.optional = optional
        self.agentCanHelp = agentCanHelp
        self.missing = missing
        self.up = up
        self.down = down
        self.guide = guide
    }
}

public struct MigrationError: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// Files kept before they are changed: a copy of each, and a list that says which ones were there at all.
/// `<data>/migrations/<number>/old` while the app runs a step, `…/agent` while an agent repairs it by hand.
struct KeptFiles {
    struct Entry: Codable, Equatable { var path: String; var existed: Bool }

    let folder: DataFolder
    let dir: String
    private var list: String { dir + "/files.json" }

    var entries: [Entry] { folder.readJSON([Entry].self, at: list) ?? [] }

    /// `path` inside the library ("accounts/a-1/account.json"). Only its first state is kept.
    func keep(_ path: String) throws {
        let fm = FileManager.default
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !parts.contains(".."), !parts.contains(""), !path.hasPrefix(LibraryUpdater.folderName) else {
            throw MigrationError("\(path) is not a file of the library")
        }
        var all = entries
        guard !all.contains(where: { $0.path == path }) else { return }
        let source = folder.path + "/" + path, copy = dir + "/files/" + path
        let existed = fm.fileExists(atPath: source)
        if existed {
            try DataPaths.makePrivate((copy as NSString).deletingLastPathComponent)
            if fm.fileExists(atPath: copy) { try fm.removeItem(atPath: copy) }
            try fm.copyItem(atPath: source, toPath: copy)
        }
        all.append(Entry(path: path, existed: existed))
        try folder.writeJSON(all, to: list)
    }

    /// Everything as it was kept, checked file by file.
    func putBack() throws {
        let fm = FileManager.default
        try folder.requireReady()
        for e in entries {
            let target = folder.path + "/" + e.path, copy = dir + "/files/" + e.path
            guard e.existed else { try folder.remove(target); continue }
            guard let old = fm.contents(atPath: copy) else { throw MigrationError("the old \(e.path) is missing") }
            if fm.contents(atPath: target) == old { continue }
            let mode = (try? fm.attributesOfItem(atPath: copy))?[.posixPermissions]
            try folder.write(old, to: target)
            if let mode { try? fm.setAttributes([.posixPermissions: mode], ofItemAtPath: target) }
            guard fm.contents(atPath: target) == old else { throw MigrationError("\(e.path) could not be put back") }
        }
    }
}

/// What `up` and `down` get. A step works on the files as they are on the disk, never with the app's own types: those
/// change in later versions, and an old step has to go on working.
public struct MigrationRun: Sendable {
    public let folder: DataFolder
    public let number: Int
    /// From the page: by account id (or any key the step uses), then by field.
    public let answers: [String: [String: String]]

    var kept: KeptFiles { KeptFiles(folder: folder, dir: LibraryUpdater.dir(folder, number) + "/old") }

    /// Keeps the file as it is now, for `down`. Call it before changing anything.
    public func keep(_ path: String) throws { try kept.keep(path) }

    public func putBack() throws { try kept.putBack() }

    /// Keeps the file, then writes it with the change. A file that isn't there starts empty.
    public func editJSON(_ path: String, _ change: (inout [String: Any]) throws -> Void) throws {
        var all = try LibraryFiles.json(folder, path) ?? [:]
        try change(&all)
        try keep(path)
        try folder.write(try LibraryFiles.data(all), to: folder.path + "/" + path)
    }

    /// Copies a file with a secret in it; the copy can be read only by the Mac user.
    public func copySecret(_ from: String, to path: String) throws {
        guard let data = FileManager.default.contents(atPath: folder.path + "/" + from) else { throw MigrationError("\(from) can't be read") }
        try keep(path)
        let target = folder.path + "/" + path
        try DataPaths.makePrivate((target as NSString).deletingLastPathComponent)
        try folder.write(data, to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target)
    }

    public func remove(_ path: String) throws {
        try keep(path)
        try folder.remove(folder.path + "/" + path)
    }
}

/// Plain reading for the steps and their checks.
public enum LibraryFiles {
    /// nil: no such file. Throws when it is there and isn't a JSON object.
    public static func json(_ folder: DataFolder, _ path: String) throws -> [String: Any]? {
        guard let data = FileManager.default.contents(atPath: folder.path + "/" + path) else { return nil }
        guard let all = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MigrationError("\(path) can't be read, it isn't valid JSON")
        }
        return all
    }

    static func data(_ all: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(all) else { throw MigrationError("a value can't be stored as JSON") }
        return try JSONSerialization.data(withJSONObject: all, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    public static func has(_ folder: DataFolder, _ path: String) -> Bool { FileManager.default.fileExists(atPath: folder.path + "/" + path) }

    /// The folders in `accounts/` that have an account.json, sorted by name.
    public static func accounts(_ folder: DataFolder) -> [String] {
        let dir = folder.path + "/accounts"
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [])
            .filter { FileManager.default.fileExists(atPath: dir + "/\($0)/account.json") }.sorted()
    }
}
