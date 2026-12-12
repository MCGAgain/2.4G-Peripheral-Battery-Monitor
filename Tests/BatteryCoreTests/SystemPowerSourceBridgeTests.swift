import Foundation
import XCTest
@testable import BatteryCore

private final class MockPowerSourceBackend: PowerSourceRegistryBackend {
    private var nextToken: Int = 1
    var createdCount: Int = 0
    var releasedCount: Int = 0
    var setCalls: [(token: Int, entry: SystemPowerSourceEntry)] = []
    var active: [Int: SystemPowerSourceEntry] = [:]

    func createPowerSource() -> UnsafeMutableRawPointer? {
        let token = nextToken
        nextToken += 1
        createdCount += 1
        return UnsafeMutableRawPointer(bitPattern: token)
    }

    func setPowerSourceDetails(_ handle: UnsafeMutableRawPointer, entry: SystemPowerSourceEntry) -> Bool {
        let token = Int(bitPattern: handle)
        setCalls.append((token, entry))
        active[token] = entry
        return true
    }

    func releasePowerSource(_ handle: UnsafeMutableRawPointer) {
        let token = Int(bitPattern: handle)
        releasedCount += 1
        active.removeValue(forKey: token)
    }
}

final class SystemPowerSourceBridgeTests: XCTestCase {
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

    func testBridgePublishesOnlineAsleepAndWiredChargingWithDiffDeduplication() {
        let backend = MockPowerSourceBackend()
        let bridge = SystemPowerSourceBridge(backend: backend)

        let kbOnline = DeviceSnapshot(descriptor: keyboard, state: .online, level: 65, lastUpdated: Date(), history: [])
        let msOnline = DeviceSnapshot(descriptor: mouse, state: .online, level: 89, lastUpdated: Date(), history: [])

        // 1. Initial publish creates 2 power sources
        bridge.sync(devices: [kbOnline, msOnline], enabled: true)
        XCTAssertEqual(backend.createdCount, 2)
        XCTAssertEqual(backend.setCalls.count, 2)
        XCTAssertEqual(backend.active.count, 2)

        let kbEntry = backend.active.values.first { $0.accessoryIdentifier == keyboard.id }
        let msEntry = backend.active.values.first { $0.accessoryIdentifier == mouse.id }
        XCTAssertEqual(kbEntry?.category, "Keyboard")
        XCTAssertEqual(kbEntry?.capacity, 65)
        XCTAssertEqual(kbEntry?.isCharging, false)
        XCTAssertEqual(msEntry?.category, "Mouse")
        XCTAssertEqual(msEntry?.capacity, 89)
        XCTAssertEqual(msEntry?.isCharging, false)

        // 2. Identical poll with newer timestamp performs ZERO redundant IOKit updates
        let kbSame = DeviceSnapshot(descriptor: keyboard, state: .online, level: 65, lastUpdated: Date().addingTimeInterval(30), history: [])
        let msAsleep = DeviceSnapshot(descriptor: mouse, state: .asleep, level: 89, lastUpdated: Date(), history: [])
        bridge.sync(devices: [kbSame, msAsleep], enabled: true)
        XCTAssertEqual(backend.setCalls.count, 2, "Unchanged battery and asleep-with-same-level must not rewrite IOKit registry")
        XCTAssertEqual(backend.active.count, 2, "Asleep device must stay visible in desktop Batteries widget")

        // 3. Keyboard switches to USB wired charging (level == nil, lastKnownLevel == 65)
        let kbWired = DeviceSnapshot(
            descriptor: keyboard,
            state: .online,
            level: nil,
            lastUpdated: Date(),
            history: [],
            isCharging: true,
            isWired: true,
            lastKnownLevel: 65
        )
        bridge.sync(devices: [kbWired, msAsleep], enabled: true)
        XCTAssertEqual(backend.setCalls.count, 3)
        let kbWiredEntry = backend.active.values.first { $0.accessoryIdentifier == keyboard.id }
        XCTAssertEqual(kbWiredEntry?.isCharging, true)
        XCTAssertEqual(kbWiredEntry?.capacity, 65)

        // 4. Unplugging mouse receiver (.disconnected) releases only the mouse power source
        let msDisconnected = DeviceSnapshot(descriptor: mouse, state: .disconnected, level: nil, lastUpdated: nil, history: [], lastKnownLevel: nil)
        bridge.sync(devices: [kbWired, msDisconnected], enabled: true)
        XCTAssertEqual(backend.active.count, 1)
        XCTAssertEqual(backend.releasedCount, 1)

        // 5. Turning off the toggle immediately unpublishes remaining devices
        bridge.sync(devices: [kbWired, msDisconnected], enabled: false)
        XCTAssertEqual(backend.active.count, 0)
        XCTAssertEqual(backend.releasedCount, 2)
    }

    func testStorePersistsWidgetSyncSettingDefaultingToTrue() {
        let suite = "test.widget.sync.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)

        let store = BatteryStore(defaults: defaults)
        XCTAssertTrue(store.syncToMacOSBatteryWidget)

        store.syncToMacOSBatteryWidget = false
        let reloaded = BatteryStore(defaults: defaults)
        XCTAssertFalse(reloaded.syncToMacOSBatteryWidget)
    }
}
