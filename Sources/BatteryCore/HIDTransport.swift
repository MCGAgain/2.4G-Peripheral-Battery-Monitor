import Foundation
import IOKit.hid

public protocol PeripheralScanner: Sendable {
    func scanAndPoll(
        registry: DriverRegistry,
        driverFilter: (@Sendable (any HIDBatteryDriver) -> Bool)?,
        receiverKeys: Set<String>?
    ) -> (results: [DriverPollResult], attachedReceiverKeys: Set<String>)
}

public extension PeripheralScanner {
    func scanAndPoll(registry: DriverRegistry) -> (results: [DriverPollResult], attachedReceiverKeys: Set<String>) {
        scanAndPoll(registry: registry, driverFilter: nil, receiverKeys: nil)
    }
}

enum IOKitHIDHelpers {
    static func intProperty(_ device: IOHIDDevice, _ key: String) -> Int? {
        IOHIDDeviceGetProperty(device, key as CFString) as? Int
    }

    static func stringProperty(_ device: IOHIDDevice, _ key: String) -> String {
        (IOHIDDeviceGetProperty(device, key as CFString) as? String) ?? ""
    }

    static func interfaceInfo(from device: IOHIDDevice) -> HIDInterfaceInfo? {
        guard let vid = intProperty(device, kIOHIDVendorIDKey),
              let pid = intProperty(device, kIOHIDProductIDKey),
              let usagePage = intProperty(device, kIOHIDPrimaryUsagePageKey) else {
            return nil
        }
        let usage = intProperty(device, kIOHIDPrimaryUsageKey) ?? 0
        let product = stringProperty(device, kIOHIDProductKey)
        let featSize = intProperty(device, kIOHIDMaxFeatureReportSizeKey) ?? 0
        let inSize = intProperty(device, kIOHIDMaxInputReportSizeKey) ?? 0
        let outSize = intProperty(device, kIOHIDMaxOutputReportSizeKey) ?? 0
        return HIDInterfaceInfo(
            vendorID: vid,
            productID: pid,
            usagePage: usagePage,
            usage: usage,
            productName: product,
            maxFeatureReportSize: featSize,
            maxInputReportSize: inSize,
            maxOutputReportSize: outSize
        )
    }

    static func matchingDictionaries(for criteria: [HIDDeviceMatch]) -> CFArray {
        let dicts: [[String: Int]] = criteria.map { c in
            [
                kIOHIDVendorIDKey: c.vendorID,
                kIOHIDProductIDKey: c.productID,
                kIOHIDPrimaryUsagePageKey: c.usagePage,
                kIOHIDPrimaryUsageKey: c.usage,
            ]
        }
        return dicts as CFArray
    }
}

/// Passively listens to unsolicited vendor Input Reports (e.g. Xiaomi 4 Pro 0x0A sleep/wake push)
/// on an `IOHIDDevice` already opened and scheduled by `IOHIDManager` on the main RunLoop.
/// Zero extra threads, zero exclusive seize, zero Input Monitoring permissions.
final class PassiveInputDeviceListener {
    private let device: IOHIDDevice
    let info: HIDInterfaceInfo
    private let driver: any HIDBatteryDriver
    private let buffer: UnsafeMutablePointer<UInt8>
    private let bufferCapacity: Int
    private let onEvents: ([DriverPollResult], HIDInterfaceInfo) -> Void
    private var isActive = false

    init(
        device: IOHIDDevice,
        info: HIDInterfaceInfo,
        driver: any HIDBatteryDriver,
        onEvents: @escaping ([DriverPollResult], HIDInterfaceInfo) -> Void
    ) {
        self.device = device
        self.info = info
        self.driver = driver
        let cap = max(info.maxInputReportSize, 64)
        self.bufferCapacity = cap
        let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
        buf.initialize(repeating: 0, count: cap)
        self.buffer = buf
        self.onEvents = onEvents
    }

    func start() {
        guard !isActive else { return }
        isActive = true
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, buffer, bufferCapacity, { context, _, _, _, _, report, reportLength in
            guard let context, reportLength > 0 else { return }
            let listener = Unmanaged<PassiveInputDeviceListener>.fromOpaque(context).takeUnretainedValue()
            let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
            let results = listener.driver.parseUnsolicitedInputReport(bytes, info: listener.info)
            if !results.isEmpty {
                listener.onEvents(results, listener.info)
            }
        }, ctx)
    }

    func stop() {
        guard isActive else { return }
        isActive = false
        IOHIDDeviceRegisterInputReportCallback(device, buffer, 0, nil, nil)
    }

    deinit {
        stop()
        buffer.deinitialize(count: bufferCapacity)
        buffer.deallocate()
    }
}

/// Short-lived synchronous IOKit HID session bound to the caller's thread RunLoop during a single poll.
/// Closes and releases all RunLoop callbacks before returning, leaving zero idle threads or listeners.
private final class IOKitHIDSession: HIDSession {
    private let device: IOHIDDevice
    private let runLoop: CFRunLoop
    private let inputBuffer: UnsafeMutablePointer<UInt8>?
    private let inputBufferCapacity: Int
    private var isScheduled = false
    private var isClosed = false
    private var pendingInputReports: [[UInt8]] = []

