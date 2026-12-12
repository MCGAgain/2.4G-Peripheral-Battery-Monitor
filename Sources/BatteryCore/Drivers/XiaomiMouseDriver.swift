import Foundation

/// Driver for Xiaomi Wireless Mouse 4 Pro (XMWXMS04PYM / internal M001) over its 2.4GHz receiver.
///
/// Protocol (macOS IOKit Report ID 0 payload, 32 bytes):
///   Output Report(0): [0x00, 0x16, 0x00, ...] (0x16 = getBatteryInfo)
///   Input Report(0):  [deviceStatus, 0x16, len, batteryStatus, batteryLevel%, ...]
///   where deviceStatus 0/1 = online, 2 = asleep; batteryLevel 1..100 (0 ignored as invalid glitch).
public struct XiaomiMouseDriver: HIDBatteryDriver {
    public let driverID: String = "xiaomi-mouse"
    public let supportsUnsolicitedInputEvents: Bool = true

    public static let vendorID: Int = 0x2717
    public static let productID: Int = 0x50FC
    public static let usagePage: Int = 0xFF03
    public static let usage: Int = 0x0000
    public static let deviceStatusCommand: UInt8 = 0x0A
    public static let batteryCommand: UInt8 = 0x16
    public static let defaultReportLength: Int = 32

    private let replyTimeoutSeconds: TimeInterval

    public init(replyTimeoutSeconds: TimeInterval = 1.0) {
        self.replyTimeoutSeconds = replyTimeoutSeconds
    }

    public var matchCriteria: [HIDDeviceMatch] {
        [
            HIDDeviceMatch(
                vendorID: Self.vendorID,
                productID: Self.productID,
                usagePage: Self.usagePage,
                usage: Self.usage
            )
        ]
    }

    public func matches(_ info: HIDInterfaceInfo) -> Bool {
        info.vendorID == Self.vendorID
            && info.productID == Self.productID
            && info.usagePage == Self.usagePage
            && info.usage == Self.usage
    }

    public static func makeBatteryRequest(length: Int = defaultReportLength) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: max(length, 2))
        bytes[0] = 0x00
        bytes[1] = batteryCommand
        return bytes
    }

    public static func parseBatteryReport(_ payload: [UInt8]) -> HIDReadingResult {
        guard payload.count >= 5, payload[1] == batteryCommand else {
            return .ignored
        }
        let deviceStatus = payload[0]
        if deviceStatus == 2 {
            return .asleep
        }
        guard deviceStatus == 0 || deviceStatus == 1 else {
            return .ignored
        }
        let level = payload[4]
        guard level >= 1 && level <= 100 else {
            return .ignored
        }
        return .online(level: Int(level))
    }

    public func parseUnsolicitedInputReport(_ payload: [UInt8], info: HIDInterfaceInfo) -> [DriverPollResult] {
        guard payload.count >= 4 else { return [] }
        let descriptor = makeDescriptor(info: info)

        // Unsolicited sleep/wake status push from M001 receiver:
        // bytes[1] == 0x0A (getDeviceStatus), bytes[2] == 0x02, bytes[3] == 0 (asleep) / non-zero (awake)
        if payload[1] == Self.deviceStatusCommand {
            guard payload[2] == 0x02 else { return [] }
            let reading: HIDReadingResult = (payload[3] == 0) ? .asleep : .onlinePendingLevel
            return [DriverPollResult(descriptor: descriptor, reading: reading)]
        }

        // Opportunistic battery report (0x16)
        if payload[1] == Self.batteryCommand {
            let parsed = Self.parseBatteryReport(payload)
            if parsed != .ignored {
                return [DriverPollResult(descriptor: descriptor, reading: parsed)]
            }
        }
        return []
    }

    public func poll(info: HIDInterfaceInfo, session: HIDSession) -> [DriverPollResult] {
        let descriptor = makeDescriptor(info: info)

        let outLen = max(info.maxOutputReportSize, Self.defaultReportLength)
        let request = Self.makeBatteryRequest(length: outLen)
        guard session.sendOutputReport(request, reportID: 0) else {
            return []
        }

        if let reply = session.readInputReport(timeoutSeconds: replyTimeoutSeconds, matcher: { bytes in
            bytes.count >= 5 && bytes[1] == Self.batteryCommand
        }) {
            let parsed = Self.parseBatteryReport(reply)
            return [DriverPollResult(descriptor: descriptor, reading: parsed)]
        }

        // Receiver is attached and accepted our output report, but the mouse did not reply in time (asleep).
        return [DriverPollResult(descriptor: descriptor, reading: .asleep)]
    }

    private func makeDescriptor(info: HIDInterfaceInfo) -> DeviceDescriptor {
        DeviceDescriptor(
            id: "xiaomi:2717:50fc",
            name: "Mi Mouse 4 Pro",
            kind: .mouse,
            powerSource: .replaceableBattery,
            vendorID: info.vendorID,
            productID: info.productID
        )
    }
}
