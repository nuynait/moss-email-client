import AppKit
import MossMailCore

/// Watches the data folder (DESIGN.md §4, §23.8): mount/unmount notifications, app activation, and a 30 s backup
/// check with generous timer tolerance. It reads, except for one case: on a Mac that never had a data folder, the
/// welcome card makes it (`makeFirst`), where the person agreed to keep it. After the folder has once been ready, a
/// missing or unmarked folder is only reported, never recreated, so data never splits between a disk that went away
/// and the Mac's own disk.
@MainActor
final class DataFolderMonitor: ObservableObject {
    @Published private(set) var state: DataFolderState
    @Published private(set) var lastCheck = Date()
    /// When the folder last became unusable, for "since 09:40:52".
    @Published private(set) var unavailableSince: Date?
    /// Names found in an unmarked folder at the path (for example a placeholder left by an unplugged disk).
    @Published private(set) var strayEntries: [String] = []

    /// Set the first time any data folder is ready on this Mac; from then on nothing is created automatically.
    static let everReadyKey = "dataFolderEverReady"

    private var folder: DataFolder
    private var observers: [NSObjectProtocol] = []
    private var timer: Timer?
    /// Checks run here, off the main thread: a disk that is going away can stall file-system calls, and that must
    /// not freeze the window. Serial, so results arrive in order; `generation` drops any result made stale by a
    /// newer check or a path change.
    private let checkQueue = DispatchQueue(label: "com.bite.moss.email.datafolder-check", qos: .utility)
    private var generation = 0

    init(path: String) {
        folder = DataFolder(path: path)
        state = folder.check()
        if state.isReady { UserDefaults.standard.set(true, forKey: Self.everReadyKey) }
        Self.log(state, folder)
        if !state.isReady { unavailableSince = Date() }
        strayEntries = Self.strays(for: state, at: folder.path)

        let ws = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification,
                     NSWorkspace.didRenameVolumeNotification, NSWorkspace.didWakeNotification] {
            observers.append(ws.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // A mount is reported before the volume is fully usable; check now and once more shortly after.
                MainActor.assumeIsolated { self?.recheck() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { MainActor.assumeIsolated { self?.recheck() } }
            })
        }
        observers.append(NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.recheck() } })

        let t = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.recheck() }
        }
        t.tolerance = 10
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    deinit {
        timer?.invalidate()
        observers.forEach { NSWorkspace.shared.notificationCenter.removeObserver($0) }
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    var path: String { folder.path }

    func setPath(_ path: String) {
        folder = DataFolder(path: path)
        recheck()
    }

    func recheck() {
        generation += 1
        let wanted = generation, folder = self.folder
        checkQueue.async { [weak self] in
            let new = folder.check()
            let strays = Self.strays(for: new, at: folder.path)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, wanted == self.generation else { return }
                    self.apply(new, strays: strays)
                }
            }
        }
    }

    /// Leaving the welcome card: the first data folder on this Mac is made. Once one has been ready, nothing is made.
    func makeFirst() throws {
        guard !state.isReady, !UserDefaults.standard.bool(forKey: Self.everReadyKey) else { return }
        // Checked now, not from the last look: the path may just have been changed.
        if !folder.check().isReady { try folder.initialize(by: "MOSS Mail · first launch") }
        generation += 1
        apply(folder.check(), strays: [])
    }

    /// Where the mail goes when the person picks a folder: the folder itself when it is empty or already MOSS Mail's,
    /// else a MossEmail folder inside it.
    static func place(in path: String) -> String {
        if DataFolder(path: path).check().isReady { return path }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { !DataFolder.systemEntries.contains($0) }
        return names.isEmpty ? path : path + "/MossEmail"
    }

    /// Only the Initialize action writes; the monitor re-checks right after.
    func initialize() throws {
        try folder.initialize(by: "MOSS Mail · Settings")
        recheck()
    }

    private func apply(_ new: DataFolderState, strays: [String]) {
        lastCheck = Date()
        if new != state {
            if new.isReady {
                unavailableSince = nil
                UserDefaults.standard.set(true, forKey: Self.everReadyKey)
                // Its settings first: what follows reads them.
                LibraryKeeper.shared.opened(folder)
            } else if unavailableSince == nil { unavailableSince = Date() }
            if new.isReady != state.isReady || new.folderPath != state.folderPath { Self.log(new, folder) }
            state = new
        }
        if strays != strayEntries { strayEntries = strays }
    }

    /// Lines written while the folder was away reach it here.
    private static func log(_ state: DataFolderState, _ folder: DataFolder) {
        if case .unavailable(_, let problem) = state {
            AppLog.shared.write(.warn, "folder", "the data folder can't be used: \(problem.summary)")
            AppLog.shared.hold()
        } else {
            AppLog.shared.use(folder)
            AppLog.shared.write(.info, "folder", "the data folder is ready")
        }
    }

    /// Read-only listing of an unmarked folder (names that keep Initialize from running).
    private nonisolated static func strays(for state: DataFolderState, at path: String) -> [String] {
        guard case .unavailable(_, .markerMissing) = state else { return [] }
        return ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? [])
            .filter { !DataFolder.systemEntries.contains($0) }
    }
}
