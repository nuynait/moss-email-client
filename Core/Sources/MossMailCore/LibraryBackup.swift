import Foundation
import SQLite3

/// File → Back Up Library… (DESIGN.md §44): a copy of the data folder that opens like any other library. Every file is
/// compared with its original after copying. The copy has another name until it is complete, so half a backup is never
/// taken for a library.
public enum LibraryBackup {
    public struct Report: Sendable, Equatable {
        public var files: Int
        public var bytes: Int64
    }

    public enum Failure: Error, Equatable, CustomStringConvertible {
        case exists, inside, cancelled
        case noSpace(needs: Int64, has: Int64)
        /// A file that is different from its original, even after another try.
        case differs(String)
        case index(String)

        public var description: String {
            func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
            switch self {
            case .exists: return "Something with this name is already there. Pick another name."
            case .inside: return "A backup can't be inside the library itself. Pick another place."
            case .cancelled: return "The backup was cancelled."
            case .noSpace(let needs, let has): return "The backup needs \(size(needs)), and only \(size(has)) is free there."
            case .differs(let file): return "The copy of \(file) is not the same as the original."
            case .index(let why): return "The mail index can't be copied: \(why)."
            }
        }
    }

    static let incomplete = ".incomplete"
    /// Not copied: temporary files and sockets, the setup browser's profile (made again when it is needed), and what
    /// macOS keeps on a volume. The index is copied by SQLite, the marker last.
    private static let left: Set<String> = DataFolder.systemEntries.union(["tmp", "browser", DataFolderMarker.fileName])

    /// `step(done, total)` in bytes; false stops the backup. Call it off the main thread.
    public static func copy(_ folder: DataFolder, to path: String, step: (Int64, Int64) -> Bool = { _, _ in true }) throws -> Report {
        try folder.requireReady()
        let fm = FileManager.default
        let target = URL(fileURLWithPath: path).standardizedFileURL.path
        if target == folder.path || target.hasPrefix(folder.path + "/") { throw Failure.inside }
        if (try? fm.attributesOfItem(atPath: target)) != nil { throw Failure.exists }

        let (dirs, files) = contents(of: folder.path)
        let index = folder.path + "/" + MailIndex.fileName
        let indexSize = size(index)
        let total = files.reduce(indexSize) { $0 + $1.size }
        if let has = LiveFileSystem().freeBytes((target as NSString).deletingLastPathComponent), has < total + total / 20 {
            throw Failure.noSpace(needs: total, has: has)
        }

        let part = target + incomplete
        try? fm.removeItem(atPath: part)
        // The sign-in is in it: only this user can open it.
        try fm.createDirectory(atPath: part, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            for d in dirs {
                let mode = (try? fm.attributesOfItem(atPath: folder.path + "/" + d))?[.posixPermissions] ?? 0o755
                try fm.createDirectory(atPath: part + "/" + d, withIntermediateDirectories: true, attributes: [.posixPermissions: mode])
            }
            var report = Report(files: 0, bytes: 0)
            for f in files {
                guard step(report.bytes, total) else { throw Failure.cancelled }
                if try copyFile(folder.path + "/" + f.path, part + "/" + f.path, name: f.path) { report.files += 1 }
                report.bytes += f.size
            }
            guard step(report.bytes, total) else { throw Failure.cancelled }
            if fm.fileExists(atPath: index) {
                try copyIndex(index, to: part + "/" + MailIndex.fileName)
                report.files += 1
                report.bytes += indexSize
            }
            _ = try copyFile(folder.markerPath, part + "/" + DataFolderMarker.fileName, name: DataFolderMarker.fileName)
            report.files += 1
            guard DataFolder(path: part).check().isReady else { throw Failure.differs(DataFolderMarker.fileName) }
            sync()
            try fm.moveItem(atPath: part, toPath: target)
            _ = step(total, total)
            return report
        } catch {
            try? fm.removeItem(atPath: part)
            throw error
        }
    }

    // MARK: files

    /// Folders and files (and links) with their sizes. `sync.json` comes first: it says up to where Gmail was read, so
    /// mail stored while the backup runs is fetched again by the copy instead of being missed.
    private static func contents(of root: String) -> (dirs: [String], files: [(path: String, size: Int64)]) {
        var dirs: [String] = [], first: [(String, Int64)] = [], rest: [(String, Int64)] = []
        guard let all = FileManager.default.enumerator(atPath: root) else { return ([], []) }
        while let path = all.nextObject() as? String {
            if !path.contains("/"), left.contains(path) || path.hasPrefix(MailIndex.fileName) {
                all.skipDescendants()
                continue
            }
            let a = all.fileAttributes
            switch a?[.type] as? FileAttributeType {
            case .typeDirectory: dirs.append(path)
            case .typeRegular, .typeSymbolicLink:
                let size = (a?[.size] as? NSNumber)?.int64Value ?? 0
                if (path as NSString).lastPathComponent == "sync.json" { first.append((path, size)) } else { rest.append((path, size)) }
            default: break
            }
        }
        return (dirs, first + rest)
    }

    /// Agents write while the app waits: a file that changed during the copy is copied again. False: it was deleted.
    private static func copyFile(_ from: String, _ to: String, name: String) throws -> Bool {
        let fm = FileManager.default
        for _ in 0..<4 {
            if (try? fm.attributesOfItem(atPath: to)) != nil { try fm.removeItem(atPath: to) }
            do { try fm.copyItem(atPath: from, toPath: to) } catch {
                if (try? fm.attributesOfItem(atPath: from)) == nil { return false }
                throw error
            }
            if fm.contentsEqual(atPath: from, andPath: to) { return true }
            if (try? fm.attributesOfItem(atPath: from)) == nil { try? fm.removeItem(atPath: to); return false }
        }
        throw Failure.differs(name)
    }

    private static func size(_ file: String) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    // MARK: the index

    /// SQLite writes the copy itself, as of one moment, while the app has the index open. (Reading the file any other
    /// way would also drop SQLite's locks on it, which belong to the whole process.)
    private static func copyIndex(_ from: String, to: String) throws {
        try open(from, SQLITE_OPEN_READWRITE) { db in
            var s: OpaquePointer?
            defer { sqlite3_finalize(s) }
            guard sqlite3_prepare_v2(db, "VACUUM INTO ?", -1, &s, nil) == SQLITE_OK else { throw Failure.index(message(db)) }
            sqlite3_bind_text(s, 1, to, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            guard sqlite3_step(s) == SQLITE_DONE else { throw Failure.index(message(db)) }
        }
        try open(to, SQLITE_OPEN_READONLY) { db in
            var s: OpaquePointer?
            defer { sqlite3_finalize(s) }
            guard sqlite3_prepare_v2(db, "PRAGMA quick_check", -1, &s, nil) == SQLITE_OK, sqlite3_step(s) == SQLITE_ROW,
                  let text = sqlite3_column_text(s, 0), String(cString: text) == "ok" else { throw Failure.index("the copy is damaged") }
        }
    }

    private static func open(_ path: String, _ flags: Int32, _ body: (OpaquePointer) throws -> Void) throws {
        var db: OpaquePointer?
        defer { sqlite3_close_v2(db) }
        guard sqlite3_open_v2(path, &db, flags | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let db else { throw Failure.index(db.map(message) ?? "it can't be opened") }
        sqlite3_busy_timeout(db, 5000)
        try body(db)
    }

    private static func message(_ db: OpaquePointer) -> String { String(cString: sqlite3_errmsg(db)) }
}
