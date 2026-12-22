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

        state.recordOnline(level: 50, at: t0, powerSource: .rechargeable)
        XCTAssertNil(state.currentEstimate(isAsleep: false))

        for i in 1...5 {
            let changed = state.recordOnline(level: 50, at: t0.addingTimeInterval(Double(i) * 300), powerSource: .rechargeable)
            XCTAssertFalse(changed)
        }
        XCTAssertNil(state.currentEstimate(isAsleep: false))

        let tDrop1 = t0.addingTimeInterval(1800)
        let dropChanged = state.recordOnline(level: 49, at: tDrop1, powerSource: .rechargeable)
        XCTAssertTrue(dropChanged)

        guard let est1 = state.currentEstimate(isAsleep: false),
              let rate1 = est1.drainRatePerHour,
              let rem1 = est1.remainingSeconds else {
            return XCTFail("Expected drain estimate immediately on first valid percentage drop")
        }
        XCTAssertEqual(rate1, 2.0, accuracy: 0.05)
        XCTAssertEqual(rem1, 49.0 / 2.0 * 3600.0, accuracy: 60.0)
        XCTAssertFalse(est1.isPaused)

        for i in 1...10 {
            let changed = state.recordOnline(level: 49, at: tDrop1.addingTimeInterval(Double(i) * 300), powerSource: .rechargeable)
            XCTAssertFalse(changed, "Unchanged battery level must not trigger unnecessary estimate refreshes")
            XCTAssertEqual(state.currentEstimate(isAsleep: false)?.remainingSeconds, rem1)
        }

        let tDrop2 = tDrop1.addingTimeInterval(3300)
        let drop2Changed = state.recordOnline(level: 48, at: tDrop2, powerSource: .rechargeable)
        XCTAssertTrue(drop2Changed)
        XCTAssertNotEqual(state.currentEstimate(isAsleep: false)?.remainingSeconds, rem1)
    }

    func testFirstDropProducesImmediateProvisionalEstimateAndSecondDropSharpensAccuracy() {
        var state = BatteryDrainState()
        var now = t0

        state.recordOnline(level: 63, at: now, powerSource: .rechargeable)
        now = now.addingTimeInterval(180)
        state.recordOnline(level: 62, at: now, powerSource: .rechargeable)

        guard let provisional = state.currentEstimate(isAsleep: false),
              let provRate = provisional.drainRatePerHour else {
            return XCTFail("First valid drop must produce an immediate provisional estimate")
        }
        XCTAssertEqual(provRate, 20.0, accuracy: 0.1)
        XCTAssertTrue(state.anchorIsExactEdge)

        for _ in 0..<11 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 62, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 61, at: now, powerSource: .rechargeable)

        let refinedRate = state.currentEstimate(isAsleep: false)?.drainRatePerHour ?? 999
        XCTAssertLessThan(refinedRate, provRate * 0.4, "Second full-interval drop must rapidly sharpen provisional estimate")
    }

    func testDynamicAdaptationWhenKeyboardBacklightTurnsOnAndOff() {
        var state = BatteryDrainState()
        var now = t0

        state.recordOnline(level: 80, at: now, powerSource: .rechargeable)
        for _ in 0..<24 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 80, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 79, at: now, powerSource: .rechargeable)
        let baselineRate = state.currentEstimate(isAsleep: false)!.drainRatePerHour!
        XCTAssertLessThan(baselineRate, 0.6)

        // Backlight ON -> 6.0 %/hr
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 79, at: now, powerSource: .rechargeable)
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 78, at: now, powerSource: .rechargeable)
        let rateAfter1Spike = state.currentEstimate(isAsleep: false)!.drainRatePerHour!
        XCTAssertGreaterThan(rateAfter1Spike, 3.0)

        now = now.addingTimeInterval(300)
        state.recordOnline(level: 78, at: now, powerSource: .rechargeable)
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 77, at: now, powerSource: .rechargeable)
        let rateAfter2Spikes = state.currentEstimate(isAsleep: false)!.drainRatePerHour!
        XCTAssertGreaterThan(rateAfter2Spikes, 4.5)

        // Backlight OFF -> 0.5 %/hr
        for _ in 0..<23 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 77, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 76, at: now, powerSource: .rechargeable)
        let rateAfterSlowDrop = state.currentEstimate(isAsleep: false)!.drainRatePerHour!
        XCTAssertLessThan(rateAfterSlowDrop, 2.7)
    }

    func testO1VarianceHuberGuardSuppressesIsolatedExtremeOutlierButAdaptsOnConfirmedShift() {
        var state = BatteryDrainState()
        var now = t0

        // Establish a rock-steady 1.0 %/hr baseline over 4 drops (dropCount = 4, tiny variance)
        state.recordOnline(level: 90, at: now, powerSource: .rechargeable)
        for dropIdx in 1...4 {
            for _ in 0..<11 {
                now = now.addingTimeInterval(300)
                state.recordOnline(level: 90 - (dropIdx - 1), at: now, powerSource: .rechargeable)
            }
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 90 - dropIdx, at: now, powerSource: .rechargeable)
        }
        let steadyRate = state.currentEstimate(isAsleep: false)!.drainRatePerHour!
        XCTAssertEqual(steadyRate, 1.0, accuracy: 0.05)

        // 1st isolated extreme spike: drops 1% in 5 minutes (12.0 %/hr, z >> 2.5!)
        // Huber guard must heavily damp this isolated glitch so steady estimate stays near ~1.0 %/hr
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 85, at: now, powerSource: .rechargeable)
        let rateAfterSingleOutlier = state.currentEstimate(isAsleep: false)!.drainRatePerHour!
        XCTAssertLessThan(rateAfterSingleOutlier, 1.3, "Isolated extreme spike must be Huber-suppressed, got \(rateAfterSingleOutlier)")
        XCTAssertEqual(state.consecutiveOutlierCount, 1)

        // 2nd consecutive extreme drop in the SAME direction (another 5-min 12.0 %/hr drop -> e.g. RGB backlight truly ON!)
        // Must confirm regime shift and adapt rapidly!
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 84, at: now, powerSource: .rechargeable)
        let rateAfterConfirmedShift = state.currentEstimate(isAsleep: false)!.drainRatePerHour!
        XCTAssertGreaterThan(rateAfterConfirmedShift, 5.0, "Two consecutive extreme drops in same direction must confirm regime shift, got \(rateAfterConfirmedShift)")
        XCTAssertEqual(state.consecutiveOutlierCount, 0)
    }

    func testSleepFreezesRemainingEstimateAndExcludesSleepDurationFromActiveTime() {
        var state = BatteryDrainState()
        var now = t0

        state.recordOnline(level: 60, at: now, powerSource: .rechargeable)
        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 60, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 59, at: now, powerSource: .rechargeable)

        let beforeSleep = state.currentEstimate(isAsleep: false)!
        XCTAssertEqual(beforeSleep.drainRatePerHour!, 2.0, accuracy: 0.05)

        state.pauseTracking()
        let duringSleep = state.currentEstimate(isAsleep: true)!
        XCTAssertTrue(duringSleep.isPaused)
        XCTAssertEqual(duringSleep.remainingSeconds!, beforeSleep.remainingSeconds!, accuracy: 0.001)

        now = now.addingTimeInterval(12 * 3600)
        state.recordOnline(level: 59, at: now, powerSource: .rechargeable)
        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 59, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 58, at: now, powerSource: .rechargeable)

        let afterWakeDrop = state.currentEstimate(isAsleep: false)!
        XCTAssertEqual(afterWakeDrop.drainRatePerHour!, 2.0, accuracy: 0.05)
    }

    func testLargeMacSleepGapWithoutExplicitPauseDoesNotPolluteActiveTime() {
        var state = BatteryDrainState()
        var now = t0

        state.recordOnline(level: 70, at: now, powerSource: .rechargeable)
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 70, at: now, powerSource: .rechargeable)

        now = now.addingTimeInterval(8 * 3600)
        state.recordOnline(level: 70, at: now, powerSource: .rechargeable)

        for _ in 0..<4 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 70, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 69, at: now, powerSource: .rechargeable)

        XCTAssertEqual(state.currentEstimate(isAsleep: false)!.drainRatePerHour!, 2.0, accuracy: 0.05)
    }

    /// Wireless charge & bounce guard regression test:
    /// 1. +3%..+9% wireless voltage rebounds (even sustained > 10 min) NEVER wipe learned models.
    /// 2. +10%..+14% resting bounce that collapses back is cancelled; sustained >= 10 min active confirms & resets.
    /// 3. If no drop occurs after reset, estimate remains nil (never fabricated without a battery drop!).
    /// 4. Immediate reset on >= +15% jump; impossible -3% in 120s (90%/h) stays pending without shifting anchor.
    func testPlanBDelayedChargeConfirmationRejectsRestingBounceAndConfirmsSustainedActiveCharge() {
        var state = BatteryDrainState()
        var now = t0

        // Establish 1.0 %/hr at 58%
        state.recordOnline(level: 59, at: now, powerSource: .rechargeable)
        for _ in 0..<11 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 59, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 58, at: now, powerSource: .rechargeable)
        let learnedRate = state.currentEstimate(isAsleep: false)!.drainRatePerHour!
        XCTAssertEqual(learnedRate, 1.0, accuracy: 0.05)

        // 1. Real-world Akko +3%..+5% voltage rebound sustained for 20+ min active MUST NOT wipe learned model!
        now = now.addingTimeInterval(180)
        state.recordOnline(level: 61, at: now, powerSource: .rechargeable) // +3%
        XCTAssertNil(state.pendingChargeLevel, "+3% wireless rise must be ignored as voltage rebound")
        for _ in 0..<4 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 63, at: now, powerSource: .rechargeable) // +5% sustained 20 min
        }
        XCTAssertNil(state.pendingChargeLevel)
        XCTAssertEqual(state.anchorLevel, 58)
        XCTAssertEqual(state.currentEstimate(isAsleep: false)!.drainRatePerHour!, learnedRate, accuracy: 0.01)

        // 2a. +10% resting bounce that sits idle > 900s and collapses back to 58% -> cancelled cleanly
        now = now.addingTimeInterval(168)
        state.recordOnline(level: 68, at: now, powerSource: .rechargeable) // +10%
        XCTAssertEqual(state.pendingChargeLevel, 68)
        now = now.addingTimeInterval(930) // > 900s idle gap -> 0 active confirmation time added
        state.recordOnline(level: 68, at: now, powerSource: .rechargeable)
        XCTAssertEqual(state.pendingChargeActiveSeconds, 0)
        now = now.addingTimeInterval(31) // snaps back to 58%
        state.recordOnline(level: 58, at: now, powerSource: .rechargeable)
        XCTAssertNil(state.pendingChargeLevel)
        XCTAssertEqual(state.currentEstimate(isAsleep: false)!.drainRatePerHour!, learnedRate, accuracy: 0.01)

        // 2b. Genuine wall-charger +10% top-up (58% -> 68%) sustained across 10 full minutes of active use
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 68, at: now, powerSource: .rechargeable)
        XCTAssertEqual(state.pendingChargeLevel, 68)

        // After 5 active minutes -> still pending confirmation
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 68, at: now, powerSource: .rechargeable)
        XCTAssertNotNil(state.currentEstimate(isAsleep: false))

        // After 10 active minutes (total 600s) -> confirmed real charge -> resets to nil ("统计耗电中")!
        now = now.addingTimeInterval(300)
        let confirmedChanged = state.recordOnline(level: 68, at: now, powerSource: .rechargeable)
        XCTAssertTrue(confirmedChanged)
        XCTAssertNil(state.currentEstimate(isAsleep: false), "Confirmed charge must reset drain models to learning state")
        XCTAssertEqual(state.anchorLevel, 68)

        // 3. Another 15 minutes pass with NO battery drop -> MUST remain nil (never invent estimate without drop!)
        for _ in 0..<3 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 68, at: now, powerSource: .rechargeable)
        }
        XCTAssertNil(state.currentEstimate(isAsleep: false))

        // 4. Immediate >= +15% charge jump resets cleanly, and a physically impossible -3% snap-back
        //    in 120s (90%/h > 25%/h) right after reset is held in pendingDrop without dragging anchor down!
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 85, at: now, powerSource: .rechargeable) // +17% immediate reset -> acc = 0
        XCTAssertNil(state.emaDrainRatePerHour)
        now = now.addingTimeInterval(120)
        state.recordOnline(level: 82, at: now, powerSource: .rechargeable) // -3% in 120s = 90%/h!
        XCTAssertNil(state.emaDrainRatePerHour, "Implausible 90%/h snap-back must be rejected")
        XCTAssertEqual(state.anchorLevel, 85, "Suspicious dip must hold anchorLevel unchanged until confirmed")
        XCTAssertEqual(state.pendingDropLevel, 82)
    }

    func testDipAndReboundDoesNotPullAnchorDownOrTriggerFalseChargeReset() {
        var state = BatteryDrainState()
        var now = t0
        var events: [String] = []

        // Establish steady 1.0%/h at 56%
        state.recordOnline(level: 57, at: now, powerSource: .rechargeable)
        for _ in 0..<11 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 57, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(300)
        state.recordOnline(level: 56, at: now, powerSource: .rechargeable)
        let learnedRate = state.currentEstimate(isAsleep: false)!.drainRatePerHour!
        XCTAssertEqual(learnedRate, 1.0, accuracy: 0.05)

        // Active for 30 min at 56%, then temporary voltage dip 56% -> 53% (-3%) for 4 min, then rebound to 56%
        for _ in 0..<6 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 56, at: now, powerSource: .rechargeable)
        }
        now = now.addingTimeInterval(120)
        state.recordOnline(level: 53, at: now, powerSource: .rechargeable) { events.append($0.event) }
        XCTAssertEqual(state.anchorLevel, 56, "Transient -3% dip must not pull anchorLevel down")
        XCTAssertEqual(state.pendingDropLevel, 53)

        now = now.addingTimeInterval(240) // 4 min < 5 min confirmation threshold
        state.recordOnline(level: 53, at: now, powerSource: .rechargeable) { events.append($0.event) }
        XCTAssertEqual(state.anchorLevel, 56)

        // Voltage recovers to true 56% and stays at 56% for 30+ min
        now = now.addingTimeInterval(120)
        state.recordOnline(level: 56, at: now, powerSource: .rechargeable) { events.append($0.event) }
        XCTAssertNil(state.pendingDropLevel)
        XCTAssertEqual(state.anchorLevel, 56)
        XCTAssertEqual(events, ["drop_pending", "drop_rebounded"])

        for _ in 0..<6 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 56, at: now, powerSource: .rechargeable) { events.append($0.event) }
        }
        XCTAssertNotNil(state.currentEstimate(isAsleep: false), "Dip-and-rebound must never reset estimate to nil")
        XCTAssertEqual(state.currentEstimate(isAsleep: false)!.drainRatePerHour!, learnedRate, accuracy: 0.01)
    }

    func testSustainedMultiPercentDropConfirmsAfterFiveMinutesActive() {
        var state = BatteryDrainState()
        var now = t0
        var events: [String] = []

        // Start at 60%, active 1 hour, then drop straight to 57% (-3%) and stay at 57% for 5 min active
        state.recordOnline(level: 60, at: now, powerSource: .rechargeable)
        for _ in 0..<12 {
            now = now.addingTimeInterval(300)
            state.recordOnline(level: 60, at: now, powerSource: .rechargeable)
        }

        now = now.addingTimeInterval(300)
        state.recordOnline(level: 57, at: now, powerSource: .rechargeable) { events.append($0.event) }
        XCTAssertEqual(state.anchorLevel, 60)
        XCTAssertEqual(state.pendingDropLevel, 57)

        now = now.addingTimeInterval(300) // 5 min active at 57% -> confirms!
        let changed = state.recordOnline(level: 57, at: now, powerSource: .rechargeable) { events.append($0.event) }
        XCTAssertTrue(changed)
        XCTAssertNil(state.pendingDropLevel)
        XCTAssertEqual(state.anchorLevel, 57)
        XCTAssertNotNil(state.currentEstimate(isAsleep: false))
        XCTAssertEqual(events, ["drop_pending", "drop_confirmed"])
    }

    func testRollingDiagnosticLoggerWritesEventsPrunesAfterThreeDaysAndAvoidsSteadyPollSpam() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("batterymonitor-log-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!

        let logger = BatteryDiagnosticLogger(directory: tempDir, retentionDays: 3, calendar: cal)
        let d1 = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 10, minute: 0))!
        let d2 = cal.date(from: DateComponents(year: 2026, month: 12, day: 19, hour: 10, minute: 0))!
        let d3 = cal.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 10, minute: 0))!
        let d4 = cal.date(from: DateComponents(year: 2026, month: 12, day: 21, hour: 10, minute: 0))!

        logger.log(deviceID: keyboard.id, deviceName: keyboard.name, event: "level_changed", at: d1, level: 60)
        logger.log(deviceID: keyboard.id, deviceName: keyboard.name, event: "level_changed", at: d2, level: 59)
        logger.log(deviceID: keyboard.id, deviceName: keyboard.name, event: "level_changed", at: d3, level: 58)
        XCTAssertTrue(FileManager.default.fileExists(atPath: logger.logFileURL(for: d1).path))

        // Writing on Day 4 must prune Day 1 while retaining Days 2, 3, 4 (3 calendar days total)
        logger.log(deviceID: keyboard.id, deviceName: keyboard.name, event: "level_changed", at: d4, level: 57)
        XCTAssertFalse(FileManager.default.fileExists(atPath: logger.logFileURL(for: d1).path), "Logs older than 3 days must be pruned")
        XCTAssertTrue(FileManager.default.fileExists(atPath: logger.logFileURL(for: d2).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: logger.logFileURL(for: d3).path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: logger.logFileURL(for: d4).path))

        // End-to-end BatteryStore integration: steady 30s polls emit zero extra lines, while dip/rebound & USB charge log cleanly
        let suite = "test.drain.logger.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults, diagnosticLogger: logger, now: d4)
        var now = d4
        store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 56))], at: now)
        let logURL = logger.logFileURL(for: d4)
        let linesAfterInitial = try String(contentsOf: logURL, encoding: .utf8).split(separator: "\n").count

        // 10 unchanged 30s polls -> ZERO additional log lines
        for _ in 0..<10 {
            now = now.addingTimeInterval(30)
            store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 56))], at: now)
        }
        let linesAfterSteady = try String(contentsOf: logURL, encoding: .utf8).split(separator: "\n").count
        XCTAssertEqual(linesAfterSteady, linesAfterInitial, "Unchanged 30s polls must not spam diagnostic logs")

        // Dip 56 -> 53 -> 56 logs drop_pending and drop_rebounded
        now = now.addingTimeInterval(60)
        store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 53))], at: now)
        now = now.addingTimeInterval(60)
        store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 56))], at: now)

        let rawContent = try String(contentsOf: logURL, encoding: .utf8)
        XCTAssertTrue(rawContent.contains("\"event\":\"drop_pending\""))
        XCTAssertTrue(rawContent.contains("\"event\":\"drop_rebounded\""))
    }

    func testConfirmedUSBWiredChargingResetsOnUnplugWhenBatteryIncreased() {
        let suite = "test.drain.usbcharge.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults)
        var now = t0

        // Establish 2.0 %/hr at 59%
        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 60))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 60))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        }
        now = now.addingTimeInterval(300)
        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 59))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        XCTAssertNotNil(store.snapshot(for: keyboard.id)?.drainEstimate)

        // Plug in USB wired to Mac and charge up to 62% (+3%)
        now = now.addingTimeInterval(300)
        store.applyPollResults(
            [
                DriverPollResult(descriptor: keyboard, reading: .asleep),
                DriverPollResult(descriptor: wiredKeyboard, reading: .wiredCharging(level: 62)),
            ],
            attachedReceiverKeys: [keyboard.receiverKey, wiredKeyboard.receiverKey],
            at: now
        )
        XCTAssertTrue(store.snapshot(for: keyboard.id)?.isCharging == true)
        XCTAssertNil(store.snapshot(for: keyboard.id)?.drainEstimate)

        // Unplug USB cable and return to 2.4G wireless at 62% -> immediately resets to learning ("统计耗电中")!
        store.markReceiverDisconnected(vendorID: wiredKeyboard.vendorID, productID: wiredKeyboard.productID)
        now = now.addingTimeInterval(60)
        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 62))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        XCTAssertNil(store.snapshot(for: keyboard.id)?.drainEstimate, "Post-USB-charge unplug with higher % must reset immediately to learning state")

        // Stays in learning state if 15 min pass without a battery drop
        for _ in 0..<3 {
            now = now.addingTimeInterval(300)
            store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 62))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        }
        XCTAssertNil(store.snapshot(for: keyboard.id)?.drainEstimate)
    }

    func testZeroOverheadDailyActiveUsageTracksTodayYesterdayAndRollsOverAcrossDays() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        let day1Morning = cal.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 9, minute: 0))!

        var state = BatteryDrainState()
        // 30 minutes active on Day 1 (6 intervals of 5 min)
        state.recordOnline(level: 80, at: day1Morning, powerSource: .rechargeable, calendar: cal)
        for i in 1...6 {
            state.recordOnline(
                level: 80,
                at: day1Morning.addingTimeInterval(Double(i) * 300),
                powerSource: .rechargeable,
                calendar: cal
            )
        }
        XCTAssertEqual(state.activeUsageSecondsToday(at: day1Morning.addingTimeInterval(1800), calendar: cal), 1800, accuracy: 0.1)
        XCTAssertEqual(DeviceUsageFormatter.formatDuration(1800), "30分钟")
        XCTAssertEqual(DeviceUsageFormatter.formatDuration(9480), "2小时38分")

        // Large overnight sleep gap (> 900s) -> Day 2 morning: Day 1 moves to yesterday, Day 2 starts at 0!
        let day2Morning = cal.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 9, minute: 0))!
        state.recordOnline(level: 80, at: day2Morning, powerSource: .rechargeable, calendar: cal)
        XCTAssertEqual(state.activeUsageSecondsToday(at: day2Morning, calendar: cal), 0, accuracy: 0.1)
        XCTAssertEqual(state.activeUsageSecondsYesterday(at: day2Morning, calendar: cal), 1800, accuracy: 0.1)

        // 15 more active minutes on Day 2
        state.recordOnline(level: 80, at: day2Morning.addingTimeInterval(300), powerSource: .rechargeable, calendar: cal)
        state.recordOnline(level: 80, at: day2Morning.addingTimeInterval(600), powerSource: .rechargeable, calendar: cal)
        state.recordOnline(level: 80, at: day2Morning.addingTimeInterval(900), powerSource: .rechargeable, calendar: cal)
        XCTAssertEqual(state.activeUsageSecondsToday(at: day2Morning.addingTimeInterval(900), calendar: cal), 900, accuracy: 0.1)
        XCTAssertEqual(state.activeUsageSecondsYesterday(at: day2Morning.addingTimeInterval(900), calendar: cal), 1800, accuracy: 0.1)

        // Resetting drain models after charging must NOT wipe today's usage total!
        state.resetAll(anchorLevel: 100, at: day2Morning.addingTimeInterval(1200))
        XCTAssertEqual(state.activeUsageSecondsToday(at: day2Morning.addingTimeInterval(1200), calendar: cal), 900, accuracy: 0.1)
    }

    func testDailyRealWorldRuntimeTracksFullDayRolloverAndSlowMultiDayMouse() {
        var kb = BatteryDrainState()
        kb.recordOnline(level: 61, at: t0, powerSource: .rechargeable)
        kb.recordOnline(level: 58, at: t0.addingTimeInterval(14 * 3600), powerSource: .rechargeable)
        XCTAssertNil(kb.emaDailyDrainPerDay, "Half-day (< 20h) must not prematurely extrapolate daily drain")

        let t21h = t0.addingTimeInterval(20.8 * 3600)
        let settled = kb.recordOnline(level: 58, at: t21h, powerSource: .rechargeable)
        XCTAssertTrue(settled)
        guard let est = kb.currentEstimate(isAsleep: false),
              let dailyRate = est.dailyDrainRatePerDay,
              let realDays = est.realWorldRemainingDays else {
            return XCTFail("Expected daily real-world runtime after >= 20h with net battery drop")
        }
        XCTAssertEqual(dailyRate, 3.0 / (20.8 / 24.0), accuracy: 0.05)
        XCTAssertEqual(realDays, 58.0 / dailyRate, accuracy: 0.2)
        XCTAssertEqual(est.formattedRealWorldDays, "约 17天")

        let tNextDay = t21h.addingTimeInterval(24 * 3600)
        kb.recordOnline(level: 54, at: tNextDay, powerSource: .rechargeable)
        let estDay2 = kb.currentEstimate(isAsleep: false)!
        XCTAssertGreaterThan(estDay2.dailyDrainRatePerDay!, dailyRate)
        XCTAssertLessThan(estDay2.realWorldRemainingDays!, realDays)

        // Slow dry-cell mouse: 0% drop for 2 full days, -1% on Day 3 -> 0.33%/day -> > 99 days
        var mouse = BatteryDrainState()
        mouse.recordOnline(level: 88, at: t0, powerSource: .replaceableBattery)
        mouse.recordOnline(level: 88, at: t0.addingTimeInterval(24 * 3600), powerSource: .replaceableBattery)
        mouse.recordOnline(level: 88, at: t0.addingTimeInterval(48 * 3600), powerSource: .replaceableBattery)
        XCTAssertNil(mouse.emaDailyDrainPerDay)

        mouse.recordOnline(level: 87, at: t0.addingTimeInterval(72 * 3600), powerSource: .replaceableBattery)
        let mouseEst = mouse.currentEstimate(isAsleep: false)!
        XCTAssertEqual(mouseEst.dailyDrainRatePerDay!, 1.0 / 3.0, accuracy: 0.01)
        XCTAssertEqual(mouseEst.formattedRealWorldDays, "> 99天")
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
        XCTAssertNil(state.emaDailyDrainPerDay)
    }

    func testEstimateChineseFormattingUsesContinuousUsageAndRealStandbyWording() {
        let dual = BatteryDrainEstimate(
            drainRatePerHour: 4.5,
            remainingSeconds: 14 * 3600,
            isPaused: false,
            dailyDrainRatePerDay: 3.4,
            realWorldRemainingDays: 17.1
        )
        XCTAssertEqual(dual.compactContinuousLabel, "连续使用 约 14小时")
        XCTAssertEqual(dual.compactRealWorldLabel, "实际待机 约 17天")
        XCTAssertEqual(dual.tooltipText, "连续使用：约 14小时 · 4.5%/时\n实际待机：约 17天 · 3.4%/天")

        let shortKB = BatteryDrainEstimate(drainRatePerHour: 8.0, remainingSeconds: 2 * 3600 + 30 * 60, isPaused: false)
        XCTAssertEqual(shortKB.compactContinuousLabel, "连续使用 约 2小时30分")
        XCTAssertNil(shortKB.compactRealWorldLabel)
        XCTAssertEqual(shortKB.tooltipText, "连续使用：约 2小时30分 · 8.0%/时")

        let paused = BatteryDrainEstimate(
            drainRatePerHour: 4.5,
            remainingSeconds: 14 * 3600,
            isPaused: true,
            dailyDrainRatePerDay: 3.4,
            realWorldRemainingDays: 17.1
        )
        XCTAssertEqual(paused.compactContinuousLabel, "连续使用 约 14小时")
        XCTAssertEqual(paused.compactRealWorldLabel, "实际待机 约 17天")
        XCTAssertEqual(paused.tooltipText, "连续使用：约 14小时 · 休眠\n实际待机：约 17天 · 3.4%/天")
        XCTAssertFalse(paused.tooltipText.contains("已暂停计算"))
        XCTAssertFalse(paused.tooltipText.contains("含日常待机"))

        let huge = BatteryDrainEstimate(
            drainRatePerHour: 0.02,
            remainingSeconds: 150 * 86_400,
            isPaused: false,
            dailyDrainRatePerDay: 0.3,
            realWorldRemainingDays: 260.0
        )
        XCTAssertEqual(huge.formattedRemainingTime, "> 99天")
        XCTAssertEqual(huge.formattedRealWorldDays, "> 99天")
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

    // MARK: - BatteryStore Self-Healing, Bootstrapping, Persistence & Zero Churn

    func testStoreSelfHealsPoisoned60PercentPerHourPersistedStateAndBootstrapsBothHorizons() throws {
        let suite = "test.drain.selfheal.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        struct SeedPersistedDevice: Codable {
            let descriptor: DeviceDescriptor
            let lastLevel: Int?
            let lastUpdated: Date?
            let showInMenuBar: Bool
            let history: [BatterySample]
            let drainState: BatteryDrainState
        }

        let poisonedState = BatteryDrainState(
            anchorLevel: 58,
            anchorIsExactEdge: true,
            accumulatedActiveSeconds: 700,
            emaDrainRatePerHour: 60.0,
            dropCount: 1,
            cachedRemainingSeconds: 3480,
            lastEstimateUpdatedAt: t0.addingTimeInterval(18 * 3600)
        )
        let seedHistory = [
            BatterySample(timestamp: t0, level: 61),
            BatterySample(timestamp: t0.addingTimeInterval(600), level: 61),
            BatterySample(timestamp: t0.addingTimeInterval(1200), level: 60),
            BatterySample(timestamp: t0.addingTimeInterval(1800), level: 60),
            BatterySample(timestamp: t0.addingTimeInterval(2400), level: 60),
            BatterySample(timestamp: t0.addingTimeInterval(3000), level: 59),
            BatterySample(timestamp: t0.addingTimeInterval(3600), level: 59),
            BatterySample(timestamp: t0.addingTimeInterval(4200), level: 58),
            BatterySample(timestamp: t0.addingTimeInterval(17 * 3600), level: 58),
            BatterySample(timestamp: t0.addingTimeInterval(17 * 3600 + 168), level: 61),
            BatterySample(timestamp: t0.addingTimeInterval(17 * 3600 + 1100), level: 61),
            BatterySample(timestamp: t0.addingTimeInterval(17 * 3600 + 1131), level: 58),
            BatterySample(timestamp: t0.addingTimeInterval(21 * 3600), level: 58),
        ]

        let payload = try JSONEncoder().encode([
            SeedPersistedDevice(
                descriptor: keyboard,
                lastLevel: 58,
                lastUpdated: t0.addingTimeInterval(21 * 3600),
                showInMenuBar: true,
                history: seedHistory,
                drainState: poisonedState
            )
        ])
        defaults.set(payload, forKey: "batterymonitor.cachedDevices")

        let store = BatteryStore(defaults: defaults, now: t0.addingTimeInterval(21 * 3600 + 60))
        guard let est = store.snapshot(for: keyboard.id)?.drainEstimate else {
            return XCTFail("Expected self-healed dual-horizon estimate after cold load")
        }
        XCTAssertNotNil(est.drainRatePerHour)
        XCTAssertLessThan(est.drainRatePerHour!, 10.0)
        XCTAssertGreaterThan(est.remainingSeconds!, 5 * 3600)
        XCTAssertNotNil(est.dailyDrainRatePerDay)
        XCTAssertEqual(est.formattedRealWorldDays, "约 17天")
    }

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
        XCTAssertNotNil(est)
        XCTAssertEqual(est!.drainRatePerHour!, 2.0, accuracy: 0.05)
        XCTAssertTrue(est!.isPaused)
    }

    func testStoreTracksDrainFreezesOnSleepHidesWhenChargingAndPersistsAcrossRestart() {
        let suite = "test.drain.store.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults)
        var now = t0

        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 60))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        XCTAssertNil(store.snapshot(for: keyboard.id)?.drainEstimate)

        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 60))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        }
        now = now.addingTimeInterval(300)
        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 59))], attachedReceiverKeys: [keyboard.receiverKey], at: now)

        let onlineEst = store.snapshot(for: keyboard.id)?.drainEstimate
        XCTAssertNotNil(onlineEst)
        XCTAssertEqual(onlineEst!.drainRatePerHour!, 2.0, accuracy: 0.05)
        XCTAssertFalse(onlineEst!.isPaused)

        now = now.addingTimeInterval(300)
        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .asleep)], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        let asleepEst = store.snapshot(for: keyboard.id)?.drainEstimate
        XCTAssertNotNil(asleepEst)
        XCTAssertTrue(asleepEst!.isPaused)
        XCTAssertEqual(asleepEst!.remainingSeconds!, onlineEst!.remainingSeconds!, accuracy: 0.01)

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

        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 80))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        for _ in 0..<5 {
            now = now.addingTimeInterval(300)
            store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 80))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        }
        now = now.addingTimeInterval(300)
        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 79))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.history.count, 7)

        let after25h = now.addingTimeInterval(25 * 3600)
        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 78))], attachedReceiverKeys: [keyboard.receiverKey], at: after25h)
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

        store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 60))], at: now)
        for _ in 0..<59 {
            now = now.addingTimeInterval(30)
            store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 60))], at: now)
        }
        now = now.addingTimeInterval(30)
        store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 59))], at: now)
        XCTAssertNotNil(store.snapshot(for: keyboard.id)?.drainEstimate)

        var onChangeCount = 0
        store.onChange = { onChangeCount += 1 }
        for _ in 0..<9 {
            now = now.addingTimeInterval(30)
            store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 59))], at: now)
        }
        XCTAssertEqual(onChangeCount, 0, "Unchanged 30s polls must trigger zero store/UI churn even while accumulating todayActiveSeconds")
        XCTAssertGreaterThan(store.snapshot(for: keyboard.id)?.todayActiveSeconds ?? 0, 1800)

        now = now.addingTimeInterval(30)
        store.applyDeviceUpdates([DriverPollResult(descriptor: keyboard, reading: .online(level: 58))], at: now)
        XCTAssertEqual(onChangeCount, 1)
    }

    // MARK: - Dashboard Dual-Horizon Runtime UI Display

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

    func testDashboardDisplaysLearningContinuousUsageAndRealStandbyRuntimes() {
        let suite = "test.drain.ui.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = BatteryStore(defaults: defaults)
        var now = t0

        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 50))], attachedReceiverKeys: [keyboard.receiverKey], at: now)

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
            store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 50))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        }
        now = now.addingTimeInterval(300)
        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 49))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        vc.reloadData()

        let continuousOnlyText = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(continuousOnlyText.contains("连续使用 约 1天"))
        XCTAssertFalse(continuousOnlyText.contains("实际待机 "))

        now = t0.addingTimeInterval(24.5 * 3600)
        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .online(level: 47))], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        vc.reloadData()

        let dualText = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(dualText.contains("连续使用 "), "Expected continuous usage line, got: \(dualText)")
        XCTAssertTrue(dualText.contains("实际待机 约 "), "Expected real-world standby line, got: \(dualText)")

        now = now.addingTimeInterval(300)
        store.applyPollResults([DriverPollResult(descriptor: keyboard, reading: .asleep)], attachedReceiverKeys: [keyboard.receiverKey], at: now)
        vc.reloadData()

        let asleepText = collectLabels(in: vc.view).joined(separator: " | ")
        XCTAssertTrue(asleepText.contains("连续使用 "))
        XCTAssertTrue(asleepText.contains("实际待机 约 "))
    }
}
