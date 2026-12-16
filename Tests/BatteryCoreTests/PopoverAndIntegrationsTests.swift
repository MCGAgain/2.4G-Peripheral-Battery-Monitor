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
        XCTAssertTrue(settingsTexts.contains("同步到 macOS 电池小组件"), "Settings should include macOS Batteries widget sync toggle")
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

    func testFloatingPanelDismissesOnCancelOperation() {
        let store = makeIsolatedStore()
        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {}
        )
        let controller = FloatingPanelController(contentViewController: vc)
        controller.showForTesting()
        XCTAssertTrue(controller.isShown)
        XCTAssertTrue(controller.activatesOnOpenForEscHandling)

        controller.handleCancelOperation()
        XCTAssertFalse(controller.isShown)
    }

    func testFloatingPanelUsesRoundedVibrancyMaskWithTransparentCorners() {
        let store = makeIsolatedStore()
        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {}
        )
        let controller = FloatingPanelController(contentViewController: vc)
        guard let mask = controller.vibrancyMaskImageForTesting else {
            XCTFail("NSVisualEffectView must configure maskImage to avoid square white backdrop corners")
            return
        }
        XCTAssertEqual(mask.resizingMode, .stretch)

        // Rasterize the mask image and verify its 4 outer corners are strictly transparent (alpha == 0)
        // while the center is opaque (alpha == 255).
        let w = Int(ceil(mask.size.width)) * 2
        let h = Int(ceil(mask.size.height)) * 2
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: w,
            pixelsHigh: h,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: w * 4,
            bitsPerPixel: 32
        )!
        rep.size = mask.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.clear.setFill()
        NSRect(origin: .zero, size: mask.size).fill()
        mask.draw(in: NSRect(origin: .zero, size: mask.size), from: .zero, operation: .sourceOver, fraction: 1.0)
        NSGraphicsContext.restoreGraphicsState()

        let data = rep.bitmapData!
        func alphaAt(_ x: Int, _ y: Int) -> UInt8 { data[y * rep.bytesPerRow + x * 4 + 3] }
        XCTAssertEqual(alphaAt(0, 0), 0)
        XCTAssertEqual(alphaAt(w - 1, 0), 0)
        XCTAssertEqual(alphaAt(0, h - 1), 0)
        XCTAssertEqual(alphaAt(w - 1, h - 1), 0)
        XCTAssertEqual(alphaAt(w / 2, h / 2), 255)
    }

    func testNotificationAuthCoordinatorCoalescesConcurrentRequests() {
        var authRequestCount = 0
        var pendingCompletion: ((Bool) -> Void)?
        var deliveredTitles: [String] = []

        let coordinator = NotificationAuthCoordinator(
            requestAuthorization: { completion in
                authRequestCount += 1
                pendingCompletion = completion
            },
            deliver: { title, _ in
                deliveredTitles.append(title)
            }
        )

        // Startup pre-auth + immediate low-battery alert before auth callback completes
        coordinator.prepareAuthorization()
        coordinator.enqueue(title: "Akko Air 01 电量低", body: "剩余 20%")
        coordinator.enqueue(title: "Mi Mouse 4 Pro 电量过低", body: "剩余 10%，建议更换电池")

        XCTAssertEqual(authRequestCount, 1, "Concurrent startup + alert must trigger only ONE authorization prompt")
        XCTAssertTrue(deliveredTitles.isEmpty)

        // Simulate UNUserNotificationCenter firing completion on a background queue
        let exp = expectation(description: "auth completion flushes queued alerts")
        DispatchQueue.global().async {
            pendingCompletion?(true)
            DispatchQueue.main.async { exp.fulfill() }
        }
        wait(for: [exp], timeout: 2.0)

        XCTAssertEqual(deliveredTitles, ["Akko Air 01 电量低", "Mi Mouse 4 Pro 电量过低"])

        // Subsequent alerts deliver immediately without requesting authorization again
        coordinator.enqueue(title: "Akko Air 01 电量过低", body: "剩余 10%，建议充电")
        XCTAssertEqual(authRequestCount, 1)
        XCTAssertEqual(deliveredTitles.count, 3)
    }

    func testPopoverShowsChargingStatusAndTearsDownPulseAnimationOnClose() {
        let store = makeIsolatedStore()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let wiredKeyboard = DeviceDescriptor(
            id: "rongyuan-wired:38ee:0005:kb",
            name: "Akko Air 01",
            kind: .keyboard,
            powerSource: .rechargeable,
            vendorID: 0x38EE,
            productID: 0x0005,
            transportLabel: "USB 有线"
        )
        store.applyPollResults(
            [
                DriverPollResult(descriptor: keyboard, reading: .asleep),
                DriverPollResult(descriptor: wiredKeyboard, reading: .wiredCharging(level: nil)),
            ],
            attachedReceiverKeys: [keyboard.receiverKey, wiredKeyboard.receiverKey],
            at: t0
        )
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.isCharging, true)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.isWired, true)

        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {}
        )
        let panelController = FloatingPanelController(contentViewController: vc)
        panelController.showForTesting()

        let texts = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(texts.contains("USB 有线 · 充电中"), "Wired charging device should show USB charging status in popover, got: \(texts)")
        for forbidden in ["60s", "60秒", "每 60", "轮询"] {
            XCTAssertFalse(texts.contains(forbidden))
        }

        func findGauges(in view: NSView) -> [CircularGaugeView] {
            var found: [CircularGaugeView] = []
            if let g = view as? CircularGaugeView { found.append(g) }
            for child in view.subviews { found.append(contentsOf: findGauges(in: child)) }
            return found
        }

        let gauges = findGauges(in: vc.view)
        XCTAssertEqual(gauges.count, 1)
        XCTAssertTrue(gauges[0].isChargingPulseActiveForTesting, "Charging pulse should animate while popover is visible")

        panelController.close()
        XCTAssertFalse(gauges[0].isChargingPulseActiveForTesting, "Charging pulse must tear down immediately on popover close for 0% idle GPU")
    }

    func testLiquidGlassSliderPersistsUpdatesLiveWithoutStoreChurnAndTogglesClassicVsNative() {
        let suite = "test.glass.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults)
        XCTAssertEqual(store.liquidGlassIntensity, 0.65, accuracy: 0.001)

        var onChangeCalls = 0
        var appearanceValues: [Double] = []
        store.onChange = { onChangeCalls += 1 }
        store.onAppearanceChange = { appearanceValues.append($0) }

        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {}
        )
        let panel = FloatingPanelController(
            contentViewController: vc,
            initialGlassIntensity: store.liquidGlassIntensity
        )
        store.onAppearanceChange = { value in
            appearanceValues.append(value)
            panel.setLiquidGlassIntensity(value)
        }

        panel.showForTesting()
        vc.showSettings()
        vc.reloadData()

        let settingsLabels = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(settingsLabels.contains("外观"))
        XCTAssertTrue(settingsLabels.contains("经典磨砂"))

        if LiquidGlassSurfaceView.supportsNativeLiquidGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            XCTAssertTrue(panel.isUsingNativeLiquidGlassForTesting, "macOS 26+ with intensity 0.65 must activate native NSGlassEffectView")
        }

        // Slide to 0.0 -> switches cleanly to classic NSVisualEffectView with zero onChange rebuild churn
        vc.setGlassSliderForTesting(0.0)
        XCTAssertEqual(onChangeCalls, 0, "Dragging Liquid Glass slider must NOT emit store.onChange view-rebuild churn")
        XCTAssertEqual(appearanceValues.last ?? -1, 0.0, accuracy: 0.001)
        XCTAssertFalse(panel.isUsingNativeLiquidGlassForTesting, "0% intensity must switch cleanly back to classic frosted vibrancy")

        // Slide to 0.90 -> smooth clear Liquid Glass & persists cleanly across store reload
        vc.setGlassSliderForTesting(0.90)
        XCTAssertEqual(onChangeCalls, 0)
        if LiquidGlassSurfaceView.supportsNativeLiquidGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            XCTAssertTrue(panel.isUsingNativeLiquidGlassForTesting)
        }

        let reloaded = BatteryStore(defaults: defaults)
        XCTAssertEqual(reloaded.liquidGlassIntensity, 0.90, accuracy: 0.001)

        panel.close()
    }

    func testDashboardShowsTodayActiveUsageCardWithoutExtraPolling() {
        let store = makeIsolatedStore()
        var now = Date()
        // Simulate 45 active minutes of keyboard usage today
        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 70))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        for _ in 0..<9 {
            now = now.addingTimeInterval(300)
            store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 70))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        }

        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {}
        )
        vc.loadView()
        vc.reloadData()

        let texts = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(texts.contains("今日使用"), "Dashboard must show 今日使用 section, got: \(texts)")
        XCTAssertTrue(texts.contains("45分钟"), "Dashboard must display 45分钟 active usage duration, got: \(texts)")
        XCTAssertTrue(texts.contains("38EE:0004"))
    }

    func testLiquidGlassRapidSliderSweepsAndPageSwitchesDeallocateWithZeroRetainCycles() {
        weak var weakPanel: FloatingPanelController?
        weak var weakVC: PopoverContentViewController?

        autoreleasepool {
            let store = makeIsolatedStore()
            let vc = PopoverContentViewController(
                store: store,
                onRefresh: {},
                onToggleLoginItem: { _ in true },
                loginItemStatus: { (false, nil) },
                onQuit: {}
            )
            let panel = FloatingPanelController(
                contentViewController: vc,
                initialGlassIntensity: store.liquidGlassIntensity
            )
            weakPanel = panel
            weakVC = vc

            panel.showForTesting()
            vc.showSettings()
            vc.reloadData()

            // Rapidly sweep across classic (0.0), regular glass (0.3), clear glass (0.7, 1.0), and back
            for value in [0.0, 0.25, 0.45, 0.70, 1.0, 0.0, 0.65, 0.0, 0.85] {
                panel.setLiquidGlassIntensity(value)
            }

            vc.showDashboard()
            vc.reloadData()
            panel.close()
        }

        XCTAssertNil(weakVC, "PopoverContentViewController must deallocate cleanly after Liquid Glass sweeps")
        XCTAssertNil(weakPanel, "FloatingPanelController (and LiquidGlassSurfaceView) must deallocate with zero retain cycles")
    }
}
