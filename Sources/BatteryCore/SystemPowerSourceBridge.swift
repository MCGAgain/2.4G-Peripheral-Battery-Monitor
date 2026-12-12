import Foundation
import IOKit

public struct SystemPowerSourceEntry: Equatable, Sendable {
    public let accessoryIdentifier: String
    public let name: String
    public let category: String
    public let transportType: String
    public let capacity: Int
    public let isCharging: Bool
    public let vendorID: Int
    public let productID: Int

    public init(
        accessoryIdentifier: String,
        name: String,
        category: String,
        transportType: String,
        capacity: Int,
        isCharging: Bool,
        vendorID: Int,
        productID: Int
    ) {
        self.accessoryIdentifier = accessoryIdentifier
        self.name = name
        self.category = category
        self.transportType = transportType
        self.capacity = capacity
        self.isCharging = isCharging
        self.vendorID = vendorID
        self.productID = productID
    }
}

public protocol PowerSourceRegistryBackend: AnyObject {
    func createPowerSource() -> UnsafeMutableRawPointer?
    func setPowerSourceDetails(_ handle: UnsafeMutableRawPointer, entry: SystemPowerSourceEntry) -> Bool
    func releasePowerSource(_ handle: UnsafeMutableRawPointer)
}

/// Publishes peripheral battery readings into macOS's native accessory power source registry
/// (`IOPSCreatePowerSource` / `IOPSSetPowerSourceDetails` / `IOPSReleasePowerSource`),
/// allowing 2.4GHz and wired keyboards/mice to appear natively in macOS's Batteries desktop widget
/// and Control Center with zero root, zero entitlements, and zero idle CPU/GPU overhead.
///
/// Important SPI contracts:
/// - `IOPSPowerSourceID` is an opaque non-CF raw pointer (never bridge to `CFTypeRef`).
/// - `"Is Present"`, `"Is Charging"`, and `"Is Charged"` must be real `CFBoolean` values.
public final class IOKitPowerSourceBackend: PowerSourceRegistryBackend {
    private typealias CreateFn = @convention(c) (UnsafeMutablePointer<UnsafeMutableRawPointer?>) -> Int32
    private typealias SetDetailsFn = @convention(c) (UnsafeMutableRawPointer, CFDictionary) -> Int32
    private typealias ReleaseFn = @convention(c) (UnsafeMutableRawPointer) -> Int32

    private static let iokitHandle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY)

    private static func resolve<T>(_ symbolName: String, as type: T.Type) -> T? {
        guard let iokitHandle, let ptr = dlsym(iokitHandle, symbolName) else { return nil }
        return unsafeBitCast(ptr, to: type)
    }

    private let createFn: CreateFn?
    private let setDetailsFn: SetDetailsFn?
    private let releaseFn: ReleaseFn?

    public init() {
        self.createFn = Self.resolve("IOPSCreatePowerSource", as: CreateFn.self)
        self.setDetailsFn = Self.resolve("IOPSSetPowerSourceDetails", as: SetDetailsFn.self)
        self.releaseFn = Self.resolve("IOPSReleasePowerSource", as: ReleaseFn.self)
    }

    public func createPowerSource() -> UnsafeMutableRawPointer? {
        guard let createFn else { return nil }
        var created: UnsafeMutableRawPointer?
        let status = createFn(&created)
        guard status == kIOReturnSuccess, let created else { return nil }
        return created
    }

    public func setPowerSourceDetails(_ handle: UnsafeMutableRawPointer, entry: SystemPowerSourceEntry) -> Bool {
        guard let setDetailsFn else { return false }
        let clamped = max(0, min(100, entry.capacity))
        let details: [String: Any] = [
            "Type": "Accessory Source",
            "Accessory Category": entry.category,
            "Accessory Identifier": entry.accessoryIdentifier,
            "Part Identifier": "Single",
            "Name": entry.name,
            "Transport Type": entry.transportType,
            "Power Source State": entry.isCharging ? "AC Power" : "Battery Power",
            "Current Capacity": clamped,
            "Max Capacity": 100,
            "Low Warn Level": 20,
            "Is Present": kCFBooleanTrue as Any,
            "Is Charging": (entry.isCharging ? kCFBooleanTrue : kCFBooleanFalse) as Any,
            "Is Charged": kCFBooleanFalse as Any,
            "Vendor ID": entry.vendorID,
            "Product ID": entry.productID,
        ]
        return setDetailsFn(handle, details as CFDictionary) == kIOReturnSuccess
    }

    public func releasePowerSource(_ handle: UnsafeMutableRawPointer) {
        _ = releaseFn?(handle)
    }
}

