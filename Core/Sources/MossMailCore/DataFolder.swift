import Foundation

/// The marker file at the root of the data folder. Its presence is what makes a folder the app's data folder; nothing
/// else creates it but `DataFolder.initialize`. The folder can be anywhere: a plain folder, or a volume mounted there.
public struct DataFolderMarker: Codable, Equatable, Sendable {
    public static let fileName = ".moss-email-root.json"
    public static let appName = "moss-email-client"
    /// The number of the last step in `LibraryMigrations` (DESIGN.md §45): raised together with a new one. A version of the app
    /// that knows a lower number doesn't open the library.
    public static let currentFormat = 4

    public var app: String
    public var format: Int
    /// The volume the folder was initialized on, for information only (a copied folder still works).
    public var volumeUUID: String
    public var createdAt: Date
    public var createdBy: String

    public init(volumeUUID: String, createdAt: Date, createdBy: String) {
        self.app = Self.appName
        self.format = Self.currentFormat
        self.volumeUUID = volumeUUID
        self.createdAt = createdAt
        self.createdBy = createdBy
    }
}

/// Why the data folder can't be used. Each case maps to one line on the "Data folder not found" screen.
public enum DataFolderProblem: Equatable, Sendable {
    /// Nothing at the path. On first use the app creates and initializes the default folder.
    case pathMissing
    /// The folder exists but has no marker: a new folder that still needs Initialize, or the wrong folder (an
    /// unplugged disk leaves its empty mount-point folder behind, which has no marker).
    case markerMissing
    /// The marker exists but can't be read, or names another app or a newer format.
    case markerInvalid(String)
    /// Marked, but this user can't write there.
    case notWritable

    public var summary: String {
        switch self {
        case .pathMissing: return "the path does not exist"
        case .markerMissing: return "\(DataFolderMarker.fileName) not found"
        case .markerInvalid(let why): return "\(DataFolderMarker.fileName) is invalid: \(why)"
        case .notWritable: return "not writable by this user"
        }
    }

    /// A missing folder, or an empty one without the marker, can be initialized; nothing else can.
    public var canInitialize: Bool { self == .markerMissing || self == .pathMissing }
}

public struct DataFolderInfo: Equatable, Sendable {
    public var path: String
    public var volumeUUID: String
    public var freeBytes: Int64?
    public var marker: DataFolderMarker
}

public enum DataFolderState: Equatable, Sendable {
    case ready(DataFolderInfo)
    case unavailable(path: String, problem: DataFolderProblem)

    public var isReady: Bool { if case .ready = self { return true } else { return false } }

    /// The folder this state is about.
    public var folderPath: String {
        switch self {
        case .ready(let info): return info.path
        case .unavailable(let path, _): return path
        }
    }
}

/// What the guard needs from the file system, so tests can fake volumes and permissions.
public protocol FileSystemInspecting: Sendable {
    func isDirectory(_ path: String) -> Bool
    func volumeUUID(_ path: String) -> String?
    func freeBytes(_ path: String) -> Int64?
    func isWritable(_ path: String) -> Bool
    func contentsOfDirectory(_ path: String) -> [String]?
    func readFile(_ path: String) -> Data?
}

public struct LiveFileSystem: FileSystemInspecting {
    public init() {}

