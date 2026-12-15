import AppKit
import XCTest
@testable import BatteryCore
@testable import BatteryUI

final class QuickDropTests: XCTestCase {
    private func makeIsolatedStore() -> BatteryStore {
        let suite = "test.quickdrop.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return BatteryStore(defaults: defaults)
    }

    // MARK: - Task 1: Core Models, Zero-Copy Validator & Store Preferences

    func testShareTargetIdentifiersMatchMacOSSharingExtensions() {
        XCTAssertEqual(ShareTargetID.allCases, [.airDrop, .xiaomiHyperConnect, .harmonyInterconnect])
        XCTAssertEqual(ShareTargetID.airDrop.serviceIdentifier, "com.apple.share.AirDrop.send")
        XCTAssertEqual(ShareTargetID.xiaomiHyperConnect.serviceIdentifier, "com.xiaomi.hyperConnect.ShareExtension")
        XCTAssertEqual(ShareTargetID.harmonyInterconnect.serviceIdentifier, "com.HarmonyOSInterconnection.app.MacShare")
        XCTAssertNil(ShareTargetID.airDrop.appBundleIdentifier)
        XCTAssertEqual(ShareTargetID.xiaomiHyperConnect.appBundleIdentifier, "com.xiaomi.hyperConnect")
        XCTAssertEqual(ShareTargetID.harmonyInterconnect.appBundleIdentifier, "com.HarmonyOSInterconnection.app")
    }

    func testZeroCopyValidatorFiltersNonFileURLsDeduplicatesAndAcceptsDirectories() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quickdrop-test-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileA = tempDir.appendingPathComponent("report.pdf")
        FileManager.default.createFile(atPath: fileA.path, contents: Data("abc".utf8))
        let subDir = tempDir.appendingPathComponent("Folder", isDirectory: true)
        try? FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        let missing = tempDir.appendingPathComponent("does-not-exist.txt")
        let webURL = URL(string: "https://apple.com")!
        let duplicateFileA = URL(fileURLWithPath: tempDir.path + "/./report.pdf")

        let validated = QuickDropFileValidator.sanitizeFileURLs([
            webURL,
            fileA,
            duplicateFileA,
            missing,
            subDir,
        ])