    init?(device: IOHIDDevice, maxInputReportSize: Int) {
        let openResult = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        guard openResult == kIOReturnSuccess else { return nil }
        self.device = device
        self.runLoop = CFRunLoopGetCurrent()

        if maxInputReportSize > 0 {
            let cap = max(maxInputReportSize, 64)
            let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: cap)
            buf.initialize(repeating: 0, count: cap)
            self.inputBuffer = buf
            self.inputBufferCapacity = cap

            IOHIDDeviceScheduleWithRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)
            self.isScheduled = true

            let ctx = Unmanaged.passUnretained(self).toOpaque()
            IOHIDDeviceRegisterInputReportCallback(device, buf, cap, { context, _, _, _, _, report, reportLength in
                guard let context, reportLength > 0 else { return }
                let session = Unmanaged<IOKitHIDSession>.fromOpaque(context).takeUnretainedValue()
                let bytes = Array(UnsafeBufferPointer(start: report, count: reportLength))
                session.pendingInputReports.append(bytes)
            }, ctx)
        } else {
            self.inputBuffer = nil
            self.inputBufferCapacity = 0
        }
    }

    func close() {
        guard !isClosed else { return }
        isClosed = true

        if isScheduled {
            if let buf = inputBuffer {
                IOHIDDeviceRegisterInputReportCallback(device, buf, 0, nil, nil)
            }
            IOHIDDeviceUnscheduleFromRunLoop(device, runLoop, CFRunLoopMode.defaultMode.rawValue)
            isScheduled = false
        }
        IOHIDDeviceClose(device, IOOptionBits(kIOHIDOptionsTypeNone))
        if let buf = inputBuffer {
            buf.deinitialize(count: inputBufferCapacity)
            buf.deallocate()
        }
    }

    deinit {
        close()
    }

    func sendFeatureReport(_ data: [UInt8], reportID: Int) -> Bool {
        guard !isClosed, !data.isEmpty else { return false }
        let status = data.withUnsafeBufferPointer { ptr -> IOReturn in
            guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, CFIndex(reportID), base, ptr.count)
        }
        return status == kIOReturnSuccess
    }

    func getFeatureReport(reportID: Int, length: Int) -> [UInt8]? {
        guard !isClosed, length > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: length)
        var actualLength = CFIndex(length)
        let status = buffer.withUnsafeMutableBufferPointer { ptr -> IOReturn in
            guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceGetReport(device, kIOHIDReportTypeFeature, CFIndex(reportID), base, &actualLength)
        }
        guard status == kIOReturnSuccess, actualLength > 0 else { return nil }
        return Array(buffer.prefix(Int(actualLength)))
    }

    func sendOutputReport(_ data: [UInt8], reportID: Int) -> Bool {
        guard !isClosed, !data.isEmpty else { return false }
        pendingInputReports.removeAll(keepingCapacity: true)
        let status = data.withUnsafeBufferPointer { ptr -> IOReturn in
            guard let base = ptr.baseAddress else { return kIOReturnBadArgument }
            return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportID), base, ptr.count)
        }
        return status == kIOReturnSuccess
    }

    func readInputReport(timeoutSeconds: TimeInterval, matcher: ([UInt8]) -> Bool) -> [UInt8]? {
        guard !isClosed, isScheduled else { return nil }
        let deadline = Date().addingTimeInterval(max(0.05, timeoutSeconds))

        while true {
            if let idx = pendingInputReports.firstIndex(where: matcher) {
                return pendingInputReports.remove(at: idx)
            }
            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                return nil
            }
            CFRunLoopRunInMode(.defaultMode, remaining, true)
        }
    }
}

public final class IOKitHIDScanner: PeripheralScanner, @unchecked Sendable {
    public init() {}

    public func scanAndPoll(
        registry: DriverRegistry,
        driverFilter: (@Sendable (any HIDBatteryDriver) -> Bool)? = nil,
        receiverKeys: Set<String>? = nil
    ) -> (results: [DriverPollResult], attachedReceiverKeys: Set<String>) {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let criteria = registry.allMatchCriteria
        if criteria.isEmpty {
            return ([], [])
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, IOKitHIDHelpers.matchingDictionaries(for: criteria))
        let openStatus = IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        defer {
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }
        guard openStatus == kIOReturnSuccess,
              let deviceSet = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else {
            return ([], [])
        }

        var attachedKeys = Set<String>()
        var allResults: [DriverPollResult] = []
        var polledInterfaces = Set<String>()

        for device in deviceSet {
            guard let info = IOKitHIDHelpers.interfaceInfo(from: device),
                  let driver = registry.driver(for: info) else {
                continue
            }
            attachedKeys.insert(info.receiverKey)

            if let driverFilter, !driverFilter(driver) {
                continue
            }
            if let receiverKeys, !receiverKeys.contains(info.receiverKey) {
                continue
            }

            let dedupKey = "\(driver.driverID):\(info.receiverKey):\(info.usagePage):\(info.usage)"
            guard polledInterfaces.insert(dedupKey).inserted else { continue }

            guard let session = IOKitHIDSession(device: device, maxInputReportSize: info.maxInputReportSize) else {
                continue
            }
            let results = driver.poll(info: info, session: session)
            session.close()
            allResults.append(contentsOf: results)
        }

        return (allResults, attachedKeys)
    }
}
