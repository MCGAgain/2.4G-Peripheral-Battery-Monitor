import AppKit
import BatteryCore
import Darwin

public protocol ShareServiceDispatching: AnyObject {
    var onUserFeedback: ((String, String) -> Void)? { get set }

    func availability(for target: ShareTargetID) -> ShareTargetAvailability
    func detailSubtitle(for target: ShareTargetID) -> String?
    func canPerform(target: ShareTargetID, with items: [URL]) -> Bool
    @discardableResult
    func perform(target: ShareTargetID, with items: [URL], sourceWindow: NSWindow?) -> Bool
    func cachedIcon(for target: ShareTargetID) -> NSImage
    func openSharingExtensionSettings()
    func openHostApplication(for target: ShareTargetID)
}

public extension ShareServiceDispatching {
    func detailSubtitle(for target: ShareTargetID) -> String? { nil }
    func openHostApplication(for target: ShareTargetID) {}
}

/// Dual-tier, zero-copy, zero-leak coordinator for Cross-Device Quick Drop:
/// - **Tier 1 (`nativeExtension`)**: macOS `NSSharingService` (AirDrop, 小米互联, 鸿蒙星河, 荣耀互联).
/// - **Tier 2 (`experimentalLocalIPC`)**: localhost HTTP IPC via ephemeral `URLSession`
///   (vivo 办公套件 `:9199/rightMenuTransfer` + `config.xml`, OPPO O+互联 `:49889/receive-path`).
///
/// Key safety invariants:
/// - Never reads file contents or creates temporary copies; forwards original `file://` URLs/paths only.
/// - Never appends `NSSharingService` instances or per-transfer delegates to an array, avoiding
///   leaks when a user dismisses AirDrop or a Share Extension without triggering delegate callbacks.
/// - Uses a single delegate-less ephemeral `URLSession` invalidated cleanly in `deinit`, and
///   non-blocking POSIX loopback `connect` (`< 1ms` on `127.0.0.1`, always closes fd) for port probes.
/// - Downsamples each target's official macOS icon once into a single compact 32x32pt Retina bitmap
///   representation (< 16 KB each) instead of retaining multi-resolution `.icns` containers.
public final class SystemFileShareDispatcher: NSObject, ShareServiceDispatching, NSSharingServiceDelegate {
    public typealias LocalHTTPPostHandler = (URL, Data, @escaping (Bool) -> Void) -> Void

    public var onUserFeedback: ((String, String) -> Void)?

    private let serviceLookup: (String) -> NSSharingService?
    private let appURLLookup: (String) -> URL?
    private let isAppRunning: (String) -> Bool
    private let isLocalPortListening: (UInt16) -> Bool
    private let vivoDevicesProvider: () -> [VivoRightMenuDevice]
    private let openApplicationHandler: (URL) -> Void
    private let fileExistsCheck: (String) -> Bool
    private let isDirectoryCheck: (URL) -> Bool
    private let localHTTPPostOverride: LocalHTTPPostHandler?

    private let ephemeralSession: URLSession
    private var iconCache: [ShareTargetID: NSImage] = [:]
    private weak var lastSourceWindow: NSWindow?