        XCTAssertEqual(validated.count, 2)
        XCTAssertEqual(validated[0].path, fileA.standardizedFileURL.path)
        XCTAssertEqual(validated[1].path, subDir.standardizedFileURL.path)
        XCTAssertEqual(QuickDropFileValidator.summaryTitle(for: [fileA]), "report.pdf")
        XCTAssertEqual(QuickDropFileValidator.summaryTitle(for: validated), "2 个项目")
        XCTAssertEqual(QuickDropFileValidator.summaryTitle(for: []), "")
    }

    func testStorePersistsQuickDropMasterAndPerTargetPreferences() {
        let suite = "test.quickdrop.persist.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults)
        XCTAssertTrue(store.quickDropEnabled)
        XCTAssertEqual(store.enabledShareTargets, Set(ShareTargetID.allCases))

        var changeCount = 0
        store.onChange = { changeCount += 1 }

        store.setShareTargetEnabled(false, for: .harmonyInterconnect)
        XCTAssertFalse(store.isShareTargetEnabled(.harmonyInterconnect))
        XCTAssertTrue(store.isShareTargetEnabled(.airDrop))
        XCTAssertTrue(store.isShareTargetEnabled(.xiaomiHyperConnect))
        XCTAssertEqual(changeCount, 1)

        // Setting the same value again must not emit duplicate onChange callbacks
        store.setShareTargetEnabled(false, for: .harmonyInterconnect)
        XCTAssertEqual(changeCount, 1)

        store.quickDropEnabled = false
        XCTAssertFalse(store.quickDropEnabled)
        XCTAssertEqual(changeCount, 2)

        // Reload from same UserDefaults suite and verify persistence
        let reloaded = BatteryStore(defaults: defaults)
        XCTAssertFalse(reloaded.quickDropEnabled)
        XCTAssertFalse(reloaded.isShareTargetEnabled(.harmonyInterconnect))
        XCTAssertTrue(reloaded.isShareTargetEnabled(.airDrop))
        XCTAssertTrue(reloaded.isShareTargetEnabled(.xiaomiHyperConnect))
    }

    // MARK: - Task 2: Zero-Leak FileShareDispatcher

    func testDispatcherDetectsReadyDisabledAndMissingTargetAvailability() {
        let syntheticAirDropService = NSSharingService(
            title: "AirDrop",
            image: NSImage(size: NSSize(width: 16, height: 16)),
            alternateImage: nil
        ) {}
        let dispatcher = SystemFileShareDispatcher(
            serviceLookup: { identifier in
                identifier == ShareTargetID.airDrop.serviceIdentifier
                    ? syntheticAirDropService
                    : nil
            },
            appURLLookup: { bundleID in
                if bundleID == ShareTargetID.xiaomiHyperConnect.appBundleIdentifier {
                    return URL(fileURLWithPath: "/Applications/小米互联服务.app")
                }
                return nil
            }
        )

        XCTAssertEqual(dispatcher.availability(for: .airDrop), .ready)
        XCTAssertEqual(dispatcher.availability(for: .xiaomiHyperConnect), .extensionDisabled)
        XCTAssertEqual(dispatcher.availability(for: .harmonyInterconnect), .notInstalled)
    }

    func testDispatcherDownsamplesIconsTo32PtAndDeallocatesCleanly() {
        weak var weakDispatcher: SystemFileShareDispatcher?
        weak var weakWindow: NSWindow?

        autoreleasepool {
            let dispatcher = SystemFileShareDispatcher()
            weakDispatcher = dispatcher

            let icon = dispatcher.cachedIcon(for: .airDrop)
            XCTAssertEqual(icon.size, NSSize(width: 32, height: 32))
            XCTAssertLessThanOrEqual(icon.representations.count, 1, "Cached icon must be a single compact 32pt bitmap, never raw multi-rep .icns")

            // Repeat calls return the exact same cached instance (no repeated allocations)
            let second = dispatcher.cachedIcon(for: .airDrop)
            XCTAssertTrue(icon === second)

            // Reject invalid non-file URLs without dispatching
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                styleMask: [.borderless],
                backing: .buffered,
                defer: false
            )
            window.isReleasedWhenClosed = false
            weakWindow = window

            let ok = dispatcher.perform(
                target: .airDrop,
                with: [URL(string: "https://example.com")!],
                sourceWindow: window
            )
            XCTAssertFalse(ok)
        }

        XCTAssertNil(weakDispatcher, "SystemFileShareDispatcher must deallocate with zero retain cycles")
        XCTAssertNil(weakWindow, "Dispatcher must never strongly retain sourceWindow")
    }

    // MARK: - Task 3: Menu Bar Morph View (Battery <-> Paperplane)

    func testStatusItemMorphViewLocksWidthAnimatesWaitingAndTearsDownCleanly() {
        let view = StatusItemMorphView(frame: NSRect(x: 0, y: 0, width: 92, height: 22))
        var lockedWidths: [CGFloat] = []
        var restoreCount = 0
        view.onLockWidth = { lockedWidths.append($0) }
        view.onDidFinishRestoreToBattery = { restoreCount += 1 }

        let batteryImg = MenuBarRenderer.renderImage(devices: [], layout: .ringWithIconAndPercent)

        XCTAssertEqual(view.modeForTesting, .idle)
        XCTAssertFalse(view.isWaitingAnimationActiveForTesting)
        XCTAssertFalse(view.hasAnyActiveLayerAnimationsForTesting)
        XCTAssertTrue(view.paperplaneImageIsTemplateForTesting, "Paperplane icon must be template for crisp dark/light menu bar tinting")
        XCTAssertTrue(view.rippleImageIsTemplateForTesting, "Ripple halo must be template for crisp dark/light menu bar tinting")
        XCTAssertEqual(view.floatingDotCountForTesting, 3, "Waiting state must include 3 crisp floating ellipsis dots")
        XCTAssertTrue(view.floatingDotsAreTemplateForTesting, "Floating ellipsis dots must be template images for crisp dark/light tinting")

        // Enter Quick Drop morph
        view.enterQuickDropMode(batteryImage: batteryImg)
        XCTAssertEqual(view.modeForTesting, .quickDrop)
        XCTAssertEqual(lockedWidths, [92], "Status bar width must lock to current width during morph so neighboring icons never jump")
        XCTAssertTrue(view.isWaitingAnimationActiveForTesting, "Continuous waiting animation must run while active")
        XCTAssertTrue(view.areFloatingDotsAnimatingWithStaggerForTesting, "All 3 floating dots must animate with staggered wave timing")

        // Exit via takeoff & wait for smooth transition completion
        let exp = expectation(description: "takeoff morph completes and restores battery")
        view.onDidFinishRestoreToBattery = {
            restoreCount += 1
            exp.fulfill()
        }
        view.exitQuickDropMode(style: .takeoff, latestBatteryImage: batteryImg)
        wait(for: [exp], timeout: 1.5)

        XCTAssertEqual(restoreCount, 1)
        XCTAssertEqual(view.modeForTesting, .idle)
        XCTAssertFalse(view.isWaitingAnimationActiveForTesting)
        XCTAssertFalse(view.areFloatingDotsAnimatingWithStaggerForTesting)
        XCTAssertFalse(view.hasAnyActiveLayerAnimationsForTesting, "Zero Core Animation layers may remain active when idle (0% idle GPU)")
    }

    func testStatusItemMorphViewEnforcesMinimumWidthForPaperplaneAndDots() {
        let narrowView = StatusItemMorphView(frame: NSRect(x: 0, y: 0, width: 24, height: 22))
        var lockedWidth: CGFloat = 0
        narrowView.onLockWidth = { lockedWidth = $0 }

        narrowView.enterQuickDropMode(batteryImage: nil, isPlaceholderPaperplane: true)
        XCTAssertGreaterThanOrEqual(lockedWidth, 50, "Narrow slots must reserve enough width for paperplane + 3 floating dots")
        narrowView.forceResetToIdle()
    }

    func testStatusItemMorphViewTransitionsFromStaticPaperplaneWithoutGhostDoublePlane() {
        let view = StatusItemMorphView(frame: NSRect(x: 0, y: 0, width: 24, height: 22))
        let staticPlane = MenuBarRenderer.renderImage(devices: [], layout: .ringWithIconAndPercent)

        // Enter from static paperplane: batterySnapshotView must remain hidden/unanimated (no ghost double plane)
        view.enterQuickDropMode(batteryImage: staticPlane, isPlaceholderPaperplane: true)
        XCTAssertEqual(view.modeForTesting, .quickDrop)
        XCTAssertFalse(view.isBatterySnapshotAnimatingForTesting, "Entering from static paperplane must not crossfade a second ghost paperplane")
        XCTAssertTrue(view.isWaitingAnimationActiveForTesting)
        XCTAssertTrue(view.areFloatingDotsAnimatingWithStaggerForTesting)

        // Cancel back to static paperplane: single paperplane glides cleanly back to center (no batterySnapshot ghost)
        let cancelExp = expectation(description: "cancel from static paperplane completes cleanly")
        view.onDidFinishRestoreToBattery = { cancelExp.fulfill() }
        view.exitQuickDropMode(style: .cancel, latestBatteryImage: staticPlane, restoringToPlaceholderPaperplane: true)
        XCTAssertFalse(view.isBatterySnapshotAnimatingForTesting, "Canceling back to static paperplane must slide the single plane back without ghost fade")
        wait(for: [cancelExp], timeout: 1.5)
        XCTAssertEqual(view.modeForTesting, .idle)
        XCTAssertFalse(view.hasAnyActiveLayerAnimationsForTesting)

        // Takeoff and restore back to static paperplane
        view.enterQuickDropMode(batteryImage: staticPlane, isPlaceholderPaperplane: true)
        let takeoffExp = expectation(description: "takeoff and restore to static paperplane completes cleanly")
        view.onDidFinishRestoreToBattery = { takeoffExp.fulfill() }
        view.exitQuickDropMode(style: .takeoff, latestBatteryImage: staticPlane, restoringToPlaceholderPaperplane: true)
        wait(for: [takeoffExp], timeout: 1.5)
        XCTAssertEqual(view.modeForTesting, .idle)
        XCTAssertFalse(view.hasAnyActiveLayerAnimationsForTesting)
    }

    func testStatusItemMorphViewRapidReentryCancelsStaleExitAndDeallocatesCleanly() {
        weak var weakView: StatusItemMorphView?

        autoreleasepool {
            let view = StatusItemMorphView(frame: NSRect(x: 0, y: 0, width: 80, height: 22))
            weakView = view
            let batteryImg = MenuBarRenderer.renderImage(devices: [], layout: .ringWithIconAndPercent)

            var restoreCount = 0
            view.onDidFinishRestoreToBattery = { restoreCount += 1 }

            view.enterQuickDropMode(batteryImage: batteryImg)
            view.exitQuickDropMode(style: .cancel, latestBatteryImage: batteryImg)
            // Rapidly re-enter before the 0.2s exit animation completes
            view.enterQuickDropMode(batteryImage: batteryImg)

            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))

            XCTAssertEqual(view.modeForTesting, .quickDrop, "Stale exit completion must not cancel an active re-entered morph")
            XCTAssertEqual(restoreCount, 0)
            XCTAssertTrue(view.isWaitingAnimationActiveForTesting)

            // Synchronous reset tears down immediately
            view.forceResetToIdle()
            XCTAssertEqual(view.modeForTesting, .idle)
            XCTAssertFalse(view.hasAnyActiveLayerAnimationsForTesting)
        }

        XCTAssertNil(weakView, "StatusItemMorphView must deallocate with zero retain cycles")
    }

    // MARK: - Task 4: Frosted Drop Panel & Unified Session Coordinator

    private final class MockShareDispatcher: ShareServiceDispatching {
        var availabilities: [ShareTargetID: ShareTargetAvailability] = [
            .airDrop: .ready,
            .xiaomiHyperConnect: .ready,
            .harmonyInterconnect: .ready,
        ]
        var dispatched: [(ShareTargetID, [URL])] = []
        var openedSettingsCount = 0

        func availability(for target: ShareTargetID) -> ShareTargetAvailability {
            availabilities[target] ?? .notInstalled
        }

        func canPerform(target: ShareTargetID, with items: [URL]) -> Bool {
            availabilities[target] == .ready && !QuickDropFileValidator.sanitizeFileURLs(items).isEmpty
        }

        func perform(target: ShareTargetID, with items: [URL], sourceWindow: NSWindow?) -> Bool {
            let valid = QuickDropFileValidator.sanitizeFileURLs(items)
            guard availabilities[target] == .ready, !valid.isEmpty else { return false }
            dispatched.append((target, valid))
            return true
        }

        func cachedIcon(for target: ShareTargetID) -> NSImage {
            NSImage(size: NSSize(width: 32, height: 32))
        }

        func openSharingExtensionSettings() {
            openedSettingsCount += 1
        }
    }

    private func makeTempFile(named name: String) -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quickdrop-panel-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent(name)
        FileManager.default.createFile(atPath: file.path, contents: Data("test".utf8))
        return file
    }

    func testDropPanelWaitingSessionDispatchesZeroCopyClearsPendingURLsAndTriggersTakeoff() {
        let store = makeIsolatedStore()
        let dispatcher = MockShareDispatcher()
        let controller = DropPanelController(store: store, dispatcher: dispatcher)
        let file = makeTempFile(named: "demo.png")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        var events: [(QuickDropSessionState, StatusItemMorphView.ExitStyle?)] = []
        controller.onSessionStateChanged = { state, style in
            events.append((state, style))
        }

        XCTAssertTrue(controller.presentWaitingSession(with: [file], relativeTo: nil))
        XCTAssertTrue(controller.isShown)
        XCTAssertEqual(controller.stateForTesting, .awaitingSelection)
        XCTAssertEqual(controller.pendingFileURLsForTesting, [file.standardizedFileURL])
        XCTAssertEqual(controller.visibleTargetIDsForTesting, [.airDrop, .xiaomiHyperConnect, .harmonyInterconnect])
        XCTAssertNotNil(controller.vibrancyMaskImageForTesting, "DropPanel must use 9-slice rounded vibrancy mask")

        // Select shortcut key '2' -> Xiaomi HyperConnect
        XCTAssertTrue(controller.handleShortcutKeyForTesting("2"))
        XCTAssertEqual(dispatcher.dispatched.count, 1)
        XCTAssertEqual(dispatcher.dispatched[0].0, .xiaomiHyperConnect)
        XCTAssertEqual(dispatcher.dispatched[0].1, [file.standardizedFileURL])
        XCTAssertFalse(controller.isShown)
        XCTAssertEqual(controller.stateForTesting, .idle)
        XCTAssertTrue(controller.pendingFileURLsForTesting.isEmpty, "Pending URLs must be cleared immediately after dispatch")
        XCTAssertEqual(events.last?.1, .takeoff)
    }

    func testDropPanelRespectsTargetPreferencesHandlesDisabledExtensionAndCancelsGraceOnPanelEntry() {
        let store = makeIsolatedStore()
        store.setShareTargetEnabled(false, for: .xiaomiHyperConnect)
        let dispatcher = MockShareDispatcher()
        dispatcher.availabilities[.harmonyInterconnect] = .extensionDisabled

        let controller = DropPanelController(store: store, dispatcher: dispatcher)
        let file = makeTempFile(named: "notes.txt")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        // Hover drag enters status item -> panel shows AirDrop + HarmonyOS (Xiaomi hidden by settings)
        XCTAssertTrue(controller.beginHoverDrag(urls: [file], relativeTo: nil))
        XCTAssertEqual(controller.stateForTesting, .hoveringDrag)
        XCTAssertEqual(controller.visibleTargetIDsForTesting, [.airDrop, .harmonyInterconnect])

        // Cursor exits status item into drop panel -> grace dismiss must be cancelled
        controller.handleStatusItemDragExited()
        controller.handlePanelDragEnteredForTesting()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
        XCTAssertTrue(controller.isShown, "Entering drop panel must cancel status-item leave grace dismissal")

        // Selecting disabled HarmonyOS target opens System Settings instead of crashing
        XCTAssertTrue(controller.presentWaitingSession(with: [file], relativeTo: nil))
        XCTAssertFalse(controller.selectTarget(.harmonyInterconnect))
        XCTAssertEqual(dispatcher.openedSettingsCount, 1)
        XCTAssertFalse(controller.isShown)
        XCTAssertTrue(controller.pendingFileURLsForTesting.isEmpty)
    }

    func testDropPanelDeallocatesCleanlyAfterRepeatedOpenDropCancelCycles() {
        weak var weakController: DropPanelController?
        let file = makeTempFile(named: "leak-check.bin")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        autoreleasepool {
            let store = makeIsolatedStore()
            let dispatcher = MockShareDispatcher()
            let controller = DropPanelController(store: store, dispatcher: dispatcher)
            weakController = controller

            for _ in 0..<5 {
                _ = controller.beginHoverDrag(urls: [file], relativeTo: nil)
                controller.cancelSession()
                _ = controller.presentWaitingSession(with: [file], relativeTo: nil)
                _ = controller.selectTarget(.airDrop)
            }
            controller.close()
        }

        XCTAssertNil(weakController, "DropPanelController must deallocate with zero retain cycles after repeated sessions")
    }

    // MARK: - Task 5: Dashboard Quick Drop Entry & Settings Integration

    private func collectVisibleLabels(in view: NSView) -> [String] {
        guard !view.isHidden else { return [] }
        var texts: [String] = []
        if let tf = view as? NSTextField, !tf.stringValue.isEmpty {
            texts.append(tf.stringValue)
        }
        if let btn = view as? NSButton, !btn.title.isEmpty {
            texts.append(btn.title)
        }
        for child in view.subviews {
            texts.append(contentsOf: collectVisibleLabels(in: child))
        }
        return texts
    }

    func testDashboardShowsQuickDropEntryAtBottomInvokesFilePickerAndHidesWhenDisabled() {
        let store = makeIsolatedStore()
        let dispatcher = MockShareDispatcher()
        var pickFilesCount = 0

        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {},
            onPickFilesForQuickDrop: { pickFilesCount += 1 },
            shareTargetAvailability: { dispatcher.availability(for: $0) },
            onOpenSharingSettings: { dispatcher.openSharingExtensionSettings() }
        )
        vc.loadView()
        vc.reloadData()

        let dashboardTexts = collectVisibleLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(dashboardTexts.contains("隔空快传"), "Dashboard must show 隔空快传 entry at bottom, got: \(dashboardTexts)")
        XCTAssertTrue(dashboardTexts.contains("选择文件"), "Dashboard Quick Drop entry should show 选择文件 hint, got: \(dashboardTexts)")

        // Trigger the Dashboard Quick Drop action
        vc.triggerQuickDropPickerForTesting()
        XCTAssertEqual(pickFilesCount, 1)

        // When Quick Drop is disabled in store, Dashboard entry hides cleanly
        store.quickDropEnabled = false
        vc.reloadData()
        let hiddenTexts = collectVisibleLabels(in: vc.view).joined(separator: " | ")
        XCTAssertFalse(hiddenTexts.contains("隔空快传"), "Dashboard Quick Drop row should hide when quickDropEnabled is false")
    }

    func testSettingsShowsQuickDropTogglesAndAvailabilityForAllThreeTargets() {
        let store = makeIsolatedStore()
        let dispatcher = MockShareDispatcher()
        dispatcher.availabilities[.harmonyInterconnect] = .extensionDisabled

        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {},
            onPickFilesForQuickDrop: {},
            shareTargetAvailability: { dispatcher.availability(for: $0) },
            onOpenSharingSettings: { dispatcher.openSharingExtensionSettings() }
        )
        vc.loadView()
        vc.showSettings()
        vc.reloadData()

        let settingsTexts = collectVisibleLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(settingsTexts.contains("隔空快传"), "Settings must show 隔空快传 section, got: \(settingsTexts)")
        XCTAssertTrue(settingsTexts.contains("AirDrop"))
        XCTAssertTrue(settingsTexts.contains("小米互联"))
        XCTAssertTrue(settingsTexts.contains("鸿蒙星河"))
        XCTAssertTrue(settingsTexts.contains("已就绪"))
        XCTAssertTrue(settingsTexts.contains("未启用"))
        XCTAssertTrue(settingsTexts.contains("去开启"))
    }

    func testPopoverAndFloatingPanelDeallocateCleanlyWithQuickDropWired() {
        weak var weakVC: PopoverContentViewController?
        weak var weakPanel: FloatingPanelController?

        autoreleasepool {
            let store = makeIsolatedStore()
            let dispatcher = MockShareDispatcher()
            let vc = PopoverContentViewController(
                store: store,
                onRefresh: {},
                onToggleLoginItem: { _ in true },
                loginItemStatus: { (false, nil) },
                onQuit: {},
                onPickFilesForQuickDrop: {},
                shareTargetAvailability: { dispatcher.availability(for: $0) },
                onOpenSharingSettings: { dispatcher.openSharingExtensionSettings() }
            )
            let panel = FloatingPanelController(contentViewController: vc)
            weakVC = vc
            weakPanel = panel

            panel.showForTesting()
            vc.showSettings()
            vc.reloadData()
            vc.showDashboard()
            vc.reloadData()
            panel.close()
        }

        XCTAssertNil(weakVC, "PopoverContentViewController must deallocate with zero retain cycles")
        XCTAssertNil(weakPanel, "FloatingPanelController must deallocate with zero retain cycles")
    }
}
