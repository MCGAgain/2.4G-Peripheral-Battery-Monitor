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

    func testSideBySideDeviceCardsHaveIdenticalSizeEvenWithDifferentRuntimeLineCounts() {
        let store = makeIsolatedStore()
        let base = Date(timeIntervalSince1970: 1_750_000_000)
        // Give keyboard full multi-day drain history (2 runtime lines: 连续使用 + 实际待机)
        // while mouse stays in 统计耗电中 (1 line).
        store.applyPollResults(
            [
                DriverPollResult(descriptor: keyboard, reading: .online(level: 80)),
                DriverPollResult(descriptor: mouse, reading: .online(level: 88)),
            ],
            attachedReceiverKeys: [keyboard.receiverKey, mouse.receiverKey],
            at: base
        )
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 78))],
            attachedReceiverKeys: [keyboard.receiverKey, mouse.receiverKey],
            at: base.addingTimeInterval(3600)
        )
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 74))],
            attachedReceiverKeys: [keyboard.receiverKey, mouse.receiverKey],
            at: base.addingTimeInterval(25 * 3600)
        )

        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {}
        )
        let panel = FloatingPanelController(contentViewController: vc)
        panel.showForTesting()

        func findDeviceCards(in view: NSView) -> [NSView] {
            guard !view.isHidden else { return [] }
            var found: [NSView] = []
            if let module = view as? AdaptiveGlassModuleView {
                let labels = collectLabels(in: module).joined(separator: "|")
                if (labels.contains("Akko Air 01") && !labels.contains("Mi Mouse 4 Pro")) ||
                    (labels.contains("Mi Mouse 4 Pro") && !labels.contains("Akko Air 01")) {
                    found.append(module)
                }
            }
            for child in view.subviews {
                found.append(contentsOf: findDeviceCards(in: child))
            }
            return found
        }

        let cards = findDeviceCards(in: vc.view)
        XCTAssertEqual(cards.count, 2)
        guard cards.count == 2 else { panel.close(); return }
        // An odd number of backing pixels cannot be split evenly across two cards.
        let pixelWidth = vc.view.convertFromBacking(NSSize(width: 1, height: 1)).width
        XCTAssertEqual(cards[0].frame.width, cards[1].frame.width, accuracy: pixelWidth)
        XCTAssertEqual(cards[0].frame.width, 140, accuracy: pixelWidth)
        XCTAssertEqual(abs(cards[1].frame.midX - cards[0].frame.midX), 152, accuracy: pixelWidth)
        XCTAssertEqual(cards[0].frame.size.height, cards[1].frame.size.height, accuracy: 0.5)
        XCTAssertEqual(cards[0].frame.origin.y, cards[1].frame.origin.y, accuracy: 0.5)
        panel.close()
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

        let rootTexts = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(rootTexts.contains("设置"))
        XCTAssertTrue(rootTexts.contains("设备管理"), "Settings root should show device management entry")
        XCTAssertTrue(rootTexts.contains("菜单栏与外观"), "Settings root should show appearance entry")
        XCTAssertTrue(rootTexts.contains("隔空快传"), "Settings root should show Quick Drop entry")
        XCTAssertTrue(rootTexts.contains("同步到 macOS 电池小组件"), "Settings root should include macOS Batteries widget sync toggle")
        // Measure card content independently from the transparent feather.
        XCTAssertLessThan(vc.fittingHeight() - vc.transparentShadowInset, 420, "Compact 2-level Settings root must fit without scrolling")

        vc.showDevicesSettings()
        vc.reloadData()

        let devicesTexts = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(devicesTexts.contains("设备管理"))
        XCTAssertTrue(devicesTexts.contains("Akko Air 01"))
        XCTAssertTrue(devicesTexts.contains("Mi Mouse 4 Pro"))

        // Toggle menu bar visibility through controller helper / store and verify live NSSwitch instance
        // is preserved in place (never destroyed mid-slide!) so Apple's native switch animation stays smooth.
        let switchBefore = vc.deviceSwitchForTesting(deviceID: keyboard.id)
        XCTAssertNotNil(switchBefore)
        vc.setDeviceMenuBarVisibility(deviceID: keyboard.id, visible: false)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.showInMenuBar, false)
        let switchAfter = vc.deviceSwitchForTesting(deviceID: keyboard.id)
        XCTAssertTrue(switchBefore === switchAfter, "Toggling device visibility must preserve live NSSwitch instance for smooth sliding animation")

        // Remove disconnected device through controller action
        vc.removeManagedDevice(deviceID: mouse.id)
        XCTAssertNil(store.snapshot(for: mouse.id))

        vc.navigateBack()
        XCTAssertEqual(vc.currentPageTitleForTesting, "设置")
        vc.navigateBack()
        XCTAssertEqual(vc.currentPageTitleForTesting, "Peripherals")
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

    func testMountedRefreshButtonActuallyCompressesOvershootsAndSettles() throws {
        try XCTSkipIf(AppleSpringMotion.reduceMotion)
        var refreshes = 0
        let vc = PopoverContentViewController(store: makeIsolatedStore(), onRefresh: { refreshes += 1 },
            onToggleLoginItem: { _ in false }, loginItemStatus: { (false, nil) }, onQuit: {})
        let panel = FloatingPanelController(contentViewController: vc)
        panel.showForTesting()
        defer { panel.close() }
        func refresh(in root: NSView) -> GlassActionButton? {
            if let button = root as? GlassActionButton, button.accessibilityLabel() == "刷新" { return button }
            return root.subviews.lazy.compactMap { refresh(in: $0) }.first
        }
        let button = try XCTUnwrap(refresh(in: vc.view))
        let window = try XCTUnwrap(button.window)
        let layer = try XCTUnwrap(button.layer)
        let point = button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
        func event(_ type: NSEvent.EventType) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        let hit = try XCTUnwrap(window.contentView?.hitTest(point))
        XCTAssertTrue(hit === button, "Refresh icon should route presses to its glass control")
        hit.mouseDown(with: try event(.leftMouseDown))
        hit.mouseUp(with: try event(.leftMouseUp))
        XCTAssertEqual(refreshes, 1)
        CATransaction.flush()
        var scales: [CGFloat] = []
        let end = CACurrentMediaTime() + 0.42
        while CACurrentMediaTime() < end {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.008))
            if let live = layer.presentation() { scales.append(live.transform.m11) }
        }
        print("Mounted button min, max, end:", scales.min() ?? 0, scales.max() ?? 0, scales.last ?? 0)
        XCTAssertEqual(try XCTUnwrap(scales.min()), 0.94, accuracy: 0.012)
        // The original damped spring crosses identity briefly, without the later fixed keyframe.
        let peak = try XCTUnwrap(scales.max())
        XCTAssertGreaterThan(peak, 1.0001)
        XCTAssertLessThan(peak, 1.015)
        XCTAssertEqual(try XCTUnwrap(scales.last), 1, accuracy: 0.002)
    }

    func testPageSlideMorphsWithoutButtonReboundInEitherDirection() throws {
        try XCTSkipIf(AppleSpringMotion.reduceMotion)
        let vc = PopoverContentViewController(store: makeIsolatedStore(), onRefresh: {},
            onToggleLoginItem: { _ in false }, loginItemStatus: { (false, nil) }, onQuit: {})
        let panel = FloatingPanelController(contentViewController: vc)
        panel.showForTesting()
        defer { panel.close() }
        let root = try XCTUnwrap(vc.view.subviews.first as? NSStackView)
        for forward in [true, false] {
            if forward { vc.showSettings() } else { vc.navigateBack() }
            let page = try XCTUnwrap(root.arrangedSubviews.last?.layer)
            let slide = try XCTUnwrap(page.animation(forKey: "apple.page.slide") as? CABasicAnimation)
            XCTAssertEqual(slide.keyPath, "transform")
            let start = try XCTUnwrap(slide.fromValue as? NSValue).caTransform3DValue
            XCTAssertLessThan(start.m11, 1)
            XCTAssertNotEqual(start.m22, 1)
            XCTAssertEqual(start.m41 > 0, forward)
            XCTAssertNil(page.animation(forKey: "apple.spring.scale"))
            CATransaction.flush()
            var frames: [CATransform3D] = []
            let end = CACurrentMediaTime() + slide.duration + 0.08
            while CACurrentMediaTime() < end {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.008))
                if let frame = page.presentation()?.transform { frames.append(frame) }
            }
            XCTAssertTrue(frames.contains { abs($0.m41) > 1 && $0.m11 < 0.998 })
            XCTAssertTrue(frames.allSatisfy { $0.m11 <= 1.001 && $0.m22 <= max(start.m22, 1) + 0.001 })
            XCTAssertTrue(CATransform3DIsIdentity(try XCTUnwrap(frames.last)))
        }
    }

    func testQuickPressAndRepeatedPressSettleAtRestWithoutStacking() {
        let view = NSView(frame: NSRect(x: 0, y: 0, width: 28, height: 28))
        view.wantsLayer = true
        guard let layer = view.layer else { return XCTFail("Expected layer-backed button") }
        for _ in 0..<5 {
            AppleSpringMotion.animateSquish(view: view, scale: 0.935)
            if !AppleSpringMotion.reduceMotion { XCTAssertLessThan(layer.transform.m11, 1) }
            AppleSpringMotion.animateRebound(view: view)
            XCTAssertEqual(layer.transform.m11, 1, accuracy: 0.001)
            XCTAssertLessThanOrEqual(layer.animationKeys()?.count ?? 0, 1)
        }
        AppleSpringMotion.resetScaleImmediately(view: view)
        XCTAssertTrue(layer.animationKeys()?.isEmpty ?? true)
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
        XCTAssertEqual(gauges[0].isChargingPulseActiveForTesting, !AppleSpringMotion.reduceMotion)
        vc.reloadData()
        XCTAssertTrue(findGauges(in: vc.view).first === gauges[0])
        vc.showSettings(animated: false)
        XCTAssertFalse(gauges[0].isChargingPulseActiveForTesting)
        vc.showDashboard(animated: false)
        XCTAssertTrue(findGauges(in: vc.view).first === gauges[0])

        panelController.close()
        XCTAssertFalse(gauges[0].isChargingPulseActiveForTesting, "Charging pulse must tear down immediately on popover close for 0% idle GPU")
    }

    func testLiquidGlassModeAndTransparencyPersistWithoutChurnAndMountSurfaceDirectly() {
        let suite = "test.glass.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults)
        XCTAssertEqual(store.appearanceMode, .liquidGlass)
        XCTAssertEqual(store.liquidGlassTransparency, 0.50, accuracy: 0.001)

        var onChangeCalls = 0
        var appearanceEvents: [(AppearanceMode, Double)] = []
        store.onChange = { onChangeCalls += 1 }

        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {}
        )
        let panel = FloatingPanelController(
            contentViewController: vc,
            initialAppearanceMode: store.appearanceMode,
            initialGlassTransparency: store.liquidGlassTransparency
        )
        store.onAppearanceChange = { mode, transparency in
            appearanceEvents.append((mode, transparency))
            panel.setAppearance(mode: mode, transparency: transparency)
        }

        panel.showForTesting()
        XCTAssertFalse(panel.isVerticalScrollerEnabledForTesting, "Compact pages must disable vertical scroller so no phantom scrollbar flashes during back navigation")
        XCTAssertTrue(
            panel.panelContentViewIsSurfaceForTesting,
            "Active surface must be mounted directly as panel.contentView to guarantee zero 90-degree shadow corners"
        )

        vc.showSettings()
        vc.showAppearanceSettings()
        vc.reloadData()

        let appearanceLabels = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(appearanceLabels.contains("外观"))
        if LiquidGlassSurfaceView.supportsNativeLiquidGlass {
            XCTAssertTrue(appearanceLabels.contains("玻璃颜色"))
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                XCTAssertTrue(appearanceLabels.contains("背景模糊"))
            }
        }
        XCTAssertTrue(appearanceLabels.contains("菜单栏样式"))
        XCTAssertTrue(vc.isTransparencySliderVisibleForTesting)
        // Measure card content independently from the transparent feather.
        XCTAssertLessThan(vc.fittingHeight() - vc.transparentShadowInset, 380, "Appearance subpage should stay compact so wallpaper remains visible behind glass")

        let expectNativeGlass = LiquidGlassSurfaceView.supportsNativeLiquidGlass
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if expectNativeGlass {
            XCTAssertTrue(panel.isUsingNativeLiquidGlassForTesting, "Liquid Glass mode on macOS 26+ must mount standalone transparent glass surface")
            XCTAssertFalse(panel.usesGlassContainerForTesting, "Liquid Glass must NOT wrap modules in NSGlassEffectContainerView (prevents CALayer text-vs-glass detachment)")
            XCTAssertTrue(vc.areModuleCardsUsingNativeGlassForTesting, "Each Control Center module card must render as its own standalone NSGlassEffectView")
            XCTAssertTrue(vc.areModuleCardsUsingSpecularOpticsForTesting, "Each Control Center Liquid Glass module must activate 4-layer Fresnel specular optics")
            XCTAssertTrue(vc.isHeaderUsingNativeGlassButtonsForTesting, "Liquid Glass mode must use native .glass header buttons")
            XCTAssertTrue(vc.isQuitButtonUsingNativeGlassForTesting, "Liquid Glass mode must use native .glass capsule buttons")
        }
        XCTAssertGreaterThanOrEqual(panel.contentContainerFrameForTesting.width, 300)
        XCTAssertGreaterThanOrEqual(panel.contentContainerFrameForTesting.height, 200)
        XCTAssertGreaterThanOrEqual(panel.scrollViewFrameForTesting.width, 300)
        XCTAssertGreaterThanOrEqual(panel.scrollViewFrameForTesting.height, 200)

        // Slide transparency continuously down to 0.0 -> MUST stay on pure Liquid Glass (no abrupt jump to classic vibrancy!)
        vc.setGlassSliderForTesting(0.0)
        XCTAssertEqual(onChangeCalls, 0, "Dragging Liquid Glass transparency must NOT emit store.onChange view-rebuild churn")
        XCTAssertEqual(appearanceEvents.last?.0, .liquidGlass)
        XCTAssertEqual(appearanceEvents.last?.1 ?? -1, 0.0, accuracy: 0.001)
        if expectNativeGlass {
            XCTAssertTrue(panel.isUsingNativeLiquidGlassForTesting, "0% transparency in Liquid Glass mode must remain pure Liquid Glass with zero sudden cliff")
            XCTAssertTrue(vc.areModuleCardsUsingNativeGlassForTesting)
        }
        XCTAssertTrue(panel.panelContentViewIsSurfaceForTesting)

        // Switch explicitly to Classic Frosted mode -> hides transparency slider, mounts BorderedVibrancyView directly as panel.contentView
        // AND MUST preserve full non-zero laid-out frame (never collapse to 0x0!)
        vc.setAppearanceModeForTesting(.classicFrosted)
        XCTAssertEqual(onChangeCalls, 0)
        XCTAssertFalse(vc.isTransparencySliderVisibleForTesting, "Classic Frosted mode must hide Liquid Glass transparency slider")
        XCTAssertFalse(panel.isUsingNativeLiquidGlassForTesting, "Classic Frosted mode must switch cleanly to BorderedVibrancyView")
        XCTAssertFalse(vc.areModuleCardsUsingNativeGlassForTesting, "Classic Frosted mode must disable per-card NSGlassEffectView")
        XCTAssertFalse(vc.areModuleCardsUsingSpecularOpticsForTesting, "Classic Frosted mode must hide Liquid Glass specular optics")
        XCTAssertTrue(panel.panelContentViewIsSurfaceForTesting, "BorderedVibrancyView must be mounted directly as panel.contentView so maskImage clips window shadow")
        XCTAssertFalse(vc.isHeaderUsingNativeGlassButtonsForTesting, "Classic Frosted mode must revert buttons to classic style")
        XCTAssertFalse(vc.isQuitButtonUsingNativeGlassForTesting)
        XCTAssertGreaterThanOrEqual(panel.contentContainerFrameForTesting.width, 300, "Classic Frosted contentContainer must never collapse to 0 width")
        XCTAssertGreaterThanOrEqual(panel.contentContainerFrameForTesting.height, 200, "Classic Frosted contentContainer must never collapse to 0 height")
        XCTAssertGreaterThanOrEqual(panel.scrollViewFrameForTesting.width, 300, "Classic Frosted scrollView must preserve full width")
        XCTAssertGreaterThanOrEqual(panel.scrollViewFrameForTesting.height, 200, "Classic Frosted scrollView must preserve full height")
        XCTAssertGreaterThanOrEqual(vc.view.frame.width, 300, "Classic Frosted documentView must remain visible and laid out")
        XCTAssertGreaterThanOrEqual(vc.view.frame.height, 150, "Classic Frosted documentView must remain visible and laid out")
        // Verify Classic Frosted sets standard Aqua/DarkAqua (never VibrantDark) so macOS 27 switches never flash cyan
        let classicAppearanceName = panel.contentContainerAppearanceNameForTesting
        XCTAssertTrue(
            classicAppearanceName == .darkAqua || classicAppearanceName == .aqua,
            "Classic Frosted contentContainer must use standard Aqua/DarkAqua (got \(String(describing: classicAppearanceName)))"
        )
        // Verify exact 0.00pt visible card coordinate parity between Classic Frosted and Liquid Glass
        let classicWidth = vc.preferredPanelWidth
        let classicTopGap = vc.panelTopGap
        let classicInset = vc.transparentShadowInset
        XCTAssertEqual(classicWidth, 316)
        XCTAssertEqual(classicTopGap, 5)
        XCTAssertEqual(classicInset, 0)

        // Switch back to Liquid Glass mode and set transparency to 0.90 -> persists cleanly and preserves full frames
        vc.setAppearanceModeForTesting(.liquidGlass)
        XCTAssertTrue(vc.isTransparencySliderVisibleForTesting)
        vc.setGlassSliderForTesting(0.90)
        XCTAssertEqual(onChangeCalls, 0)
        if expectNativeGlass {
            XCTAssertTrue(panel.isUsingNativeLiquidGlassForTesting)
            XCTAssertTrue(vc.areModuleCardsUsingNativeGlassForTesting)
            XCTAssertTrue(vc.isHeaderUsingNativeGlassButtonsForTesting)
            XCTAssertTrue(vc.isQuitButtonUsingNativeGlassForTesting)
            XCTAssertNil(panel.contentContainerAppearanceNameForTesting, "Liquid Glass mode must leave appearance nil for native adaptive glass")
            XCTAssertEqual(vc.preferredPanelWidth - vc.transparentShadowInset * 2, classicWidth, accuracy: 0.01, "Visible card column width and horizontal origin must have 0.00pt shift")
            XCTAssertEqual(vc.panelTopGap + 16, classicTopGap + 11, accuracy: 0.01, "Visible top edge below menu bar must have 0.00pt shift")
        }
        XCTAssertTrue(panel.panelContentViewIsSurfaceForTesting)
        XCTAssertGreaterThanOrEqual(panel.contentContainerFrameForTesting.width, 300)
        XCTAssertGreaterThanOrEqual(panel.contentContainerFrameForTesting.height, 200)
        XCTAssertGreaterThanOrEqual(panel.scrollViewFrameForTesting.width, 300)
        XCTAssertGreaterThanOrEqual(panel.scrollViewFrameForTesting.height, 200)

        let reloaded = BatteryStore(defaults: defaults)
        XCTAssertEqual(reloaded.appearanceMode, .liquidGlass)
        XCTAssertEqual(reloaded.liquidGlassTransparency, 0.90, accuracy: 0.001)

        // Verify legacy v1.4.0 intensity preference migrates cleanly
        let legacySuite = "test.glass.legacy.\(UUID().uuidString)"
        let legacyDefaults = UserDefaults(suiteName: legacySuite)!
        legacyDefaults.removePersistentDomain(forName: legacySuite)
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        legacyDefaults.set(0.0, forKey: "batterymonitor.liquidGlassIntensity")
        let migratedClassic = BatteryStore(defaults: legacyDefaults)
        XCTAssertEqual(migratedClassic.appearanceMode, .classicFrosted)

        panel.close()
    }

    func testTwoLevelSettingsTransitionsEmitDirectionalNavigationAndPreserveAnchorPoint() {
        let store = makeIsolatedStore()
        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {}
        )
        vc.loadView()
        vc.setPopoverVisible(true)

        var recordedDirections: [PageTransitionDirection] = []
        vc.onPageTransition = { recordedDirections.append($0) }

        vc.showSettings()
        XCTAssertEqual(vc.currentPageTitleForTesting, "设置")
        vc.showAppearanceSettings()
        XCTAssertEqual(vc.currentPageTitleForTesting, "菜单栏与外观")
        vc.navigateBack()
        XCTAssertEqual(vc.currentPageTitleForTesting, "设置")
        vc.showDevicesSettings()
        XCTAssertEqual(vc.currentPageTitleForTesting, "设备管理")
        vc.navigateBack()
        vc.showQuickDropSettings()
        XCTAssertEqual(vc.currentPageTitleForTesting, "隔空快传")
        vc.navigateBack()
        vc.navigateBack()
        XCTAssertEqual(vc.currentPageTitleForTesting, "Peripherals")

        XCTAssertEqual(
            recordedDirections,
            [.forward, .forward, .backward, .forward, .backward, .forward, .backward, .backward]
        )

        // Verify centered scale matrix math keeps visual center pinned even during spring overshoot
        let testView = NSView(frame: NSRect(x: 0, y: 0, width: 120, height: 40))
        testView.wantsLayer = true
        let initialAnchor = testView.layer?.anchorPoint
        for scale in [CGFloat(0.89), CGFloat(1.04)] {
            let t = AppleSpringMotion.centeredScaleTransform(for: testView.bounds, scale: scale)
            let affine = CATransform3DGetAffineTransform(t)
            let center = CGPoint(x: 60, y: 20).applying(affine)
            XCTAssertEqual(center.x, 60, accuracy: 0.001)
            XCTAssertEqual(center.y, 20, accuracy: 0.001)
        }
        AppleSpringMotion.animateSquish(view: testView, scale: 0.92)
        AppleSpringMotion.animateRebound(view: testView, toScale: 1.0)
        AppleSpringMotion.resetScaleImmediately(view: testView)
        XCTAssertEqual(testView.layer?.anchorPoint, initialAnchor, "Spring motion must never mutate AppKit layer anchorPoint")
        XCTAssertNil(testView.layer?.animationKeys(), "Resetting spring scale must leave zero idle animations")

        // Verify Control Center top-anchor bloom pivot math keeps anchor X pinned at top edge
        let bloomPivot = CGPoint(x: 90, y: 40)
        let bloomT = AppleSpringMotion.pivotScaleTranslateTransform(pivot: bloomPivot, scale: 0.85, dy: 0)
        let mappedPivot = bloomPivot.applying(CATransform3DGetAffineTransform(bloomT))
        XCTAssertEqual(mappedPivot.x, bloomPivot.x, accuracy: 0.001)
        XCTAssertEqual(mappedPivot.y, bloomPivot.y, accuracy: 0.001)
    }

    func testWindowVisibilityAnimatesBothSurfacesAndCanReverse() throws {
        for mode in [AppearanceMode.classicFrosted, .liquidGlass] {
            let frame = NSRect(x: 80, y: 100, width: 312, height: 280)
            let panel = NSPanel(contentRect: frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
            panel.isOpaque = false
            panel.backgroundColor = .clear
            let host = PanelSurfaceHost(panel: panel, initialSize: frame.size, initialMode: mode)
            let glass = host.isUsingNativeLiquidGlassForTesting
            let pivot = CGPoint(x: 156, y: 280)
            let start = !glass && !AppleSpringMotion.reduceMotion ? frame.offsetBy(dx: 0, dy: 16) : frame
            panel.setFrame(start, display: true)
            panel.alphaValue = 0
            panel.orderBack(nil)
            defer { panel.orderOut(nil) }
            func sample(_ duration: Double) -> [(alpha: CGFloat, y: CGFloat, scale: CGFloat)] {
                var frames: [(CGFloat, CGFloat, CGFloat)] = []
                let end = CACurrentMediaTime() + duration
                while CACurrentMediaTime() < end {
                    RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.008))
                    frames.append((panel.alphaValue, panel.frame.minY, host.animationRootView.layer?.transform.m11 ?? 1))
                }
                return frames
            }
            host.animateVisibility(opening: true, pivot: pivot, targetFrame: frame)
            let opening = sample(0.32)
            XCTAssertTrue(opening.contains { $0.alpha > 0 && $0.alpha < 1 })
            XCTAssertEqual(panel.alphaValue, 1, accuracy: 0.001)
            XCTAssertEqual(panel.frame.minY, frame.minY, accuracy: 0.5)
            var closed = 0
            host.animateVisibility(opening: false, pivot: pivot) { closed += 1 }
            _ = sample(0.055)
            let interrupted = panel.alphaValue
            host.animateVisibility(opening: true, pivot: pivot, targetFrame: frame)
            XCTAssertEqual(panel.alphaValue, interrupted, accuracy: 0.03)
            _ = sample(0.31)
            XCTAssertEqual(closed, 0)
            host.animateVisibility(opening: false, pivot: pivot) {
                closed += 1
                panel.orderOut(nil)
            }
            let closing = sample(0.27)
            print("Window motion", mode, "opening/closing intermediate samples", opening.filter { $0.alpha > 0 && $0.alpha < 1 }.count, closing.filter { $0.alpha > 0 && $0.alpha < 1 }.count)
            XCTAssertTrue(closing.contains { $0.alpha > 0 && $0.alpha < 1 })
            XCTAssertEqual(closed, 1)
            XCTAssertFalse(panel.isVisible)
            host.resetTransition()
            XCTAssertEqual(panel.alphaValue, 0, "A dismissed panel must not relight its backdrop")
            XCTAssertEqual(host.animationRootView.layer?.transform.m11, 1)
            if !AppleSpringMotion.reduceMotion {
                for frames in [opening, closing] {
                    if glass {
                        XCTAssertTrue(frames.contains { $0.scale > 0.915 && $0.scale < 1 })
                        // AppKit may discard or reset the layer once the window is invisible.
                        for f in frames where f.alpha > 0 {
                            XCTAssertEqual(f.scale, 0.915 + 0.085 * f.alpha, accuracy: 0.001)
                        }
                    } else {
                        XCTAssertTrue(frames.contains { $0.y > 100 && $0.y < 114 })
                    }
                }
            }
        }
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
                initialAppearanceMode: store.appearanceMode,
                initialGlassTransparency: store.liquidGlassTransparency
            )
            weakPanel = panel
            weakVC = vc

            panel.showForTesting()
            // Rapidly navigate across all 5 Control Center pages, flip modes, and sweep transparency
            vc.showSettings()
            vc.showDevicesSettings()
            vc.navigateBack()
            vc.showAppearanceSettings()
            for (mode, val) in [
                (AppearanceMode.classicFrosted, 0.0),
                (.liquidGlass, 0.25),
                (.liquidGlass, 0.50),
                (.liquidGlass, 1.0),
                (.classicFrosted, 0.75),
                (.liquidGlass, 0.85),
            ] {
                panel.setAppearance(mode: mode, transparency: val)
            }
            vc.navigateBack()
            vc.showQuickDropSettings()
            vc.navigateBack()
            vc.navigateBack()
            panel.close()
        }

        XCTAssertNil(weakVC, "PopoverContentViewController must deallocate cleanly after Liquid Glass sweeps")
        XCTAssertNil(weakPanel, "FloatingPanelController (and LiquidGlassSurfaceView) must deallocate with zero retain cycles")
    }

    func testTransparentGapGlobalClickBackdropClickAndResignAutoDismissWithAnchorExemption() {
        let store = makeIsolatedStore()
        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {}
        )
        let panel = FloatingPanelController(contentViewController: vc)

        // 1. Clicking a point INSIDE panel.frame that passed through alpha==0 to another app MUST close panel
        panel.showForTesting()
        let frame = panel.panelFrameForTesting
        let insideGapPoint = NSPoint(x: frame.midX, y: frame.midY)
        XCTAssertTrue(
            panel.handleGlobalClickForTesting(at: insideGapPoint, anchorFrame: nil),
            "Global click passed through transparent gap inside panel.frame must dismiss panel to prevent subdued non-glass cards"
        )
        XCTAssertFalse(panel.isShown)

        // 2. Clicking anchorButton itself must NOT close via global monitor (toggle handles it)
        panel.showForTesting()
        let anchorRect = NSRect(x: 900, y: 880, width: 60, height: 24)
        XCTAssertFalse(panel.handleGlobalClickForTesting(at: NSPoint(x: 920, y: 890), anchorFrame: anchorRect))
        XCTAssertTrue(panel.isShown)

        // 3. Resign while pressing mouse down on anchorButton must be exempted (prevents StatusItem mouseUp double-toggle!)
        panel.handleResignEventForTesting(mouseInAnchor: true, mousePressed: true)
        XCTAssertTrue(panel.isShown, "Resign on anchorButton mouseDown must not close before mouseUp toggle")

        // 4. Resign anywhere else (transparent gap click, Cmd-Tab, other app) must close immediately
        panel.handleResignEventForTesting(mouseInAnchor: false, mousePressed: false)
        XCTAssertFalse(panel.isShown, "App/window resign must dismiss panel cleanly instead of leaving flat gray subdued glass")

        // 5. Shadow-halo backdrop click inside our window must close cleanly
        panel.showForTesting()
        panel.triggerBackdropClickForTesting()
        XCTAssertFalse(panel.isShown, "Clicking transparent shadow halo or inter-card air gap must close panel")
    }

    func testControlCenterGlassOpticsNonLinearTintSpecularGainAndIncreaseContrastFloor() {
        XCTAssertEqual(ControlCenterGlassStyle.tintAlpha(transparency: BatteryStore.defaultGlassTransparency, increaseContrast: false), 0.30, accuracy: 0.001)
        XCTAssertEqual(ControlCenterGlassStyle.tintAlpha(transparency: 1, increaseContrast: false), 0.065, accuracy: 0.001)
        XCTAssertEqual(ControlCenterGlassStyle.specularGain(transparency: 1.0), 0.78, accuracy: 0.001)

        XCTAssertEqual(ControlCenterGlassStyle.tintAlpha(transparency: 0.75, increaseContrast: false), 0.1875, accuracy: 0.001)
        XCTAssertEqual(ControlCenterGlassStyle.specularGain(transparency: 0.75), 0.76, accuracy: 0.001)

        // 0% transparency -> high-legibility smoked glass while keeping delicate satin rim (0.70)
        XCTAssertEqual(ControlCenterGlassStyle.tintAlpha(transparency: 0.0, increaseContrast: false), 0.495, accuracy: 0.001)
        XCTAssertEqual(ControlCenterGlassStyle.specularGain(transparency: 0.0), 0.70, accuracy: 0.001)

        // Increase Contrast accessibility enforces veil floor even at 100% slider
        XCTAssertGreaterThanOrEqual(ControlCenterGlassStyle.tintAlpha(transparency: 1, increaseContrast: true), 0.50)
    }

    func testBlurSliderDoesNotTintOrTriggerPolling() throws {
        try XCTSkipUnless(LiquidGlassSurfaceView.supportsNativeLiquidGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        let suite = "test.neutral.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = BatteryStore(defaults: defaults)
        let vc = PopoverContentViewController(store: store, onRefresh: { XCTFail("Unexpected poll") },
            onToggleLoginItem: { _ in false }, loginItemStatus: { (false, nil) }, onQuit: {})
        let panel = FloatingPanelController(contentViewController: vc)
        panel.showForTesting()
        defer { panel.close() }
        vc.showAppearanceSettings(animated: false)
        store.onChange = { XCTFail("Changing blur must not rebuild devices") }
        store.onAppearanceChange = { _, _ in XCTFail("Changing blur must not change glass tint") }
        func sliders(_ view: NSView) -> [NSSlider] {
            if let slider = view as? NSSlider { return [slider] }
            return view.subviews.flatMap(sliders)
        }
        let backdrop = try XCTUnwrap(panel.transparentHostViewForTesting.subviews.first?.subviews.first as? ControlCenterBackdrop)
        store.onBackdropBlurChange = { [weak panel] in panel?.setBackdropBlur($0) }
        XCTAssertEqual(BatteryStore(defaults: defaults).backdropBlur, 0.7)
        let controls = sliders(vc.view)
        XCTAssertEqual(controls.count, 2)
        let blur = try XCTUnwrap(controls.first { $0.accessibilityLabel() == "背景模糊" })
        XCTAssertEqual(blur.doubleValue, 0.7, accuracy: 0.001)
        blur.doubleValue = 0
        XCTAssertTrue(blur.sendAction(blur.action, to: blur.target))
        XCTAssertEqual(store.liquidGlassTransparency, 0.5, accuracy: 0.001)
        XCTAssertTrue(vc.areModuleCardsUsingNativeGlassForTesting)
        XCTAssertTrue(backdrop.isHidden)
        XCTAssertEqual(BatteryStore(defaults: defaults).backdropBlur, 0)
        blur.doubleValue = 0.82
        XCTAssertTrue(blur.sendAction(blur.action, to: blur.target))
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.08))
        XCTAssertFalse(backdrop.isHidden)
        let parts = backdrop.layer?.sublayers?.flatMap { $0.sublayers ?? [] } ?? []
        let output = try XCTUnwrap(parts.first { $0.filters?.isEmpty == false })
        func radius() throws -> Double {
            let filter = try XCTUnwrap((output.filters as? [NSObject])?.first)
            XCTAssertEqual(filter.value(forKey: "type") as? String, "gaussianBlur")
            return try XCTUnwrap(filter.value(forKey: "inputRadius") as? NSNumber).doubleValue
        }
        let strongRadius = try radius()
        var previous = 0.0
        for step in [1, 4, 10, 25, 50, 70, 100] {
            store.backdropBlur = Double(step) / 100
            let current = try radius()
            XCTAssertGreaterThan(current, previous)
            if step == 4 { XCTAssertLessThan(current, 0.5) }
            if step == 70 { XCTAssertTrue((1.8...2.5).contains(current)) }
            XCTAssertEqual(output.opacity, 1)
            previous = current
        }
        store.backdropBlur = 0.82
        store.onAppearanceChange = nil
        vc.setGlassSliderForTesting(0.36)
        let reloaded = BatteryStore(defaults: defaults)
        XCTAssertEqual(reloaded.backdropBlur, 0.82, accuracy: 0.001)
        XCTAssertEqual(reloaded.liquidGlassTransparency, 0.36, accuracy: 0.001)
        XCTAssertEqual(try radius(), strongRadius, accuracy: 0.001)
        store.backdropBlur = 2
        XCTAssertEqual(store.backdropBlur, 1)
        store.backdropBlur = -1
        XCTAssertEqual(store.backdropBlur, 0)
    }

    func testNeutralBackdropStopsBeforeGlassExit() throws {
        try XCTSkipUnless(LiquidGlassSurfaceView.supportsNativeLiquidGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        XCTAssertLessThanOrEqual(ControlCenterBackdrop.gutter, 26)
        let panel = NSPanel(contentRect: NSRect(x: 80, y: 80, width: 344, height: 300), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        let surface = PanelSurfaceHost(panel: panel, initialSize: panel.frame.size)
        let backdrop = try XCTUnwrap(surface.animationRootView.subviews.first as? ControlCenterBackdrop)
        panel.orderBack(nil)
        defer { panel.orderOut(nil) }
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            panel.appearance = NSAppearance(named: appearance)
            panel.contentView?.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.06))
            let layers = backdrop.layer?.sublayers?.flatMap { $0.sublayers ?? [] } ?? []
            XCTAssertFalse(backdrop.isHidden)
            XCTAssertTrue(layers.contains { $0.filters?.isEmpty == false && !$0.isHidden && $0.opacity > 0 })
            XCTAssertFalse(layers.contains { !$0.isHidden && $0.opacity > 0 && ($0.backgroundColor?.alpha ?? 0) > 0.01 }, "Visible solid fill over blur")
        }
        let pivot = CGPoint(x: 172, y: 300)
        // At ~70 ms into a 175 ms close only one 60 Hz frame remains before halfway.
        panel.alphaValue = 0.63
        surface.animateVisibility(opening: false, pivot: pivot)
        XCTAssertTrue(backdrop.isHidden, "Stop one frame ahead of the midpoint")
        surface.animateVisibility(opening: true, pivot: pivot, targetFrame: panel.frame)
        XCTAssertTrue(backdrop.isHidden, "Reverse from the same material mix")
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
        for reverse in [true, false] {
            surface.animateVisibility(opening: false, pivot: pivot)
            let limit = CACurrentMediaTime() + 0.25
            while panel.alphaValue > 0.48 && CACurrentMediaTime() < limit {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.006))
            }
            XCTAssertGreaterThan(panel.alphaValue, 0)
            XCTAssertTrue(backdrop.isHidden, "No remaining backdrop in the second half of close")
            if reverse {
                surface.animateVisibility(opening: true, pivot: pivot, targetFrame: panel.frame)
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.3))
                XCTAssertFalse(backdrop.isHidden)
            }
        }
    }

    func testGlassGutterFitsAtEitherScreenEdge() {
        for screenX in [-1440.0, 0.0, 1920.0] {
            let screen = NSRect(x: screenX, y: 0, width: 1440, height: 900)
            for center in [screen.minX + 4, screen.midX, screen.maxX - 4] {
                let width = PopoverContentViewController.cardColumnWidth + 2 * ControlCenterBackdrop.gutter
                let x = ControlCenterBackdrop.originX(center: center, width: width, in: screen)
                XCTAssertGreaterThanOrEqual(x, screen.minX)
                XCTAssertLessThanOrEqual(x + width, screen.maxX)
            }
        }
    }

    func testLiquidGlassGapMaskAndForegroundInLightAppearance() throws {
        try XCTSkipUnless(LiquidGlassSurfaceView.supportsNativeLiquidGlass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 404, height: 450), styleMask: .borderless, backing: .buffered, defer: false)
        let surface = PanelSurfaceHost(panel: panel, initialSize: panel.frame.size)
        let host = surface.animationRootView
        host.appearance = NSAppearance(named: .aqua)
        let backdrop = try XCTUnwrap(host.subviews.first as? ControlCenterBackdrop)
        XCTAssertTrue(surface.contentContainer.superview === backdrop.superview)
        for (scale, compact) in [(1,false), (2,false), (1,true), (2,true)] {
            let quickDrop = ControlCenterBackdrop(frame: .zero, compact: true)
            let source = try XCTUnwrap(compact ? quickDrop.maskImage : backdrop.maskImage)
            let size = compact ? NSSize(width: 208, height: 186) : NSSize(width: 344, height: 450)
            panel.setContentSize(size)
            panel.contentView?.layoutSubtreeIfNeeded()
            XCTAssertEqual(backdrop.frame.size, size)
            let mask = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
                pixelsHigh: Int(size.height) * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 32))
            mask.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: mask))
            source.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            let w = mask.pixelsWide, h = mask.pixelsHigh
            for side in 0..<4 {
                var samples: [CGFloat] = []
                for d in 0..<(28 * scale) {
                    let (x,y) = [(d,h/2), (w-1-d,h/2), (w/2,d), (w/2,h-1-d)][side]
                    samples.append(try XCTUnwrap(mask.colorAt(x:x, y:y)).alphaComponent)
                }
                XCTAssertTrue(samples.prefix(6 * scale).allSatisfy { $0 <= 0.004 })
                let top = side == 2
                let limit: CGFloat = top && compact ? 0.75 : 0.17
                XCTAssertTrue(zip(samples, samples.dropFirst()).allSatisfy { $1 >= $0 && $1 - $0 < limit })
                let full = top ? (compact ? 8 : 16) : 26
                XCTAssertGreaterThan(samples[full * scale], 0.98)
            }
        }
        let tile = AdaptiveGlassModuleView(cornerRadius: 34)
        host.addSubview(tile)
        let gauge = CircularGaugeView()
        tile.bodyContainer.addSubview(gauge)
        let glass = try XCTUnwrap(tile.subviews.first { NSStringFromClass(type(of: $0)).contains("NSGlassEffectView") })
        XCTAssertNil(glass.appearance, "Native glass should inherit the panel appearance")
        XCTAssertEqual(gauge.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .darkAqua)
        tile.setAppearance(mode: .classicFrosted, transparency: 0.75)
        XCTAssertEqual(gauge.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]), .aqua)
    }

    func testTransparentHostHitTestsCardsVsAirGapsAndClassicVibrancyTracksLiveDarkLightSwitch() {
        let store = makeIsolatedStore()
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 72))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: Date()
        )
        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {}
        )
        let panel = FloatingPanelController(
            contentViewController: vc,
            initialAppearanceMode: .liquidGlass,
            initialGlassTransparency: 0.75
        )
        panel.showForTesting()

        let expectNativeGlass = LiquidGlassSurfaceView.supportsNativeLiquidGlass
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if expectNativeGlass {
            let host = panel.transparentHostViewForTesting
            host.layoutSubtreeIfNeeded()
            // Outer transparent shadow gutter corner (2, 2) must NOT register as a card/control
            XCTAssertFalse(
                host.isPointOnCardOrControl(NSPoint(x: 2, y: 2)),
                "Outer transparent shadow gutter must register as backdrop click to dismiss panel"
            )
            // Center of panel hits a visible module card -> MUST stay open
            XCTAssertTrue(
                host.isPointOnCardOrControl(NSPoint(x: host.bounds.midX, y: host.bounds.midY)),
                "Clicking inside a visible glass card must NOT dismiss panel"
            )
            // Specular optics layers must sync window backing scale (2.0 on Retina Macs, 1.0 on headless VMs)
            let expectedScale = host.window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
            XCTAssertEqual(vc.moduleOpticsContentsScaleForTesting, expectedScale, accuracy: 0.01)
        }

        // Switch to Classic Frosted and verify live Aqua <-> DarkAqua changes propagate via BorderedVibrancyView
        panel.setAppearance(mode: .classicFrosted, transparency: 0.75)
        let vibrancy = panel.classicVibrancyViewForTesting
        vibrancy.appearance = NSAppearance(named: .aqua)
        vibrancy.viewDidChangeEffectiveAppearance()
        XCTAssertEqual(
            panel.contentContainerAppearanceNameForTesting,
            .aqua,
            "Classic Frosted contentContainer must track live Light Mode switches via root BorderedVibrancyView"
        )
        vibrancy.appearance = NSAppearance(named: .darkAqua)
        vibrancy.viewDidChangeEffectiveAppearance()
        XCTAssertEqual(
            panel.contentContainerAppearanceNameForTesting,
            .darkAqua,
            "Classic Frosted contentContainer must track live Dark Mode switches via root BorderedVibrancyView"
        )

        panel.close()
    }
}
