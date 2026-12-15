import AppKit
import Foundation
import XCTest
@testable import BatteryCore
@testable import BatteryUI

final class BatteryDrainEstimatorTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_750_000_000)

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

    func testSteadyActiveDrainRefreshesOnlyOnBatteryDropAndZeroWorkOnSteadySyncs() {
        var state = BatteryDrainState()

        // First online reading sets anchor at 50% (no estimate yet)
        state.recordOnline(level: 50, at: t0, powerSource: .rechargeable)
        XCTAssertNil(state.currentEstimate(isAsleep: false))

        // Online syncs every 5 min (300s); after 30 min (1800s), drops 50% -> 49% => 2.0 %/hr
        for i in 1...5 {
            let changed = state.recordOnline(level: 50, at: t0.addingTimeInterval(Double(i) * 300), powerSource: .rechargeable)
            XCTAssertFalse(changed)
        }
        XCTAssertNil(state.currentEstimate(isAsleep: false))

        let tDrop1 = t0.addingTimeInterval(1800)
        let dropChanged = state.recordOnline(level: 49, at: tDrop1, powerSource: .rechargeable)
        XCTAssertTrue(dropChanged)

        guard let est1 = state.currentEstimate(isAsleep: false) else {
            return XCTFail("Expected drain estimate immediately on first valid percentage drop")
        }
        XCTAssertEqual(est1.drainRatePerHour, 2.0, accuracy: 0.05)
        // 49% at 2%/hr = 24.5 hours = 88200s
        XCTAssertEqual(est1.remainingSeconds, 49.0 / 2.0 * 3600.0, accuracy: 60.0)
        XCTAssertFalse(est1.isPaused)

        // While battery level stays unchanged at 49%, estimate is NOT recomputed on intermediate syncs
        for i in 1...10 {
            let changed = state.recordOnline(level: 49, at: tDrop1.addingTimeInterval(Double(i) * 300), powerSource: .rechargeable)
            XCTAssertFalse(changed, "Unchanged battery level must not trigger unnecessary estimate refreshes")
            XCTAssertEqual(state.currentEstimate(isAsleep: false)?.remainingSeconds, est1.remainingSeconds)
        }

        // Next real drop (49% -> 48%) refreshes remaining time cleanly
        let tDrop2 = tDrop1.addingTimeInterval(1800 + 300 * 5) // wait: continue from i=10 (+3000s) -> +300s = 3300s
        let drop2Changed = state.recordOnline(level: 48, at: tDrop2, powerSource: .rechargeable)
        XCTAssertTrue(drop2Changed)
        XCTAssertNotEqual(state.currentEstimate(isAsleep: false)?.remainingSeconds, est1.remainingSeconds)
    }

    func testFirstDropProducesImmediateProvisionalEstimateAndSecondDropSharpensAccuracy() {
        var state = BatteryDrainState()
        var now = t0

        // Even a single drop after 2 minutes (120s >= 60s) immediately produces a provisional estimate
        state.recordOnline(level: 63, at: now, powerSource: .rechargeable)
        now = now.addingTimeInterval(120)
        state.recordOnline(level: 62, at: now, powerSource: .rechargeable)

        guard let provisional = state.currentEstimate(isAsleep: false) else {
            return XCTFail("First valid drop (>= 60s) must produce an immediate provisional estimate")
        }
        XCTAssertGreaterThan(provisional.drainRatePerHour, 0)
        XCTAssertTrue(state.anchorIsExactEdge)

        // Second drop is a full 1-hour (3600s) exact interval -> 1.0 %/hr; fast lock-on pulls estimate sharply down
        for _ in 0..<11 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 62, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 61, at: now, powerSource: .rechargeable)

        let refined = state.currentEstimate(isAsleep: false)!
        XCTAssertLessThan(refined.drainRatePerHour, provisional.drainRatePerHour * 0.4, "Second full-interval drop must rapidly sharpen provisional estimate")
    }

    func testDynamicAdaptationWhenKeyboardBacklightTurnsOnAndOff() {
        var state = BatteryDrainState()
        var now = t0

        // Baseline: backlight OFF -> 1% every 2 hours (0.5 %/hr)
        state.recordOnline(level: 80, at: now, powerSource: .rechargeable)
        for _ in 0..<24 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 80, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 79, at: now, powerSource: .rechargeable)
        let baselineRate = state.currentEstimate(isAsleep: false)!.drainRatePerHour
        XCTAssertLessThan(baselineRate, 0.6)

        // User turns ON full RGB backlight -> drops 1% in 10 minutes (6.0 %/hr)!
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 79, at: now, powerSource: .rechargeable)
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 78, at: now, powerSource: .rechargeable)

        let rateAfter1Spike = state.currentEstimate(isAsleep: false)!.drainRatePerHour
        XCTAssertGreaterThan(rateAfter1Spike, 3.0, "Backlight ON must adapt rapidly, got \(rateAfter1Spike)")

        // Second 10-minute drop brings rate near ~4.8-5.5 %/hr
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 78, at: now, powerSource: .rechargeable)
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 77, at: now, powerSource: .rechargeable)
        let rateAfter2Spikes = state.currentEstimate(isAsleep: false)!.drainRatePerHour
        XCTAssertGreaterThan(rateAfter2Spikes, 4.5)

        // User turns backlight OFF -> stays at 77% for 2 hours, then drops to 76% (0.5 %/hr)
        for _ in 0..<23 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 77, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 76, at: now, powerSource: .rechargeable)

        let rateAfterSlowDrop = state.currentEstimate(isAsleep: false)!.drainRatePerHour
        XCTAssertLessThan(rateAfterSlowDrop, 2.7, "Backlight OFF drop must adapt rate rapidly downward, got \(rateAfterSlowDrop)")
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

        // Device goes asleep for 12 hours: estimate stays frozen and marked paused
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

        let afterWakeDrop = state.currentEstimate(isAsleep: false)!
        XCTAssertEqual(afterWakeDrop.drainRatePerHour, 2.0, accuracy: 0.05)
    }

    func testLargeMacSleepGapWithoutExplicitPauseDoesNotPolluteActiveTime() {
        var state = BatteryDrainState()
        var now = t0

        state.recordOnline(level: 70, at: now, powerSource: .rechargeable)
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 70, at: now, powerSource: .rechargeable) // 5m active

        // Suddenly 8 hours jump (Mac slept overnight without poll)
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

    func testSmallBounceIgnoredWhileRiseOfThreePercentOrMoreResetsDrainCalculation() {
        var state = BatteryDrainState()
        var now = t0

        // Establish ~1.0 %/hr on device
        state.recordOnline(level: 88, at: now, powerSource: .rechargeable)
        for _ in 0..<11 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 88, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 87, at: now, powerSource: .rechargeable)
        let learnedRate = state.currentEstimate(isAsleep: false)!.drainRatePerHour
        XCTAssertEqual(learnedRate, 1.0, accuracy: 0.05)

        // Small +1%..+2% bounce (87 -> 88 -> 89): ignored without wiping drain model
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 88, at: now, powerSource: .rechargeable)
        XCTAssertEqual(state.currentEstimate(isAsleep: false)!.drainRatePerHour, learnedRate, accuracy: 0.01)
        XCTAssertEqual(state.anchorLevel, 87)

        now = now.addingTimeInterval(300)
        state.recordOnline(level: 89, at: now, powerSource: .rechargeable)
        XCTAssertEqual(state.currentEstimate(isAsleep: false)!.drainRatePerHour, learnedRate, accuracy: 0.01)
        XCTAssertEqual(state.anchorLevel, 87)

        // Significant rise >= +3% (87 -> 90): detected as charged -> clears old drain data and starts fresh!
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 90, at: now, powerSource: .rechargeable)
        XCTAssertNil(state.currentEstimate(isAsleep: false), "Battery rise >= +3% must clear old drain data and restart fresh")
        XCTAssertNil(state.emaDrainRatePerHour)
        XCTAssertEqual(state.anchorLevel, 90)
        XCTAssertEqual(state.dropCount, 0)

        // Same >= +3% reset also applies to replaceable-battery devices
        var dryCell = BatteryDrainState()
        dryCell.recordOnline(level: 50, at: now, powerSource: .replaceableBattery)
        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            dryCell.recordOnline(level: 50, at: now, powerSource: .replaceableBattery)
        }
        now = now.addingTimeInterval(300)
        dryCell.recordOnline(level: 49, at: now, powerSource: .replaceableBattery)
        XCTAssertNotNil(dryCell.currentEstimate(isAsleep: false))

        now = now.addingTimeInterval(300)
        dryCell.recordOnline(level: 53, at: now, powerSource: .replaceableBattery) // +4% >= +3%
        XCTAssertNil(dryCell.currentEstimate(isAsleep: false))
        XCTAssertEqual(dryCell.anchorLevel, 53)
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

    // MARK: - BatteryStore Integration, Bootstrapping, Persistence & Zero Churn

    func testStoreBootstrapsDrainEstimateFromExistingPersistedHistoryOnColdLoad() throws {
        let suite = "test.drain.bootstrap.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        struct SeedPersistedDevice: Codable {
            let descriptor: DeviceDescriptor
            let lastLevel: Int?
            let lastUpdated: Date?
            let showInMenuBar: Bool
            let history: [BatterySample]
        }

        // Persisted history has a 30-min 1% drop (64% -> 63%) but no drainState yet
        let seedHistory = [
            BatterySample(timestamp: t0, level: 64),
            BatterySample(timestamp: t0.addingTimeInterval(600), level: 64),
            BatterySample(timestamp: t0.addingTimeInterval(1200), level: 64),
            BatterySample(timestamp: t0.addingTimeInterval(1800), level: 63),
        ]
        let payload = try JSONEncoder().encode([
            SeedPersistedDevice(
                descriptor: keyboard,
                lastLevel: 63,
                lastUpdated: t0.addingTimeInterval(1800),
                showInMenuBar: true,
                history: seedHistory
            )
        ])
        defaults.set(payload, forKey: "batterymonitor.cachedDevices")

        let store = BatteryStore(defaults: defaults, now: t0.addingTimeInterval(1900))
        let est = store.snapshot(for: keyboard.id)?.drainEstimate
        XCTAssertNotNil(est, "Cold load should bootstrap drain estimate immediately when persisted history already contains a drop")
        XCTAssertEqual(est!.drainRatePerHour, 2.0, accuracy: 0.05)
        XCTAssertTrue(est!.isPaused)
    }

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

        store.pauseActiveTracking()
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.drainEstimate?.remainingSeconds, onlineEst!.remainingSeconds)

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

        let reloaded = BatteryStore(defaults: defaults, now: now.addingTimeInterval(60))
        let reloadedSnap = reloaded.snapshot(for: keyboard.id)
        XCTAssertNotNil(reloadedSnap?.drainEstimate)
        XCTAssertEqual(reloadedSnap?.drainEstimate?.drainRatePerHour ?? 0, 2.0, accuracy: 0.05)
        XCTAssertTrue(reloadedSnap?.drainEstimate?.isPaused == true)
        XCTAssertFalse(reloadedSnap?.history.isEmpty ?? true)
    }

    func testStorePrunesStaleHistoryOlderThan24HoursAndStaleDrainOlderThan7Days() {
        let suite = "test.drain.prune.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults)
        var now = t0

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

        let after25h = now.addingTimeInterval(25 * 3600)
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 78))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: after25h
        )
        let prunedHistory = store.snapshot(for: keyboard.id)?.history ?? []
        XCTAssertEqual(prunedHistory.count, 1)
        XCTAssertEqual(prunedHistory.first?.level, 78)

        let after8Days = after25h.addingTimeInterval(8 * 86_400)
        let expiredReload = BatteryStore(defaults: defaults, now: after8Days)
        let snap = expiredReload.snapshot(for: keyboard.id)
        XCTAssertNotNil(snap)
        XCTAssertTrue(snap?.history.isEmpty == true)
        XCTAssertNil(snap?.drainEstimate)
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

    func testFast30SecondPollsWithUnchangedLevelProduceZeroStoreChurnUntilDrop() {
        let suite = "test.drain.nochurn.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults)
        var now = t0

        // Establish rate (60% -> 59% in 30m)
        store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 60))], at: now)
        for _ in 0..<59 {
            now = now.addingTimeInterval(30)
            store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 60))], at: now)
        }
        now = now.addingTimeInterval(30)
        store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 59))], at: now)
        XCTAssertNotNil(store.snapshot(for: keyboard.id)?.drainEstimate)

        // 9 consecutive 30s polls at 59% (4.5m < 5m history sampleMinInterval) -> 0 store.onChange emissions
        var onChangeCount = 0
        store.onChange = { onChangeCount += 1 }
        for _ in 0..<9 {
            now = now.addingTimeInterval(30)
            store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 59))], at: now)
        }
        XCTAssertEqual(onChangeCount, 0, "Unchanged 30s polls must trigger zero store/UI churn")

        // When battery actually drops 59% -> 58%, store refreshes immediately once
        now = now.addingTimeInterval(30)
        store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 58))], at: now)
        XCTAssertEqual(onChangeCount, 1)
    }

    // MARK: - Dashboard Runtime UI Display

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
        XCTAssertTrue(learningText.contains("统计耗电中"))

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
        XCTAssertTrue(onlineText.contains("2.0%/时"))
        XCTAssertTrue(onlineText.contains("约 1天"))

        now = now.addingTimeInterval(300)
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .asleep)],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: now
        )
        vc.reloadData()

        let asleepText = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(asleepText.contains("约 1天"))
        XCTAssertFalse(asleepText.contains("2.0%/时"))
    }
}
