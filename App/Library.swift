import AppKit
import MossMailCore
import SwiftUI

// Libraries (DESIGN.md §44). The data folder is a library, as in Apple Music: File → New Library…, Open Library… and
// Open Recent, a question at launch while ⌥ is held, and File → Back Up Library…. The app restarts to open another
// one, so nothing of two libraries is ever in memory together.

/// The open library's settings: loaded from it at launch and when its disk comes back, saved to it a moment after each
/// change (`LibrarySettings`).
@MainActor
final class LibraryKeeper {
    static let shared = LibraryKeeper()

    /// Previews and debug copies leave libraries as they are. `-testLibrary YES`: a test copy, which has its own bundle
    /// id and so its own preferences, does everything here.
    static let active: Bool = {
        let d = UserDefaults.standard
        if d.bool(forKey: "previewOnly") { return d.bool(forKey: "testLibrary") && Bundle.main.bundleIdentifier != AppSettings.domain }
        return Bundle.main.bundleIdentifier == AppSettings.domain
    }()

    /// The settings on screen are read again (the hub sets it).
    var onLoaded: (() -> Void)?
    private var settings: LibrarySettings?
    private var folder: DataFolder?
    private var waiting: DispatchWorkItem?

    /// At launch, before anything reads a setting.
    func start() {
        guard Self.active, let id = Bundle.main.bundleIdentifier else { return }
        settings = LibrarySettings(store: .standard, domain: id)
        opened(AppSettings.load().dataFolder)
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.changed() }
        }
    }

    /// A library is there: at launch, when it was made, or when its disk came back.
    func opened(_ folder: DataFolder) {
        guard let settings else { return }
        self.folder = folder
        guard folder.check().isReady else { return }
        RecentLibraries.note(AppSettings.load().dataFolderPath, in: .standard)
        if settings.follow(folder) { onLoaded?() }
    }

    /// Settings change in groups: one write for all of them.
    private func changed() {
        guard waiting == nil else { return }
        let item = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.save() } }
        waiting = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: item)
    }

    func save() {
        waiting?.cancel()
        waiting = nil
        if let folder { settings?.keep(in: folder) }
    }
}

/// Opens an app after this copy has quit (another library, or the app moved to Applications).
enum Relaunch {
    static func afterQuit(_ app: URL, eject volume: String = "") throws {
        let me = ProcessInfo.processInfo.processIdentifier
        let script = "while kill -0 \(me) 2>/dev/null; do sleep 0.1; done; open \"$1\"; [ -z \"$2\" ] || { sleep 2; hdiutil detach -quiet \"$2\"; }"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", app.path, volume]
        try p.run()
    }
}

// MARK: the panels

/// The Mac's own panels and alerts: they work before the window is there, and the same in both looks.
@MainActor
enum LibraryPanels {
    #if DEBUG
    /// `-testPanelPath <path>` answers the panels, and alerts take their first button (their text goes to the log).
    private static let testPath = LibraryKeeper.active ? UserDefaults.standard.string(forKey: "testPanelPath") : nil
    #else
    private static let testPath: String? = nil
    #endif
    static var testing: Bool { testPath != nil }

    /// An existing library, or nil. A folder that isn't one is explained, and the panel comes back.
    static func open() -> String? {
        while true {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.message = "Choose a MOSS Mail library: the folder that holds your mail, or a backup of it."
            panel.prompt = "Open"
            guard let path = testPath ?? (panel.runModal() == .OK ? panel.url?.path : nil) else { return nil }
            if let found = find(in: path) { return found }
            alert("“\((path as NSString).lastPathComponent)” isn't a library MOSS Mail can open", why(path))
            if testPath != nil { return nil }
        }
    }

