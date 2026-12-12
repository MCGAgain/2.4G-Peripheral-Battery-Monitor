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

/// Thread-safe coordinator that coalesces concurrent `UNUserNotificationCenter` authorization prompts
/// and safely buffers alerts emitted while authorization is in flight.
public final class NotificationAuthCoordinator: @unchecked Sendable {
    private enum AuthState {
        case unknown
        case requesting
        case granted
        case denied
    }

    private let lock = NSLock()
    private var state: AuthState = .unknown
    private var pendingAlerts: [(title: String, body: String)] = []
    private let requestAuthorization: (@escaping @Sendable (Bool) -> Void) -> Void
    private let deliver: (String, String) -> Void

    public init(
        requestAuthorization: @escaping (@escaping @Sendable (Bool) -> Void) -> Void,
        deliver: @escaping (String, String) -> Void
    ) {
        self.requestAuthorization = requestAuthorization
        self.deliver = deliver
    }

    public func prepareAuthorization() {
        var shouldRequest = false
        lock.lock()
        if state == .unknown {
            state = .requesting
            shouldRequest = true
        }
        lock.unlock()

        if shouldRequest {
            beginAuthorizationRequest()
        }
    }

    public func enqueue(title: String, body: String) {
        var shouldDeliverNow = false
        var shouldRequest = false

        lock.lock()
        switch state {
        case .granted:
            shouldDeliverNow = true
        case .denied:
            break
        case .requesting:
            pendingAlerts.append((title, body))
        case .unknown:
            state = .requesting
            pendingAlerts.append((title, body))
            shouldRequest = true
        }
        lock.unlock()

        if shouldDeliverNow {
            deliver(title, body)
        } else if shouldRequest {
            beginAuthorizationRequest()
        }
    }

    private func beginAuthorizationRequest() {
        requestAuthorization { [weak self] granted in
            guard let self else { return }
            let flushed: [(title: String, body: String)]

            self.lock.lock()
            self.state = granted ? .granted : .denied
            flushed = granted ? self.pendingAlerts : []
            self.pendingAlerts.removeAll()
            self.lock.unlock()

            for item in flushed {
                self.deliver(item.title, item.body)
            }
        }
    }
}
