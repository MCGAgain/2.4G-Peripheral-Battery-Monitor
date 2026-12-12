import Foundation

public struct LowBatteryAlert: Equatable, Sendable {
    public let deviceID: String
    public let deviceName: String
    public let tier: Int
    public let level: Int
    public let title: String
    public let body: String

    public init(
        deviceID: String,
        deviceName: String,
        tier: Int,
        level: Int,
        title: String,
        body: String
    ) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.tier = tier
        self.level = level
        self.title = title
        self.body = body
    }
}

/// Evaluates 20% / 10% / 5% low-battery notification tiers per device with:
/// - `+5%` hysteresis reset (prevents dry-cell voltage bounce re-triggers),
/// - multi-tier jump collapse (fires only ONE alert for the lowest crossed tier),
/// - concise Chinese copy distinguishing rechargeable ("充电") vs replaceable dry-cell ("更换电池").
public final class LowBatteryEvaluator {
    public static let tiers: [Int] = [20, 10, 5]
    public static let hysteresisMargin: Int = 5

    private var notifiedTiers: [String: Set<Int>] = [:]

    public init() {}

    public func evaluate(device: DeviceDescriptor, level: Int, enabled: Bool) -> LowBatteryAlert? {
        guard (1...100).contains(level) else { return nil }

        var notified = notifiedTiers[device.id] ?? []

        // Always update hysteresis resets even if notifications are momentarily paused.
        for tier in Self.tiers where level > tier + Self.hysteresisMargin {
            notified.remove(tier)
        }

        guard enabled else {
            notifiedTiers[device.id] = notified
            return nil
        }

        let newlyCrossed = Self.tiers.filter { level <= $0 && !notified.contains($0) }
        guard let lowestTier = newlyCrossed.min() else {
            notifiedTiers[device.id] = notified
            return nil
        }

        for tier in newlyCrossed {
            notified.insert(tier)
        }
        notifiedTiers[device.id] = notified

        let (title, body) = Self.makeCopy(device: device, tier: lowestTier, level: level)
        return LowBatteryAlert(
            deviceID: device.id,
            deviceName: device.name,
            tier: lowestTier,
            level: level,
            title: title,
            body: body
        )
    }

    public func reset(deviceID: String) {
        notifiedTiers.removeValue(forKey: deviceID)
    }

    private static func makeCopy(device: DeviceDescriptor, tier: Int, level: Int) -> (String, String) {
        let action = (device.powerSource == .replaceableBattery) ? "更换电池" : "充电"
        switch tier {
        case ...5:
            return ("\(device.name) 电量即将耗尽", "剩余 \(level)%，请立即\(action)")
        case ...10:
            return ("\(device.name) 电量过低", "剩余 \(level)%，建议\(action)")
        default:
            return ("\(device.name) 电量低", "剩余 \(level)%")
        }
    }
}
