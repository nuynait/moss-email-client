import Foundation

/// How `mossmail` tells a running app that something waits for it (a send request): a Darwin notification, which
/// needs no connection and is ignored when the app isn't running (it then finds the request at launch).
public enum AppSignal {
    public static let request = "com.bite.moss.email.request"
    public static let bundleId = AppSettings.domain

    public static func post(_ name: String = request) {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(), CFNotificationName(name as CFString),
                                             nil, nil, true)
    }
}
