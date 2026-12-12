import Foundation

public enum AppRuntimeGuards {
    /// `UNUserNotificationCenter.current()` raises an ObjC exception if called outside a `.app` bundle
    /// (for example under `xctest` or a bare SwiftPM executable).
    public static func canUseUserNotifications(bundleURL: URL) -> Bool {
        bundleURL.pathExtension.lowercased() == "app"
    }

    /// Prevents spawning duplicate menu bar icons when the app is launched while already running.
    public static func shouldTerminateAsDuplicate(bundleIdentifier: String?, matchingProcessCount: Int) -> Bool {
        guard let id = bundleIdentifier, !id.isEmpty else { return false }
        return matchingProcessCount > 1
    }
}
