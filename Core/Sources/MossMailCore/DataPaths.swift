import Foundation

/// Where the app keeps things inside the data folder (DESIGN.md §25). Everything the app stores lives here:
/// mail, drafts, sessions, the Google client files, the setup browser's profile and temporary downloads.
/// The sign-in tokens are here too (`accounts/<id>/auth/`, TokenFile).
///
///     <data>/clients/<kind>.json     Google OAuth client per account kind (0600; contains the client secret)
///     <data>/clients/agent.json      the AI-agent client for Google's Gmail MCP server (0600)
///     <data>/browser/setup/          the setup browser's Chrome profile (keeps the Google sign-in)
///     <data>/tmp/downloads/          the setup browser's downloads; the app moves files out of it
///     <data>/tmp/tmux.conf           the app's tmux settings
///     <data>/tmp/ab/                 agent-browser control sockets (when the path is short enough)
public struct DataPaths: Sendable, Equatable {
    public let root: String

    public init(root: String) {
        self.root = URL(fileURLWithPath: (root as NSString).expandingTildeInPath).standardizedFileURL.path
    }

    /// The data folder from the app's settings.
    public static var current: DataPaths { DataPaths(root: AppSettings.load().dataFolderPath) }

    /// The data folder of a session (`<data>/sessions/<id>/work`).
    public init(sessionWorkdir: String) {
        self.init(root: URL(fileURLWithPath: sessionWorkdir).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().path)
    }

    public var clients: String { (root as NSString).appendingPathComponent("clients") }
    public func client(_ kind: GoogleClientKind) -> String { clients + "/\(kind.rawValue).json" }
    /// The AI-agent OAuth client for Google's Gmail MCP server (DESIGN.md §37): a Desktop app client created
    /// with "Use this client for an AI-powered agent", in its own Cloud project (0600).
    public var agentClient: String { clients + "/agent.json" }
    public var browserProfile: String { (root as NSString).appendingPathComponent("browser/setup") }
    public var tmp: String { (root as NSString).appendingPathComponent("tmp") }
    public var downloads: String { tmp + "/downloads" }
    public var tmuxConfig: String { tmp + "/tmux.conf" }

    /// A Unix socket path may be at most 103 bytes. `<dir>/mm1234.sock` must fit, so a long data folder path uses
    /// a short folder in the home folder instead.
    public var browserSockets: String {
        let inData = tmp + "/ab"
        return inData.utf8.count + 12 <= 100 ? inData : NSHomeDirectory() + "/.config/mossmail/ab"
    }

    /// Makes a folder for private data (0700).
    public static func makePrivate(_ path: String) throws {
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: path)
    }

    // MARK: Moving files from the old places

    /// Before 2026-12-10 the app kept these in `~/.config/mossmail`.
    public static var oldConfig: String { NSHomeDirectory() + "/.config/mossmail" }

    /// Moves old client files into the data folder (only where the data folder has none yet) and returns what
    /// moved. The setup profile moves separately (`moveOldBrowserProfile`), only while no browser uses it.
    @discardableResult
    public func moveOldClients(from old: String = DataPaths.oldConfig) -> [String] {
        let fm = FileManager.default
        var moved: [String] = []
        var sources: [(String, GoogleClientKind)] = GoogleClientKind.allCases.map { (old + "/clients/\($0.rawValue).json", $0) }
        sources.append((old + "/google-oauth-client.json", .workspace))
        for (source, kind) in sources where fm.fileExists(atPath: source) {
            let dest = client(kind)
            guard !fm.fileExists(atPath: dest) else { continue }
            do {
                try Self.makePrivate(clients)
                try fm.moveItem(atPath: source, toPath: dest)
                try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest)
                moved.append(dest)
            } catch {
                continue
            }
        }
        return moved
    }

    /// Moves the old setup browser profile (with its Google sign-in) into the data folder.
    @discardableResult
    public func moveOldBrowserProfile(from old: String = DataPaths.oldConfig + "/setup-browser") -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: old), !fm.fileExists(atPath: browserProfile) else { return false }
        do {
            try Self.makePrivate((browserProfile as NSString).deletingLastPathComponent)
            try fm.moveItem(atPath: old, toPath: browserProfile)
            return true
        } catch {
            return false
        }
    }
}
