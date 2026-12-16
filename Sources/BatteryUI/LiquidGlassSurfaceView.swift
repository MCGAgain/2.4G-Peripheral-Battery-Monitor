import AppKit
import BatteryCore
import QuartzCore

/// Rounded frosted-glass view (`NSVisualEffectView`) designed to be mounted **directly** as
/// `panel.contentView` in Classic Frosted mode. Per AppKit's `NSVisualEffectView` contract,
/// setting `maskImage` directly on the window's `contentView` ensures WindowServer clips BOTH
/// the frosted backdrop AND the window drop shadow cleanly with zero 90-degree corner artifacts.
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

/// Shared optical recipe for Apple Control Center `.regular` Liquid Glass modules.
/// Always stays on `.regular` (`0`, soft gaussian background blur + specular refractive rim)
/// with smooth continuous transparency modulation (`1.0` pure glass -> `0.0` higher-contrast tint)
/// and ZERO mid-slider threshold cliff.
internal enum ControlCenterGlassStyle {
    static var supportsNativeLiquidGlass: Bool {
        if #available(macOS 26.0, *) {
            return NSClassFromString("NSGlassEffectView") != nil
        }
        return false
    }

    static var supportsGlassContainer: Bool {
        if #available(macOS 26.0, *) {
            return NSClassFromString("NSGlassEffectContainerView") != nil
        }
        return false
    }

    static func makeNativeGlassView(
        frame: NSRect = .zero,
        cornerRadius: CGFloat,
        interactive: Bool
    ) -> NSView? {
        guard #available(macOS 26.0, *),
              let cls = NSClassFromString("NSGlassEffectView") as? NSView.Type else {
            return nil
        }
        let view = cls.init(frame: frame)
        view.setValue(NSNumber(value: Double(cornerRadius)), forKey: "cornerRadius")
        view.setValue(NSNumber(value: 0), forKey: "style") // .regular (Control Center blurred glass)
        if #available(macOS 27.0, *),
           interactive,
           view.responds(to: NSSelectorFromString("setEffectIsInteractive:")) {
            view.setValue(NSNumber(value: true), forKey: "effectIsInteractive")
        }
        return view
    }

    static func makeGlassContainerView(frame: NSRect, spacing: CGFloat = 10) -> NSView? {
        guard #available(macOS 26.0, *),
              let cls = NSClassFromString("NSGlassEffectContainerView") as? NSView.Type else {
            return nil
        }
        let view = cls.init(frame: frame)
        view.setValue(NSNumber(value: Double(spacing)), forKey: "spacing")
        return view
    }

    static func configureGlass(_ glass: NSView, cornerRadius: CGFloat, transparency: Double) {
        glass.setValue(NSNumber(value: Double(cornerRadius)), forKey: "cornerRadius")
        glass.setValue(NSNumber(value: 0), forKey: "style")

        let clamped = min(1.0, max(0.0, transparency))
        let veilAlpha = CGFloat((1.0 - clamped) * 0.48)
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
}

/// A self-sizing Control Center module card that renders as:
/// - **Liquid Glass mode**: its own floating native `NSGlassEffectView` (`.regular` blurred glass
///   with luminous refractive rim, batched by the enclosing `NSGlassEffectContainerView`).
/// - **Classic Frosted mode**: either a crisp translucent recessed card (`classicShowsCardChrome = true`)
///   or transparent chrome (`classicShowsCardChrome = false`, e.g. header/footer labels) inside the
///   single unified `BorderedVibrancyView` panel.
///
/// Guarantees Auto Layout constraints are strictly re-bound whenever detaching from `NSGlassEffectView`
/// so content NEVER collapses to `0x0`.
internal class AdaptiveGlassModuleView: NSView {
    let bodyContainer = NSView()

    private let glassCornerRadius: CGFloat
    private let classicCornerRadius: CGFloat
    private let classicShowsCardChrome: Bool
    private let interactiveGlass: Bool
    private let nativeGlassView: NSView?

