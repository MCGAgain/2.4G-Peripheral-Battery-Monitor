import AppKit
import Foundation
import XCTest
@testable import BatteryCore
@testable import BatteryUI

final class BatteryDrainEstimatorTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_750_000_000)

    func testSteadyActiveDrainCalculatesRateAndBatchesIntermediateSyncRefreshes() {
        var state = BatteryDrainState()

        // First online reading sets anchor at 50% (no estimate yet)
        state.recordOnline(level: 50, at: t0, powerSource: .rechargeable)
        XCTAssertNil(state.currentEstimate(isAsleep: false))

        // Online syncs every 5 min (300s); after 30 min (1800s), drops 50% -> 49% => 2.0 %/hr
        for i in 1...5 {
            state.recordOnline(level: 50, at: t0.addingTimeInterval(Double(i) * 300), powerSource: .rechargeable)
        }
        XCTAssertNil(state.currentEstimate(isAsleep: false))

        let tDrop1 = t0.addingTimeInterval(1800)
        state.recordOnline(level: 49, at: tDrop1, powerSource: .rechargeable)

        guard let est1 = state.currentEstimate(isAsleep: false) else {
            return XCTFail("Expected drain estimate after first valid percentage drop")
        }
        XCTAssertEqual(est1.drainRatePerHour, 2.0, accuracy: 0.05)
        // 49% at 2%/hr = 24.5 hours = 88200s
        XCTAssertEqual(est1.remainingSeconds, 49.0 / 2.0 * 3600.0, accuracy: 60.0)
        XCTAssertFalse(est1.isPaused)

        // Batched sync stride = 3: sync #1 and #2 with unchanged level must NOT recompute remainingSeconds
        let beforeBatched = est1.remainingSeconds
        state.recordOnline(level: 49, at: tDrop1.addingTimeInterval(300), powerSource: .rechargeable)
        XCTAssertEqual(state.currentEstimate(isAsleep: false)?.remainingSeconds, beforeBatched)
        state.recordOnline(level: 49, at: tDrop1.addingTimeInterval(600), powerSource: .rechargeable)
        XCTAssertEqual(state.currentEstimate(isAsleep: false)?.remainingSeconds, beforeBatched)

        // Sync #3 (15 min active without dropping) refreshes cached remaining time smoothly (~900s less)
        state.recordOnline(level: 49, at: tDrop1.addingTimeInterval(900), powerSource: .rechargeable)
        let afterBatched = state.currentEstimate(isAsleep: false)!.remainingSeconds
        XCTAssertEqual(beforeBatched - afterBatched, 900.0, accuracy: 5.0)
    }

    func testDynamicAdaptationWhenKeyboardBacklightTurnsOnAndOff() {
        var state = BatteryDrainState()
        var now = t0

        // Baseline: backlight OFF -> 1% every 2 hours (0.5 %/hr)
        state.recordOnline(level: 80, at: now, powerSource: .rechargeable)
        for _ in 0..<24 { // 24 * 5min = 2h
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 80, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 79, at: now, powerSource: .rechargeable) // ~0.48%/hr
        let baselineRate = state.currentEstimate(isAsleep: false)!.drainRatePerHour
        XCTAssertLessThan(baselineRate, 0.6)

        // User suddenly turns ON full RGB backlight -> drops 1% in 10 minutes (6.0 %/hr)!
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 79, at: now, powerSource: .rechargeable)
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 78, at: now, powerSource: .rechargeable)

        let rateAfter1Spike = state.currentEstimate(isAsleep: false)!.drainRatePerHour
        // Fast regime-shift alpha (0.55) jumps immediately above 3.0 %/hr on the very first spike drop
        XCTAssertGreaterThan(rateAfter1Spike, 3.0, "Backlight ON must adapt rapidly, got \(rateAfter1Spike)")

        // Second 10-minute drop brings rate near ~4.8-5.5 %/hr
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 78, at: now, powerSource: .rechargeable)
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 77, at: now, powerSource: .rechargeable)
        let rateAfter2Spikes = state.currentEstimate(isAsleep: false)!.drainRatePerHour
        XCTAssertGreaterThan(rateAfter2Spikes, 4.5)

        // Now user turns backlight OFF again -> stays at 77% for 2 hours without dropping!
        // Expected interval at ~4.8%/hr was ~12.5 min; 2h quiet online span proves drain slowed down.
        for _ in 0..<24 { // 24 * 5min = 2 hours
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 77, at: now, powerSource: .rechargeable)
        }
        let rateAfterQuiet = state.currentEstimate(isAsleep: false)!.drainRatePerHour
        XCTAssertLessThan(rateAfterQuiet, 1.5, "Turning backlight OFF must relax overestimated drain rate during quiet online spans, got \(rateAfterQuiet)")
    }

    func testSleepFreezesRemainingEstimateAndExcludesSleepDurationFromActiveTime() {
        var state = BatteryDrainState()
        var now = t0

        // Establish 2.0 %/hr rate (1% in 30 min)
        state.recordOnline(level: 60, at: now, powerSource: .rechargeable)
        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 60, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 59, at: now, powerSource: .rechargeable)

        let beforeSleep = state.currentEstimate(isAsleep: false)!
        XCTAssertEqual(beforeSleep.drainRatePerHour, 2.0, accuracy: 0.05)

        // Device goes asleep for 12 hours: estimate must stay frozen and marked paused
        state.pauseTracking()
        let duringSleep = state.currentEstimate(isAsleep: true)!
        XCTAssertTrue(duringSleep.isPaused)
        XCTAssertEqual(duringSleep.remainingSeconds, beforeSleep.remainingSeconds, accuracy: 0.001)

        // 12 hours later, device wakes up still at 59%, then uses 30 active minutes and drops to 58%
        now = now.addingTimeInterval(12 * 3600)
        state.recordOnline(level: 59, at: now, powerSource: .rechargeable)
        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 59, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 58, at: now, powerSource: .rechargeable)

        // Rate must STILL be ~2.0 %/hr (the 12 sleep hours must contribute 0s!)
        let afterWakeDrop = state.currentEstimate(isAsleep: false)!
        XCTAssertEqual(afterWakeDrop.drainRatePerHour, 2.0, accuracy: 0.05)
    }

    func testLargeMacSleepGapWithoutExplicitPauseDoesNotPolluteActiveTime() {
        var state = BatteryDrainState()
        var now = t0

        state.recordOnline(level: 70, at: now, powerSource: .rechargeable)
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 70, at: now, powerSource: .rechargeable) // 5m active

        // Suddenly 8 hours jump (e.g. Mac slept overnight without poll)
        now = now.addingTimeInterval(8 * 3600)
        state.recordOnline(level: 70, at: now, powerSource: .rechargeable) // gap > 900s ignored!

        // 25 more active minutes -> total active = 30 min -> drop to 69% => 2.0 %/hr
        for _ in 0..<4 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 70, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 69, at: now, powerSource: .rechargeable)

        XCTAssertEqual(state.currentEstimate(isAsleep: false)!.drainRatePerHour, 2.0, accuracy: 0.05)
    }

    func testDryCellVoltageBounceBatterySwapAndUSBRechargeBehavior() {
        var dryCell = BatteryDrainState()
        var now = t0

        // Establish ~1.0 %/hr on dry-cell mouse
        dryCell.recordOnline(level: 88, at: now, powerSource: .replaceableBattery)
        for _ in 0..<11 {
            now = now.addingTimeInterval(300)
            dryCell.recordOnline(level: 88, at: now, powerSource: .replaceableBattery)
        }
        now = now.addingTimeInterval(300)
        dryCell.recordOnline(level: 87, at: now, powerSource: .replaceableBattery)
        let learnedRate = dryCell.currentEstimate(isAsleep: false)!.drainRatePerHour
        XCTAssertEqual(learnedRate, 1.0, accuracy: 0.05)

        // +1% dry-cell bounce (87 -> 88): must NOT wipe learned rate or shift anchor upward
        now = now.addingTimeInterval(300)
        dryCell.recordOnline(level: 88, at: now, powerSource: .replaceableBattery)
        XCTAssertEqual(dryCell.currentEstimate(isAsleep: false)!.drainRatePerHour, learnedRate, accuracy: 0.01)
        XCTAssertEqual(dryCell.anchorLevel, 87)

        // Fresh AA battery swap (87 -> 100 -> wait: jump >= 15%: say 70 -> 98) resets rate cleanly
        var swapped = dryCell
        swapped.anchorLevel = 70
        now = now.addingTimeInterval(300)
        swapped.recordOnline(level: 98, at: now, powerSource: .replaceableBattery)
        XCTAssertNil(swapped.currentEstimate(isAsleep: false), "Fresh dry-cell replacement must reset learned drain rate")
        XCTAssertEqual(swapped.anchorLevel, 98)

        // Rechargeable keyboard USB charge (40% -> 95%): preserves learned rate as warm prior & updates remaining time
        var rechargeable = dryCell
        rechargeable.anchorLevel = 40
        now = now.addingTimeInterval(300)
        rechargeable.recordOnline(level: 95, at: now, powerSource: .rechargeable)
        let afterCharge = rechargeable.currentEstimate(isAsleep: false)!
        XCTAssertEqual(afterCharge.drainRatePerHour, learnedRate, accuracy: 0.05)
        XCTAssertEqual(afterCharge.remainingSeconds, 95.0 / learnedRate * 3600.0, accuracy: 60.0)
    }

    func testStaleDrainStateExpiresAfterSevenDaysTTL() {
        var state = BatteryDrainState()
        var now = t0
        state.recordOnline(level: 50, at: now, powerSource: .rechargeable)
        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 50, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 49, at: now, powerSource: .rechargeable)
        XCTAssertNotNil(state.currentEstimate(isAsleep: false))

        // 8 days later -> stale TTL prunes old learned rate
        let eightDaysLater = now.addingTimeInterval(8 * 86_400)
        state.pruneIfStale(now: eightDaysLater)
        XCTAssertNil(state.currentEstimate(isAsleep: false))
        XCTAssertNil(state.emaDrainRatePerHour)
    }

    func testEstimateChineseFormattingCoversFastKeyboardAndSlowMouseAndPausedStates() {
        let fastKB = BatteryDrainEstimate(drainRatePerHour: 4.5, remainingSeconds: 14 * 3600, isPaused: false)
        XCTAssertEqual(fastKB.compactCardLabel, "约 14小时 · 4.5%/时")

        let shortKB = BatteryDrainEstimate(drainRatePerHour: 8.0, remainingSeconds: 2 * 3600 + 30 * 60, isPaused: false)
        XCTAssertEqual(shortKB.compactCardLabel, "约 2小时30分 · 8.0%/时")

        let slowMouse = BatteryDrainEstimate(drainRatePerHour: 0.1, remainingSeconds: 36 * 86_400, isPaused: false)
        XCTAssertEqual(slowMouse.compactCardLabel, "约 36天 · 2.4%/天")

        let paused = BatteryDrainEstimate(drainRatePerHour: 4.5, remainingSeconds: 14 * 3600, isPaused: true)
        XCTAssertEqual(paused.compactCardLabel, "约 14小时")

        let huge = BatteryDrainEstimate(drainRatePerHour: 0.02, remainingSeconds: 150 * 86_400, isPaused: false)
        XCTAssertEqual(huge.formattedRemainingTime, "> 99天")
    }

    func testO1ConstantTimePerformanceFor10000Updates() {
        var state = BatteryDrainState()
        var now = t0
        let start = CFAbsoluteTimeGetCurrent()
        for i in 0..<10_000 {
            now = now.addingTimeInterval(60)
            let level = max(1, 100 - (i / 100) % 99)
            state.recordOnline(level: level, at: now, powerSource: .rechargeable)
        }
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        XCTAssertLessThan(elapsed, 0.25, "10,000 O(1) updates should complete in milliseconds, took \(elapsed)s")
    }

    // MARK: - Step 3: BatteryStore Integration, Persistence & Stale Data Maintenance

    private let keyboard = DeviceDescriptor(
        id: "rongyuan:38ee:0004:kb",
        name: "Akko Air 01",
        kind: .keyboard,
        powerSource: .rechargeable,
        vendorID: 0x38EE,
        productID: 0x0004
    )

    private let wiredKeyboard = DeviceDescriptor(
        id: "rongyuan-wired:38ee:0005:kb",
        name: "Akko Air 01",
        kind: .keyboard,
        powerSource: .rechargeable,
        vendorID: 0x38EE,
        productID: 0x0005,
        transportLabel: "USB 有线"
    )

    func testStoreTracksDrainFreezesOnSleepHidesWhenChargingAndPersistsAcrossRestart() {
        let suite = "test.drain.store.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults)
        var now = t0

        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 60))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: now
        )
        XCTAssertNil(store.snapshot(for: keyboard.id)?.drainEstimate)

        // Active 30 min -> drop 60% -> 59% => 2.0 %/hr
        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            store.applyPollResults(
                [DriverPollResult(descriptor: keyboard, reading: .online(level: 60))],
                attachedReceiverKeys: [keyboard.receiverKey],
                at: now
            )
        }
        now = now.addingTimeInterval(300)
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 59))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: now
        )

        let onlineEst = store.snapshot(for: keyboard.id)?.drainEstimate
        XCTAssertNotNil(onlineEst)
        XCTAssertEqual(onlineEst!.drainRatePerHour, 2.0, accuracy: 0.05)
        XCTAssertFalse(onlineEst!.isPaused)

        // Device goes asleep: estimate stays frozen with isPaused == true
        now = now.addingTimeInterval(300)
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .asleep)],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: now
        )
        let asleepEst = store.snapshot(for: keyboard.id)?.drainEstimate
        XCTAssertNotNil(asleepEst)
        XCTAssertTrue(asleepEst!.isPaused)
        XCTAssertEqual(asleepEst!.remainingSeconds, onlineEst!.remainingSeconds, accuracy: 0.01)

        // Mac sleeps -> pauseActiveTracking() preserves frozen state cleanly
        store.pauseActiveTracking()
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.drainEstimate?.remainingSeconds, onlineEst!.remainingSeconds)

        // Plug in USB wired charging -> drainEstimate hides (nil) while charging
        now = now.addingTimeInterval(300)
        store.applyPollResults(
            [
                DriverPollResult(descriptor: keyboard, reading: .asleep),
                DriverPollResult(descriptor: wiredKeyboard, reading: .wiredCharging(level: 60)),
            ],
            attachedReceiverKeys: [keyboard.receiverKey, wiredKeyboard.receiverKey],
            at: now
        )
        XCTAssertNil(store.snapshot(for: keyboard.id)?.drainEstimate)

        // Reload from same UserDefaults -> learned drain state & recent history survive restart
        let reloaded = BatteryStore(defaults: defaults, now: now.addingTimeInterval(60))
        let reloadedSnap = reloaded.snapshot(for: keyboard.id)
        XCTAssertNotNil(reloadedSnap?.drainEstimate)
        XCTAssertEqual(reloadedSnap?.drainEstimate?.drainRatePerHour ?? 0, 2.0, accuracy: 0.05)
        XCTAssertTrue(reloadedSnap?.drainEstimate?.isPaused == true, "Cold-start cached asleep device should show paused estimate")
        XCTAssertFalse(reloadedSnap?.history.isEmpty ?? true)
    }

    func testStorePrunesStaleHistoryOlderThan24HoursAndStaleDrainOlderThan7Days() {
        let suite = "test.drain.prune.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults)
        var now = t0

        // Record two samples + 1 drop at t0..t0+30m
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 80))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: now
        )
        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            store.applyPollResults(
                [DriverPollResult(descriptor: keyboard, reading: .online(level: 80))],
                attachedReceiverKeys: [keyboard.receiverKey],
                at: now
            )
        }
        now = now.addingTimeInterval(300)
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 79))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: now
        )
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.history.count, 7)

        // 25 hours later, a new sample arrives -> all samples older than 24h must be pruned automatically
        let after25h = now.addingTimeInterval(25 * 3600)
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 78))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: after25h
        )
        let prunedHistory = store.snapshot(for: keyboard.id)?.history ?? []
        XCTAssertEqual(prunedHistory.count, 1, "Samples older than 24 hours must be pruned")
        XCTAssertEqual(prunedHistory.first?.level, 78)

        // Reload 8 days later -> both 24h history AND 7-day drain estimate must be auto-expired
        let after8Days = after25h.addingTimeInterval(8 * 86_400)
        let expiredReload = BatteryStore(defaults: defaults, now: after8Days)
        let snap = expiredReload.snapshot(for: keyboard.id)
        XCTAssertNotNil(snap, "Device registration/preferences should remain intact")
        XCTAssertTrue(snap?.history.isEmpty == true, "History older than 24h must expire on cold load")
        XCTAssertNil(snap?.drainEstimate, "Drain estimate older than 7 days must expire on cold load")
    }

    func testStoreMigratesLegacyV111PersistedDevicesWithoutDrainState() throws {
        let suite = "test.drain.legacy.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        struct LegacyPersistedDevice: Codable {
            let descriptor: DeviceDescriptor
            let lastLevel: Int?
            let lastUpdated: Date?
            let showInMenuBar: Bool
        }
        let legacyData = try JSONEncoder().encode([
            LegacyPersistedDevice(descriptor: keyboard, lastLevel: 63, lastUpdated: t0, showInMenuBar: true)
        ])
        defaults.set(legacyData, forKey: "batterymonitor.cachedDevices")

        let store = BatteryStore(defaults: defaults, now: t0.addingTimeInterval(60))
        let snap = store.snapshot(for: keyboard.id)
        XCTAssertEqual(snap?.level, 63)
        XCTAssertEqual(snap?.state, .asleep)
        XCTAssertNil(snap?.drainEstimate)
    }

    // MARK: - Step 4: Dashboard Runtime UI Display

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

    func testDashboardDisplaysLearningOnlineEstimateAndFrozenSleepEstimate() {
        let suite = "test.drain.ui.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults)
        var now = t0

        // First reading: online, no drop yet -> shows "统计耗电中"
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 50))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: now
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

        let learningText = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(learningText.contains("统计耗电中"), "Online device before first drop should show 统计耗电中, got: \(learningText)")

        // Drop 1% in 30 min -> 2.0%/时, 49% remaining => ~24小时 / 1天
        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            store.applyPollResults(
                [DriverPollResult(descriptor: keyboard, reading: .online(level: 50))],
                attachedReceiverKeys: [keyboard.receiverKey],
                at: now
            )
        }
        now = now.addingTimeInterval(300)
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 49))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: now
        )
        vc.reloadData()

        let onlineText = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(onlineText.contains("2.0%/时"), "Online card must show active burn rate, got: \(onlineText)")
        XCTAssertTrue(onlineText.contains("约 1天"), "Online card must show estimated remaining runtime, got: \(onlineText)")

        // Transition to asleep -> frozen remaining runtime remains visible, active burn rate hides
        now = now.addingTimeInterval(300)
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .asleep)],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: now
        )
        vc.reloadData()

        let asleepText = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(asleepText.contains("约 1天"), "Sleeping card should retain frozen remaining time, got: \(asleepText)")
        XCTAssertFalse(asleepText.contains("2.0%/时"), "Sleeping card must not display active burn rate while paused, got: \(asleepText)")
    }

    func testColdStartPartialBoundaryDropUnder3MinIsIgnoredAndNextExactEdgeDropLocksOnAccurately() {
        var state = BatteryDrainState()
        var now = t0

        // App starts when keyboard is about to tick from 63% -> 62% just 90s later
        state.recordOnline(level: 63, at: now, powerSource: .rechargeable)
        now = now.addingTimeInterval(90)
        state.recordOnline(level: 62, at: now, powerSource: .rechargeable)

        // Partial <3m cold-start boundary crossing must NOT emit a bogus 40%/hr estimate!
        XCTAssertNil(state.currentEstimate(isAsleep: false))
        XCTAssertTrue(state.anchorIsExactEdge, "First crossing establishes an exact integer edge at 62%")

        // Now true full 1% interval takes 30 min -> exact 2.0 %/hr on first real drop!
        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 62, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 61, at: now, powerSource: .rechargeable)

        XCTAssertEqual(state.currentEstimate(isAsleep: false)!.drainRatePerHour, 2.0, accuracy: 0.05)
    }

    func testFast30SecondPollsDoNotChurnStoreOnChangeBetween5MinBatches() {
        let suite = "test.drain.nochurn.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults)
        var now = t0

        // Establish rate (60% -> 59% in 30m)
        store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 60))], at: now)
        for _ in 0..<60 {
            now = now.addingTimeInterval(30)
            store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 60))], at: now)
        }
        now = now.addingTimeInterval(30)
        store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 59))], at: now)
        XCTAssertNotNil(store.snapshot(for: keyboard.id)?.drainEstimate)

        // Now count store.onChange emissions over 9 consecutive 30s polls (4.5 min < 5 min minBatchedRefreshInterval)
        var onChangeCount = 0
        store.onChange = { onChangeCount += 1 }
        for _ in 0..<9 {
            now = now.addingTimeInterval(30)
            store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 59))], at: now)
        }
        XCTAssertEqual(onChangeCount, 0, "Steady 30s dongle polls under 5 min must trigger zero store/UI/UserDefaults churn")

        // On the 10th 30s poll (5.0 min elapsed), batched refresh fires cleanly once
        now = now.addingTimeInterval(30)
        store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 59))], at: now)
        XCTAssertEqual(onChangeCount, 1)
    }
}
