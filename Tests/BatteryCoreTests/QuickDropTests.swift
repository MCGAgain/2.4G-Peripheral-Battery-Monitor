import AppKit
import QuartzCore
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

    // MARK: - Task 1: Core Models, Zero-Copy Validator, XML/Payload Builders & Store Migration

    func testShareTargetIdentifiersTiersAndCapabilities() {
        XCTAssertEqual(
            ShareTargetID.allCases,
            [.airDrop, .xiaomiHyperConnect, .harmonyInterconnect, .honorConnect, .vivoOfficeKit, .oppoConnect]
        )
        XCTAssertEqual(
            ShareTargetID.nativeTargets,
            [.airDrop, .xiaomiHyperConnect, .harmonyInterconnect, .honorConnect]
        )
        XCTAssertEqual(
            ShareTargetID.experimentalTargets,
            [.vivoOfficeKit, .oppoConnect]
        )

        // Native macOS Share Extension targets
        XCTAssertEqual(ShareTargetID.airDrop.serviceIdentifier, "com.apple.share.AirDrop.send")
        XCTAssertEqual(ShareTargetID.xiaomiHyperConnect.serviceIdentifier, "com.xiaomi.hyperConnect.ShareExtension")
        XCTAssertEqual(ShareTargetID.harmonyInterconnect.serviceIdentifier, "com.HarmonyOSInterconnection.app.MacShare")
        XCTAssertEqual(ShareTargetID.honorConnect.serviceIdentifier, "com.hihonor.hihonornote.shareextension")

        XCTAssertNil(ShareTargetID.airDrop.appBundleIdentifier)
        XCTAssertEqual(ShareTargetID.xiaomiHyperConnect.appBundleIdentifier, "com.xiaomi.hyperConnect")
        XCTAssertEqual(ShareTargetID.harmonyInterconnect.appBundleIdentifier, "com.HarmonyOSInterconnection.app")
        XCTAssertEqual(ShareTargetID.honorConnect.appBundleIdentifier, "com.hihonor.hihonornote")
        XCTAssertFalse(ShareTargetID.honorConnect.isExperimental)
        XCTAssertNil(ShareTargetID.honorConnect.localIPCPort)
        XCTAssertTrue(ShareTargetID.honorConnect.supportsDirectories)

        // Experimental local-IPC targets
        XCTAssertTrue(ShareTargetID.vivoOfficeKit.isExperimental)
        XCTAssertTrue(ShareTargetID.oppoConnect.isExperimental)
        XCTAssertEqual(ShareTargetID.vivoOfficeKit.appBundleIdentifier, "com.vivo.pcsuite")
        XCTAssertEqual(ShareTargetID.oppoConnect.appBundleIdentifier, "com.oplus.devicespace")
        XCTAssertEqual(ShareTargetID.vivoOfficeKit.localIPCPort, 9199)
        XCTAssertEqual(ShareTargetID.oppoConnect.localIPCPort, 49889)
        XCTAssertTrue(ShareTargetID.vivoOfficeKit.supportsDirectories)
        XCTAssertFalse(ShareTargetID.oppoConnect.supportsDirectories)
    }

    func testZeroCopyValidatorFiltersDeduplicatesAndPartitionsFilesAndDirectories() {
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

        let partitioned = QuickDropFileValidator.partitionFilesAndDirectories(validated)
        XCTAssertEqual(partitioned.files, [fileA.standardizedFileURL])
        XCTAssertEqual(partitioned.directories, [subDir.standardizedFileURL])
    }

    func testVivoRightMenuConfigParserPrioritizesConnectedDevicesAndBuildsExactJSON() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <root>
          <menu text="发送至 vivo 设备" name="initmenu" icon="/Applications/pcsuite.app/Contents/MacOS/tjicon.png">
            <item text="vivo Pad3 (待连接)" name="PAD_PRECONNECT_01" path="/Applications/pcsuite.app/Contents/MacOS/pcsuite" arguments="--target=/home --deviceid=PAD_PRECONNECT_01 --filepath=${selection}" workpath="/Applications/pcsuite.app/Contents/MacOS/pcsuite"/>
            <item text="vivo X200 Pro" name="PHONE_CONN_99" path="/Applications/pcsuite.app/Contents/MacOS/pcsuite" arguments="--target=/filemanager --deviceid=PHONE_CONN_99 --filepath=${selection}" workpath="/Applications/pcsuite.app/Contents/MacOS/pcsuite"/>
            <item text="打开 vivo 办公套件" name="default" path="/Applications/pcsuite.app/Contents/MacOS/pcsuite" arguments="--target=/home" workpath="/Applications/pcsuite.app/Contents/MacOS/pcsuite"/>
          </menu>
        </root>
        """

        let devices = VivoRightMenuConfigParser.parse(xmlData: Data(xml.utf8))
        XCTAssertEqual(devices.count, 2)
        XCTAssertEqual(devices[0].deviceID, "PHONE_CONN_99")
        XCTAssertEqual(devices[0].deviceName, "vivo X200 Pro")
        XCTAssertTrue(devices[0].isConnected)
        XCTAssertEqual(devices[1].deviceID, "PAD_PRECONNECT_01")
        XCTAssertFalse(devices[1].isConnected)

        let bodyData = try XCTUnwrap(
            VivoRightMenuConfigParser.buildTransferRequestBody(
                device: devices[0],
                fileURLs: [
                    URL(fileURLWithPath: "/Users/test/a.png"),
                    URL(fileURLWithPath: "/Users/test/folder"),
                ]
            )
        )
        let outer = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(outer["target"] as? String, "/filemanager")
        XCTAssertEqual(outer["deviceid"] as? String, "PHONE_CONN_99")

        let innerStr = try XCTUnwrap(outer["filepath"] as? String)
        let inner = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(innerStr.utf8)) as? [String: Any])
        XCTAssertEqual(inner["mode"] as? Int, 0)
        XCTAssertEqual(inner["path"] as? [String], ["/Users/test/a.png", "/Users/test/folder"])
    }

    func testOppoReceivePathPayloadBuilderEncodesAbsolutePath() throws {
        let data = try XCTUnwrap(
            OppoReceivePathPayloadBuilder.buildRequestBody(for: URL(fileURLWithPath: "/tmp/photo 1.jpg"))
        )
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["path"] as? String, "/tmp/photo 1.jpg")
    }

    func testStorePersistsQuickDropMasterPerTargetAndMigratesLegacyPrefs() {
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
        XCTAssertTrue(store.isShareTargetEnabled(.honorConnect))
        XCTAssertTrue(store.isShareTargetEnabled(.vivoOfficeKit))
        XCTAssertEqual(changeCount, 1)

        // Duplicate assignment emits no extra onChange
        store.setShareTargetEnabled(false, for: .harmonyInterconnect)
        XCTAssertEqual(changeCount, 1)

        store.quickDropEnabled = false
        XCTAssertFalse(store.quickDropEnabled)
        XCTAssertEqual(changeCount, 2)

        // Reload from same suite
        let reloaded = BatteryStore(defaults: defaults)
        XCTAssertFalse(reloaded.quickDropEnabled)
        XCTAssertFalse(reloaded.isShareTargetEnabled(.harmonyInterconnect))
        XCTAssertTrue(reloaded.isShareTargetEnabled(.honorConnect))
        XCTAssertTrue(reloaded.isShareTargetEnabled(.vivoOfficeKit))
        XCTAssertTrue(reloaded.isShareTargetEnabled(.oppoConnect))

        // Legacy v1.1/v1.2 migration: user had only 3 legacy keys stored with harmony disabled
        let legacySuite = "test.quickdrop.legacy.\(UUID().uuidString)"
        let legacyDefaults = UserDefaults(suiteName: legacySuite)!
        legacyDefaults.removePersistentDomain(forName: legacySuite)
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        legacyDefaults.set(["airdrop", "xiaomi_hyperconnect"], forKey: "batterymonitor.enabledShareTargets")

        let migrated = BatteryStore(defaults: legacyDefaults)
        XCTAssertTrue(migrated.isShareTargetEnabled(.airDrop))
        XCTAssertTrue(migrated.isShareTargetEnabled(.xiaomiHyperConnect))
        XCTAssertFalse(migrated.isShareTargetEnabled(.harmonyInterconnect), "Explicitly disabled legacy target must stay disabled")
        XCTAssertTrue(migrated.isShareTargetEnabled(.honorConnect), "Newly added Honor target must auto-enable on upgrade")
        XCTAssertTrue(migrated.isShareTargetEnabled(.vivoOfficeKit), "Newly added vivo target must auto-enable on upgrade")
        XCTAssertTrue(migrated.isShareTargetEnabled(.oppoConnect), "Newly added OPPO target must auto-enable on upgrade")
    }

    // MARK: - Task 2: Zero-Leak Dual-Tier FileShareDispatcher

    func testDispatcherDetectsNativeAndExperimentalAvailabilities() {
        let syntheticService = NSSharingService(
            title: "Mock",
            image: NSImage(size: NSSize(width: 16, height: 16)),
            alternateImage: nil
        ) {}

        var runningBundleIDs: Set<String> = []
        var listeningPorts: Set<UInt16> = []
        var vivoDevices: [VivoRightMenuDevice] = []

        let dispatcher = SystemFileShareDispatcher(
            serviceLookup: { identifier in
                if identifier == ShareTargetID.airDrop.serviceIdentifier ||
                    identifier == ShareTargetID.honorConnect.serviceIdentifier {
                    return syntheticService
                }
                return nil
            },
            appURLLookup: { bundleID in
                switch bundleID {
                case ShareTargetID.xiaomiHyperConnect.appBundleIdentifier,
                     ShareTargetID.honorConnect.appBundleIdentifier,
                     ShareTargetID.vivoOfficeKit.appBundleIdentifier,
                     ShareTargetID.oppoConnect.appBundleIdentifier:
                    return URL(fileURLWithPath: "/Applications/\(bundleID).app")
                default:
                    return nil
                }
            },
            isAppRunning: { runningBundleIDs.contains($0) },
            isLocalPortListening: { listeningPorts.contains($0) },
            vivoDevicesProvider: { vivoDevices }
        )

        // Native tier
        XCTAssertEqual(dispatcher.availability(for: .airDrop), .ready)
        XCTAssertEqual(dispatcher.availability(for: .xiaomiHyperConnect), .extensionDisabled)
        XCTAssertEqual(dispatcher.availability(for: .harmonyInterconnect), .notInstalled)
        XCTAssertEqual(dispatcher.availability(for: .honorConnect), .ready)

        // Experimental tier: installed but not running
        XCTAssertEqual(dispatcher.availability(for: .vivoOfficeKit), .appNotRunning)
        XCTAssertEqual(dispatcher.availability(for: .oppoConnect), .appNotRunning)

        // Experimental tier: running & listening, vivo has no device in config.xml yet
        runningBundleIDs = ["com.vivo.pcsuite", "com.oplus.devicespace"]
        listeningPorts = [9199, 49889]
        XCTAssertEqual(dispatcher.availability(for: .vivoOfficeKit), .deviceNotConnected)
        XCTAssertEqual(dispatcher.availability(for: .oppoConnect), .ready)

        // Experimental tier: vivo device connected
        vivoDevices = [VivoRightMenuDevice(deviceID: "VIVO_1", deviceName: "X200 Pro", targetRoute: "/filemanager")]
        XCTAssertEqual(dispatcher.availability(for: .vivoOfficeKit), .ready)
        XCTAssertEqual(dispatcher.detailSubtitle(for: .vivoOfficeKit), "X200 Pro")
    }

    func testDispatcherVivoAndOppoLocalIPCTransferAndDirectoryGuard() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("quickdrop-ipc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let file1 = tempDir.appendingPathComponent("doc1.pdf")
        let file2 = tempDir.appendingPathComponent("doc2.png")
        let subDir = tempDir.appendingPathComponent("Album", isDirectory: true)
        FileManager.default.createFile(atPath: file1.path, contents: Data("1".utf8))
        FileManager.default.createFile(atPath: file2.path, contents: Data("2".utf8))
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)

        var postedRequests: [(URL, Data)] = []
        var openedAppURLs: [URL] = []
        var feedbacks: [(String, String)] = []

        let dispatcher = SystemFileShareDispatcher(
            serviceLookup: { _ in nil },
            appURLLookup: { bundleID in
                URL(fileURLWithPath: "/Applications/\(bundleID).app")
            },
            isAppRunning: { _ in true },
            isLocalPortListening: { _ in true },
            vivoDevicesProvider: {
                [VivoRightMenuDevice(deviceID: "DEV_42", deviceName: "vivo X200", targetRoute: "/filemanager")]
            },
            openApplicationHandler: { openedAppURLs.append($0) },
            localHTTPPost: { url, body, completion in
                postedRequests.append((url, body))
                completion(true)
            }
        )
        dispatcher.onUserFeedback = { title, body in
            feedbacks.append((title, body))
        }

        // 1. vivo supports files + folders in one /rightMenuTransfer POST
        XCTAssertTrue(dispatcher.perform(target: .vivoOfficeKit, with: [file1, subDir], sourceWindow: nil))
        XCTAssertEqual(postedRequests.count, 1)
        XCTAssertEqual(postedRequests[0].0.absoluteString, "http://127.0.0.1:9199/rightMenuTransfer")
        let vivoOuter = try XCTUnwrap(JSONSerialization.jsonObject(with: postedRequests[0].1) as? [String: Any])
        XCTAssertEqual(vivoOuter["deviceid"] as? String, "DEV_42")
        XCTAssertEqual(vivoOuter["target"] as? String, "/filemanager")

        // 2. OPPO directory-only drop is blocked gracefully and opens O+Connect with feedback
        postedRequests.removeAll()
        XCTAssertFalse(dispatcher.perform(target: .oppoConnect, with: [subDir], sourceWindow: nil))
        XCTAssertTrue(postedRequests.isEmpty)
        XCTAssertEqual(openedAppURLs.last?.lastPathComponent, "com.oplus.devicespace.app")
        XCTAssertEqual(feedbacks.count, 1)
        XCTAssertTrue(feedbacks[0].0.contains("文件夹"))

        // 3. OPPO mixed files + folder sends regular files sequentially and skips directory with notice
        feedbacks.removeAll()
        XCTAssertTrue(dispatcher.perform(target: .oppoConnect, with: [file1, subDir, file2], sourceWindow: nil))
        XCTAssertEqual(postedRequests.count, 2)
        XCTAssertEqual(postedRequests[0].0.absoluteString, "http://127.0.0.1:49889/receive-path")
        XCTAssertEqual(postedRequests[1].0.absoluteString, "http://127.0.0.1:49889/receive-path")
        let p0 = try XCTUnwrap(JSONSerialization.jsonObject(with: postedRequests[0].1) as? [String: String])
        let p1 = try XCTUnwrap(JSONSerialization.jsonObject(with: postedRequests[1].1) as? [String: String])
        XCTAssertEqual(p0["path"], file1.standardizedFileURL.path)
        XCTAssertEqual(p1["path"], file2.standardizedFileURL.path)
        XCTAssertEqual(feedbacks.count, 1)
        XCTAssertTrue(feedbacks[0].0.contains("跳过 1 个文件夹"))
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

            let second = dispatcher.cachedIcon(for: .airDrop)
            XCTAssertTrue(icon === second)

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

        view.enterQuickDropMode(batteryImage: batteryImg)
        XCTAssertEqual(view.modeForTesting, .quickDrop)
        XCTAssertEqual(lockedWidths, [92], "Status bar width must lock to current width during morph so neighboring icons never jump")
        XCTAssertTrue(view.isWaitingAnimationActiveForTesting, "Continuous waiting animation must run while active")
        XCTAssertTrue(view.areFloatingDotsAnimatingWithStaggerForTesting, "All 3 floating dots must animate with staggered wave timing")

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

        view.enterQuickDropMode(batteryImage: staticPlane, isPlaceholderPaperplane: true)
        XCTAssertEqual(view.modeForTesting, .quickDrop)
        XCTAssertFalse(view.isBatterySnapshotAnimatingForTesting, "Entering from static paperplane must not crossfade a second ghost paperplane")
        XCTAssertTrue(view.isWaitingAnimationActiveForTesting)
        XCTAssertTrue(view.areFloatingDotsAnimatingWithStaggerForTesting)

        let cancelExp = expectation(description: "cancel from static paperplane completes cleanly")
        view.onDidFinishRestoreToBattery = { cancelExp.fulfill() }
        view.exitQuickDropMode(style: .cancel, latestBatteryImage: staticPlane, restoringToPlaceholderPaperplane: true)
        XCTAssertFalse(view.isBatterySnapshotAnimatingForTesting, "Canceling back to static paperplane must slide the single plane back without ghost fade")
        wait(for: [cancelExp], timeout: 1.5)
        XCTAssertEqual(view.modeForTesting, .idle)
        XCTAssertFalse(view.hasAnyActiveLayerAnimationsForTesting)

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
            view.enterQuickDropMode(batteryImage: batteryImg)

            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))

            XCTAssertEqual(view.modeForTesting, .quickDrop, "Stale exit completion must not cancel an active re-entered morph")
            XCTAssertEqual(restoreCount, 0)
            XCTAssertTrue(view.isWaitingAnimationActiveForTesting)

            view.forceResetToIdle()
            XCTAssertEqual(view.modeForTesting, .idle)
            XCTAssertFalse(view.hasAnyActiveLayerAnimationsForTesting)
        }

        XCTAssertNil(weakView, "StatusItemMorphView must deallocate with zero retain cycles")
    }

    // MARK: - Task 4: Tiered Frosted Drop Panel & Unified Session Coordinator

    private final class MockShareDispatcher: ShareServiceDispatching {
        var onUserFeedback: ((String, String) -> Void)?

        var availabilities: [ShareTargetID: ShareTargetAvailability] = [
            .airDrop: .ready,
            .xiaomiHyperConnect: .ready,
            .harmonyInterconnect: .ready,
            .honorConnect: .ready,
            .vivoOfficeKit: .notInstalled,
            .oppoConnect: .notInstalled,
        ]
        var dispatched: [(ShareTargetID, [URL])] = []
        var openedSettingsCount = 0
        var openedHostApps: [ShareTargetID] = []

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

        func openHostApplication(for target: ShareTargetID) {
            openedHostApps.append(target)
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

    func testDropPanelWaitingSessionGroupsNativeAndExperimentalTargetsWithShortcuts1To6() {
        let store = makeIsolatedStore()
        let dispatcher = MockShareDispatcher()
        let controller = DropPanelController(store: store, dispatcher: dispatcher)
        let file = makeTempFile(named: "demo.png")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        var events: [(QuickDropSessionState, StatusItemMorphView.ExitStyle?)] = []
        controller.onSessionStateChanged = { state, style in
            events.append((state, style))
        }

        // Case 1: Only the 4 native Share Extensions installed -> experimental row hidden
        XCTAssertTrue(controller.presentWaitingSession(with: [file], relativeTo: nil))
        XCTAssertTrue(controller.isShown)
        XCTAssertEqual(controller.stateForTesting, .awaitingSelection)
        XCTAssertEqual(controller.pendingFileURLsForTesting, [file.standardizedFileURL])
        XCTAssertEqual(
            controller.visibleNativeTargetIDsForTesting,
            [.airDrop, .xiaomiHyperConnect, .harmonyInterconnect, .honorConnect]
        )
        XCTAssertTrue(controller.visibleExperimentalTargetIDsForTesting.isEmpty)
        XCTAssertFalse(controller.isExperimentalSectionVisibleForTesting)
        XCTAssertEqual(controller.panelSizeForTesting.height, 152)
        XCTAssertNotNil(controller.vibrancyMaskImageForTesting, "DropPanel must use 9-slice rounded vibrancy mask")
        XCTAssertTrue(controller.panelContentViewIsSurfaceForTesting, "DropPanel must mount active surface directly as panel.contentView for clean rounded shadows")

        // Shortcut '4' -> Honor Connect
        XCTAssertTrue(controller.handleShortcutKeyForTesting("4"))
        XCTAssertEqual(dispatcher.dispatched.count, 1)
        XCTAssertEqual(dispatcher.dispatched[0].0, .honorConnect)
        XCTAssertEqual(dispatcher.dispatched[0].1, [file.standardizedFileURL])
        XCTAssertFalse(controller.isShown)
        XCTAssertEqual(controller.stateForTesting, .idle)
        XCTAssertTrue(controller.pendingFileURLsForTesting.isEmpty, "Pending URLs must be cleared immediately after dispatch")
        XCTAssertEqual(events.last?.1, .takeoff)

        // Case 2: All 6 targets visible (4 native + 2 experimental) -> tiered 2-row layout, shortcuts 1–6
        dispatcher.availabilities[.vivoOfficeKit] = .ready
        dispatcher.availabilities[.oppoConnect] = .ready
        XCTAssertTrue(controller.presentWaitingSession(with: [file], relativeTo: nil))
        XCTAssertTrue(controller.isExperimentalSectionVisibleForTesting)
        XCTAssertEqual(controller.visibleExperimentalTargetIDsForTesting, [.vivoOfficeKit, .oppoConnect])
        XCTAssertEqual(controller.visibleTargetIDsForTesting.count, 6)
        XCTAssertEqual(controller.panelSizeForTesting.height, 240)

        // Shortcut '6' -> OPPO Connect
        XCTAssertTrue(controller.handleShortcutKeyForTesting("6"))
        XCTAssertEqual(dispatcher.dispatched.last?.0, .oppoConnect)
        XCTAssertFalse(controller.isShown)
    }

    func testDropPanelOpensHostAppWhenExperimentalTargetNotConnectedOrNotRunning() {
        let store = makeIsolatedStore()
        let dispatcher = MockShareDispatcher()
        dispatcher.availabilities[.vivoOfficeKit] = .deviceNotConnected
        dispatcher.availabilities[.oppoConnect] = .appNotRunning

        var feedbackTitles: [String] = []
        dispatcher.onUserFeedback = { title, _ in feedbackTitles.append(title) }

        let controller = DropPanelController(store: store, dispatcher: dispatcher)
        let file = makeTempFile(named: "slides.key")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        XCTAssertTrue(controller.presentWaitingSession(with: [file], relativeTo: nil))
        XCTAssertFalse(controller.selectTarget(.vivoOfficeKit))
        XCTAssertEqual(dispatcher.openedHostApps, [.vivoOfficeKit])
        XCTAssertTrue(controller.pendingFileURLsForTesting.isEmpty)
        XCTAssertEqual(feedbackTitles.count, 1)

        XCTAssertTrue(controller.presentWaitingSession(with: [file], relativeTo: nil))
        XCTAssertFalse(controller.selectTarget(.oppoConnect))
        XCTAssertEqual(dispatcher.openedHostApps, [.vivoOfficeKit, .oppoConnect])
        XCTAssertEqual(feedbackTitles.count, 2)
    }

    func testDropPanelRespectsTargetPreferencesHandlesDisabledExtensionAndCancelsGraceOnPanelEntry() {
        let store = makeIsolatedStore()
        store.setShareTargetEnabled(false, for: .xiaomiHyperConnect)
        store.setShareTargetEnabled(false, for: .honorConnect)
        let dispatcher = MockShareDispatcher()
        dispatcher.availabilities[.harmonyInterconnect] = .extensionDisabled

        let controller = DropPanelController(store: store, dispatcher: dispatcher)
        let file = makeTempFile(named: "notes.txt")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        XCTAssertTrue(controller.beginHoverDrag(urls: [file], relativeTo: nil))
        XCTAssertEqual(controller.stateForTesting, .hoveringDrag)
        XCTAssertEqual(controller.visibleTargetIDsForTesting, [.airDrop, .harmonyInterconnect])

        controller.handleStatusItemDragExited()
        controller.handlePanelDragEnteredForTesting()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.35))
        XCTAssertTrue(controller.isShown, "Entering drop panel must cancel status-item leave grace dismissal")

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
            dispatcher.availabilities[.vivoOfficeKit] = .ready
            dispatcher.availabilities[.oppoConnect] = .ready
            let controller = DropPanelController(store: store, dispatcher: dispatcher)
            weakController = controller

            for _ in 0..<5 {
                _ = controller.beginHoverDrag(urls: [file], relativeTo: nil)
                controller.cancelSession()
                _ = controller.presentWaitingSession(with: [file], relativeTo: nil)
                _ = controller.selectTarget(.vivoOfficeKit)
            }
            controller.close()
        }

        XCTAssertNil(weakController, "DropPanelController must deallocate with zero retain cycles after repeated sessions")
    }

    // MARK: - Task 5: Dashboard Quick Drop Entry & Grouped Settings Integration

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

        vc.triggerQuickDropPickerForTesting()
        XCTAssertEqual(pickFilesCount, 1)

        store.quickDropEnabled = false
        vc.reloadData()
        let hiddenTexts = collectVisibleLabels(in: vc.view).joined(separator: " | ")
        XCTAssertFalse(hiddenTexts.contains("隔空快传"), "Dashboard Quick Drop row should hide when quickDropEnabled is false")
    }

    func testSettingsShowsNativeAndExperimentalQuickDropTargetsWithBadgesAndActions() {
        let store = makeIsolatedStore()
        let dispatcher = MockShareDispatcher()
        dispatcher.availabilities[.harmonyInterconnect] = .extensionDisabled
        dispatcher.availabilities[.vivoOfficeKit] = .deviceNotConnected
        dispatcher.availabilities[.oppoConnect] = .appNotRunning

        let vc = PopoverContentViewController(
            store: store,
            onRefresh: {},
            onToggleLoginItem: { _ in true },
            loginItemStatus: { (false, nil) },
            onQuit: {},
            onPickFilesForQuickDrop: {},
            shareTargetAvailability: { dispatcher.availability(for: $0) },
            onOpenSharingSettings: { dispatcher.openSharingExtensionSettings() },
            onOpenShareHostApp: { dispatcher.openHostApplication(for: $0) }
        )
        vc.loadView()
        vc.showSettings()
        vc.reloadData()

        let rootTexts = collectVisibleLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(rootTexts.contains("隔空快传"), "Settings root must show Quick Drop navigation row")

        vc.showQuickDropSettings()
        vc.reloadData()

        let settingsTexts = collectVisibleLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(settingsTexts.contains("隔空快传"))
        XCTAssertTrue(settingsTexts.contains("AirDrop"))
        XCTAssertTrue(settingsTexts.contains("小米互联"))
        XCTAssertTrue(settingsTexts.contains("鸿蒙星河"))
        XCTAssertTrue(settingsTexts.contains("荣耀互联"))
        XCTAssertTrue(settingsTexts.contains("实验性"))
        XCTAssertFalse(settingsTexts.contains("本机接口"))
        XCTAssertTrue(settingsTexts.contains("vivo 互联"))
        XCTAssertTrue(settingsTexts.contains("OPPO 互联"))
        XCTAssertTrue(settingsTexts.contains("实验"))
        XCTAssertTrue(settingsTexts.contains("已就绪"))
        XCTAssertTrue(settingsTexts.contains("未启用"))
        XCTAssertTrue(settingsTexts.contains("去开启"))
        XCTAssertTrue(settingsTexts.contains("未连设备"))
        XCTAssertTrue(settingsTexts.contains("未启动"))
        XCTAssertTrue(settingsTexts.contains("打开"))
    }

    func testPopoverAndFloatingPanelDeallocateCleanlyWithQuickDropWired() {
        weak var weakVC: PopoverContentViewController?
        weak var weakPanel: FloatingPanelController?

        autoreleasepool {
            let store = makeIsolatedStore()
            let dispatcher = MockShareDispatcher()
            dispatcher.availabilities[.vivoOfficeKit] = .deviceNotConnected
            dispatcher.availabilities[.oppoConnect] = .ready
            let vc = PopoverContentViewController(
                store: store,
                onRefresh: {},
                onToggleLoginItem: { _ in true },
                loginItemStatus: { (false, nil) },
                onQuit: {},
                onPickFilesForQuickDrop: {},
                shareTargetAvailability: { dispatcher.availability(for: $0) },
                onOpenSharingSettings: { dispatcher.openSharingExtensionSettings() },
                onOpenShareHostApp: { dispatcher.openHostApplication(for: $0) }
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

    func testDropPanelIgnoresResignDuringHoverDragButDismissesOnWaitingSelectionResignAndGlobalClick() {
        let store = makeIsolatedStore()
        let dispatcher = MockShareDispatcher()
        let controller = DropPanelController(store: store, dispatcher: dispatcher, isDragButtonHeld: { false })
        let file = makeTempFile(named: "archive.zip")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        // 1. During `.hoveringDrag`, Finder stays active -> resign-active MUST NOT close the drop panel
        XCTAssertTrue(controller.beginHoverDrag(urls: [file], relativeTo: nil))
        XCTAssertEqual(controller.stateForTesting, .hoveringDrag)
        controller.handleResignActiveForTesting(mouseInAnchor: false, mousePressed: false)
        XCTAssertTrue(controller.isShown, "DropPanel must stay open during .hoveringDrag when app is inactive")

        // 2. During `.awaitingSelection`, clicking anchorButton mouseDown is exempted, other resign dismisses cleanly
        XCTAssertTrue(controller.presentWaitingSession(with: [file], relativeTo: nil))
        XCTAssertEqual(controller.stateForTesting, .awaitingSelection)
        controller.handleResignActiveForTesting(mouseInAnchor: true, mousePressed: true)
        XCTAssertTrue(controller.isShown, "DropPanel must exempt anchorButton press to avoid double-toggle")
        controller.handleResignActiveForTesting(mouseInAnchor: false, mousePressed: false)
        XCTAssertFalse(controller.isShown, "DropPanel waiting session must close cleanly on app resign")
        XCTAssertEqual(controller.stateForTesting, .idle)

        // 3. Global click passing through transparent shadow gutter must cancel waiting session
        XCTAssertTrue(controller.presentWaitingSession(with: [file], relativeTo: nil))
        XCTAssertTrue(controller.handleGlobalClickForTesting(at: NSPoint(x: 10, y: 10), anchorFrame: nil))
        XCTAssertFalse(controller.isShown)
        XCTAssertEqual(controller.stateForTesting, .idle)
    }

    func testDropPanelHoverDragUsesActiveLiquidGlassMatchingWaitingSession() throws {
        try XCTSkipUnless(
            LiquidGlassSurfaceView.supportsNativeLiquidGlass
                && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        )

        let store = makeIsolatedStore()
        let dispatcher = MockShareDispatcher()
        let controller = DropPanelController(store: store, dispatcher: dispatcher, isDragButtonHeld: { false })
        defer { controller.close() }

        let file = makeTempFile(named: "hover-glass.png")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }

        struct GlassMetrics {
            let outerRefraction: Double
            let blurRadius: Double
            let sdfRimOpacities: [Float]
        }

        func measureGlassMetrics() throws -> GlassMetrics {
            let module = controller.dropGlassModuleForTesting
            for _ in 0..<4 {
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.04))
                module.window?.contentView?.layoutSubtreeIfNeeded()
                CATransaction.flush()
            }

            let glassView = try XCTUnwrap(
                module.subviews.first { NSStringFromClass(type(of: $0)).contains("NSGlassEffectView") },
                "DropPanel must host an active NSGlassEffectView"
            )
            let rootLayer = try XCTUnwrap(glassView.layer)

            var outerRefraction: Double?
            var blurRadius: Double?
            var sdfRimOpacities: [Float] = []

            func walk(_ layer: CALayer) {
                if let filters = layer.filters {
                    for filter in filters {
                        if let obj = filter as? NSObject,
                           (obj.value(forKey: "type") as? String) == "glassBackground" {
                            outerRefraction = (obj.value(forKey: "inputOuterRefractionAmount") as? NSNumber)?.doubleValue
                            blurRadius = (obj.value(forKey: "inputBlurRadius") as? NSNumber)?.doubleValue
                        }
                    }
                }
                if NSStringFromClass(type(of: layer)) == "CASDFLayer",
                   let filters = layer.filters,
                   !filters.isEmpty {
                    sdfRimOpacities.append(layer.opacity)
                }
                for sublayer in layer.sublayers ?? [] {
                    walk(sublayer)
                }
            }
            walk(rootLayer)

            return GlassMetrics(
                outerRefraction: try XCTUnwrap(outerRefraction, "Missing glassBackground inputOuterRefractionAmount"),
                blurRadius: try XCTUnwrap(blurRadius, "Missing glassBackground inputBlurRadius"),
                sdfRimOpacities: sdfRimOpacities
            )
        }

        XCTAssertTrue(controller.beginHoverDrag(urls: [file], relativeTo: nil))
        XCTAssertTrue(controller.isShown)
        XCTAssertTrue(controller.isUsingNativeLiquidGlassForTesting)
        XCTAssertTrue(controller.dropGlassModuleForTesting.isSpecularOpticsActiveForTesting)
        XCTAssertFalse(controller.isPanelKeyWindowForTesting, "Hover-drag must not steal key focus from source app")

        let hoverMetrics = try measureGlassMetrics()
        XCTAssertGreaterThan(hoverMetrics.outerRefraction, 0)
        XCTAssertEqual(hoverMetrics.blurRadius, 0, accuracy: 0.001)
        XCTAssertFalse(hoverMetrics.sdfRimOpacities.isEmpty)
        XCTAssertTrue(hoverMetrics.sdfRimOpacities.allSatisfy { $0 > 0.5 }, "Hover-drag glass rim opacities must stay active: \(hoverMetrics.sdfRimOpacities)")

        XCTAssertTrue(controller.presentWaitingSession(with: [file], relativeTo: nil))
        let waitingMetrics = try measureGlassMetrics()
        XCTAssertGreaterThan(waitingMetrics.outerRefraction, 0)
        XCTAssertEqual(waitingMetrics.blurRadius, 0, accuracy: 0.001)
        XCTAssertTrue(waitingMetrics.sdfRimOpacities.allSatisfy { $0 > 0.5 })
        XCTAssertEqual(hoverMetrics.outerRefraction, waitingMetrics.outerRefraction, accuracy: 0.01)
    }
}