    private var classicBodyConstraints: [NSLayoutConstraint] = []
    private var currentMode: AppearanceMode
    private var currentTransparency: Double
    private var isApplyingStyle: Bool = false

    internal var isUsingModuleGlassForTesting: Bool {
        nativeGlassView != nil && nativeGlassView?.isHidden == false
    }

    init(
        cornerRadius: CGFloat = 20,
        classicCornerRadius: CGFloat = 12,
        classicShowsCardChrome: Bool = true,
        interactiveGlass: Bool = false,
        initialMode: AppearanceMode = .liquidGlass,
        initialTransparency: Double = 0.75
    ) {
        self.glassCornerRadius = cornerRadius
        self.classicCornerRadius = classicCornerRadius
        self.classicShowsCardChrome = classicShowsCardChrome
        self.interactiveGlass = interactiveGlass
        self.currentMode = initialMode
        self.currentTransparency = min(1.0, max(0.0, initialTransparency))
        self.nativeGlassView = ControlCenterGlassStyle.makeNativeGlassView(
            cornerRadius: cornerRadius,
            interactive: interactiveGlass
        )

        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = false

        bodyContainer.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.wantsLayer = true
        bodyContainer.layer?.backgroundColor = NSColor.clear.cgColor

        if let glass = nativeGlassView {
            glass.translatesAutoresizingMaskIntoConstraints = false
            glass.isHidden = true
            addSubview(glass)
            NSLayoutConstraint.activate([
                glass.topAnchor.constraint(equalTo: topAnchor),
                glass.bottomAnchor.constraint(equalTo: bottomAnchor),
                glass.leadingAnchor.constraint(equalTo: leadingAnchor),
                glass.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
        }

        applyAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setAppearance(mode: AppearanceMode, transparency: Double) {
        let clamped = min(1.0, max(0.0, transparency))
        let changed = (currentMode != mode) || abs(currentTransparency - clamped) > 0.0005
        guard changed else { return }
        currentMode = mode
        currentTransparency = clamped
        applyAppearance()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    func updateClassicChromeColors(hovered: Bool = false, pressed: Bool = false) {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let useGlass = (!reduceTransparency && currentMode == .liquidGlass && nativeGlassView != nil)
        guard !useGlass else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
            return
        }

        guard classicShowsCardChrome else {
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
            return
        }

        layer?.cornerRadius = classicCornerRadius
        layer?.borderWidth = 0.5
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let alpha: CGFloat
            if pressed {
                alpha = isDark ? 0.165 : 0.125
            } else if hovered {
                alpha = isDark ? 0.115 : 0.09
            } else {
                alpha = isDark ? 0.075 : 0.055
            }
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
            layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(hovered ? 0.22 : 0.13)
                : NSColor.labelColor.withAlphaComponent(hovered ? 0.13 : 0.075)).cgColor
        }
    }

    private func applyAppearance() {
        guard !isApplyingStyle else { return }
        isApplyingStyle = true
        defer { isApplyingStyle = false }

        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let useGlass = (!reduceTransparency && currentMode == .liquidGlass && nativeGlassView != nil)

        if useGlass, let glass = nativeGlassView {
            NSLayoutConstraint.deactivate(classicBodyConstraints)
            classicBodyConstraints.removeAll()

            glass.isHidden = false
            let currentContent = glass.value(forKey: "contentView") as? NSView
            if currentContent !== bodyContainer {
                bodyContainer.removeFromSuperview()
                bodyContainer.translatesAutoresizingMaskIntoConstraints = false
                glass.setValue(bodyContainer, forKey: "contentView")
            }
            ControlCenterGlassStyle.configureGlass(
                glass,
                cornerRadius: glassCornerRadius,
                transparency: currentTransparency
            )
            layer?.backgroundColor = NSColor.clear.cgColor
            layer?.borderColor = NSColor.clear.cgColor
            layer?.borderWidth = 0
        } else {
            if let glass = nativeGlassView {
                if glass.responds(to: NSSelectorFromString("setContentView:")) {
                    glass.setValue(nil, forKey: "contentView")
                }
                glass.isHidden = true
            }
            if bodyContainer.superview !== self {
                bodyContainer.removeFromSuperview()
                bodyContainer.translatesAutoresizingMaskIntoConstraints = false
                addSubview(bodyContainer)
                classicBodyConstraints = [
                    bodyContainer.topAnchor.constraint(equalTo: topAnchor),
                    bodyContainer.bottomAnchor.constraint(equalTo: bottomAnchor),
                    bodyContainer.leadingAnchor.constraint(equalTo: leadingAnchor),
                    bodyContainer.trailingAnchor.constraint(equalTo: trailingAnchor),
                ]
                NSLayoutConstraint.activate(classicBodyConstraints)
            }
            updateClassicChromeColors()
        }
    }
}

/// Manages a borderless floating `NSPanel`'s root surface by mounting the active surface view
/// **directly** as `panel.contentView` — never wrapping it in an unclipped container `NSView`.
///
/// - **Liquid Glass mode (macOS 26+)**: mounts `NSGlassEffectContainerView` directly as `panel.contentView`
///   with `panel.hasShadow = false` (transparent air between floating Control Center glass modules,
///   matching macOS 27 Control Center). Zero outer box, zero square shadow corners possible!
/// - **Classic Frosted mode**: mounts `BorderedVibrancyView` directly as `panel.contentView` with
///   `panel.hasShadow = true` and explicit Auto Layout constraints pinning `contentContainer` edge-to-edge
///   so switching back from `NSGlassEffectContainerView` NEVER collapses content to `0x0`.
internal final class PanelSurfaceHost {
    static let cornerRadius: CGFloat = BorderedVibrancyView.cornerRadius

