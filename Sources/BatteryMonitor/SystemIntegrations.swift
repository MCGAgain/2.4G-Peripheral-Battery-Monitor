import AppKit
import BatteryCore
import BatteryUI
import ServiceManagement
import UserNotifications

final class SystemIntegrations: NSObject, UNUserNotificationCenterDelegate {
    private var notificationAuthorized = false
    private var notificationCenterReady = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []

    deinit {
        let wsCenter = NSWorkspace.shared.notificationCenter
        for token in workspaceObservers {
            wsCenter.removeObserver(token)
        }
        let distCenter = DistributedNotificationCenter.default()
        for token in distributedObservers {
            distCenter.removeObserver(token)
        }
    }

    static func isAlreadyRunningAnotherInstance() -> Bool {
        let bundleID = Bundle.main.bundleIdentifier
        let count: Int
        if let bundleID {
            count = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).count
        } else {
            count = 0
        }
        return AppRuntimeGuards.shouldTerminateAsDuplicate(
            bundleIdentifier: bundleID,
            matchingProcessCount: count
        )
    }

    // MARK: - macOS Notification Center (20% / 10% / 5% banners)

    func setupNotifications() {
        guard AppRuntimeGuards.canUseUserNotifications(bundleURL: Bundle.main.bundleURL) else {
            return
        }
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        notificationCenterReady = true
        center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
            self?.notificationAuthorized = granted
        }
    }

    func postLowBatteryAlert(_ alert: LowBatteryAlert) {
        guard notificationCenterReady,
              AppRuntimeGuards.canUseUserNotifications(bundleURL: Bundle.main.bundleURL) else {
            return
        }
        let center = UNUserNotificationCenter.current()

        let deliver = {
            let content = UNMutableNotificationContent()
            content.title = alert.title
            content.body = alert.body
            content.sound = .default

            let request = UNNotificationRequest(
                identifier: "low-battery-\(alert.deviceID)-\(alert.tier)",
                content: content,
                trigger: nil
            )
            center.add(request, withCompletionHandler: nil)
        }

        if notificationAuthorized {
            deliver()
        } else {
            center.requestAuthorization(options: [.alert, .sound]) { [weak self] granted, _ in
                self?.notificationAuthorized = granted
                if granted {
                    deliver()
                }
            }
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound])
    }

    // MARK: - Launch at Login (SMAppService)

    func loginItemState() -> (enabled: Bool, hint: String?) {
        guard AppRuntimeGuards.canUseUserNotifications(bundleURL: Bundle.main.bundleURL) else {
            return (false, "安装到「应用程序」后可开启")
        }
        let status = SMAppService.mainApp.status
        switch status {
        case .enabled:
            return (true, nil)
        case .requiresApproval:
            return (true, "请在系统设置 → 通用 → 登录项中允许")
        case .notRegistered, .notFound:
            return (false, nil)
        @unknown default:
            return (false, nil)
        }
    }

    func setLoginItemEnabled(_ enabled: Bool) -> Bool {
        guard AppRuntimeGuards.canUseUserNotifications(bundleURL: Bundle.main.bundleURL) else {
            return false
        }
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            return false
        }
    }

    // MARK: - Sleep / Screen Lock Power Management

    func observePowerEvents(onSleep: @escaping () -> Void, onWake: @escaping () -> Void) {
        let wsCenter = NSWorkspace.shared.notificationCenter
        let sleepNames: [NSNotification.Name] = [
            NSWorkspace.willSleepNotification,
            NSWorkspace.screensDidSleepNotification,
        ]
        for name in sleepNames {
            workspaceObservers.append(
                wsCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                    onSleep()
                }
            )
        }

        let wakeNames: [NSNotification.Name] = [
            NSWorkspace.didWakeNotification,
            NSWorkspace.screensDidWakeNotification,
        ]
        for name in wakeNames {
            workspaceObservers.append(
                wsCenter.addObserver(forName: name, object: nil, queue: .main) { _ in
                    onWake()
                }
            )
        }

        let distCenter = DistributedNotificationCenter.default()
        distributedObservers.append(
            distCenter.addObserver(
                forName: NSNotification.Name("com.apple.screenIsLocked"),
                object: nil,
                queue: .main
            ) { _ in
                onSleep()
            }
        )
        distributedObservers.append(
            distCenter.addObserver(
                forName: NSNotification.Name("com.apple.screenIsUnlocked"),
                object: nil,
                queue: .main
            ) { _ in
                onWake()
            }
        )
    }
}
