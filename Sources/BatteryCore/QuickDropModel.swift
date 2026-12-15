import Foundation

/// Supported native macOS sharing targets for Cross-Device Quick Drop.
public enum ShareTargetID: String, CaseIterable, Codable, Hashable, Sendable {
    case airDrop = "airdrop"
    case xiaomiHyperConnect = "xiaomi_hyperconnect"
    case harmonyInterconnect = "harmony_interconnect"

    /// macOS `NSSharingService.Name` / Share Extension bundle identifier.
    public var serviceIdentifier: String {
        switch self {
        case .airDrop:
            return "com.apple.share.AirDrop.send"
        case .xiaomiHyperConnect:
            return "com.xiaomi.hyperConnect.ShareExtension"
        case .harmonyInterconnect:
            return "com.HarmonyOSInterconnection.app.MacShare"
        }
    }

    /// Host application bundle identifier for checking installation when the extension is disabled.
    public var appBundleIdentifier: String? {
        switch self {
        case .airDrop:
            return nil
        case .xiaomiHyperConnect:
            return "com.xiaomi.hyperConnect"
        case .harmonyInterconnect:
            return "com.HarmonyOSInterconnection.app"
        }
    }

    public var displayName: String {
        switch self {
        case .airDrop:
            return "AirDrop"
        case .xiaomiHyperConnect:
            return "小米互联"
        case .harmonyInterconnect:
            return "鸿蒙星河"
        }
    }

    public var subtitle: String {
        switch self {
        case .airDrop:
            return "Apple 设备"
        case .xiaomiHyperConnect:
            return "小米设备"
        case .harmonyInterconnect:
            return "鸿蒙设备"
        }
    }
}

public enum ShareTargetAvailability: Equatable, Sendable {
    case ready
    case extensionDisabled
    case notInstalled

    public var localizedStatusLabel: String {
        switch self {
        case .ready:
            return "已就绪"
        case .extensionDisabled:
            return "未启用"
        case .notInstalled:
            return "未安装"
        }
    }
}

public struct ShareTargetDescriptor: Equatable, Sendable {
    public let id: ShareTargetID
    public let availability: ShareTargetAvailability
    public let isEnabledInSettings: Bool

    public init(
        id: ShareTargetID,
        availability: ShareTargetAvailability,
        isEnabledInSettings: Bool
    ) {
        self.id = id
        self.availability = availability
        self.isEnabledInSettings = isEnabledInSettings
    }
}

public enum QuickDropSessionState: Equatable, Sendable {
    case idle
    case hoveringDrag
    case awaitingSelection
    case takingOff
}

/// Strict zero-copy file URL validator: inspects URL metadata only, never reads file bytes
/// and never creates temporary file copies.
public enum QuickDropFileValidator {
    public static func sanitizeFileURLs(
        _ urls: [URL],
        fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) -> [URL] {
        var seenPaths = Set<String>()
        var result: [URL] = []
        result.reserveCapacity(urls.count)

        for rawURL in urls {
            guard rawURL.isFileURL else { continue }
            let standardized = rawURL.standardizedFileURL
            let path = standardized.path
            guard !path.isEmpty, fileExists(path) else { continue }
            if seenPaths.insert(path).inserted {
                result.append(standardized)
            }
        }
        return result
    }

    public static func summaryTitle(for urls: [URL]) -> String {
        guard !urls.isEmpty else { return "" }
        if urls.count == 1 {
            return urls[0].lastPathComponent
        }
        return "\(urls.count) 个项目"
    }
}
