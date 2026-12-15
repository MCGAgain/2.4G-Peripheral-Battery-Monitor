import Foundation

/// Integration tier distinguishing native macOS Share Extensions from experimental local IPC adapters.
public enum ShareTargetTier: String, Codable, Equatable, Sendable {
    /// Native macOS Share Extension (`NSSharingService`): Apple AirDrop, 小米互联, 鸿蒙星河, 荣耀互联.
    case nativeExtension
    /// Experimental localhost HTTP IPC adapter (no macOS Share Extension): vivo 办公套件, OPPO O+互联.
    case experimentalLocalIPC
}

/// Supported cross-device Quick Drop targets, ordered with native Share Extensions first
/// followed by experimental local-IPC desktop suites.
public enum ShareTargetID: String, CaseIterable, Codable, Hashable, Sendable {
    case airDrop = "airdrop"
    case xiaomiHyperConnect = "xiaomi_hyperconnect"
    case harmonyInterconnect = "harmony_interconnect"
    case honorConnect = "honor_connect"
    case vivoOfficeKit = "vivo_office_kit"
    case oppoConnect = "oppo_connect"

    public static let nativeTargets: [ShareTargetID] = [
        .airDrop,
        .xiaomiHyperConnect,
        .harmonyInterconnect,
        .honorConnect,
    ]

    public static let experimentalTargets: [ShareTargetID] = [
        .vivoOfficeKit,
        .oppoConnect,
    ]

    public var tier: ShareTargetTier {
        switch self {
        case .airDrop, .xiaomiHyperConnect, .harmonyInterconnect, .honorConnect:
            return .nativeExtension
        case .vivoOfficeKit, .oppoConnect:
            return .experimentalLocalIPC
        }
    }

    public var isExperimental: Bool {
        tier == .experimentalLocalIPC
    }

    /// macOS `NSSharingService.Name` / Share Extension bundle identifier (`nil` for local-IPC targets).
    public var serviceIdentifier: String {
        switch self {
        case .airDrop:
            return "com.apple.share.AirDrop.send"
        case .xiaomiHyperConnect:
            return "com.xiaomi.hyperConnect.ShareExtension"
        case .harmonyInterconnect:
            return "com.HarmonyOSInterconnection.app.MacShare"
        case .honorConnect:
            return "com.hihonor.hihonornote.shareextension"
        case .vivoOfficeKit, .oppoConnect:
            return ""
        }
    }

    /// Host application bundle identifier for checking installation / launch state.
    public var appBundleIdentifier: String? {
        switch self {
        case .airDrop:
            return nil
        case .xiaomiHyperConnect:
            return "com.xiaomi.hyperConnect"
        case .harmonyInterconnect:
            return "com.HarmonyOSInterconnection.app"
        case .honorConnect:
            return "com.hihonor.hihonornote"
        case .vivoOfficeKit:
            return "com.vivo.pcsuite"
        case .oppoConnect:
            return "com.oplus.devicespace"
        }
    }

    /// Localhost HTTP port used by experimental desktop-suite targets (`nil` for native extensions).
    public var localIPCPort: UInt16? {
        switch self {
        case .vivoOfficeKit:
            return 9199
        case .oppoConnect:
            return 49889
        case .airDrop, .xiaomiHyperConnect, .harmonyInterconnect, .honorConnect:
            return nil
        }
    }

    /// Whether the target reliably accepts directories directly.
    /// OPPO O+Connect's `/receive-path` handler throws in its directory branch and drops `addressStr`.
    public var supportsDirectories: Bool {
        self != .oppoConnect
    }

    public var displayName: String {
        switch self {
        case .airDrop:
            return "AirDrop"
        case .xiaomiHyperConnect:
            return "小米互联"
        case .harmonyInterconnect:
            return "鸿蒙星河"
        case .honorConnect:
            return "荣耀互联"
        case .vivoOfficeKit:
            return "vivo 互联"
        case .oppoConnect:
            return "OPPO 互联"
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
        case .honorConnect:
            return "荣耀设备"
        case .vivoOfficeKit:
            return "vivo 设备"
        case .oppoConnect:
            return "OPPO 设备"
        }
    }
}

public enum ShareTargetAvailability: Equatable, Sendable {
    case ready
    case extensionDisabled
    case appNotRunning
    case deviceNotConnected
    case notInstalled