    public static var supportsNativeLiquidGlass: Bool {
        ControlCenterGlassStyle.supportsNativeLiquidGlass
    }

    let contentContainer: NSView

    private weak var panel: NSWindow?
    private let classicVibrancyView: BorderedVibrancyView
    private let glassContainerView: NSView?
    private var classicContainerConstraints: [NSLayoutConstraint] = []
    private var accessibilityObserver: NSObjectProtocol?

    private var _mode: AppearanceMode
    private var _transparency: Double
    private var isApplyingSurface: Bool = false

    var mode: AppearanceMode { _mode }
    var transparency: Double { _transparency }

    /// The view whose layer should be transformed during Control Center open/close bloom animations.
    var animationRootView: NSView {
        if isUsingNativeLiquidGlassForTesting {
            return contentContainer
        }
        return classicVibrancyView
    }

    internal var isUsingNativeLiquidGlassForTesting: Bool {
        guard let panel, let glassContainerView else { return false }
        return panel.contentView === glassContainerView
    }

    internal var panelContentViewIsSurfaceForTesting: Bool {
        guard let contentView = panel?.contentView else { return false }
        return contentView === classicVibrancyView || (glassContainerView != nil && contentView === glassContainerView)
    }

    internal var classicMaskImageForTesting: NSImage? {
        classicVibrancyView.maskImage
    }

