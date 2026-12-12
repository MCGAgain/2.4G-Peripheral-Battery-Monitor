import AppKit
import XCTest
@testable import BatteryCore
@testable import BatteryUI

final class PopoverAndIntegrationsTests: XCTestCase {
    private let keyboard = DeviceDescriptor(
        id: "rongyuan:38ee:0004:kb",
        name: "Akko Air 01",
        kind: .keyboard,
        powerSource: .rechargeable,
        vendorID: 0x38EE,
        productID: 0x0004
    )

    private let mouse = DeviceDescriptor(
        id: "xiaomi:2717:50fc",
        name: "Mi Mouse 4 Pro",
        kind: .mouse,
        powerSource: .replaceableBattery,
        vendorID: 0x2717,
        productID: 0x50FC
    )

    private func makeIsolatedStore() -> BatteryStore {
        let suite = "test.popover.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return BatteryStore(defaults: defaults)
    }

    private func collectLabels(in view: NSView) -> [String] {
        guard !view.isHidden else { return [] }
        var texts: [String] = []
        if let tf = view as? NSTextField, !tf.stringValue.isEmpty {
            texts.append(tf.stringValue)
        }
        for child in view.subviews {
            texts.append(contentsOf: collectLabels(in: child))
        }
        return texts
    }

    func testPopoverMainViewContainsDeviceDetailsAndNoPollingIntervalCopy() {
        let store = makeIsolatedStore()
        store.applyPollResults(
            [
                DriverPollResult(descriptor: keyboard, reading: .online(level: 64)),
                DriverPollResult(descriptor: mouse, reading: .online(level: 88)),
            ],
            attachedReceiverKeys: [keyboard.receiverKey, mouse.receiverKey],
            at: Date()
        )

        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {}
        )
        vc.loadView()
        vc.reloadData()

        let texts = collectLabels(in: vc.view)
        let joined = texts.joined(separator: " | ")

        XCTAssertTrue(joined.contains("Peripherals"), "Missing header in: \(joined)")
        XCTAssertTrue(joined.contains("Akko Air 01"), "Missing Akko Air 01 in: \(joined)")
        XCTAssertTrue(joined.contains("Mi Mouse 4 Pro"), "Missing Mi Mouse 4 Pro in: \(joined)")
        XCTAssertTrue(joined.contains("38EE:0004"), "Missing Akko VID:PID in: \(joined)")
        XCTAssertTrue(joined.contains("2717:50FC"), "Missing Xiaomi VID:PID in: \(joined)")

        // Must NEVER show polling interval wording in main dashboard
        for forbidden in ["60s", "60秒", "每 60", "轮询"] {
            XCTAssertFalse(joined.contains(forbidden), "Main popover must not contain '\(forbidden)', got: \(joined)")
        }
    }

    func testMultiDeviceControlPageListsDevicesTogglesVisibilityAndRemovesDisconnected() {
        let store = makeIsolatedStore()
        store.applyPollResults(
            [
                DriverPollResult(descriptor: keyboard, reading: .online(level: 64)),
                DriverPollResult(descriptor: mouse, reading: .online(level: 88)),
            ],
            attachedReceiverKeys: [keyboard.receiverKey, mouse.receiverKey],
            at: Date()
        )
        // Unplug mouse so it becomes removable in device management
        store.markReceiverDisconnected(vendorID: mouse.vendorID, productID: mouse.productID)

        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {}
        )
        vc.loadView()
        vc.showSettings()
        vc.reloadData()

        let settingsTexts = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(settingsTexts.contains("设备管理"), "Settings should show device management section")
        XCTAssertTrue(settingsTexts.contains("Akko Air 01"))
        XCTAssertTrue(settingsTexts.contains("Mi Mouse 4 Pro"))

        // Toggle menu bar visibility through controller helper / store
        vc.setDeviceMenuBarVisibility(deviceID: keyboard.id, visible: false)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.showInMenuBar, false)

        // Remove disconnected device through controller action
        vc.removeManagedDevice(deviceID: mouse.id)
        XCTAssertNil(store.snapshot(for: mouse.id))
    }

    func testRuntimeGuardsBundleSafetyAndDuplicateInstance() {
        XCTAssertFalse(AppRuntimeGuards.canUseUserNotifications(bundleURL: URL(fileURLWithPath: "/usr/bin/xctest")))
        XCTAssertFalse(AppRuntimeGuards.canUseUserNotifications(bundleURL: URL(fileURLWithPath: "/tmp/BatteryMonitor")))
        XCTAssertTrue(AppRuntimeGuards.canUseUserNotifications(bundleURL: URL(fileURLWithPath: "/Applications/BatteryMonitor.app")))

        XCTAssertTrue(AppRuntimeGuards.shouldTerminateAsDuplicate(bundleIdentifier: "io.github.batterymonitor.app", matchingProcessCount: 2))
        XCTAssertFalse(AppRuntimeGuards.shouldTerminateAsDuplicate(bundleIdentifier: "io.github.batterymonitor.app", matchingProcessCount: 1))
        XCTAssertFalse(AppRuntimeGuards.shouldTerminateAsDuplicate(bundleIdentifier: nil, matchingProcessCount: 3))
    }
}
