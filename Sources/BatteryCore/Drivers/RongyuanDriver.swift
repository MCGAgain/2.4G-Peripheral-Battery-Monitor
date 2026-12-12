import Foundation

/// Universal driver for Rongyuan (RY) 2.4GHz wireless receivers used by Akko, Attack Shark,
/// AJAZZ, EWEADN, and many other keyboards and mice.
///
/// Protocol (macOS IOKit Report ID 0 payload, 64 bytes without leading report ID):
///   SetFeature(0): [0xF7, 0x00, ...]
///   Wait ~25ms
///   GetFeature(0): [canRead, kbLevel%, msLevel%, kbOffline, msOffline, canSend, ...]
///   where offline == 0 indicates the paired device is online/awake.
public struct RongyuanDriver: HIDBatteryDriver {
    public let driverID: String = "rongyuan"
    public let prefersFastDongleStatusCheck: Bool = true

    public static let usagePage: Int = 0xFFFF
    public static let usage: Int = 0x0002
    public static let statusCommand: UInt8 = 0xF7
    public static let defaultReportLength: Int = 64

    /// Known (VID << 16) | PID values for Rongyuan 2.4GHz receivers.
    public static let receiverIDs: [UInt32] = [
        0x0DB0197E, 0x0DB08E9A, 0x145F0376, 0x145F038D, 0x14A5C045,
        0x25AA2008, 0x25AA4008, 0x25AA4018, 0x31514011, 0x31514014,
        0x31514017, 0x31514021, 0x31514027, 0x3151402D, 0x31514038,
        0x31515006, 0x31515007, 0x31515008, 0x31515020, 0x31515026,
        0x3151502B, 0x31515031, 0x31515037, 0x31515038, 0x3151503D,
        0x3151503F, 0x31515040, 0x31515042, 0x31515045, 0x3151504B,
        0x3151504E, 0x31515050, 0x31515052, 0x31515055, 0x3151505A,
        0x342DE3E0, 0x342DE3E1, 0x342DE3E2, 0x342DE3E6, 0x342DE3E7,
        0x342DE3E8, 0x342DE3F5, 0x342DE3F6, 0x342DE3F7, 0x342DE3FB,
        0x342DE3FC, 0x342DE3FD, 0x347AA302, 0x347AA305, 0x374AA205,
        0x374AA217, 0x374AA220, 0x374AA223, 0x374AA226, 0x374AA229,
        0x374AA234, 0x374AA237, 0x374AA251, 0x374AA263, 0x374AA268,
        0x374AA311, 0x374AA314, 0x374AA319, 0x374AA322, 0x374AA329,
        0x374AA355, 0x379A1803, 0x379A1804, 0x379A1807, 0x38A90002,
        0x38EE0000, 0x38EE0002, 0x38EE0004, 0x38EE0039, 0x391D1A04,
        0x391D1A08, 0x391D1A0E, 0x391D1A13, 0x391D1A25, 0x391D1A2B,
        0x391D1A34, 0x391D2017, 0x391D2A05, 0x391D2A07, 0x39AB7000,
        0x39AB7003, 0x39AB7006, 0x39AB7007, 0x39AB7008, 0x39AB7009,
    ]

    private static let receiverSet: Set<UInt32> = Set(receiverIDs)

    private static let friendlyNames: [UInt32: (name: String, defaultKind: PeripheralKind)] = [
        0x38EE0004: ("Akko Air 01", .keyboard),
        0x3151402D: ("Attack Shark R3", .mouse),
    ]

    private let sleepMicroseconds: @Sendable (UInt32) -> Void

    public init(sleepMicroseconds: @escaping @Sendable (UInt32) -> Void = { usleep($0) }) {
        self.sleepMicroseconds = sleepMicroseconds
    }

    public var matchCriteria: [HIDDeviceMatch] {
        Self.receiverIDs.map { combined in
            HIDDeviceMatch(
                vendorID: Int((combined >> 16) & 0xFFFF),
                productID: Int(combined & 0xFFFF),
                usagePage: Self.usagePage,
                usage: Self.usage
            )
        }
    }

    public func matches(_ info: HIDInterfaceInfo) -> Bool {
        guard info.usagePage == Self.usagePage,
              info.usage == Self.usage,
              info.maxFeatureReportSize >= 6 else {
            return false
        }
        let combined = (UInt32(info.vendorID & 0xFFFF) << 16) | UInt32(info.productID & 0xFFFF)
        return Self.receiverSet.contains(combined)
    }

