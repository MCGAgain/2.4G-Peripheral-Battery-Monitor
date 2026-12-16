import AppKit
import BatteryCore
import QuartzCore

/// Rounded frosted-glass view (`NSVisualEffectView`) designed to be mounted **directly** as
/// `panel.contentView`. Per AppKit's `NSVisualEffectView` contract, setting `maskImage` directly
/// on the window's `contentView` ensures WindowServer clips BOTH the frosted backdrop AND the
/// window drop shadow cleanly with zero 90-degree corner artifacts.
internal final class BorderedVibrancyView: NSVisualEffectView {
    static let cornerRadius: CGFloat = 20

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        maskImage = Self.makeRoundedMaskImage(cornerRadius: Self.cornerRadius)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
        layer?.cornerCurve = .circular
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        updateBorderColor()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBorderColor()
    }

    private func updateBorderColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
    }

    /// 9-slice stretchable rounded mask so macOS WindowServer clips both the `CABackdropLayer`
    /// frosted glass and the panel's drop shadow cleanly with zero square corner artifacts.
    static func makeRoundedMaskImage(cornerRadius: CGFloat) -> NSImage {
        let edge = cornerRadius * 2 + 2
        let size = NSSize(width: edge, height: edge)
        let image = NSImage(size: size, flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: cornerRadius, yRadius: cornerRadius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(
            top: cornerRadius,
            left: cornerRadius,
            bottom: cornerRadius,
            right: cornerRadius
        )
        image.resizingMode = .stretch
        return image
    }
}

private final class AppearanceObservingContainerView: NSView {
    var onAppearanceChanged: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }
}

/// Manages a borderless floating `NSPanel`'s backdrop by mounting the single active surface view
/// **directly** as `panel.contentView` — never wrapping it in an unclipped container `NSView`.
///
/// Two cleanly separated modes (zero mid-slider cliff or sudden material jumps):
/// - `.classicFrosted`: mounts `BorderedVibrancyView` directly as `panel.contentView` (pure matte frosted glass).
/// - `.liquidGlass`: on macOS 26+, mounts Apple's native `NSGlassEffectView` directly as `panel.contentView`
///   using `.regular` style (`0`) across the entire transparency range — matching Apple Control Center and
///   native `NSPopover` with gentle background blur, crisp specular rim, and continuously adjustable
///   transparency veil (`0%` high-contrast readable glass -> `100%` pure maximum native glass translucency).
internal final class PanelSurfaceHost {
    static let cornerRadius: CGFloat = BorderedVibrancyView.cornerRadius