    init(
        panel: NSWindow,
        initialSize: NSSize,
        initialMode: AppearanceMode = .liquidGlass,
        initialTransparency: Double = 0.75,
        glassSpacing: CGFloat = 10
    ) {
        self.panel = panel
        self._mode = initialMode
        self._transparency = min(1.0, max(0.0, initialTransparency))

        let initialRect = NSRect(origin: .zero, size: initialSize)
        self.classicVibrancyView = BorderedVibrancyView(frame: initialRect)
        self.classicVibrancyView.autoresizingMask = [.width, .height]

        self.glassContainerView = ControlCenterGlassStyle.makeGlassContainerView(
            frame: initialRect,
            spacing: glassSpacing
        )
        self.glassContainerView?.autoresizingMask = [.width, .height]

        let container = AppearanceObservingContainerView(frame: initialRect)
        container.autoresizingMask = [.width, .height]
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        self.contentContainer = container

        container.onAppearanceChanged = { [weak self] in
            self?.applySurface(forceShadowInvalidation: false)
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

    func update(mode: AppearanceMode, transparency: Double) {
        let clamped = min(1.0, max(0.0, transparency))
        let modeChanged = (_mode != mode)
        let transparencyChanged = abs(_transparency - clamped) > 0.0005
        guard modeChanged || transparencyChanged else { return }

        _mode = mode
        _transparency = clamped
        applySurface(forceShadowInvalidation: modeChanged)
    }

    private func applySurface(forceShadowInvalidation: Bool) {
        guard !isApplyingSurface, let panel else { return }
        isApplyingSurface = true
        defer { isApplyingSurface = false }

        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let useNativeGlass = (!reduceTransparency && _mode == .liquidGlass && glassContainerView != nil)
        let currentSize = panel.contentLayoutRect.size
        let targetBounds = NSRect(origin: .zero, size: currentSize)

        var swappedContentView = false

        if useNativeGlass, let glassContainer = glassContainerView {
            if panel.contentView !== glassContainer {
                NSLayoutConstraint.deactivate(classicContainerConstraints)
                classicContainerConstraints.removeAll()
                contentContainer.removeFromSuperview()

                glassContainer.frame = targetBounds
                panel.hasShadow = false
                panel.contentView = glassContainer

                // Restore nil appearance so NSGlassEffectView's native adaptive appearance runs unimpeded.
                contentContainer.appearance = nil
                // NSGlassEffectContainerView binds its contentView via Auto Layout;
                // reset frame & autoresizing cleanly before handing off.
                contentContainer.translatesAutoresizingMaskIntoConstraints = true
                contentContainer.autoresizingMask = [.width, .height]
                contentContainer.frame = glassContainer.bounds
                glassContainer.setValue(contentContainer, forKey: "contentView")
                swappedContentView = true
            }
        } else {
            if panel.contentView !== classicVibrancyView {
                if let glassContainer = glassContainerView,
                   glassContainer.responds(to: NSSelectorFromString("setContentView:")) {
                    glassContainer.setValue(nil, forKey: "contentView")
                }
                contentContainer.removeFromSuperview()

                classicVibrancyView.frame = targetBounds
                panel.hasShadow = true
                panel.contentView = classicVibrancyView

                // CRITICAL: NSGlassEffectContainerView mutates contentContainer.translatesAutoresizingMaskIntoConstraints
                // to `false`; always pin with explicit Auto Layout constraints so Classic Frosted NEVER collapses to 0x0!
                contentContainer.translatesAutoresizingMaskIntoConstraints = false
                classicVibrancyView.addSubview(contentContainer)
                classicContainerConstraints = [
                    contentContainer.topAnchor.constraint(equalTo: classicVibrancyView.topAnchor),
                    contentContainer.bottomAnchor.constraint(equalTo: classicVibrancyView.bottomAnchor),
                    contentContainer.leadingAnchor.constraint(equalTo: classicVibrancyView.leadingAnchor),
                    contentContainer.trailingAnchor.constraint(equalTo: classicVibrancyView.trailingAnchor),
                ]
                NSLayoutConstraint.activate(classicContainerConstraints)
                swappedContentView = true
            }
            // Prevent NSVisualEffectView's legacy NSAppearanceNameVibrantDark from causing macOS 27
            // AppKitSwitch press highlight to boost system blue (#007AFF) into electric cyan (#4EE5FF).
            let appAppearance = NSApp?.effectiveAppearance ?? classicVibrancyView.effectiveAppearance
            let isDark = appAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            contentContainer.appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
            configureClassicVibrancy(
                classicVibrancyView,
                mode: _mode,
                transparency: _transparency,
                reduceTransparency: reduceTransparency
            )
        }

        if swappedContentView {
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        if swappedContentView || forceShadowInvalidation {
            panel.invalidateShadow()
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
}

/// Compatibility namespace exposing native Liquid Glass capability query.
internal enum LiquidGlassSurfaceView {
    public static var supportsNativeLiquidGlass: Bool {
        PanelSurfaceHost.supportsNativeLiquidGlass
    }
}
