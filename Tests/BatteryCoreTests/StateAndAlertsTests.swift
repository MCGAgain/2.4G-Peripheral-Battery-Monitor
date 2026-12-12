import Foundation
import XCTest
@testable import BatteryCore

final class StateAndAlertsTests: XCTestCase {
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

    private func makeIsolatedDefaults() -> UserDefaults {
        let suite = "test.batterymonitor.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    func testTierAlertsFireOnceAt20_10_5WithExactCopy() {
        let eval = LowBatteryEvaluator()

        XCTAssertNil(eval.evaluate(device: keyboard, level: 21, enabled: true))

        let kb20 = eval.evaluate(device: keyboard, level: 20, enabled: true)
        XCTAssertEqual(kb20?.tier, 20)
        XCTAssertEqual(kb20?.level, 20)
        XCTAssertEqual(kb20?.title, "Akko Air 01 电量低")
        XCTAssertEqual(kb20?.body, "剩余 20%")

        XCTAssertNil(eval.evaluate(device: keyboard, level: 19, enabled: true))

        let kb10 = eval.evaluate(device: keyboard, level: 10, enabled: true)
        XCTAssertEqual(kb10?.tier, 10)
        XCTAssertEqual(kb10?.title, "Akko Air 01 电量过低")
        XCTAssertEqual(kb10?.body, "剩余 10%，建议充电")

        let kb5 = eval.evaluate(device: keyboard, level: 5, enabled: true)
        XCTAssertEqual(kb5?.tier, 5)
        XCTAssertEqual(kb5?.title, "Akko Air 01 电量即将耗尽")
        XCTAssertEqual(kb5?.body, "剩余 5%，请立即充电")

        // Dry-cell mouse wording differs ("更换电池")
        let ms10 = eval.evaluate(device: mouse, level: 10, enabled: true)
        XCTAssertEqual(ms10?.tier, 10)
        XCTAssertEqual(ms10?.title, "Mi Mouse 4 Pro 电量过低")
        XCTAssertEqual(ms10?.body, "剩余 10%，建议更换电池")

        let ms5 = eval.evaluate(device: mouse, level: 4, enabled: true)
        XCTAssertEqual(ms5?.tier, 5)
        XCTAssertEqual(ms5?.title, "Mi Mouse 4 Pro 电量即将耗尽")
        XCTAssertEqual(ms5?.body, "剩余 4%，请立即更换电池")
    }

    func testMultiTierJumpEmitsOnlyLowestTier() {
        let eval = LowBatteryEvaluator()
        XCTAssertNil(eval.evaluate(device: mouse, level: 26, enabled: true))

        // Drops straight across 20% and 10% to 8% -> only ONE alert for tier 10
        let alert = eval.evaluate(device: mouse, level: 8, enabled: true)
        XCTAssertEqual(alert?.tier, 10)
        XCTAssertEqual(alert?.level, 8)

        // Subsequent readings at 15% or 10% do NOT re-fire tier 20 or tier 10
        XCTAssertNil(eval.evaluate(device: mouse, level: 15, enabled: true))
        XCTAssertNil(eval.evaluate(device: mouse, level: 10, enabled: true))

        // Dropping to 5% still triggers tier 5
        let alert5 = eval.evaluate(device: mouse, level: 5, enabled: true)
        XCTAssertEqual(alert5?.tier, 5)
    }

    func testDryCellVoltageBounceHysteresis() {
        let eval = LowBatteryEvaluator()
        XCTAssertEqual(eval.evaluate(device: mouse, level: 20, enabled: true)?.tier, 20)
        // Bounce up to 25 (<= 20 + 5) does not reset tier 20
        XCTAssertNil(eval.evaluate(device: mouse, level: 21, enabled: true))
        XCTAssertNil(eval.evaluate(device: mouse, level: 25, enabled: true))
        XCTAssertNil(eval.evaluate(device: mouse, level: 19, enabled: true))
        // Rise strictly above 25 (> 20 + 5) resets tier 20
        XCTAssertNil(eval.evaluate(device: mouse, level: 26, enabled: true))
        XCTAssertEqual(eval.evaluate(device: mouse, level: 20, enabled: true)?.tier, 20)
    }

