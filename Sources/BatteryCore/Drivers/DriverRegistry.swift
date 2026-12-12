import Foundation

public struct DriverRegistry: Sendable {
    public static let `default` = DriverRegistry(drivers: [
        RongyuanDriver(),
        RongyuanWiredDriver(),
        XiaomiMouseDriver(),
    ])

    public let drivers: [any HIDBatteryDriver]

    public init(drivers: [any HIDBatteryDriver]) {
        self.drivers = drivers
    }

    public var allMatchCriteria: [HIDDeviceMatch] {
        drivers.flatMap(\.matchCriteria)
    }

    public func driver(for info: HIDInterfaceInfo) -> (any HIDBatteryDriver)? {
        drivers.first { $0.matches(info) }
    }
}