    public func isDirectory(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    public func volumeUUID(_ path: String) -> String? {
        try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    public func freeBytes(_ path: String) -> Int64? {
        // The "important usage" figure reads 0 on some external volumes; the plain capacity is right there.
        let values = try? URL(fileURLWithPath: path)
            .resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 { return important }
        return values?.volumeAvailableCapacity.map(Int64.init)
    }

    public func isWritable(_ path: String) -> Bool { access(path, W_OK) == 0 }

    public func contentsOfDirectory(_ path: String) -> [String]? {
        try? FileManager.default.contentsOfDirectory(atPath: path)
    }

    public func readFile(_ path: String) -> Data? { FileManager.default.contents(atPath: path) }
}

/// The fail-closed guard (DESIGN.md §4). `check()` never writes; `initialize()` is the only writer of the marker.
public struct DataFolder: Sendable {
    public let path: String
    let fs: FileSystemInspecting

    public init(path: String, fileSystem: FileSystemInspecting = LiveFileSystem()) {
        self.path = URL(fileURLWithPath: (path as NSString).expandingTildeInPath).standardizedFileURL.path
        self.fs = fileSystem
    }

    public var markerPath: String { (path as NSString).appendingPathComponent(DataFolderMarker.fileName) }

    /// Runs every check in order and stops at the first failure. Reads only.
    public func check() -> DataFolderState {
        guard fs.isDirectory(path) else { return .unavailable(path: path, problem: .pathMissing) }
        guard let data = fs.readFile(markerPath) else { return .unavailable(path: path, problem: .markerMissing) }
        let marker: DataFolderMarker
        do {
            marker = try JSONCoding.decoder.decode(DataFolderMarker.self, from: data)
        } catch {
            return .unavailable(path: path, problem: .markerInvalid("not readable JSON"))
        }
        guard marker.app == DataFolderMarker.appName else {
            return .unavailable(path: path, problem: .markerInvalid("made by \(marker.app)"))
        }
        guard marker.format <= DataFolderMarker.currentFormat else {
            return .unavailable(path: path, problem: .markerInvalid("format \(marker.format) is newer than this app"))
        }
        let uuid = fs.volumeUUID(path) ?? "unknown"
        guard fs.isWritable(path) else { return .unavailable(path: path, problem: .notWritable) }
        return .ready(DataFolderInfo(path: path, volumeUUID: uuid, freeBytes: fs.freeBytes(path), marker: marker))
    }

    /// Entries macOS itself puts in a fresh volume or folder; a folder holding only these counts as empty.
    public static let systemEntries: Set<String> = [
        ".fseventsd", ".Spotlight-V100", ".Trashes", ".TemporaryItems", ".DS_Store",
        ".DocumentRevisions-V100", ".VolumeIcon.icns", ".metadata_never_index", ".com.apple.timemachine.donotpresent",
    ]

    public enum InitializeError: Error, Equatable, CustomStringConvertible {
        case notAllowed(DataFolderProblem)
        case alreadyInitialized
        case notEmpty([String])
        case writeFailed(String)

        public var description: String {
            switch self {
            case .notAllowed(let p): return "cannot initialize: \(p.summary)"
            case .alreadyInitialized: return "already initialized"
            case .notEmpty(let names): return "the folder is not empty: \(names.prefix(5).joined(separator: ", "))"
            case .writeFailed(let why): return "write failed: \(why)"
            }
        }
    }

    /// Creates the folder if it is missing (its parent must exist and be writable), then writes the layout and the
    /// marker. Refuses a folder that already has other files, so it never takes over someone else's folder, and a
    /// read-only one, such as the locked mount point an unplugged disk leaves behind.
    @discardableResult
    public func initialize(by who: String, now: Date = Date()) throws -> DataFolderInfo {
        switch check() {
        case .ready: throw InitializeError.alreadyInitialized
        case .unavailable(_, let problem) where !problem.canInitialize: throw InitializeError.notAllowed(problem)
        case .unavailable: break
        }
        let fm = FileManager.default
        if !fs.isDirectory(path) {
            let parent = (path as NSString).deletingLastPathComponent
            guard fs.isDirectory(parent), fs.isWritable(parent) else { throw InitializeError.notAllowed(.pathMissing) }
            do {
                try fm.createDirectory(atPath: path, withIntermediateDirectories: false)
            } catch {
                throw InitializeError.writeFailed(error.localizedDescription)
            }
        }
        guard fs.isWritable(path) else { throw InitializeError.notAllowed(.notWritable) }
        let others = (fs.contentsOfDirectory(path) ?? []).filter { !Self.systemEntries.contains($0) }
        guard others.isEmpty else { throw InitializeError.notEmpty(others.sorted()) }
        let uuid = fs.volumeUUID(path) ?? "unknown"
        do {
            for dir in DataLayout.topLevelDirectories {
                try fm.createDirectory(atPath: (path as NSString).appendingPathComponent(dir),
                                       withIntermediateDirectories: false)
            }
            let events = (path as NSString).appendingPathComponent(DataLayout.eventsFile)
            guard fm.createFile(atPath: events, contents: Data()) else { throw InitializeError.writeFailed(events) }
            // The marker goes last: a half-finished initialize leaves no marker, so the folder stays unusable.
            let marker = DataFolderMarker(volumeUUID: uuid, createdAt: now, createdBy: who)
            try JSONCoding.encoder.encode(marker).write(to: URL(fileURLWithPath: markerPath), options: .atomic)
        } catch let error as InitializeError {
            throw error
        } catch {
            throw InitializeError.writeFailed(error.localizedDescription)
        }
        guard case .ready(let info) = check() else { throw InitializeError.writeFailed("check failed afterwards") }
        return info
    }
}

/// Names inside the data folder (DESIGN.md §4 Layout).
public enum DataLayout {
    public static let topLevelDirectories = ["accounts", "sessions"]
    public static let eventsFile = "events.jsonl"
}

public enum JSONCoding {
    public static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    public static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
