import Foundation
import XCTest
@testable import BatteryCore

private final class MockInputActivitySource: InputActivitySource, @unchecked Sendable {
    var idleByKind: [PeripheralKind: TimeInterval] = [
        .keyboard: 120,
        .mouse: 120,
        .headset: 120,
        .gamepad: 120,
    ]

    func secondsSinceLastActivity(for kind: PeripheralKind) -> TimeInterval {
        idleByKind[kind] ?? 999
    }
}

final class WakeDetectorTests: XCTestCase {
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

    func testNoProbeWhenAllDevicesOnlineOrIdle() {
        let detector = SleepingDeviceWakeDetector()
        let activity = MockInputActivitySource()
        activity.idleByKind[.keyboard] = 0.5
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let onlineDevices = [
            DeviceSnapshot(descriptor: keyboard, state: .online, level: 64, lastUpdated: t0, history: []),
            DeviceSnapshot(descriptor: mouse, state: .online, level: 88, lastUpdated: t0, history: []),
        ]
        XCTAssertFalse(detector.hasSleepingDevices(onlineDevices))
        XCTAssertTrue(detector.deviceIDsNeedingWakeProbe(devices: onlineDevices, activitySource: activity, now: t0).isEmpty)

        // Sleeping keyboard, but user is idle (not typing) -> no USB probe
        activity.idleByKind[.keyboard] = 30.0
        let asleepDevices = [
            DeviceSnapshot(descriptor: keyboard, state: .asleep, level: 64, lastUpdated: t0, history: []),
        ]
        XCTAssertTrue(detector.hasSleepingDevices(asleepDevices))
        XCTAssertTrue(detector.deviceIDsNeedingWakeProbe(devices: asleepDevices, activitySource: activity, now: t0).isEmpty)
    }

    func testFreshActivityTriggersImmediateWakeProbeAndBacksOffIfStillAsleep() {
        let detector = SleepingDeviceWakeDetector()
        let activity = MockInputActivitySource()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        let asleepKeyboard = [
            DeviceSnapshot(descriptor: keyboard, state: .asleep, level: 64, lastUpdated: t0, history: []),
        ]

        // User presses a key -> triggers immediate wake probe
        activity.idleByKind[.keyboard] = 0.8
        let first = detector.deviceIDsNeedingWakeProbe(devices: asleepKeyboard, activitySource: activity, now: t0)
        XCTAssertEqual(first, [keyboard.id])

        // If external keyboard was switched OFF (user typing on built-in MacBook keyboard),
        // subsequent checks within 15s backoff do NOT spam USB probes
        let duringBackoff1 = detector.deviceIDsNeedingWakeProbe(
            devices: asleepKeyboard,
            activitySource: activity,
            now: t0.addingTimeInterval(5)
        )
        XCTAssertTrue(duringBackoff1.isEmpty)

        // After 15s -> 2nd probe allowed, next backoff becomes 60s
        let second = detector.deviceIDsNeedingWakeProbe(
            devices: asleepKeyboard,
            activitySource: activity,
            now: t0.addingTimeInterval(15)
        )
        XCTAssertEqual(second, [keyboard.id])

        let duringBackoff2 = detector.deviceIDsNeedingWakeProbe(
            devices: asleepKeyboard,
            activitySource: activity,
            now: t0.addingTimeInterval(15 + 30)
        )
        XCTAssertTrue(duringBackoff2.isEmpty)

        // After 60s -> 3rd probe allowed, next backoff becomes 300s
        let third = detector.deviceIDsNeedingWakeProbe(
            devices: asleepKeyboard,
            activitySource: activity,
            now: t0.addingTimeInterval(15 + 60)
        )
        XCTAssertEqual(third, [keyboard.id])

        // Once keyboard comes online, backoff resets so future sleep wakes immediately again
        let onlineKeyboard = [
            DeviceSnapshot(descriptor: keyboard, state: .online, level: 64, lastUpdated: t0, history: []),
        ]
        _ = detector.deviceIDsNeedingWakeProbe(
            devices: onlineKeyboard,
            activitySource: activity,
            now: t0.addingTimeInterval(80)
        )
        let afterRecovery = detector.deviceIDsNeedingWakeProbe(
            devices: asleepKeyboard,
            activitySource: activity,
            now: t0.addingTimeInterval(85)
        )
        XCTAssertEqual(afterRecovery, [keyboard.id])
    }

    func testTargetedStoreUpdatePreservesOtherDevicesState() {
        let suite = "test.targeted.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let store = BatteryStore(defaults: defaults)
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        store.applyPollResults(
            [
                DriverPollResult(descriptor: keyboard, reading: .online(level: 64)),
                DriverPollResult(descriptor: mouse, reading: .online(level: 88)),
            ],
            attachedReceiverKeys: [keyboard.receiverKey, mouse.receiverKey],
            at: t0
        )

        // Unsolicited Xiaomi 0x0A sleep push arrives -> ONLY mouse becomes asleep, keyboard stays online!
        store.applyDeviceUpdates(
            [DriverPollResult(descriptor: mouse, reading: .asleep)],
            at: t0.addingTimeInterval(10)
        )
        XCTAssertEqual(store.snapshot(for: mouse.id)?.state, .asleep)
        XCTAssertEqual(store.snapshot(for: mouse.id)?.level, 88)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.state, .online)
        XCTAssertEqual(store.snapshot(for: keyboard.id)?.level, 64)

        // Unsolicited Xiaomi 0x0A wake push arrives -> mouse immediately transitions back to online keeping 88%
        store.applyDeviceUpdates(
            [DriverPollResult(descriptor: mouse, reading: .onlinePendingLevel)],
            at: t0.addingTimeInterval(20)
        )
        XCTAssertEqual(store.snapshot(for: mouse.id)?.state, .online)
        XCTAssertEqual(store.snapshot(for: mouse.id)?.level, 88)
    }
}