    public var localizedStatusLabel: String {
        switch self {
        case .ready:
            return "已就绪"
        case .extensionDisabled:
            return "未启用"
        case .appNotRunning:
            return "未启动"
        case .deviceNotConnected:
            return "未连设备"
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

    /// Splits already-validated URLs into regular files vs directories using filesystem metadata only.
    public static func partitionFilesAndDirectories(
        _ urls: [URL],
        isDirectory: (URL) -> Bool = { url in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        }
    ) -> (files: [URL], directories: [URL]) {
        var files: [URL] = []
        var directories: [URL] = []
        files.reserveCapacity(urls.count)
        for url in urls {
            if isDirectory(url) {
                directories.append(url)
            } else {
                files.append(url)
            }
        }
        return (files, directories)
    }

    public static func summaryTitle(for urls: [URL]) -> String {
        guard !urls.isEmpty else { return "" }
        if urls.count == 1 {
            return urls[0].lastPathComponent
        }
        return "\(urls.count) 个项目"
    }
}

// MARK: - Experimental Local IPC Helpers (vivo & OPPO)

/// A connected or pre-connect vivo device parsed from `pcsuite_ex`'s `config.xml`.
public struct VivoRightMenuDevice: Equatable, Sendable {
    public let deviceID: String
    public let deviceName: String
    public let targetRoute: String

    public var isConnected: Bool {
        targetRoute.lowercased() == "/filemanager"
    }

    public init(deviceID: String, deviceName: String, targetRoute: String) {
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.targetRoute = targetRoute
    }
}

/// Pure-Foundation XML & payload builder for vivo Office Kit's local `/rightMenuTransfer` IPC.
/// Reads metadata written by `pcsuite.app` (`RightMenuManager.updateDevices`) with zero copying.
public enum VivoRightMenuConfigParser {
    public static var defaultConfigURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Containers/com.vivo.pcsuite.pcsuite-ex/Data/config.xml")
    }

    /// Parses `<item text="..." name="..." arguments="--target=... --deviceid=... ..."/>` entries.
    /// Connected devices (`--target=/filemanager`) are prioritized ahead of pre-connect entries.
    public static func parse(xmlData: Data) -> [VivoRightMenuDevice] {
        guard !xmlData.isEmpty else { return [] }
        let delegate = XMLItemCollector()
        let parser = XMLParser(data: xmlData)
        parser.delegate = delegate
        guard parser.parse() else { return [] }

        var connected: [VivoRightMenuDevice] = []
        var preConnect: [VivoRightMenuDevice] = []
        var seenIDs = Set<String>()

        for attrs in delegate.itemAttributes {
            let nameAttr = (attrs["name"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if nameAttr.isEmpty || nameAttr.caseInsensitiveCompare("default") == .orderedSame {
                continue
            }
            let argsString = attrs["arguments"] ?? ""
            let parsedArgs = parseArguments(argsString)
            let deviceID = parsedArgs.deviceID ?? nameAttr
            guard !deviceID.isEmpty, seenIDs.insert(deviceID).inserted else { continue }

            let deviceName = (attrs["text"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let targetRoute = parsedArgs.target ?? "/filemanager"
            let device = VivoRightMenuDevice(
                deviceID: deviceID,
                deviceName: deviceName.isEmpty ? "vivo 设备" : deviceName,
                targetRoute: targetRoute
            )
            if device.isConnected {
                connected.append(device)
            } else {
                preConnect.append(device)
            }
        }
        return connected + preConnect
    }

    /// Encodes the exact JSON body expected by `POST http://127.0.0.1:9199/rightMenuTransfer`
    /// (`pcsuite_ex` + `handleOuterUploadFiles`):
    /// `{"target":"/filemanager","deviceid":"<id>","filepath":"{\"mode\":0,\"path\":[\"/a\",\"/b\"]}"}`
    public static func buildTransferRequestBody(
        device: VivoRightMenuDevice,
        fileURLs: [URL]
    ) -> Data? {
        let paths = fileURLs.map(\.path)
        guard !paths.isEmpty else { return nil }

        let innerPayload: [String: Any] = [
            "mode": 0,
            "path": paths,
        ]
        guard let innerData = try? JSONSerialization.data(withJSONObject: innerPayload, options: []),
              let innerJSON = String(data: innerData, encoding: .utf8) else {
            return nil
        }

        let outerPayload: [String: Any] = [
            "target": device.targetRoute,
            "deviceid": device.deviceID,
            "filepath": innerJSON,
        ]
        return try? JSONSerialization.data(withJSONObject: outerPayload, options: [])
    }

    private static func parseArguments(_ args: String) -> (target: String?, deviceID: String?) {
        var target: String?
        var deviceID: String?
        for token in args.split(whereSeparator: { $0.isWhitespace }) {
            if token.hasPrefix("--target=") {
                let value = String(token.dropFirst("--target=".count))
                if !value.isEmpty { target = value }
            } else if token.hasPrefix("--deviceid=") {
                let value = String(token.dropFirst("--deviceid=".count))
                if !value.isEmpty { deviceID = value }
            }
        }
        return (target, deviceID)
    }

    private final class XMLItemCollector: NSObject, XMLParserDelegate {
        var itemAttributes: [[String: String]] = []

        func parser(
            _ parser: XMLParser,
            didStartElement elementName: String,
            namespaceURI: String?,
            qualifiedName qName: String?,
            attributes attributeDict: [String: String] = [:]
        ) {
            if elementName == "item" {
                itemAttributes.append(attributeDict)
            }
        }
    }
}

/// Payload encoder for OPPO O+Connect's local `POST http://127.0.0.1:49889/receive-path` IPC.
public enum OppoReceivePathPayloadBuilder {
    public static func buildRequestBody(for fileURL: URL) -> Data? {
        let path = fileURL.path
        guard !path.isEmpty else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["path": path], options: [])
    }
}