    /// Returns true on macOS 26+ where Apple's native `NSGlassEffectView` class exists in AppKit.
    public static var supportsNativeLiquidGlass: Bool {
        if #available(macOS 26.0, *) {
            return NSClassFromString("NSGlassEffectView") != nil
        }
        return false
    }

    let contentContainer: NSView

    private weak var panel: NSWindow?
    private let classicVibrancyView: BorderedVibrancyView
    private let nativeGlassView: NSView?
    private let interactiveGlass: Bool
    private var accessibilityObserver: NSObjectProtocol?

    private var _mode: AppearanceMode
    private var _transparency: Double
    private var isApplyingSurface: Bool = false

    var mode: AppearanceMode { _mode }
    var transparency: Double { _transparency }

    internal var isUsingNativeLiquidGlassForTesting: Bool {
        guard let panel, let nativeGlassView else { return false }
        return panel.contentView === nativeGlassView
    }

    internal var panelContentViewIsSurfaceForTesting: Bool {
        guard let contentView = panel?.contentView else { return false }
        return contentView === classicVibrancyView || (nativeGlassView != nil && contentView === nativeGlassView)
    }

    internal var classicMaskImageForTesting: NSImage? {
        classicVibrancyView.maskImage
    }

    init(
        panel: NSWindow,
        initialSize: NSSize,
        initialMode: AppearanceMode = .liquidGlass,
        initialTransparency: Double = 0.75,
        interactiveGlass: Bool = false
    ) {
        self.panel = panel
        self._mode = initialMode
        self._transparency = min(1.0, max(0.0, initialTransparency))
        self.interactiveGlass = interactiveGlass

        let initialRect = NSRect(origin: .zero, size: initialSize)
        self.classicVibrancyView = BorderedVibrancyView(frame: initialRect)
        self.classicVibrancyView.autoresizingMask = [.width, .height]

        self.nativeGlassView = Self.makeNativeGlassView(
            frame: initialRect,
            interactive: interactiveGlass
        )
        self.nativeGlassView?.autoresizingMask = [.width, .height]

        let container = AppearanceObservingContainerView(frame: initialRect)
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        self.contentContainer = container

        container.onAppearanceChanged = { [weak self] in
            self?.refreshSurfaceAppearance(invalidateShadow: false)
        }

        applySurface(forceShadowInvalidation: true)

        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.applySurface(forceShadowInvalidation: true)
        }
    }

    deinit {
        if let observer = accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            accessibilityObserver = nil
        }
        if let container = contentContainer as? AppearanceObservingContainerView {
            container.onAppearanceChanged = nil
        }
    }

    /// Updates mode and/or transparency in O(1). Swaps `panel.contentView` ONLY when the surface
    /// type actually changes; live transparency slider drags touch only `tintColor` at 120fps.
    func update(mode: AppearanceMode, transparency: Double) {
        let clamped = min(1.0, max(0.0, transparency))
        let modeChanged = (_mode != mode)
        let transparencyChanged = abs(_transparency - clamped) > 0.0005
        guard modeChanged || transparencyChanged else { return }

        _mode = mode
        _transparency = clamped
        applySurface(forceShadowInvalidation: modeChanged)
    }

    private func refreshSurfaceAppearance(invalidateShadow: Bool) {
        applySurface(forceShadowInvalidation: invalidateShadow)
    }

    private func applySurface(forceShadowInvalidation: Bool) {
        guard !isApplyingSurface, let panel else { return }
        isApplyingSurface = true
        defer { isApplyingSurface = false }

        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let useNativeGlass = (!reduceTransparency && _mode == .liquidGlass && nativeGlassView != nil)
        let currentSize = panel.contentLayoutRect.size
        let targetBounds = NSRect(origin: .zero, size: currentSize)

        var swappedContentView = false

        if useNativeGlass, let glass = nativeGlassView {
            if panel.contentView !== glass {
                contentContainer.removeFromSuperview()
                glass.frame = targetBounds
                panel.contentView = glass
                contentContainer.frame = glass.bounds
                glass.setValue(contentContainer, forKey: "contentView")
                swappedContentView = true
            }
            configureNativeGlass(glass, transparency: _transparency)
        } else {
            if panel.contentView !== classicVibrancyView {
                if let glass = nativeGlassView,
                   glass.responds(to: NSSelectorFromString("setContentView:")) {
                    glass.setValue(nil, forKey: "contentView")
                }
                contentContainer.removeFromSuperview()
                classicVibrancyView.frame = targetBounds
                panel.contentView = classicVibrancyView
                contentContainer.frame = classicVibrancyView.bounds
                classicVibrancyView.addSubview(contentContainer)
                swappedContentView = true
            }
            configureClassicVibrancy(
                classicVibrancyView,
                mode: _mode,
                transparency: _transparency,
                reduceTransparency: reduceTransparency
            )
        }

        if swappedContentView || forceShadowInvalidation {
            panel.invalidateShadow()
        }
    }

    private func configureNativeGlass(_ glass: NSView, transparency: Double) {
        glass.setValue(NSNumber(value: Double(Self.cornerRadius)), forKey: "cornerRadius")
        // Stay continuously on `.regular` (0) — Apple Control Center / native NSPopover Liquid Glass
        // with gentle background blur, crisp specular rim, and zero abrupt material cliff.
        glass.setValue(NSNumber(value: 0), forKey: "style")

        // 1.0 -> pure native Control Center Liquid Glass (tintColor = nil, maximum native translucency).
        // 0.0 -> softly tinted high-contrast Liquid Glass for maximum text legibility over bright windows.
        let veilAlpha = CGFloat((1.0 - min(1.0, max(0.0, transparency))) * 0.52)
        if veilAlpha <= 0.008 {
            glass.setValue(nil, forKey: "tintColor")
        } else {
            glass.effectiveAppearance.performAsCurrentDrawingAppearance {
                let isDark = glass.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let tint = isDark
                    ? NSColor(white: 0.14, alpha: veilAlpha)
                    : NSColor(white: 0.96, alpha: veilAlpha)
                glass.setValue(tint, forKey: "tintColor")
            }
        }
    }

    private func configureClassicVibrancy(
        _ view: BorderedVibrancyView,
        mode: AppearanceMode,
        transparency: Double,
        reduceTransparency: Bool
    ) {
        if reduceTransparency {
            view.material = .windowBackground
            view.state = .inactive
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                view.layer?.borderColor = NSColor.separatorColor.cgColor
                view.layer?.borderWidth = 0.75
            }
            return
        }

        view.state = .active
        if mode == .classicFrosted {
            view.material = .popover
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.clear.cgColor
                view.layer?.borderColor = NSColor.separatorColor.cgColor
                view.layer?.borderWidth = 0.5
            }
        } else {
            // Graceful macOS 13–15 fallback when `.liquidGlass` is chosen on pre-macOS 26 systems
            view.material = transparency > 0.5 ? .hudWindow : .popover
            let rimAlpha = CGFloat(0.14 + transparency * 0.22)
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.clear.cgColor
                let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let rimColor = NSColor.white.withAlphaComponent(isDark ? rimAlpha : rimAlpha + 0.14)
                view.layer?.borderColor = rimColor.cgColor
                view.layer?.borderWidth = 0.75
            }
        }
    }

    private static func makeNativeGlassView(frame: NSRect, interactive: Bool) -> NSView? {
        guard #available(macOS 26.0, *),
              let cls = NSClassFromString("NSGlassEffectView") as? NSView.Type else {
            return nil
        }
        let view = cls.init(frame: frame)
        view.clipsToBounds = true
        view.setValue(NSNumber(value: Double(Self.cornerRadius)), forKey: "cornerRadius")
        view.setValue(NSNumber(value: 0), forKey: "style")
        if #available(macOS 27.0, *),
           interactive,
           view.responds(to: NSSelectorFromString("setEffectIsInteractive:")) {
            view.setValue(NSNumber(value: true), forKey: "effectIsInteractive")
        }
        return view
    }
}

/// Compatibility namespace exposing native Liquid Glass capability query.
internal enum LiquidGlassSurfaceView {
    public static var supportsNativeLiquidGlass: Bool {
        PanelSurfaceHost.supportsNativeLiquidGlass
    }
}
