import AppKit
import MossMailCore

/// A copy opened from the disk image or from Downloads can't update itself, and open at login would point at a place
/// that goes away: it offers to move itself to Applications (DESIGN.md §43.8).
@MainActor
enum MoveToApplications {
    /// `-applicationsFolder <dir>` moves a test copy somewhere else than /Applications.
    private static var target: URL {
        URL(fileURLWithPath: UserDefaults.standard.string(forKey: "applicationsFolder") ?? "/Applications").appendingPathComponent("MOSS Mail.app")
    }
    private static let declinedKey = "moveDeclined"

    private static let here = original(Bundle.main.bundleURL)
    private static let onImage = readOnlyVolume(here)

    static let applies: Bool = {
        let d = UserDefaults.standard
        guard !d.bool(forKey: "previewOnly") || d.string(forKey: "applicationsFolder") != nil else { return false }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.resolvingSymlinksInPath().path
        let path = here.resolvingSymlinksInPath().path
        guard onImage || here != Bundle.main.bundleURL || downloads.map({ path.hasPrefix($0 + "/") }) == true, here != target else { return false }
        // "Not Now" counts for a copy in Downloads; one on a disk image is asked again each time.
        return onImage || d.string(forKey: declinedKey) != here.path
    }()

    /// Asks when it applies. True: the app is moving and quits.
    static func offer() -> Bool {
        guard applies else { return false }
        let d = UserDefaults.standard

        let alert = NSAlert()
        alert.messageText = "Move MOSS Mail to Applications?"
        alert.informativeText = "It runs from \(onImage ? "the disk image" : "your Downloads folder") now. In Applications it can update itself and open at login."
            + (FileManager.default.fileExists(atPath: target.path) ? " The copy that is there now goes to the Trash; your mail isn't touched." : "")
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        let yes = d.bool(forKey: "testMove") || alert.runModal() == .alertFirstButtonReturn
        guard yes else {
            d.set(here.path, forKey: declinedKey)
            return false
        }
        do { try move() } catch {
            AppLog.shared.write(.error, "app", "moving to Applications failed: \(error.localizedDescription)")
            let sorry = NSAlert()
            sorry.messageText = "MOSS Mail couldn't be moved"
            sorry.informativeText = "\(error.localizedDescription) Quit it and drag it to Applications in the Finder."
            sorry.runModal()
            return false
        }
        NSApp.terminate(nil)
        return true
    }

    private static func move() throws {
        let fm = FileManager.default
        // Another copy that runs from there would keep running from the Trash.
        let me = ProcessInfo.processInfo.processIdentifier
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        where app.processIdentifier != me && app.bundleURL == target {
            app.terminate()
            let end = Date().addingTimeInterval(5)
            while !app.isTerminated, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.1)) }
            if !app.isTerminated { throw Problem.running }
        }
        // Copied beside the target and checked first, so a copy that fails leaves what is there alone.
        let part = target.deletingLastPathComponent().appendingPathComponent(".MOSS Mail-\(me).app")
        try? fm.removeItem(at: part)
        do {
            try fm.copyItem(at: here, to: part)
            try checkSignature(part)
            if fm.fileExists(atPath: target.path) { try fm.trashItem(at: target, resultingItemURL: nil) }
            try fm.moveItem(at: part, to: target)
        } catch {
            try? fm.removeItem(at: part)
            throw error
        }
        // macOS checked this app when it was opened. Without this it would still run the moved copy from a hidden
        // read-only place, as it does with downloads that weren't moved by hand, and updates couldn't replace it.
        run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", target.path])
        if !onImage { try? fm.trashItem(at: here, resultingItemURL: nil) }
        // Opened once this copy is gone; the disk image is ejected then too.
        let script = "while kill -0 \(me) 2>/dev/null; do sleep 0.1; done; open \"$1\"; [ -z \"$2\" ] || { sleep 2; hdiutil detach -quiet \"$2\"; }"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", script, "sh", target.path, onImage ? volume(here) : ""]
        try p.run()
        AppLog.shared.write(.info, "app", "moved to \(target.deletingLastPathComponent().path)")
    }

    private enum Problem: LocalizedError {
        case running, signature
        var errorDescription: String? {
            switch self {
            case .running: return "The copy in Applications is still running."
            case .signature: return "The copied app is damaged."
            }
        }
    }

    /// The copy is complete and signed by the same team as this app.
    private static func checkSignature(_ url: URL) throws {
        var mine: SecCode?, own: SecStaticCode?, need: SecRequirement?, copy: SecStaticCode?
        guard SecCodeCopySelf([], &mine) == errSecSuccess, let mine, SecCodeCopyStaticCode(mine, [], &own) == errSecSuccess, let own,
              SecCodeCopyDesignatedRequirement(own, [], &need) == errSecSuccess,
              SecStaticCodeCreateWithPath(url as CFURL, [], &copy) == errSecSuccess, let copy,
              SecStaticCodeCheckValidity(copy, SecCSFlags(rawValue: kSecCSCheckNestedCode | kSecCSStrictValidate), need) == errSecSuccess
        else { throw Problem.signature }
    }

    /// Where the app really is: macOS runs a download that wasn't moved yet from a hidden read-only place.
    private static func original(_ url: URL) -> URL {
        guard url.path.contains("/AppTranslocation/"), let h = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY) else { return url }
        defer { dlclose(h) }
        typealias Original = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        guard let s = dlsym(h, "SecTranslocateCreateOriginalPathForURL") else { return url }
        return unsafeBitCast(s, to: Original.self)(url as CFURL, nil)?.takeRetainedValue() as URL? ?? url
    }

    private static func readOnlyVolume(_ url: URL) -> Bool {
        url.path.hasPrefix("/Volumes/") && (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
    }

    private static func volume(_ url: URL) -> String {
        (try? url.resourceValues(forKeys: [.volumeURLKey]))?.volume?.path ?? ""
    }

    private static func run(_ tool: String, _ arguments: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = arguments
        guard (try? p.run()) != nil else { return }
        p.waitUntilExit()
    }
}

/// Another copy of the app that is already running (from a disk image beside the installed one, say).
@MainActor
enum OtherCopy {
    /// Brings it forward. True: there is one, and this copy quits. Previews run beside it on purpose.
    static func show() -> Bool {
        guard !UserDefaults.standard.bool(forKey: "previewOnly"), let id = Bundle.main.bundleIdentifier else { return false }
        let me = ProcessInfo.processInfo.processIdentifier
        guard let other = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first(where: { $0.processIdentifier != me && !$0.isTerminated }) else { return false }
        AppLog.shared.write(.info, "app", "another copy is running, this one quits")
        other.activate()
        return true
    }
}
