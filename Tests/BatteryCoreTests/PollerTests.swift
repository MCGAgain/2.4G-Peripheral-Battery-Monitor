import Foundation
import XCTest
@testable import BatteryCore

private final class MockScanner: PeripheralScanner, @unchecked Sendable {
    private let lock = NSLock()
    var scanCount = 0
    var nextResults: [DriverPollResult] = []
    var nextAttached: Set<String> = []

    func scanAndPoll(registry: DriverRegistry) -> (results: [DriverPollResult], attachedReceiverKeys: Set<String>) {
        lock.lock()
        defer { lock.unlock() }
        scanCount += 1
        return (nextResults, nextAttached)
    }

    func getScanCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return scanCount
    }
}

final class PollerTests: XCTestCase {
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
        let suite = "test.poller.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return BatteryStore(defaults: defaults)
    }

    func testRefreshUpdatesDevicesAndReconcilesUnpluggedReceiver() {
        let store = makeIsolatedStore()
        let scanner = MockScanner()
        scanner.nextResults = [
            DriverPollResult(descriptor: keyboard, reading: .online(level: 64)),
            DriverPollResult(descriptor: mouse, reading: .online(level: 88)),
        ]
        scanner.nextAttached = [keyboard.receiverKey, mouse.receiverKey]

        let poller = PeripheralPoller(
            store: store,
            scanner: scanner,
            pollInterval: 60,
            leeway: 1,
            debounceInterval: 5,
            enableHotPlugWatcher: false
        )

        let exp1 = expectation(description: "first refresh")
        store.onChange = { exp1.fulfill() }
        poller.refreshNow(force: true)
        wait(for: [exp1], timeout: 2.0)

        XCTAssertEqual(store.snapshot(for: keyboard.id)?.level, 64)
        XCTAssertEqual(store.snapshot(for: mouse.id)?.level, 88)

        // Simulate mouse receiver unplugged on next poll
        scanner.nextResults = [
            DriverPollResult(descriptor: keyboard, reading: .online(level: 63)),
        ]
        scanner.nextAttached = [keyboard.receiverKey]

        let exp2 = expectation(description: "second refresh")
        store.onChange = { exp2.fulfill() }
        poller.refreshNow(force: true)
        wait(for: [exp2], timeout: 2.0)

        XCTAssertEqual(store.snapshot(for: keyboard.id)?.level, 63)
        XCTAssertEqual(store.snapshot(for: mouse.id)?.state, .disconnected)
        XCTAssertNil(store.snapshot(for: mouse.id)?.level)
    }

    func testDebounceSkipsRapidNonForcedCallsButAllowsForced() {
        let store = makeIsolatedStore()
        let scanner = MockScanner()
        scanner.nextResults = [DriverPollResult(descriptor: keyboard, reading: .online(level: 64))]
        scanner.nextAttached = [keyboard.receiverKey]

        let poller = PeripheralPoller(
            store: store,
            scanner: scanner,
            pollInterval: 60,
            leeway: 1,
            debounceInterval: 10,
            enableHotPlugWatcher: false
        )

        let exp1 = expectation(description: "initial non-forced refresh")
        store.onChange = { exp1.fulfill() }
        poller.refreshNow(force: false)
        wait(for: [exp1], timeout: 2.0)
        XCTAssertEqual(scanner.getScanCount(), 1)

        // Second non-forced refresh within debounce window is skipped
        poller.refreshNow(force: false)
        Thread.sleep(forTimeInterval: 0.1)
        XCTAssertEqual(scanner.getScanCount(), 1)

        // Forced refresh bypasses debounce immediately
        scanner.nextResults = [DriverPollResult(descriptor: keyboard, reading: .online(level: 62))]
        let exp2 = expectation(description: "forced refresh")
        store.onChange = { exp2.fulfill() }
        poller.refreshNow(force: true)
        wait(for: [exp2], timeout: 2.0)
        XCTAssertEqual(scanner.getScanCount(), 2)
    }

    func testPauseStopsTimerUntilResume() {
        let store = makeIsolatedStore()
        let scanner = MockScanner()
        scanner.nextResults = [DriverPollResult(descriptor: keyboard, reading: .online(level: 64))]
        scanner.nextAttached = [keyboard.receiverKey]

        let poller = PeripheralPoller(
            store: store,
            scanner: scanner,
            pollInterval: 0.05,
            leeway: 0.005,
            debounceInterval: 0,
            enableHotPlugWatcher: false
        )
        poller.start()
        Thread.sleep(forTimeInterval: 0.12)
        poller.pause()
        Thread.sleep(forTimeInterval: 0.05)
        let countAfterPause = scanner.getScanCount()
        XCTAssertGreaterThanOrEqual(countAfterPause, 1)

        Thread.sleep(forTimeInterval: 0.16)
        XCTAssertEqual(scanner.getScanCount(), countAfterPause)

        poller.resume(after: 0.02)
        Thread.sleep(forTimeInterval: 0.15)
        XCTAssertGreaterThan(scanner.getScanCount(), countAfterPause)
        poller.stop()
    }

    func testHotPlugWatcherSafeOffMainThreadLifecycleAndRapidRestart() {
        let store = makeIsolatedStore()
        let scanner = MockScanner()
        let exp = expectation(description: "off-main lifecycle completes")

        DispatchQueue.global(qos: .userInitiated).async {
            var poller: PeripheralPoller? = PeripheralPoller(
                store: store,
                scanner: scanner,
                pollInterval: 60,
                leeway: 1,
                debounceInterval: 0,
                enableHotPlugWatcher: true
            )
            poller?.start()
            poller?.stop()
            poller?.start()
            XCTAssertTrue(poller?.usesSafeWeakHotPlugContext == true)
            poller = nil // deinit off main thread must never leave dangling callback context
            exp.fulfill()
        }

        wait(for: [exp], timeout: 3.0)
        // Pump main runloop briefly so queued main-thread HID manager cleanup executes safely
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    }

    func testDefaultLowPowerPollingCadence() {
        XCTAssertEqual(PeripheralPoller.defaultPollInterval, 300)
        XCTAssertEqual(PeripheralPoller.defaultLeeway, 30)
    }
}