    public static func makeStatusRequest(length: Int = defaultReportLength) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: max(length, 6))
        bytes[0] = statusCommand
        return bytes
    }

    /// Parses a macOS IOKit 64-byte GetFeature payload (without leading report ID 0x00).
    /// Returns `nil` if the frame is too short or all status bytes are zero (receiver not ready).
    public static func parseStatus(_ payload: [UInt8]) -> (keyboard: HIDReadingResult, mouse: HIDReadingResult)? {
        guard payload.count >= 6 else { return nil }
        let activityMask = payload[1] | payload[2] | payload[3] | payload[4] | payload[5]
        guard activityMask != 0 else { return nil }

        let kb = parseSlot(level: payload[1], offline: payload[3])
        let ms = parseSlot(level: payload[2], offline: payload[4])
        return (keyboard: kb, mouse: ms)
    }

    private static func parseSlot(level: UInt8, offline: UInt8) -> HIDReadingResult {
        guard offline == 0 else { return .asleep }
        if level >= 1 && level <= 100 {
            return .online(level: Int(level))
        }
        return .onlinePendingLevel
    }

    public static func displayName(for info: HIDInterfaceInfo, kind: PeripheralKind) -> String {
        let combined = (UInt32(info.vendorID & 0xFFFF) << 16) | UInt32(info.productID & 0xFFFF)
        if let known = friendlyNames[combined], known.defaultKind == kind {
            // Keep explicit friendly name when USB string is generic (e.g. "Akko 2.4G Wireless Keyboard")
            // or doesn't include a distinct brand override like AJAZZ sharing 3151:402D.
            let brand = extractBrand(from: info.productName)
            if combined == 0x38EE0004 || brand.isEmpty {
                return known.name
            }
        }
        let brand = extractBrand(from: info.productName)
        let role = (kind == .keyboard) ? "Wireless Keyboard" : "Wireless Mouse"
        return brand.isEmpty ? role : "\(brand) \(role)"
    }

    public static func extractBrand(from product: String) -> String {
        let noiseWords: Set<String> = [
            "2.4G", "2.4GHZ", "8K", "4K", "2K", "1K",
            "RECEIVER", "WIRELESS", "DONGLE", "USB",
            "MOUSE", "KEYBOARD"
        ]
        let kept = product
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !noiseWords.contains($0.uppercased()) }
        return kept.joined(separator: " ")
    }

    public func poll(info: HIDInterfaceInfo, session: HIDSession) -> [DriverPollResult] {
        let reportLen = max(info.maxFeatureReportSize, Self.defaultReportLength)
        let request = Self.makeStatusRequest(length: reportLen)

        var parsed: (keyboard: HIDReadingResult, mouse: HIDReadingResult)?
        for attempt in 0..<3 {
            if attempt > 0 {
                sleepMicroseconds(100_000)
            }
            guard session.sendFeatureReport(request, reportID: 0) else {
                return []
            }
            sleepMicroseconds(25_000)
            if let reply = session.getFeatureReport(reportID: 0, length: reportLen),
               let status = Self.parseStatus(reply) {
                parsed = status
                break
            }
        }

        guard let status = parsed else { return [] }

        let vidHex = String(format: "%04x", info.vendorID)
        let pidHex = String(format: "%04x", info.productID)
        var results: [DriverPollResult] = []

        if status.keyboard != .asleep {
            let desc = DeviceDescriptor(
                id: "rongyuan:\(vidHex):\(pidHex):kb",
                name: Self.displayName(for: info, kind: .keyboard),
                kind: .keyboard,
                powerSource: .rechargeable,
                vendorID: info.vendorID,
                productID: info.productID
            )
            results.append(DriverPollResult(descriptor: desc, reading: status.keyboard))
        }

        if status.mouse != .asleep {
            let desc = DeviceDescriptor(
                id: "rongyuan:\(vidHex):\(pidHex):ms",
                name: Self.displayName(for: info, kind: .mouse),
                kind: .mouse,
                powerSource: .rechargeable,
                vendorID: info.vendorID,
                productID: info.productID
            )
            results.append(DriverPollResult(descriptor: desc, reading: status.mouse))
        }

        // If both slots are currently asleep on a single-role receiver (e.g. Akko Air 01 sleeping at cold start),
        // report that primary slot as asleep so the receiver still appears in the UI rather than vanishing.
        if results.isEmpty, let primaryKind = inferPrimaryKind(for: info) {
            let slotSuffix = (primaryKind == .keyboard) ? "kb" : "ms"
            let desc = DeviceDescriptor(
                id: "rongyuan:\(vidHex):\(pidHex):\(slotSuffix)",
                name: Self.displayName(for: info, kind: primaryKind),
                kind: primaryKind,
                powerSource: .rechargeable,
                vendorID: info.vendorID,
                productID: info.productID
            )
            results.append(DriverPollResult(descriptor: desc, reading: .asleep))
        }

        return results
    }

    private func inferPrimaryKind(for info: HIDInterfaceInfo) -> PeripheralKind? {
        let combined = (UInt32(info.vendorID & 0xFFFF) << 16) | UInt32(info.productID & 0xFFFF)
        if let known = Self.friendlyNames[combined] {
            return known.defaultKind
        }
        let lower = info.productName.lowercased()
        if lower.contains("keyboard") { return .keyboard }
        if lower.contains("mouse") { return .mouse }
        return nil
    }
}