    /// Makes a new, empty library and returns it.
    static func new() -> String? {
        while true {
            let panel = NSSavePanel()
            panel.title = "New Library"
            panel.message = "A new library is empty and has its own sign-in and settings. The one you use now stays as it is."
            panel.nameFieldLabel = "Name:"
            panel.nameFieldStringValue = "MOSS Mail Library"
            panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
            panel.prompt = "Create"
            guard let path = testPath ?? (panel.runModal() == .OK ? panel.url?.path : nil) else { return nil }
            do {
                return try DataFolder(path: path).initialize(by: "MOSS Mail · New Library").path
            } catch {
                switch error as? DataFolder.InitializeError {
                case .alreadyInitialized: alert("This is a library already", "Open it with File › Open Library…, or pick another name for the new one.")
                case .notEmpty: alert("This folder isn't empty", "A library needs a folder of its own. Pick another name.")
                default: alert("The library could not be made", "\(error)".capitalizedFirst + ".")
                }
                if testPath != nil { return nil }
            }
        }
    }

    /// Where a backup goes. Nothing is made yet.
    static func backup() -> String? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        let panel = NSSavePanel()
        panel.title = "Back Up Library"
        panel.message = "The backup has everything in your library, with your Gmail sign-in: keep it as safe as a password."
        panel.nameFieldLabel = "Name:"
        panel.nameFieldStringValue = "MOSS Mail Backup \(f.string(from: Date()))"
        panel.prompt = "Back Up"
        return testPath ?? (panel.runModal() == .OK ? panel.url?.path : nil)
    }

    /// The library in a folder: the folder itself, or the only one directly inside it.
    static func find(in path: String) -> String? {
        if DataFolder(path: path).check().isReady { return path }
        let inside = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).map { path + "/" + $0 }
            .filter { DataFolder(path: $0).check().isReady }
        return inside.count == 1 ? inside[0] : nil
    }

    static func why(_ path: String) -> String {
        guard case .unavailable(_, let p) = DataFolder(path: path).check() else { return "" }
        switch p {
        case .pathMissing: return "It isn't there. If it is on an external disk, connect the disk first."
        case .markerMissing: return "It has no MOSS Mail files. A new library is made with File › New Library…"
        case .markerInvalid(let why): return "Its marker file can't be used: \(why)."
        case .notWritable: return "Your Mac user can't write in it."
        }
    }

    @discardableResult
    static func alert(_ title: String, _ text: String, buttons: [String] = ["OK"], accessory: NSView? = nil) -> Int {
        AppLog.shared.write(.info, "library", title)
        if testPath != nil, UserDefaults.standard.string(forKey: "testAlertShot") == nil { return 0 }
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        buttons.forEach { a.addButton(withTitle: $0) }
        a.accessoryView = accessory
        #if DEBUG
        // `-testAlertShot <file.png>`: the alert runs without being seen, is drawn into a picture, and is answered.
        if testPath != nil, let file = UserDefaults.standard.string(forKey: "testAlertShot") {
            a.window.alphaValue = 0
            let timer = Timer(timeInterval: 1, repeats: false) { _ in
                MainActor.assumeIsolated {
                    if let v = a.window.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                        v.cacheDisplay(in: v.bounds, to: rep)
                        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: file))
                    }
                    a.buttons[0].performClick(nil)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
        }
        #endif
        return a.runModal().rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    }

    // MARK: ⌥ at launch

    /// ⌥ held while the app opens asks which library to use, before any is touched. False: quit.
    static func chooseAtLaunch() -> Bool {
        let held = NSEvent.modifierFlags.intersection([.option, .command, .control, .shift]) == .option
        guard LibraryKeeper.active, held || UserDefaults.standard.bool(forKey: "testChooser") else { return true }
        if !testing {
            NSApplication.shared.setActivationPolicy(.regular)
            NSApplication.shared.activate(ignoringOtherApps: true)
        }
        let now = AppSettings.load().dataFolderPath
        let known = [now] + RecentLibraries.list(.standard).filter { $0 != now }
        while true {
            let menu = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26), pullsDown: false)
            menu.autoenablesItems = false
            for p in known {
                // Not `addItem(withTitle:)`: it drops an item with the same title.
                let there = DataFolder(path: p).check().isReady
                let item = NSMenuItem(title: AppModel.tildePath(p) + (there ? "" : " (not found)"), action: nil, keyEquivalent: "")
                item.isEnabled = there
                menu.menu?.addItem(item)
            }
            if let first = menu.itemArray.firstIndex(where: \.isEnabled) { menu.selectItem(at: first) }
            let any = menu.itemArray.contains(where: \.isEnabled)
            let buttons = (any ? ["Open"] : []) + ["Choose Another…", "New Library…", "Quit"]
            let answer = alert("Which library do you want to open?", "A library is the folder with your mail, drafts, settings and sign-in.",
                               buttons: buttons, accessory: menu)
            var path: String?
            switch buttons[answer] {
            case "Open": path = known[menu.indexOfSelectedItem]
            case "Choose Another…": path = open()
            case "New Library…": path = new()
            default: return false
            }
            guard let path else { continue }
            AppSettings.setDataFolder(AppModel.tildePath(path))
            return true
        }
    }
}

