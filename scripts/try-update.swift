// Does an installed copy update itself? Runs Sparkle for a copy of the app, the way the copy would do it, and says yes
// to every question. scripts/release.sh publish uses it with the version before, from the real web address.
//   try-update <MOSS Mail.app>
import AppKit
import Sparkle

final class Yes: NSObject, SPUUserDriver, SPUUpdaterDelegate {
    func done(_ text: String, _ code: Int32) { print(text); exit(code) }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: false, sendSystemProfile: false))
    }
    func showUpdateFound(with item: SUAppcastItem, state: SPUUserUpdateState, reply: @escaping (SPUUserUpdateChoice) -> Void) {
        print("found \(item.displayVersionString)")
        reply(.install)
    }
    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) { print("downloaded and checked"); reply(.install) }
    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) { done("no update: \(error.localizedDescription)", 1) }
    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        done("failed: \(error.localizedDescription) \((error as NSError).userInfo[NSUnderlyingErrorKey] ?? "")", 1)
    }
    func showInstallingUpdate(withApplicationTerminated terminated: Bool, retryTerminatingApplication: @escaping () -> Void) { print("installing") }
    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) { acknowledgement(); done("installed", 0) }
    func dismissUpdateInstallation() { done("handed to the installer", 0) }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}
    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}
    func showDownloadInitiated(cancellation: @escaping () -> Void) {}
    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {}
    func showDownloadDidReceiveData(ofLength length: UInt64) {}
    func showDownloadDidStartExtractingUpdate() {}
    func showExtractionReceivedProgress(_ progress: Double) {}

    // The copy isn't running, and it stays that way.
    func updaterShouldRelaunchApplication(_ updater: SPUUpdater) -> Bool { false }
}

setbuf(stdout, nil)
guard CommandLine.arguments.count == 2, let copy = Bundle(path: CommandLine.arguments[1]) else { print("usage: try-update <MOSS Mail.app>"); exit(2) }
let yes = Yes()
let updater = SPUUpdater(hostBundle: copy, applicationBundle: copy, userDriver: yes, delegate: yes)
do { try updater.start() } catch { print("the updater didn't start: \(error.localizedDescription)"); exit(1) }
updater.checkForUpdates()
DispatchQueue.main.asyncAfter(deadline: .now() + 120) { print("nothing happened for 2 minutes"); exit(1) }
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
