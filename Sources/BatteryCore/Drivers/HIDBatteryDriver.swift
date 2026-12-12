import Foundation

public struct HIDDeviceMatch: Equatable, Hashable, Sendable {
    public let vendorID: Int
    public let productID: Int
    public let usagePage: Int
    public let usage: Int

    public init(vendorID: Int, productID: Int, usagePage: Int, usage: Int) {
        self.vendorID = vendorID
        self.productID = productID
        self.usagePage = usagePage
        self.usage = usage
    }

    public var receiverKey: String {
        String(format: "%04X:%04X", vendorID, productID)
    }
}

public struct HIDInterfaceInfo: Equatable, Sendable {
    public let vendorID: Int
    public let productID: Int
    public let usagePage: Int
    public let usage: Int
    public let productName: String
    public let maxFeatureReportSize: Int
    public let maxInputReportSize: Int
    public let maxOutputReportSize: Int

    public init(
        vendorID: Int,
        productID: Int,
        usagePage: Int,
        usage: Int,
        productName: String,
        maxFeatureReportSize: Int,
        maxInputReportSize: Int,
        maxOutputReportSize: Int
    ) {
        self.vendorID = vendorID
        self.productID = productID
        self.usagePage = usagePage
        self.usage = usage
        self.productName = productName
        self.maxFeatureReportSize = maxFeatureReportSize
        self.maxInputReportSize = maxInputReportSize
        self.maxOutputReportSize = maxOutputReportSize
    }

    public var receiverKey: String {
        String(format: "%04X:%04X", vendorID, productID)
    }
}

public protocol HIDSession {
    func sendFeatureReport(_ data: [UInt8], reportID: Int) -> Bool
    func getFeatureReport(reportID: Int, length: Int) -> [UInt8]?
    func sendOutputReport(_ data: [UInt8], reportID: Int) -> Bool
    func readInputReport(timeoutSeconds: TimeInterval, matcher: ([UInt8]) -> Bool) -> [UInt8]?
}

public struct DriverPollResult: Equatable, Sendable {
    public let descriptor: DeviceDescriptor
    public let reading: HIDReadingResult

    public init(descriptor: DeviceDescriptor, reading: HIDReadingResult) {
        self.descriptor = descriptor
        self.reading = reading
    }
}

public protocol HIDBatteryDriver: Sendable {
    var driverID: String { get }
    var matchCriteria: [HIDDeviceMatch] { get }
    /// True when the receiver pushes unsolicited status/battery Input Reports (e.g. sleep/wake interrupts).
    var supportsUnsolicitedInputEvents: Bool { get }
    /// True when polling only reads local dongle RAM (zero peripheral RF wake, <1ms) and can safely run
    /// on a lighter status-check interval (e.g. 30s) to detect sleep/power-off promptly.
    var prefersFastDongleStatusCheck: Bool { get }
    func matches(_ info: HIDInterfaceInfo) -> Bool
    func poll(info: HIDInterfaceInfo, session: HIDSession) -> [DriverPollResult]
    func parseUnsolicitedInputReport(_ payload: [UInt8], info: HIDInterfaceInfo) -> [DriverPollResult]
}

public extension HIDBatteryDriver {
    var supportsUnsolicitedInputEvents: Bool { false }
    var prefersFastDongleStatusCheck: Bool { false }
    func parseUnsolicitedInputReport(_ payload: [UInt8], info: HIDInterfaceInfo) -> [DriverPollResult] { [] }
}