extension AccountHub {
    /// The end of the quit that opens another library.
    func openNextLibrary() {
        guard let path = nextLibrary else { return }
        models.forEach { $0.mail.sessions.stopAllForQuit() }
        LibraryKeeper.shared.save()
        AppSettings.setDataFolder(path)
        AppLog.shared.write(.info, "library", "opening another library")
        do { try Relaunch.afterQuit(Bundle.main.bundleURL) } catch {
            AppLog.shared.write(.error, "library", "the app could not start itself again: \(error.localizedDescription)")
        }
    }
}

// MARK: actions

extension AppModel {
    /// The libraries opened before, without the open one.
    var otherLibraries: [String] {
        let now = DataFolder(path: settings.dataFolderPath).path
        return RecentLibraries.list(.standard).filter { DataFolder(path: $0).path != now }
    }

    func openLibrary() {
        leavingLibrary { [weak self] in if let path = LibraryPanels.open() { self?.switchLibrary(to: path) } }
    }

    func openRecentLibrary(_ path: String) {
        leavingLibrary { [weak self] in
            if DataFolder(path: path).check().isReady { self?.switchLibrary(to: path); return }
            let name = (path as NSString).lastPathComponent
            if LibraryPanels.alert("“\(name)” can't be opened now", LibraryPanels.why(path), buttons: ["OK", "Remove from Recent"]) == 1 {
                RecentLibraries.forget(path, in: .standard)
            }
        }
    }

    func newLibrary() {
        leavingLibrary { [weak self] in if let path = LibraryPanels.new() { self?.switchLibrary(to: path) } }
    }

    func showLibrary() { revealInFinder(dataFolder.path) }

    /// Everything that could be lost is asked first, so the panel is the last question.
    private func leavingLibrary(_ go: @escaping () -> Void) {
        guard LibraryKeeper.active else { mail.notice = "preview: the library stays"; return }
        guard !hub.isHolding else { mail.notice = "an email is about to be sent · undo it or wait a moment"; return }
        leavingPane { [weak self] in
            // From the run loop: a panel opened from the main queue would keep everything on that queue waiting.
            RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated {
                guard let self else { return }
                let working = self.hub.sessionsWorking
                if working > 0 {
                    let text = "\(working == 1 ? "An agent is" : "\(working) agents are") still working. It stops when another library opens; what is written so far is kept."
                    guard LibraryPanels.alert("Agents are working in this library", text, buttons: ["Go On", "Cancel"]) == 0 else { return }
                }
                go()
            } }
        }
    }

    /// The app quits as it always does (an open draft is saved) and opens again with the other library.
    func switchLibrary(to path: String) {
        guard DataFolder(path: path).path != dataFolder.path || !dataFolder.state.isReady else { return }
        hub.nextLibrary = Self.tildePath(DataFolder(path: path).path)
        NSApp.terminate(nil)
        // Only when the quit was cancelled: a later ⌘Q is a plain quit again.
        hub.nextLibrary = nil
    }

    // MARK: backup

    func backUpLibrary() {
        guard LibraryKeeper.active else { mail.notice = "preview: nothing is backed up"; return }
        guard dataFolder.state.isReady else { mail.notice = "the library isn't there"; return }
        RunLoop.main.perform(inModes: [.common]) { [weak self] in MainActor.assumeIsolated {
            guard let self, let path = LibraryPanels.backup() else { return }
            let name = (path as NSString).lastPathComponent
            let copy = LibraryCopy(name: name)
            let result = copy.run(self.mail.dataFolder, to: path) { [weak self] in
                guard let self else { return }
                LibraryKeeper.shared.save()
                for m in self.hub.models {
                    for c in m.openDrafts { _ = await c.save() }
                    await m.mail.pauseFetching()
                }
            }
            self.hub.models.forEach { $0.mail.resumeFetching() }
            switch result {
            case .success(let r):
                AppLog.shared.write(.info, "library", "backed up: \(r.files) files, \(r.bytes) bytes")
                let size = ByteCountFormatter.string(fromByteCount: r.bytes, countStyle: .file)
                let text = "“\(name)” has \(r.files.formatted()) files (\(size)), and every one was compared with its original.\n\nTo go back to it, choose File › Open Library… and pick that folder."
                if LibraryPanels.alert("Your library is backed up", text, buttons: ["OK", "Show in Finder"]) == 1 { revealInFinder(path) }
            case .failure(LibraryBackup.Failure.cancelled): self.mail.notice = "backup cancelled · nothing is left of it"
            case .failure(let error):
                let why = (error as? LibraryBackup.Failure)?.description ?? error.localizedDescription
                AppLog.shared.write(.error, "library", "the backup failed: \(why)")
                LibraryPanels.alert("The library wasn't backed up", why + " Nothing is left of the unfinished copy.")
            }
        } }
    }
}

