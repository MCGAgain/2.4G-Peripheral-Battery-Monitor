import AppKit
import BatteryCore
import BatteryUI
import ServiceManagement
import UserNotifications

final class SystemIntegrations: NSObject, UNUserNotificationCenterDelegate {
    private var notificationCoordinator: NotificationAuthCoordinator?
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

        let coordinator = NotificationAuthCoordinator(
            requestAuthorization: { completion in
                center.getNotificationSettings { settings in
                    switch settings.authorizationStatus {
                    case .authorized, .provisional:
                        completion(true)
                    case .denied:
                        completion(false)
                    case .notDetermined:
                        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                            completion(granted)
                        }
                    @unknown default:
                        completion(false)
                    }
                }
            },
            deliver: { title, body in
                let content = UNMutableNotificationContent()
                content.title = title
                content.body = body
                content.sound = .default

                let request = UNNotificationRequest(
                    identifier: "low-battery-\(UUID().uuidString)",
                    content: content,
                    trigger: nil
                )
                center.add(request, withCompletionHandler: nil)
            }
        )
        notificationCoordinator = coordinator
        coordinator.prepareAuthorization()
    }

    func postLowBatteryAlert(_ alert: LowBatteryAlert) {
        notificationCoordinator?.enqueue(title: alert.title, body: alert.body)
    }

    func postBatteryReplacedNotice(_ event: BatteryReplacedEvent) {
        notificationCoordinator?.enqueue(
            title: "\(event.deviceName) 已更换电池",
            body: "当前电量 \(event.newLevel)%"
        )
    }

    func postQuickDropNotice(title: String, body: String) {
        notificationCoordinator?.enqueue(title: title, body: body)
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