    func testDisabledAlertsSuppressOutput() {
        let eval = LowBatteryEvaluator()
        XCTAssertNil(eval.evaluate(device: keyboard, level: 5, enabled: false))
    }

    func testMultiDeviceStateTransitionsSleepPreserveAndUnplug() {
        let defaults = makeIsolatedDefaults()
        let store = BatteryStore(defaults: defaults)
        var emittedAlerts: [LowBatteryAlert] = []
        store.onAlert = { emittedAlerts.append($0) }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        store.applyPollResults(
            [
                DriverPollResult(descriptor: keyboard, reading: .online(level: 64)),
                DriverPollResult(descriptor: mouse, reading: .online(level: 88)),
            ],
            attachedReceiverKeys: [keyboard.receiverKey, mouse.receiverKey],
            at: t0
        )

        XCTAssertEqual(store.devices.count, 2)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.state, .online)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.level, 64)
        XCTAssertEqual(store.snapshot(for: mouse.id)?.state, .online)
        XCTAssertEqual(store.snapshot(for: mouse.id)?.level, 88)

        // Mouse enters sleep, keyboard emits ignored glitch -> mouse keeps 88% dimmed, keyboard keeps 64% online
        store.applyPollResults(
            [
                DriverPollResult(descriptor: keyboard, reading: .ignored),
                DriverPollResult(descriptor: mouse, reading: .asleep),
            ],
            attachedReceiverKeys: [keyboard.receiverKey, mouse.receiverKey],
            at: t0.addingTimeInterval(60)
        )
        XCTAssertEqual(store.snapshot(for: mouse.id)?.state, .asleep)
        XCTAssertEqual(store.snapshot(for: mouse.id)?.level, 88)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.state, .online)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.level, 64)

        // Physically unplug ONLY the mouse receiver -> mouse becomes disconnected (level nil), keyboard stays online
        store.applyPollResults(
            [
                DriverPollResult(descriptor: keyboard, reading: .online(level: 19)),
            ],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: t0.addingTimeInterval(120)
        )
        XCTAssertEqual(store.snapshot(for: mouse.id)?.state, .disconnected)
        XCTAssertNil(store.snapshot(for: mouse.id)?.level)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.state, .online)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.level, 19)
        XCTAssertEqual(emittedAlerts.count, 1)
        XCTAssertEqual(emittedAlerts[0].tier, 20)
    }

    func testColdStartCacheVisibilityToggleAndRemoveDevice() {
        let defaults = makeIsolatedDefaults()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let store1 = BatteryStore(defaults: defaults)
        store1.applyPollResults(
            [
                DriverPollResult(descriptor: keyboard, reading: .online(level: 64)),
                DriverPollResult(descriptor: mouse, reading: .online(level: 88)),
            ],
            attachedReceiverKeys: [keyboard.receiverKey, mouse.receiverKey],
            at: t0
        )
        store1.setShowInMenuBar(false, for: mouse.id)
        store1.layout = .compactStacked
        XCTAssertEqual(store1.menuBarDevices.map(\.descriptor.id), [keyboard.id])

        // Cold restart restores cached devices as asleep with persisted levels and menu bar visibility
        let store2 = BatteryStore(defaults: defaults)
        XCTAssertEqual(store2.layout, .compactStacked)
        XCTAssertEqual(store2.snapshot(for: keyboard.id)?.state, .asleep)
        XCTAssertEqual(store2.snapshot(for: keyboard.id)?.level, 64)
        XCTAssertEqual(store2.snapshot(for: mouse.id)?.state, .asleep)
        XCTAssertEqual(store2.snapshot(for: mouse.id)?.level, 88)
        XCTAssertEqual(store2.menuBarDevices.map(\.descriptor.id), [keyboard.id])

        // Removing a device forgets it from active and cached lists
        store2.removeDevice(id: mouse.id)
        XCTAssertNil(store2.snapshot(for: mouse.id))
        let store3 = BatteryStore(defaults: defaults)
        XCTAssertNil(store3.snapshot(for: mouse.id))
        XCTAssertNotNil(store3.snapshot(for: keyboard.id))
    }

    func testHistoryRingBufferCapsAt48Samples() {
        let defaults = makeIsolatedDefaults()
        let store = BatteryStore(defaults: defaults, historyLimit: 48)
        let base = Date(timeIntervalSince1970: 1_700_000_000)

        for i in 0..<60 {
            let level = 100 - (i % 50)
            store.applyPollResults(
                [DriverPollResult(descriptor: keyboard, reading: .online(level: level))],
                attachedReceiverKeys: [keyboard.receiverKey],
                at: base.addingTimeInterval(Double(i) * 600)
            )
        }

        let history = store.snapshot(for: keyboard.id)?.history ?? []
        XCTAssertEqual(history.count, 48)
        XCTAssertEqual(history.first?.timestamp, base.addingTimeInterval(12 * 600))
        XCTAssertEqual(history.last?.timestamp, base.addingTimeInterval(59 * 600))
    }

    func test24GBatteryRiseDoesNotInferChargingAndWiredUSBCorrelatesSeamlessly() {
        let defaults = makeIsolatedDefaults()
        let store = BatteryStore(defaults: defaults)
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

        // 1. 2.4G mode rising 60% -> 65% must NOT infer charging (2.4G charging heuristic removed)
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 60))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: t0
        )
        store.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 65))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: t0.addingTimeInterval(60)
        )
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.isCharging, false)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.isWired, false)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.localizedStatusLabel, "2.4G · 在线")

        // 2. Flip keyboard switch to USB wired: dongle reports asleep + 0x38EE:0x0005 enumerates
        store.applyPollResults(
            [
                DriverPollResult(descriptor: keyboard, reading: .asleep),
                DriverPollResult(descriptor: wiredKeyboard, reading: .wiredCharging(level: nil)),
            ],
            attachedReceiverKeys: [keyboard.receiverKey, wiredKeyboard.receiverKey],
            at: t0.addingTimeInterval(120)
        )
        // Must correlate into ONE single device card (no duplicate Akko Air 01!)
        XCTAssertEqual(store.devices.count, 1)
        let wiredSnap = store.snapshot(for: keyboard.id)
        XCTAssertEqual(wiredSnap?.state, .online)
        XCTAssertEqual(wiredSnap?.isWired, true)
        XCTAssertEqual(wiredSnap?.isCharging, true)
        XCTAssertNil(wiredSnap?.level)
        XCTAssertEqual(wiredSnap?.localizedStatusLabel, "USB 有线 · 充电中")

        // 3. Fast 30s 2.4G dongle poll reporting .asleep must NOT clobber active USB wired charging
        store.applyDeviceUpdates(
            [DriverPollResult(descriptor: keyboard, reading: .asleep)],
            at: t0.addingTimeInterval(150)
        )
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.state, .online)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.isWired, true)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.isCharging, true)

        // 4. Flip keyboard back to 2.4G: wired USB detaches immediately -> clears charging & restores cached 65%
        store.markReceiverDisconnected(vendorID: 0x38EE, productID: 0x0005)
        let afterUnplug = store.snapshot(for: keyboard.id)
        XCTAssertEqual(afterUnplug?.isWired, false)
        XCTAssertEqual(afterUnplug?.isCharging, false)
        XCTAssertEqual(afterUnplug?.level, 65)

        // 5. Fresh 2.4G poll brings back charged level 92%
        store.applyDeviceUpdates(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 92))],
            at: t0.addingTimeInterval(160)
        )
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.state, .online)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.isWired, false)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.isCharging, false)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.level, 92)
    }

    func testStandaloneWiredKeyboardWithoutMatchingWirelessDeviceIsIgnored() {
        let defaults = makeIsolatedDefaults()
        let store = BatteryStore(defaults: defaults)
        let wiredOnly = DeviceDescriptor(
            id: "rongyuan-wired:38ee:0009:kb",
            name: "Akko Wired",
            kind: .keyboard,
            powerSource: .rechargeable,
            vendorID: 0x38EE,
            productID: 0x0009,
            transportLabel: "USB 有线"
        )
        store.applyPollResults(
            [DriverPollResult(descriptor: wiredOnly, reading: .wiredCharging(level: nil))],
            attachedReceiverKeys: [wiredOnly.receiverKey],
            at: Date()
        )
        XCTAssertTrue(store.devices.isEmpty, "Purely wired keyboards without a paired 2.4G wireless device must not clutter the battery list")
    }

    func testReplaceableBatteryJumpTriggersReplacementEventAndResetsHistory() {
        let defaults = makeIsolatedDefaults()
        let store = BatteryStore(defaults: defaults)
        var replacedEvents: [BatteryReplacedEvent] = []
        store.onBatteryReplaced = { replacedEvents.append($0) }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Old battery draining 30% -> 18%
        store.applyPollResults(
            [DriverPollResult(descriptor: mouse, reading: .online(level: 30))],
            attachedReceiverKeys: [mouse.receiverKey],
            at: t0
        )
        store.applyPollResults(
            [DriverPollResult(descriptor: mouse, reading: .online(level: 18))],
            attachedReceiverKeys: [mouse.receiverKey],
            at: t0.addingTimeInterval(600)
        )
        XCTAssertEqual(store.snapshot(for: mouse.id)?.history.count, 2)

        // Normal dry-cell voltage rebound (+3%: 18 -> 21) does NOT trigger replacement or charging
        store.applyPollResults(
            [DriverPollResult(descriptor: mouse, reading: .online(level: 21))],
            attachedReceiverKeys: [mouse.receiverKey],
            at: t0.addingTimeInterval(900)
        )
        XCTAssertTrue(replacedEvents.isEmpty)
        XCTAssertEqual(store.snapshot(for: mouse.id)?.isCharging, false)

        // User removes battery (0x0A asleep push) then inserts fresh AA battery -> 98% (+77% jump!)
        store.applyDeviceUpdates(
            [DriverPollResult(descriptor: mouse, reading: .asleep)],
            at: t0.addingTimeInterval(950)
        )
        store.applyDeviceUpdates(
            [DriverPollResult(descriptor: mouse, reading: .online(level: 98))],
            at: t0.addingTimeInterval(960)
        )

        XCTAssertEqual(replacedEvents.count, 1)
        XCTAssertEqual(replacedEvents[0].deviceID, mouse.id)
        XCTAssertEqual(replacedEvents[0].previousLevel, 21)
        XCTAssertEqual(replacedEvents[0].newLevel, 98)
        // Dry-cell mouse never marks isCharging
        XCTAssertEqual(store.snapshot(for: mouse.id)?.isCharging, false)
        // History resets cleanly to the new battery's starting sample
        XCTAssertEqual(store.snapshot(for: mouse.id)?.history.count, 1)
        XCTAssertEqual(store.snapshot(for: mouse.id)?.history.first?.level, 98)
    }

    func testColdStartCachedLevelDoesNotFalselyTriggerChargingOnFirstLiveRead() {
        let defaults = makeIsolatedDefaults()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let firstStore = BatteryStore(defaults: defaults)
        firstStore.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 60))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: t0
        )

        // Simulate app relaunch the next morning after charging overnight and unplugging at 100%
        let relaunched = BatteryStore(defaults: defaults)
        relaunched.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 100))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: t0.addingTimeInterval(36_000)
        )
        XCTAssertEqual(relaunched.snapshot(for: keyboard.id)?.isCharging, false)
        // A repeated 100% poll also remains not charging
        relaunched.applyPollResults(
            [DriverPollResult(descriptor: keyboard, reading: .online(level: 100))],
            attachedReceiverKeys: [keyboard.receiverKey],
            at: t0.addingTimeInterval(36_060)
        )
        XCTAssertEqual(relaunched.snapshot(for: keyboard.id)?.isCharging, false)
    }
}