/// The copy under way, in a small window of its own. The app waits for it: the window is modal, and nothing is fetched.
@MainActor
final class LibraryCopy: ObservableObject {
    @Published private(set) var done: Int64 = 0
    @Published private(set) var total: Int64 = 0
    let name: String

    /// Between the copying thread and the window.
    private final class Shared: @unchecked Sendable {
        private let lock = NSLock()
        private var values: (done: Int64, total: Int64) = (0, 0)
        private var stop = false
        private var end: Result<LibraryBackup.Report, Error>?
        func step(_ d: Int64, _ t: Int64) -> Bool { lock.withLock { values = (d, t); return !stop } }
        func cancel() { lock.withLock { stop = true } }
        func finish(_ r: Result<LibraryBackup.Report, Error>) { lock.withLock { end = r } }
        var progress: (Int64, Int64) { lock.withLock { values } }
        var result: Result<LibraryBackup.Report, Error>? { lock.withLock { end } }
    }
    private let shared = Shared()

    init(name: String) { self.name = name }

    func cancel() { shared.cancel() }

    func run(_ folder: DataFolder, to path: String, prepare: @escaping @MainActor () async -> Void) -> Result<LibraryBackup.Report, Error> {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 130), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Back Up Library"
        panel.contentView = NSHostingView(rootView: LibraryCopyView(copy: self))
        panel.center()
        if LibraryPanels.testing { panel.alphaValue = 0 }
        let shared = shared
        Task.detached(priority: .userInitiated) {
            await prepare()
            shared.finish(Result { try LibraryBackup.copy(folder, to: path) { shared.step($0, $1) } })
        }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                (self.done, self.total) = shared.progress
                if shared.result != nil { NSApp.stopModal() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        NSApp.runModal(for: panel)
        timer.invalidate()
        panel.orderOut(nil)
        return shared.result ?? .failure(LibraryBackup.Failure.cancelled)
    }
}

private struct LibraryCopyView: View {
    @ObservedObject var copy: LibraryCopy

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Backing up to “\(copy.name)”").font(.headline).lineLimit(1).truncationMode(.middle)
            ProgressView(value: copy.total > 0 ? Double(copy.done) / Double(copy.total) : 0)
            HStack {
                Text(copy.total == 0 ? "Finishing what is being fetched…"
                     : "\(size(copy.done)) of \(size(copy.total)) · every file is compared with its original")
                    .font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Spacer()
                Button("Cancel") { copy.cancel() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 420)
    }

    private func size(_ n: Int64) -> String { ByteCountFormatter.string(fromByteCount: n, countStyle: .file) }
}