    public init(
        serviceLookup: @escaping (String) -> NSSharingService? = {
            NSSharingService(named: NSSharingService.Name($0))
        },
        appURLLookup: @escaping (String) -> URL? = {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        },
        isAppRunning: @escaping (String) -> Bool = { bundleID in
            !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
        },
        isLocalPortListening: ((UInt16) -> Bool)? = nil,
        vivoDevicesProvider: (() -> [VivoRightMenuDevice])? = nil,
        openApplicationHandler: @escaping (URL) -> Void = { appURL in
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: appURL, configuration: config, completionHandler: nil)
        },
        fileExistsCheck: @escaping (String) -> Bool = {
            FileManager.default.fileExists(atPath: $0)
        },
        isDirectoryCheck: @escaping (URL) -> Bool = { url in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        },
        localHTTPPost: LocalHTTPPostHandler? = nil
    ) {
        self.serviceLookup = serviceLookup
        self.appURLLookup = appURLLookup
        self.isAppRunning = isAppRunning
        self.isLocalPortListening = isLocalPortListening ?? { port in
            SystemFileShareDispatcher.probeLoopbackTCPPort(port)
        }
        self.vivoDevicesProvider = vivoDevicesProvider ?? {
            SystemFileShareDispatcher.loadVivoRightMenuDevices()
        }
        self.openApplicationHandler = openApplicationHandler
        self.fileExistsCheck = fileExistsCheck
        self.isDirectoryCheck = isDirectoryCheck
        self.localHTTPPostOverride = localHTTPPost

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 2.5
        config.timeoutIntervalForResource = 5.0
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        self.ephemeralSession = URLSession(configuration: config)

        super.init()
    }

    deinit {
        ephemeralSession.invalidateAndCancel()
        onUserFeedback = nil
    }

    public func availability(for target: ShareTargetID) -> ShareTargetAvailability {
        switch target.tier {
        case .nativeExtension:
            if serviceLookup(target.serviceIdentifier) != nil {
                return .ready
            }
            if let bundleID = target.appBundleIdentifier, appURLLookup(bundleID) != nil {
                return .extensionDisabled
            }
            return .notInstalled

        case .experimentalLocalIPC:
            guard let bundleID = target.appBundleIdentifier,
                  appURLLookup(bundleID) != nil else {
                return .notInstalled
            }
            guard isAppRunning(bundleID),
                  let port = target.localIPCPort,
                  isLocalPortListening(port) else {
                return .appNotRunning
            }
            switch target {
            case .vivoOfficeKit:
                return vivoDevicesProvider().isEmpty ? .deviceNotConnected : .ready
            case .oppoConnect:
                return .ready
            default:
                return .notInstalled
            }
        }
    }

    public func detailSubtitle(for target: ShareTargetID) -> String? {
        switch target {
        case .vivoOfficeKit:
            guard let first = vivoDevicesProvider().first else { return nil }
            return first.isConnected ? first.deviceName : "\(first.deviceName) · 待连接"
        case .oppoConnect:
            return nil
        default:
            return nil
        }
    }

    public func canPerform(target: ShareTargetID, with items: [URL]) -> Bool {
        let validURLs = QuickDropFileValidator.sanitizeFileURLs(items, fileExists: fileExistsCheck)
        guard !validURLs.isEmpty else { return false }

        switch target.tier {
        case .nativeExtension:
            guard let service = serviceLookup(target.serviceIdentifier) else {
                return false
            }
            return service.canPerform(withItems: validURLs)

        case .experimentalLocalIPC:
            guard availability(for: target) == .ready else { return false }
            if target == .oppoConnect {
                let partitioned = QuickDropFileValidator.partitionFilesAndDirectories(
                    validURLs,
                    isDirectory: isDirectoryCheck
                )
                return !partitioned.files.isEmpty
            }
            return true
        }
    }

    @discardableResult
    public func perform(target: ShareTargetID, with items: [URL], sourceWindow: NSWindow?) -> Bool {
        let validURLs = QuickDropFileValidator.sanitizeFileURLs(items, fileExists: fileExistsCheck)
        guard !validURLs.isEmpty else { return false }

        switch target.tier {
        case .nativeExtension:
            guard let service = serviceLookup(target.serviceIdentifier),
                  service.canPerform(withItems: validURLs) else {
                return false
            }

            lastSourceWindow = sourceWindow
            service.delegate = self

            // Ensure menu-bar accessory apps present AirDrop / Share Extension sheets in the foreground.
            NSApp.activate(ignoringOtherApps: true)
            service.perform(withItems: validURLs)
            return true

        case .experimentalLocalIPC:
            switch target {
            case .vivoOfficeKit:
                return performVivoTransfer(with: validURLs)
            case .oppoConnect:
                return performOppoTransfer(with: validURLs)
            default:
                return false
            }
        }
    }

    public func cachedIcon(for target: ShareTargetID) -> NSImage {
        if let existing = iconCache[target] {
            return existing
        }
        let rawIcon = resolveRawIcon(for: target)
        let compact = Self.renderCompactIcon(from: rawIcon, pointSize: 32)
        iconCache[target] = compact
        return compact
    }

    public func openSharingExtensionSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.ExtensionsPreferences?extensionPointIdentifier=com.apple.share-services",
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
        ]
        for urlString in candidates {
            if let url = URL(string: urlString), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    public func openHostApplication(for target: ShareTargetID) {
        guard let bundleID = target.appBundleIdentifier,
              let appURL = appURLLookup(bundleID) else {
            return
        }
        openApplicationHandler(appURL)
    }

    // MARK: - Experimental Local IPC Dispatchers

    private func performVivoTransfer(with validURLs: [URL]) -> Bool {
        guard availability(for: .vivoOfficeKit) == .ready,
              let device = vivoDevicesProvider().first,
              let endpoint = URL(string: "http://127.0.0.1:9199/rightMenuTransfer"),
              let body = VivoRightMenuConfigParser.buildTransferRequestBody(
                  device: device,
                  fileURLs: validURLs
              ) else {
            return false
        }

        postLocalJSON(to: endpoint, body: body) { [weak self] ok in
            guard let self, !ok else { return }
            DispatchQueue.main.async {
                self.openHostApplication(for: .vivoOfficeKit)
                self.onUserFeedback?(
                    "vivo 互联发送未响应",
                    "已打开 vivo 办公套件，请确认手机已连接后重试。"
                )
            }
        }
        return true
    }

    private func performOppoTransfer(with validURLs: [URL]) -> Bool {
        guard availability(for: .oppoConnect) == .ready,
              let endpoint = URL(string: "http://127.0.0.1:49889/receive-path") else {
            return false
        }

        let partitioned = QuickDropFileValidator.partitionFilesAndDirectories(
            validURLs,
            isDirectory: isDirectoryCheck
        )

        guard !partitioned.files.isEmpty else {
            openHostApplication(for: .oppoConnect)
            onUserFeedback?(
                "OPPO 互联暂不支持直接发送文件夹",
                "已打开 O+互联，请将文件夹直接拖入 O+互联窗口，或改为选择单个/多个文件。"
            )
            return false
        }

        let payloads: [Data] = partitioned.files.compactMap {
            OppoReceivePathPayloadBuilder.buildRequestBody(for: $0)
        }
        guard !payloads.isEmpty else { return false }

        if !partitioned.directories.isEmpty {
            onUserFeedback?(
                "OPPO 互联已跳过 \(partitioned.directories.count) 个文件夹",
                "已发送其余 \(payloads.count) 个文件（OPPO 实验接口暂不支持文件夹）。"
            )
        }

        sendSequentialOppoPayloads(payloads, index: 0, endpoint: endpoint)
        return true
    }

    private func sendSequentialOppoPayloads(_ payloads: [Data], index: Int, endpoint: URL) {
        guard index < payloads.count else { return }
        postLocalJSON(to: endpoint, body: payloads[index]) { [weak self] ok in
            guard let self else { return }
            if ok {
                self.sendSequentialOppoPayloads(payloads, index: index + 1, endpoint: endpoint)
            } else {
                DispatchQueue.main.async {
                    self.openHostApplication(for: .oppoConnect)
                    self.onUserFeedback?(
                        "OPPO 互联发送未响应",
                        "已打开 O+互联，请确认手机已连接后重试。"
                    )
                }
            }
        }
    }

    private func postLocalJSON(to url: URL, body: Data, completion: @escaping (Bool) -> Void) {
        if let override = localHTTPPostOverride {
            override(url, body, completion)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body

        let task = ephemeralSession.dataTask(with: request) { _, response, error in
            if error != nil {
                completion(false)
                return
            }
            if let http = response as? HTTPURLResponse {
                completion((200...299).contains(http.statusCode))
            } else {
                completion(false)
            }
        }
        task.resume()
    }

    // MARK: - Lightweight Local Probes (Zero Leaks, < 1ms on Loopback)

    private static func loadVivoRightMenuDevices() -> [VivoRightMenuDevice] {
        guard let data = try? Data(contentsOf: VivoRightMenuConfigParser.defaultConfigURL) else {
            return []
        }
        return VivoRightMenuConfigParser.parse(xmlData: data)
    }

    /// Non-blocking loopback TCP connect probe with 40ms poll timeout; closes fd unconditionally.
    internal static func probeLoopbackTCPPort(_ port: UInt16, timeoutMs: Int32 = 40) -> Bool {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { Darwin.close(fd) }

        let flags = Darwin.fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = Darwin.fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

        let connectResult = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { saPtr in
                Darwin.connect(fd, saPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        if connectResult == 0 {
            return true
        }
        guard errno == EINPROGRESS else {
            return false
        }

        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        let pollResult = Darwin.poll(&pfd, 1, timeoutMs)
        guard pollResult > 0, (pfd.revents & Int16(POLLOUT)) != 0 else {
            return false
        }

        var soError: Int32 = 0
        var errLen = socklen_t(MemoryLayout<Int32>.size)
        guard Darwin.getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &errLen) == 0 else {
            return false
        }
        return soError == 0
    }

    // MARK: - NSSharingServiceDelegate

    public func sharingService(
        _ sharingService: NSSharingService,
        sourceWindowForShareItems items: [Any],
        sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>
    ) -> NSWindow? {
        guard let window = lastSourceWindow,
              window.isVisible,
              window.level != .statusBar else {
            return nil
        }
        return window
    }

    public func sharingService(_ sharingService: NSSharingService, didShareItems items: [Any]) {
        lastSourceWindow = nil
    }

    public func sharingService(
        _ sharingService: NSSharingService,
        didFailToShareItems items: [Any],
        error: Error
    ) {
        lastSourceWindow = nil
    }

    // MARK: - Compact Icon Rendering

    private func resolveRawIcon(for target: ShareTargetID) -> NSImage {
        switch target {
        case .airDrop:
            let systemIconPaths = [
                "/System/Library/PrivateFrameworks/FinderKit.framework/Versions/A/PlugIns/AirDrop.appex/Contents/Resources/AirDrop_AppIcon.icns",
                "/System/Library/CoreServices/CoreTypes.bundle/Contents/Resources/AirDrop.icns",
            ]
            for path in systemIconPaths {
                if let img = NSImage(contentsOfFile: path) {
                    return img
                }
            }
            if let svcIcon = serviceLookup(target.serviceIdentifier)?.image {
                return svcIcon
            }
            return NSImage(systemSymbolName: "dot.radiowaves.left.and.right", accessibilityDescription: target.displayName)
                ?? NSImage(size: NSSize(width: 32, height: 32))

        case .xiaomiHyperConnect, .harmonyInterconnect, .honorConnect, .vivoOfficeKit, .oppoConnect:
            if let bundleID = target.appBundleIdentifier,
               let appURL = appURLLookup(bundleID) {
                return NSWorkspace.shared.icon(forFile: appURL.path)
            }
            if !target.serviceIdentifier.isEmpty,
               let svcIcon = serviceLookup(target.serviceIdentifier)?.image {
                return svcIcon
            }
            return NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: target.displayName)
                ?? NSImage(size: NSSize(width: 32, height: 32))
        }
    }

    private static func renderCompactIcon(from source: NSImage, pointSize: CGFloat) -> NSImage {
        let scale: CGFloat = 2.0
        let pixelSide = Int(pointSize * scale)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelSide,
            pixelsHigh: pixelSide,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 32
        ) else {
            return NSImage(size: NSSize(width: pointSize, height: pointSize))
        }
        rep.size = NSSize(width: pointSize, height: pointSize)

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            NSColor.clear.setFill()
            NSRect(x: 0, y: 0, width: pointSize, height: pointSize).fill()
            source.draw(
                in: NSRect(x: 0, y: 0, width: pointSize, height: pointSize),
                from: .zero,
                operation: .sourceOver,
                fraction: 1.0
            )
        }
        NSGraphicsContext.restoreGraphicsState()

        let result = NSImage(size: NSSize(width: pointSize, height: pointSize))
        result.addRepresentation(rep)
        result.isTemplate = source.isTemplate
        return result
    }
}
