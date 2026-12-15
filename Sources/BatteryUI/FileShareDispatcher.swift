import AppKit
import BatteryCore

public protocol ShareServiceDispatching: AnyObject {
    func availability(for target: ShareTargetID) -> ShareTargetAvailability
    func canPerform(target: ShareTargetID, with items: [URL]) -> Bool
    @discardableResult
    func perform(target: ShareTargetID, with items: [URL], sourceWindow: NSWindow?) -> Bool
    func cachedIcon(for target: ShareTargetID) -> NSImage
    func openSharingExtensionSettings()
}

/// Single-instance, zero-copy, zero-leak coordinator around macOS `NSSharingService`.
///
/// Key safety invariants:
/// - Never reads file contents or creates temporary copies; forwards original `file://` URLs only.
/// - Never appends `NSSharingService` instances or per-transfer delegates to an array, avoiding
///   leaks when a user dismisses AirDrop or a Share Extension without triggering delegate callbacks.
/// - Downsamples each target's official macOS icon once into a single compact 32x32pt Retina bitmap
///   representation (< 16 KB each) instead of retaining multi-resolution `.icns` containers.
public final class SystemFileShareDispatcher: NSObject, ShareServiceDispatching, NSSharingServiceDelegate {
    private let serviceLookup: (String) -> NSSharingService?
    private let appURLLookup: (String) -> URL?

    private var iconCache: [ShareTargetID: NSImage] = [:]
    private weak var lastSourceWindow: NSWindow?

    public init(
        serviceLookup: @escaping (String) -> NSSharingService? = {
            NSSharingService(named: NSSharingService.Name($0))
        },
        appURLLookup: @escaping (String) -> URL? = {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }
    ) {
        self.serviceLookup = serviceLookup
        self.appURLLookup = appURLLookup
        super.init()
    }

    public func availability(for target: ShareTargetID) -> ShareTargetAvailability {
        if serviceLookup(target.serviceIdentifier) != nil {
            return .ready
        }
        if let bundleID = target.appBundleIdentifier, appURLLookup(bundleID) != nil {
            return .extensionDisabled
        }
        return .notInstalled
    }

    public func canPerform(target: ShareTargetID, with items: [URL]) -> Bool {
        let validURLs = QuickDropFileValidator.sanitizeFileURLs(items)
        guard !validURLs.isEmpty,
              let service = serviceLookup(target.serviceIdentifier) else {
            return false
        }
        return service.canPerform(withItems: validURLs)
    }

    @discardableResult
    public func perform(target: ShareTargetID, with items: [URL], sourceWindow: NSWindow?) -> Bool {
        let validURLs = QuickDropFileValidator.sanitizeFileURLs(items)
        guard !validURLs.isEmpty,
              let service = serviceLookup(target.serviceIdentifier),
              service.canPerform(withItems: validURLs) else {
            return false
        }

        lastSourceWindow = sourceWindow
        service.delegate = self

        // Ensure menu-bar accessory apps present AirDrop / Share Extension sheets in the foreground.
        NSApp.activate(ignoringOtherApps: true)
        service.perform(withItems: validURLs)
        return true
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

        case .xiaomiHyperConnect, .harmonyInterconnect:
            if let bundleID = target.appBundleIdentifier,
               let appURL = appURLLookup(bundleID) {
                return NSWorkspace.shared.icon(forFile: appURL.path)
            }
            if let svcIcon = serviceLookup(target.serviceIdentifier)?.image {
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
            let fallback = NSImage(size: NSSize(width: pointSize, height: pointSize))
            return fallback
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