/// Diffing coordinator that mirrors `BatteryStore` device snapshots into macOS's native
/// Batteries widget & Control Center power source registry.
/// Writes to IOKit ONLY when a device's visible widget state actually changes.
public final class SystemPowerSourceBridge {
    private let lock = NSLock()
    private let backend: PowerSourceRegistryBackend
    private var handlesByDeviceID: [String: UnsafeMutableRawPointer] = [:]
    private var lastEntriesByDeviceID: [String: SystemPowerSourceEntry] = [:]

    public init(backend: PowerSourceRegistryBackend = IOKitPowerSourceBackend()) {
        self.backend = backend
    }

    deinit {
        unpublishAll()
    }

    public func sync(devices: [DeviceSnapshot], enabled: Bool) {
        lock.lock()
        defer { lock.unlock() }

        guard enabled else {
            unpublishAllLocked()
            return
        }

        var desired: [String: SystemPowerSourceEntry] = [:]
        for snap in devices {
            guard snap.state != .disconnected else { continue }
            let charging = (snap.state == .online && snap.isCharging)
            guard let capacity = snap.level ?? snap.lastKnownLevel ?? (charging ? 100 : nil) else {
                continue
            }
            desired[snap.descriptor.id] = SystemPowerSourceEntry(
                accessoryIdentifier: snap.descriptor.id,
                name: snap.descriptor.name,
                category: Self.accessoryCategory(for: snap.descriptor.kind),
                transportType: "USB",
                capacity: max(0, min(100, capacity)),
                isCharging: charging,
                vendorID: snap.descriptor.vendorID,
                productID: snap.descriptor.productID
            )
        }

        // Remove devices that disconnected or were removed from the store.
        let staleIDs = Array(handlesByDeviceID.keys).filter { desired[$0] == nil }
        for id in staleIDs {
            if let handle = handlesByDeviceID.removeValue(forKey: id) {
                backend.releasePowerSource(handle)
            }
            lastEntriesByDeviceID.removeValue(forKey: id)
        }

        // Publish or update only changed entries.
        for (id, entry) in desired {
            if lastEntriesByDeviceID[id] == entry, handlesByDeviceID[id] != nil {
                continue
            }
            let handle: UnsafeMutableRawPointer
            if let existing = handlesByDeviceID[id] {
                handle = existing
            } else if let created = backend.createPowerSource() {
                handlesByDeviceID[id] = created
                handle = created
            } else {
                continue
            }

            if backend.setPowerSourceDetails(handle, entry: entry) {
                lastEntriesByDeviceID[id] = entry
            }
        }
    }

    public func unpublishAll() {
        lock.lock()
        defer { lock.unlock() }
        unpublishAllLocked()
    }

    private func unpublishAllLocked() {
        for handle in handlesByDeviceID.values {
            backend.releasePowerSource(handle)
        }
        handlesByDeviceID.removeAll()
        lastEntriesByDeviceID.removeAll()
    }

    private static func accessoryCategory(for kind: PeripheralKind) -> String {
        switch kind {
        case .keyboard: return "Keyboard"
        case .mouse: return "Mouse"
        case .headset: return "Headset"
        case .gamepad: return "Game Controller"
        }
    }
}
