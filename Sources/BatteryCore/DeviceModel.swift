import Foundation

public enum PeripheralKind: String, Codable, CaseIterable, Sendable {
    case keyboard
    case mouse
    case headset
    case gamepad

    public var shortCode: String {
        switch self {
        case .keyboard: return "K"
        case .mouse: return "M"
        case .headset: return "H"
        case .gamepad: return "G"
        }
    }

    public var localizedLabel: String {
        switch self {
        case .keyboard: return "键盘"
        case .mouse: return "鼠标"
        case .headset: return "耳机"
        case .gamepad: return "手柄"
        }
    }
}

public enum PowerSource: String, Codable, Equatable, Sendable {
    case rechargeable
    case replaceableBattery
}

public enum ConnectionState: String, Codable, Equatable, Sendable {
    case online
    case asleep
    case disconnected

    public var localizedStatus: String {
        switch self {
        case .online: return "2.4G · 在线"
        case .asleep: return "2.4G · 休眠"
        case .disconnected: return "未连接"
        }
    }
}

public struct BatterySample: Codable, Equatable, Sendable {
    public let timestamp: Date
    public let level: Int

    public init(timestamp: Date, level: Int) {
        self.timestamp = timestamp
        self.level = level
    }
}

public struct DeviceDescriptor: Codable, Equatable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let kind: PeripheralKind
    public let powerSource: PowerSource
    public let vendorID: Int
    public let productID: Int
    public let transportLabel: String

    public init(
        id: String,
        name: String,
        kind: PeripheralKind,
        powerSource: PowerSource,
        vendorID: Int,
        productID: Int,
        transportLabel: String = "2.4GHz"
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.powerSource = powerSource
        self.vendorID = vendorID
        self.productID = productID
        self.transportLabel = transportLabel
    }

    public var usbIdentifier: String {
        String(format: "%04X:%04X", vendorID, productID)
    }

    public var receiverKey: String {
        usbIdentifier
    }
}

public struct BatteryReplacedEvent: Equatable, Sendable {
    public let deviceID: String
    public let deviceName: String
    public let previousLevel: Int
    public let newLevel: Int

    public init(deviceID: String, deviceName: String, previousLevel: Int, newLevel: Int) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.previousLevel = previousLevel
        self.newLevel = newLevel
    }
}

public struct DeviceSnapshot: Equatable, Sendable {
    public let descriptor: DeviceDescriptor
    public let state: ConnectionState
    public let level: Int?
    public let lastUpdated: Date?
    public let history: [BatterySample]
    public let showInMenuBar: Bool
    public let isCharging: Bool
    public let isWired: Bool
    public let lastKnownLevel: Int?
    public let drainEstimate: BatteryDrainEstimate?
    public let todayActiveSeconds: TimeInterval
    public let yesterdayActiveSeconds: TimeInterval

    public init(
        descriptor: DeviceDescriptor,
        state: ConnectionState,
        level: Int?,
        lastUpdated: Date?,
        history: [BatterySample],
        showInMenuBar: Bool = true,
        isCharging: Bool = false,
        isWired: Bool = false,
        lastKnownLevel: Int? = nil,
        drainEstimate: BatteryDrainEstimate? = nil,
        todayActiveSeconds: TimeInterval = 0,
        yesterdayActiveSeconds: TimeInterval = 0
    ) {
        self.descriptor = descriptor
        self.state = state
        self.level = level
        self.lastUpdated = lastUpdated
        self.history = history
        self.showInMenuBar = showInMenuBar
        self.isCharging = isCharging
        self.isWired = isWired
        self.lastKnownLevel = lastKnownLevel ?? level
        self.drainEstimate = drainEstimate
        self.todayActiveSeconds = max(0, todayActiveSeconds)
        self.yesterdayActiveSeconds = max(0, yesterdayActiveSeconds)
    }

    public var localizedStatusLabel: String {
        if state == .online && isCharging {
            return isWired ? "USB 有线 · 充电中" : "2.4G · 充电中"
        }
        return state.localizedStatus
    }
}

public enum AppearanceMode: String, Codable, CaseIterable, Equatable, Sendable {
    case classicFrosted = "classic_frosted"
    case liquidGlass = "liquid_glass"

    public var displayTitle: String {
        switch self {
        case .classicFrosted: return "经典磨砂"
        case .liquidGlass: return "液态玻璃"
        }
    }
}

public enum MenuBarLayout: String, Codable, CaseIterable, Sendable {
    case ringWithIconAndPercent
    case compactStacked
    case letterAndRingDigits

    public var displayTitle: String {
        switch self {
        case .ringWithIconAndPercent: return "图标 + 环 + 百分比"
        case .compactStacked: return "上下双行紧凑"
        case .letterAndRingDigits: return "字母 + 环内数字"
        }
    }
}

public enum HIDReadingResult: Equatable, Sendable {
    case online(level: Int)
    case onlinePendingLevel
    case wiredCharging(level: Int?)
    case asleep
    case notReady
    case ignored
}
