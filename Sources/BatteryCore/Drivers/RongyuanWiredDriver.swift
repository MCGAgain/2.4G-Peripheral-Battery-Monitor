import Foundation

/// Universal wired-USB companion driver for Rongyuan (RY) tri-mode keyboards (Akko, MonsGeek,
/// Epomaker, Feker, Womier, etc.).
///
/// When a tri-mode Rongyuan keyboard is switched from 2.4GHz wireless to USB wired mode for
/// charging, macOS enumerates its wired USB HID interface (`UsagePage = 0xFFFF, Usage = 0x0002`).
/// Stock Rongyuan wired firmware does not report battery percentage over USB, so this driver
/// provides instant, zero-latency hardware charging detection via `IOHIDManager` hot-plug and
/// correlates into the paired 2.4G wireless keyboard record in `BatteryStore`.
public struct RongyuanWiredDriver: HIDBatteryDriver {
    public let driverID: String = "rongyuan-wired"
    public let prefersFastDongleStatusCheck: Bool = false

    public static let usagePage: Int = 0xFFFF
    public static let usage: Int = 0x0002
    public static let getVersionCommand: UInt8 = 0x8F
    public static let defaultReportLength: Int = 64

    /// Known (VID << 16) | PID values for Rongyuan wired keyboards whose VIDs also ship 2.4G dongles.
    /// Strictly disjoint from `RongyuanDriver.receiverIDs`.
    public static let wiredKeyboardIDs: [UInt32] = [
        0x0DB032C0, 0x0DB0EBBE, 0x145F0379, 0x145F038E, 0x145F03B3,
        0x145F03B4, 0x14A5C046, 0x25AA2005, 0x25AA2006, 0x25AA2007,
        0x25AA8002, 0x31514007, 0x31514008, 0x31514010, 0x31514015,
        0x31514018, 0x3151401B, 0x3151401E, 0x31514022, 0x3151402F,
        0x31514035, 0x3151403A, 0x3151403C, 0x31515002, 0x31515009,
        0x3151500A, 0x31515021, 0x31515025, 0x31515029, 0x3151502C,
        0x3151502D, 0x3151502E, 0x3151502F, 0x31515030, 0x31515033,
        0x31515041, 0x3151504C, 0x3151504F, 0x31515054, 0x31515056,
        0x3151506A, 0x3151506C, 0x31515074, 0x342DE3D7, 0x342DE3D8,
        0x342DE3D9, 0x342DE3DA, 0x342DE3DB, 0x342DE3DC, 0x342DE3DD,
        0x342DE3DE, 0x342DE3DF, 0x342DE3EC, 0x342DE3ED, 0x342DE3EE,
        0x342DE3EF, 0x342DE3F0, 0x342DE3F1, 0x342DE3F2, 0x342DE3F3,
        0x342DE3F4, 0x374AA204, 0x374AA213, 0x374AA216, 0x374AA219,
        0x374AA222, 0x374AA225, 0x374AA228, 0x374AA231, 0x374AA232,
        0x374AA233, 0x374AA236, 0x374AA242, 0x374AA250, 0x374AA260,
        0x374AA262, 0x374AA264, 0x374AA267, 0x374AA270, 0x379A1806,
        0x379A1809, 0x38A90000, 0x38A90006, 0x38A90015, 0x38A90017,
        0x38A90023, 0x38A90024, 0x38A90025, 0x38EE0001, 0x38EE0003,
        0x38EE0005, 0x38EE0009, 0x38EE000A, 0x38EE0016, 0x38EE0040,
        0x38EE0045, 0x38EE0046, 0x391D2001, 0x391D200D, 0x391D200F,
        0x391D2016, 0x39AB9007, 0x39AB9008, 0x39AB9013, 0x39AB9016,
    ]

    private static let wiredKeyboardSet: Set<UInt32> = Set(wiredKeyboardIDs)

    private static let knownDeviceIDNames: [UInt16: String] = [
        0x0FAA: "Akko Air 01",
    ]

    private let sleepMicroseconds: @Sendable (UInt32) -> Void

    public init(sleepMicroseconds: @escaping @Sendable (UInt32) -> Void = { usleep($0) }) {
        self.sleepMicroseconds = sleepMicroseconds
    }

    public var matchCriteria: [HIDDeviceMatch] {
        Self.wiredKeyboardIDs.map { combined in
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
              info.maxFeatureReportSize >= 8 else {
            return false
        }
        let combined = (UInt32(info.vendorID & 0xFFFF) << 16) | UInt32(info.productID & 0xFFFF)
        return Self.wiredKeyboardSet.contains(combined)
    }

    public static func makeVersionRequest(length: Int = defaultReportLength) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: max(length, 8))
        bytes[0] = getVersionCommand
        bytes[7] = UInt8((255 - Int(getVersionCommand)) & 0xFF)
        return bytes
    }

    public static func parseDeviceID(_ payload: [UInt8]) -> UInt16? {
        guard payload.count >= 3, payload[0] == getVersionCommand else { return nil }
        let id = UInt16(payload[1]) | (UInt16(payload[2]) << 8)
        return id == 0 ? nil : id
    }

    public func poll(info: HIDInterfaceInfo, session: HIDSession) -> [DriverPollResult] {
        let reportLen = max(info.maxFeatureReportSize, Self.defaultReportLength)
        var resolvedName: String?

        let request = Self.makeVersionRequest(length: reportLen)
        if session.sendFeatureReport(request, reportID: 0) {
            sleepMicroseconds(15_000)
            if let reply = session.getFeatureReport(reportID: 0, length: reportLen),
               let deviceID = Self.parseDeviceID(reply),
               let friendly = Self.knownDeviceIDNames[deviceID] {
                resolvedName = friendly
            }
        }

        let name = resolvedName ?? fallbackDisplayName(for: info)
        let vidHex = String(format: "%04x", info.vendorID)
        let pidHex = String(format: "%04x", info.productID)

        let desc = DeviceDescriptor(
            id: "rongyuan-wired:\(vidHex):\(pidHex):kb",
            name: name,
            kind: .keyboard,
            powerSource: .rechargeable,
            vendorID: info.vendorID,
            productID: info.productID,
            transportLabel: "USB 有线"
        )
        return [DriverPollResult(descriptor: desc, reading: .wiredCharging(level: nil))]
    }

    private func fallbackDisplayName(for info: HIDInterfaceInfo) -> String {
        let brand = RongyuanDriver.extractBrand(from: info.productName)
        return brand.isEmpty ? "Wired Keyboard" : "\(brand) Keyboard"
    }
}
