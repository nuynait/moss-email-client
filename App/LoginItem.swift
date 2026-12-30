import ServiceManagement

/// "Open at login" (DESIGN.md §43.6): on by default from the setup, a switch in Settings → General. macOS keeps the
/// real setting (System Settings → General → Login Items), so it is read from there when a switch comes on screen.
@MainActor
final class LoginItem: ObservableObject {
    static let shared = LoginItem()

    @Published private(set) var on = false
    @Published private(set) var error: String?
    /// The first setup on this Mac isn't finished: the switch shows what will be set, on unless turned off.
    @Published private(set) var inSetup = !UserDefaults.standard.bool(forKey: offeredKey)
    private static let offeredKey = "loginItemOffered"
    /// A preview only pretends. Read here, since the account loads before the app is fully up.
    private let pretends = UserDefaults.standard.bool(forKey: "previewOnly")

    private init() { on = inSetup }

    /// The first setup finishes: macOS is asked now, once per Mac.
    func finishSetup() {
        guard inSetup else { return }
        inSetup = false
        UserDefaults.standard.set(true, forKey: Self.offeredKey)
        if on { set(true) }
    }

    /// An account set up before this switch existed: nothing is turned on for it.
    func setUpBefore() {
        guard inSetup, !pretends else { return }
        inSetup = false
        UserDefaults.standard.set(true, forKey: Self.offeredKey)
        on = false
    }

    func toggle() { set(!on) }

    func refresh() {
        guard !pretends, !inSetup else { return }
        let now = SMAppService.mainApp.status == .enabled
        if now != on { on = now }
    }

    func set(_ wanted: Bool) {
        error = nil
        if pretends || inSetup { on = wanted; return }
        do {
            if wanted { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            self.error = "macOS refused: \(error.localizedDescription)"
        }
        refresh()
        // Turned off by the person in System Settings: only they can turn it on again, there.
        if wanted, !on, SMAppService.mainApp.status == .requiresApproval {
            self.error = "Allow MOSS Mail in System Settings → General → Login Items"
            SMAppService.openSystemSettingsLoginItems()
        }
    }
}
