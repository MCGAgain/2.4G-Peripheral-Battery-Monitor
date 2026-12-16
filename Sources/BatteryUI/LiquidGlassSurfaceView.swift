import AppKit
import BatteryCore
import QuartzCore

/// Rounded frosted-glass view (`NSVisualEffectView`) mounted **directly** as `panel.contentView`
/// in Classic Frosted mode (and on macOS 13–15). Keeping `appearance == nil` on this root view
/// guarantees `viewDidChangeEffectiveAppearance()` always fires on live Light ↔ Dark switches
/// even while child `contentContainer` uses standard non-vibrant Aqua/DarkAqua.
internal final class BorderedVibrancyView: NSVisualEffectView {
    static let cornerRadius: CGFloat = 20

    var onAppearanceChanged: (() -> Void)?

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
        onAppearanceChanged?()
    }

    private func updateBorderColor() {
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        layer?.borderWidth = increaseContrast ? 1.0 : 0.5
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

/// Transparent root surface mounted directly as `panel.contentView` in Liquid Glass mode.
/// Keeping `appearance == nil` ensures live Light ↔ Dark updates propagate cleanly; overriding
/// `mouseDown` / `rightMouseDown` catches clicks inside the transparent shadow halo or inter-card
/// air gaps (where WindowServer shadow alpha prevents pass-through to `globalClickMonitor`).
internal final class TransparentSurfaceHostView: NSView {
    var onAppearanceChanged: (() -> Void)?
    var onBackdropClick: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChanged?()
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !isPointOnCardOrControl(pt) {
            onBackdropClick?()
            return
        }
        super.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !isPointOnCardOrControl(pt) {
            onBackdropClick?()
            return
        }
        super.rightMouseDown(with: event)
    }

    /// Hit-tests subviews in `self`'s coordinate space (since `NSView.hitTest(_:)` takes a point in the
    /// receiver's superview coordinates, calling it on children with `pointInSelf` honors AppKit's contract).
    internal func isPointOnCardOrControl(_ pointInSelf: NSPoint) -> Bool {
        guard let hit = subviews.reversed().lazy.compactMap({ $0.hitTest(pointInSelf) }).first else {
            return false
        }
        var cursor: NSView? = hit
        while let view = cursor, view !== self {
            if view is AdaptiveGlassModuleView || view is NSControl {
                return true
            }
            cursor = view.superview
        }
        return false
    }
}

/// Visual tier controlling specular bevel thickness and intensity across Control Center module sizes.
internal enum GlassOpticsTier {
    /// Large floating cards (`Akko Air 01`, `今日使用`, Settings cards, Quick Drop tray).
    case card
    /// Full-capsule interactive action rows (`隔空快传`, Settings navigation rows).
    case capsule
    /// Compact floating pills (`Peripherals`, `上次更新`, footnote).
    case pill

    var sizeScale: CGFloat {
        switch self {
        case .card: return 1.00
        case .capsule: return 0.92
        case .pill: return 0.80
        }
    }

    var bevelWidth: CGFloat {
        switch self {
        case .card: return 2.8
        case .capsule: return 2.2
        case .pill: return 1.5
        }
    }

    var rimWidth: CGFloat {
        switch self {
        case .card: return 1.05
        case .capsule: return 0.95
        case .pill: return 0.80
        }
    }
}

/// Shared optical recipe for Apple Control Center `.regular` Liquid Glass modules.
/// Always stays on `.regular` (`0`, soft gaussian background blur) with non-linear transparency
/// modulation (`pow(1 - t, 1.35)`), specular gain coupling (`0.65 -> 1.05`), and full
/// `Increase Contrast` & `Reduce Transparency` calibration.
internal enum ControlCenterGlassStyle {
    static var supportsNativeLiquidGlass: Bool {
        if #available(macOS 26.0, *) {
            return NSClassFromString("NSGlassEffectView") != nil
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
           view.responds(to: NSSelectorFromString("setEffectIsInteractive:")) {
            view.setValue(NSNumber(value: interactive), forKey: "effectIsInteractive")
        }
        return view
    }

    /// Computes non-linear tint veil alpha so 75% transparency stays crisp obsidian/porcelain
    /// rather than muddy gray, while 0% increases contrast cleanly with zero cliff.
    static func tintAlpha(transparency: Double, isDark: Bool, increaseContrast: Bool) -> CGFloat {
        let t = min(1.0, max(0.0, transparency))
        let frosted = pow(1.0 - t, 1.35)
        let raw = CGFloat(frosted * (isDark ? 0.40 : 0.52))
        if increaseContrast {
            return max(isDark ? 0.38 : 0.48, raw)
        }
        return raw
    }

    /// Couples specular highlight brilliance smoothly to transparency (`0.65` at 0% -> `1.05` at 100%).
    static func specularGain(transparency: Double) -> CGFloat {
        let t = min(1.0, max(0.0, transparency))
        return CGFloat(0.65 + 0.40 * t)
    }

    static func configureGlass(_ glass: NSView, cornerRadius: CGFloat, transparency: Double) {
        glass.setValue(NSNumber(value: Double(cornerRadius)), forKey: "cornerRadius")
        glass.setValue(NSNumber(value: 0), forKey: "style")

        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        glass.effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = glass.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let alpha = tintAlpha(transparency: transparency, isDark: isDark, increaseContrast: increaseContrast)
            if alpha <= 0.008 {
                glass.setValue(nil, forKey: "tintColor")
            } else {
                let tint = isDark
                    ? NSColor(white: 0.10, alpha: alpha)
                    : NSColor(white: 0.98, alpha: alpha)
                glass.setValue(tint, forKey: "tintColor")
            }
        }
    }
}

/// Pure static Core Animation 4-layer optical stack replicating macOS 27 Control Center's luminous
/// top-layer Liquid Glass sheen inside `AdaptiveGlassModuleView.bodyContainer.layer` (`zPosition = -1`):
/// 1. Subtle `0.5pt` outer dark contact hairline framing the outermost `0.0..0.5pt` boundary.
/// 2. Overhead skylight crown (top 14%) + whisper-soft bottom caustic bounce (bottom 12%), clear middle.
/// 3. Soft inner refraction bevel (`1.5–2.8pt` `.continuous` squircle border mask at Retina `contentsScale`).
/// 4. Crisp diagonal Fresnel specular rim (`0.80–1.05pt` `.continuous` squircle border mask inset `0.5pt`
///    so the contact hairline frames it cleanly without dimming the luminous white rim!).
///
/// Zero timers, zero repeating animations, zero idle GPU cost; moves 100% locked with the glass card & text.
internal final class GlassSpecularOpticsLayer: CALayer {
    private let contactBorderLayer = CALayer()
    private let crownLayer = CAGradientLayer()
    private let innerBevelGradient = CAGradientLayer()
    private let innerBevelMask = CALayer()
    private let outerRimGradient = CAGradientLayer()
    private let outerRimMask = CALayer()

    internal var appliedContentsScaleForTesting: CGFloat {
        outerRimMask.contentsScale
    }

    override init() {
        super.init()
        setupSublayers()
    }

    override init(layer: Any) {
        super.init(layer: layer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupSublayers() {
        zPosition = -1
        masksToBounds = false

        // Contact hairline sits behind the specular rim so it frames the outer 0.5pt without dimming the rim!
        contactBorderLayer.backgroundColor = NSColor.clear.cgColor
        contactBorderLayer.cornerCurve = .continuous
        addSublayer(contactBorderLayer)

        crownLayer.cornerCurve = .continuous
        crownLayer.locations = [0.00, 0.14, 0.34, 0.86, 1.00]
        addSublayer(crownLayer)

        innerBevelMask.backgroundColor = NSColor.clear.cgColor
        innerBevelMask.borderColor = NSColor.white.cgColor
        innerBevelMask.cornerCurve = .continuous
        innerBevelGradient.cornerCurve = .continuous
        innerBevelGradient.locations = [0.00, 0.22, 0.50, 0.78, 1.00]
        innerBevelGradient.mask = innerBevelMask
        addSublayer(innerBevelGradient)

        outerRimMask.backgroundColor = NSColor.clear.cgColor
        outerRimMask.borderColor = NSColor.white.cgColor
        outerRimMask.cornerCurve = .continuous
        outerRimGradient.cornerCurve = .continuous
        outerRimGradient.locations = [0.00, 0.22, 0.50, 0.78, 1.00]
        outerRimGradient.mask = outerRimMask
        addSublayer(outerRimGradient)
    }

    func configure(
        bounds rect: CGRect,
        cornerRadius: CGFloat,
        tier: GlassOpticsTier,
        transparency: Double,
        isDark: Bool,
        increaseContrast: Bool,
        hovered: Bool,
        pressed: Bool,
        contentsScale scale: CGFloat,
        isFlipped: Bool,
        colorTransitionDuration: CFTimeInterval = 0
    ) {
        let effectiveScale = max(1.0, scale)
        let localBounds = CGRect(origin: .zero, size: rect.size)

        // Geometry & mask dimensions always update immediately without implicit drift
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        frame = rect
        contentsScale = effectiveScale
        contactBorderLayer.contentsScale = effectiveScale
        crownLayer.contentsScale = effectiveScale
        innerBevelGradient.contentsScale = effectiveScale
        innerBevelMask.contentsScale = effectiveScale
        outerRimGradient.contentsScale = effectiveScale
        outerRimMask.contentsScale = effectiveScale

        guard localBounds.width > 1, localBounds.height > 1 else {
            CATransaction.commit()
            return
        }

        let effectiveRadius = min(cornerRadius, min(localBounds.width, localBounds.height) / 2.0)
        let topY: CGFloat = (isFlipped || contentsAreFlipped()) ? 0.0 : 1.0
        let bottomY: CGFloat = (isFlipped || contentsAreFlipped()) ? 1.0 : 0.0

        contactBorderLayer.frame = localBounds
        contactBorderLayer.cornerRadius = effectiveRadius

        if increaseContrast {
            crownLayer.isHidden = true
            innerBevelGradient.isHidden = true
            outerRimGradient.isHidden = true
            contactBorderLayer.borderWidth = 1.0
            contactBorderLayer.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.55)
                : NSColor.black.withAlphaComponent(0.38)).cgColor
            CATransaction.commit()
            return
        }

        crownLayer.isHidden = false
        innerBevelGradient.isHidden = false
        outerRimGradient.isHidden = false

        // Layer 1 (outer frame): 0.5pt dark contact hairline at 0.0..0.5pt
        contactBorderLayer.borderWidth = 0.5
        let lightContactAlpha: CGFloat = transparency > 0.85 ? 0.14 : 0.10
        contactBorderLayer.borderColor = (isDark
            ? NSColor.black.withAlphaComponent(0.24)
            : NSColor.black.withAlphaComponent(lightContactAlpha)).cgColor

        // Layer 2: Pure vertical top overhead skylight + symmetric bottom caustic bounce
        crownLayer.frame = localBounds
        crownLayer.cornerRadius = effectiveRadius
        crownLayer.startPoint = CGPoint(x: 0.5, y: topY)
        crownLayer.endPoint = CGPoint(x: 0.5, y: bottomY)

        // Layer 3: Soft inner refraction bevel (pure vertical top-and-bottom lighting, inset 0.75pt)
        let bevelInsetRect = localBounds.insetBy(dx: 0.75, dy: 0.75)
        innerBevelGradient.frame = localBounds
        innerBevelGradient.cornerRadius = effectiveRadius
        innerBevelGradient.startPoint = CGPoint(x: 0.5, y: topY)
        innerBevelGradient.endPoint = CGPoint(x: 0.5, y: bottomY)
        innerBevelMask.frame = bevelInsetRect
        innerBevelMask.cornerRadius = max(0, effectiveRadius - 0.75)
        innerBevelMask.borderWidth = tier.bevelWidth

        // Layer 4: Crisp vertical top-and-bottom Fresnel specular rim (inset 0.5pt inside contact hairline)
        let rimInsetRect = localBounds.insetBy(dx: 0.5, dy: 0.5)
        outerRimGradient.frame = localBounds
        outerRimGradient.cornerRadius = effectiveRadius
        outerRimGradient.startPoint = CGPoint(x: 0.5, y: topY)
        outerRimGradient.endPoint = CGPoint(x: 0.5, y: bottomY)
        outerRimMask.frame = rimInsetRect
        outerRimMask.cornerRadius = max(0, effectiveRadius - 0.5)
        outerRimMask.borderWidth = tier.rimWidth

        CATransaction.commit()

        // Apply luminance colors (smoothly animated on hover/press shimmer, instant on layout/drag)
        let baseGain = ControlCenterGlassStyle.specularGain(transparency: transparency) * tier.sizeScale
        let hoverMultiplier: CGFloat = hovered ? 1.16 : 1.0
        let crownMultiplier: CGFloat = pressed ? 1.25 : hoverMultiplier
        let rimGain = baseGain * hoverMultiplier
        let crownGain = baseGain * crownMultiplier

        func whiteColors(_ alphas: [CGFloat], scale: CGFloat) -> [CGColor] {
            alphas.map { NSColor.white.withAlphaComponent(min(1.0, max(0.0, $0 * scale))).cgColor }
        }

        let animateColors = colorTransitionDuration > 0 && !AppleSpringMotion.reduceMotion
        CATransaction.begin()
        if animateColors {
            CATransaction.setDisableActions(false)
            CATransaction.setAnimationDuration(colorTransitionDuration)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0))
        } else {
            CATransaction.setDisableActions(true)
        }

        crownLayer.colors = isDark
            ? whiteColors([0.16, 0.045, 0.00, 0.00, 0.06], scale: crownGain)
            : whiteColors([0.28, 0.08, 0.00, 0.00, 0.09], scale: crownGain)

        innerBevelGradient.colors = isDark
            ? whiteColors([0.24, 0.055, 0.015, 0.045, 0.18], scale: rimGain)
            : whiteColors([0.44, 0.13, 0.035, 0.10, 0.32], scale: rimGain)

        outerRimGradient.colors = isDark
            ? whiteColors([0.68, 0.18, 0.08, 0.16, 0.48], scale: rimGain)
            : whiteColors([0.88, 0.30, 0.14, 0.28, 0.64], scale: rimGain)

        CATransaction.commit()
    }
}

private final class OpticsBodyContainerView: NSView {
    var onLayout: (() -> Void)?

    override func layout() {
        super.layout()
        onLayout?()
    }
}

/// A self-sizing Control Center module card that renders as:
/// - **Liquid Glass mode**: a standalone native `NSGlassEffectView` (`.regular` blurred glass)
///   enhanced with `GlassSpecularOpticsLayer` locked inside `bodyContainer.layer` so glass,
///   Retina specular rim, and text transform together with 0.00px detachment.
/// - **Classic Frosted mode**: either a crisp translucent recessed card (`classicShowsCardChrome = true`)
///   or transparent chrome (`classicShowsCardChrome = false`) inside the unified `BorderedVibrancyView`.
internal class AdaptiveGlassModuleView: NSView {
    let bodyContainer: NSView = OpticsBodyContainerView()

    private let glassCornerRadius: CGFloat
    private let classicCornerRadius: CGFloat
    private let classicShowsCardChrome: Bool
    private let interactiveGlass: Bool
    private let opticsTier: GlassOpticsTier
    private let nativeGlassView: NSView?
    private let opticsLayer = GlassSpecularOpticsLayer()

    private var classicBodyConstraints: [NSLayoutConstraint] = []
    private var currentMode: AppearanceMode
    private var currentTransparency: Double
    private var isHoveredState: Bool = false
    private var isPressedState: Bool = false
    private var isApplyingStyle: Bool = false

    internal var isUsingModuleGlassForTesting: Bool {
        nativeGlassView != nil && nativeGlassView?.isHidden == false
    }

    internal var isSpecularOpticsActiveForTesting: Bool {
        isUsingModuleGlassForTesting && !opticsLayer.isHidden && opticsLayer.superlayer != nil
    }

    internal var opticsContentsScaleForTesting: CGFloat {
        opticsLayer.appliedContentsScaleForTesting
    }

    init(
        cornerRadius: CGFloat = 22,
        classicCornerRadius: CGFloat = 12,
        classicShowsCardChrome: Bool = true,
        interactiveGlass: Bool = false,
        opticsTier: GlassOpticsTier = .card,
        initialMode: AppearanceMode = .liquidGlass,
        initialTransparency: Double = 0.75
    ) {
        self.glassCornerRadius = cornerRadius
        self.classicCornerRadius = classicCornerRadius
        self.classicShowsCardChrome = classicShowsCardChrome
        self.interactiveGlass = interactiveGlass
        self.opticsTier = opticsTier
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
        bodyContainer.layer?.masksToBounds = false
        opticsLayer.isHidden = true
        bodyContainer.layer?.addSublayer(opticsLayer)

        if let opticsHost = bodyContainer as? OpticsBodyContainerView {
            opticsHost.onLayout = { [weak self] in
                self?.syncSpecularOptics()
            }
        }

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

    deinit {
        if let opticsHost = bodyContainer as? OpticsBodyContainerView {
            opticsHost.onLayout = nil
        }
    }

    func setAppearance(mode: AppearanceMode, transparency: Double, force: Bool = false) {
        let clamped = min(1.0, max(0.0, transparency))
        let changed = force || (currentMode != mode) || abs(currentTransparency - clamped) > 0.0005
        guard changed else { return }
        currentMode = mode
        currentTransparency = clamped
        applyAppearance()
    }

    /// Updates interactive hover/press highlight in BOTH modes:
    /// - Liquid Glass: smoothly modulates top skylight crown & Fresnel specular rim intensity (0.14s hover / 0.09s press).
    /// - Classic Frosted: modulates recessed translucent fill & border alpha.
    func setInteractiveHighlight(hovered: Bool, pressed: Bool) {
        let pressChanged = (isPressedState != pressed)
        isHoveredState = hovered
        isPressedState = pressed
        updateClassicChromeColors(hovered: hovered, pressed: pressed)
        if isUsingModuleGlassForTesting {
            syncSpecularOptics(colorTransitionDuration: pressChanged ? 0.09 : 0.14)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncSpecularOptics()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            syncSpecularOptics()
        }
    }

    override func layout() {
        super.layout()
        syncSpecularOptics()
    }

    func updateClassicChromeColors(hovered: Bool = false, pressed: Bool = false) {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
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
        layer?.borderWidth = increaseContrast ? 1.0 : (reduceTransparency ? 0.75 : 0.5)
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if reduceTransparency {
                layer?.backgroundColor = NSColor.controlBackgroundColor.cgColor
                layer?.borderColor = NSColor.separatorColor.cgColor
                return
            }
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
            if increaseContrast {
                layer?.borderColor = NSColor.separatorColor.cgColor
            } else {
                layer?.borderColor = (isDark
                    ? NSColor.white.withAlphaComponent(hovered ? 0.22 : 0.13)
                    : NSColor.labelColor.withAlphaComponent(hovered ? 0.13 : 0.075)).cgColor
            }
        }
    }

    private func syncSpecularOptics(colorTransitionDuration: CFTimeInterval = 0) {
        guard isUsingModuleGlassForTesting else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            opticsLayer.isHidden = true
            CATransaction.commit()
            return
        }

        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let targetBounds = bodyContainer.bounds.isEmpty ? bounds : bodyContainer.bounds
        let backingScale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let isFlipped = bodyContainer.isFlipped

        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if opticsLayer.superlayer == nil {
                bodyContainer.wantsLayer = true
                bodyContainer.layer?.addSublayer(opticsLayer)
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            opticsLayer.isHidden = false
            CATransaction.commit()
            opticsLayer.configure(
                bounds: targetBounds,
                cornerRadius: glassCornerRadius,
                tier: opticsTier,
                transparency: currentTransparency,
                isDark: isDark,
                increaseContrast: increaseContrast,
                hovered: isHoveredState,
                pressed: isPressedState,
                contentsScale: backingScale,
                isFlipped: isFlipped,
                colorTransitionDuration: colorTransitionDuration
            )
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
            syncSpecularOptics()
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
            syncSpecularOptics()
            updateClassicChromeColors(hovered: isHoveredState, pressed: isPressedState)
        }
    }
}

/// Manages a borderless floating `NSPanel`'s root surface under Approach A (Hybrid Native Architecture):
///
/// - **Liquid Glass mode (macOS 26+)**: mounts plain `TransparentSurfaceHostView` (`panel.hasShadow = false`,
///   NO `NSGlassEffectContainerView` portal layer!) directly as `panel.contentView`, hosting full-bounds
///   `animationRootView` -> `contentContainer`. Each standalone `NSGlassEffectView` keeps its `CASDFLayer`
///   inside its own `BackingLayer`, guaranteeing 100%-locked Control Center scale bloom, page slide, and
///   Q-弹 press animations with 0.00px text-vs-glass detachment.
/// - **Classic Frosted mode (and macOS 13–15)**: mounts Apple's native `BorderedVibrancyView` (`maskImage` +
///   `panel.hasShadow = true`) directly as `panel.contentView` with live Light ↔ Dark observation on the
///   root view and standard Aqua/DarkAqua on `contentContainer` (zero electric-cyan switch flash).
internal final class PanelSurfaceHost {
    static let cornerRadius: CGFloat = BorderedVibrancyView.cornerRadius

    public static var supportsNativeLiquidGlass: Bool {
        ControlCenterGlassStyle.supportsNativeLiquidGlass
    }

    let contentContainer: NSView
    let animationRootView: NSView

    var onBackdropClick: (() -> Void)? {
        didSet {
            transparentHostView.onBackdropClick = onBackdropClick
        }
    }

    /// Invoked whenever macOS accessibility display options (Reduce Transparency / Increase Contrast)
    /// change live so owning panel controllers refresh module cards, glass buttons, gutters, and frames.
    var onDisplayOptionsChanged: (() -> Void)?

    private weak var panel: NSWindow?
    private let classicVibrancyView: BorderedVibrancyView
    private let transparentHostView: TransparentSurfaceHostView
    private var containerConstraints: [NSLayoutConstraint] = []
    private var accessibilityObserver: NSObjectProtocol?

    private var _mode: AppearanceMode
    private var _transparency: Double
    private var isApplyingSurface: Bool = false

    var mode: AppearanceMode { _mode }
    var transparency: Double { _transparency }

    internal var isUsingNativeLiquidGlassForTesting: Bool {
        guard let panel else { return false }
        return panel.contentView === transparentHostView
    }

    internal var usesGlassContainerForTesting: Bool {
        false
    }

    internal var panelContentViewIsSurfaceForTesting: Bool {
        guard let contentView = panel?.contentView else { return false }
        return contentView === classicVibrancyView || contentView === transparentHostView
    }

    internal var classicMaskImageForTesting: NSImage? {
        classicVibrancyView.maskImage
    }

    internal var transparentHostViewForTesting: TransparentSurfaceHostView {
        transparentHostView
    }

    internal var classicVibrancyViewForTesting: BorderedVibrancyView {
        classicVibrancyView
    }

    init(
        panel: NSWindow,
        initialSize: NSSize,
        initialMode: AppearanceMode = .liquidGlass,
        initialTransparency: Double = 0.75
    ) {
        self.panel = panel
        self._mode = initialMode
        self._transparency = min(1.0, max(0.0, initialTransparency))

        let initialRect = NSRect(origin: .zero, size: initialSize)
        self.classicVibrancyView = BorderedVibrancyView(frame: initialRect)
        self.classicVibrancyView.autoresizingMask = [.width, .height]

        self.transparentHostView = TransparentSurfaceHostView(frame: initialRect)
        self.transparentHostView.autoresizingMask = [.width, .height]

        let animRoot = NSView(frame: initialRect)
        animRoot.translatesAutoresizingMaskIntoConstraints = false
        animRoot.wantsLayer = true
        animRoot.layer?.backgroundColor = NSColor.clear.cgColor
        animRoot.layer?.masksToBounds = false
        self.animationRootView = animRoot

        transparentHostView.addSubview(animRoot)
        NSLayoutConstraint.activate([
            animRoot.topAnchor.constraint(equalTo: transparentHostView.topAnchor),
            animRoot.bottomAnchor.constraint(equalTo: transparentHostView.bottomAnchor),
            animRoot.leadingAnchor.constraint(equalTo: transparentHostView.leadingAnchor),
            animRoot.trailingAnchor.constraint(equalTo: transparentHostView.trailingAnchor),
        ])

        let container = NSView(frame: initialRect)
        container.translatesAutoresizingMaskIntoConstraints = false
        container.wantsLayer = true
        container.layer?.backgroundColor = NSColor.clear.cgColor
        container.layer?.masksToBounds = false
        self.contentContainer = container

        classicVibrancyView.onAppearanceChanged = { [weak self] in
            self?.applySurface(forceShadowInvalidation: false)
        }
        transparentHostView.onAppearanceChanged = { [weak self] in
            self?.applySurface(forceShadowInvalidation: false)
        }

        applySurface(forceShadowInvalidation: true)

        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            self.applySurface(forceShadowInvalidation: true)
            self.onDisplayOptionsChanged?()
        }
    }

    deinit {
        if let observer = accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            accessibilityObserver = nil
        }
        classicVibrancyView.onAppearanceChanged = nil
        transparentHostView.onAppearanceChanged = nil
        transparentHostView.onBackdropClick = nil
        onDisplayOptionsChanged = nil
    }

    func update(mode: AppearanceMode, transparency: Double, force: Bool = false) {
        let clamped = min(1.0, max(0.0, transparency))
        let modeChanged = (_mode != mode)
        let transparencyChanged = abs(_transparency - clamped) > 0.0005
        guard force || modeChanged || transparencyChanged else { return }

        _mode = mode
        _transparency = clamped
        applySurface(forceShadowInvalidation: force || modeChanged)
    }

    private func applySurface(forceShadowInvalidation: Bool) {
        guard !isApplyingSurface, let panel else { return }
        isApplyingSurface = true
        defer { isApplyingSurface = false }

        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let useNativeGlass = (!reduceTransparency && _mode == .liquidGlass && Self.supportsNativeLiquidGlass)
        let currentSize = panel.contentLayoutRect.size
        let targetBounds = NSRect(origin: .zero, size: currentSize)

        var swappedContentView = false

        if useNativeGlass {
            if panel.contentView !== transparentHostView {
                NSLayoutConstraint.deactivate(containerConstraints)
                containerConstraints.removeAll()
                contentContainer.removeFromSuperview()

                transparentHostView.frame = targetBounds
                panel.hasShadow = false
                panel.contentView = transparentHostView

                // Keep nil appearance so standalone NSGlassEffectView's native adaptive appearance runs unimpeded.
                contentContainer.appearance = nil
                contentContainer.translatesAutoresizingMaskIntoConstraints = false
                animationRootView.addSubview(contentContainer)
                containerConstraints = [
                    contentContainer.topAnchor.constraint(equalTo: animationRootView.topAnchor),
                    contentContainer.bottomAnchor.constraint(equalTo: animationRootView.bottomAnchor),
                    contentContainer.leadingAnchor.constraint(equalTo: animationRootView.leadingAnchor),
                    contentContainer.trailingAnchor.constraint(equalTo: animationRootView.trailingAnchor),
                ]
                NSLayoutConstraint.activate(containerConstraints)
                swappedContentView = true
            }
        } else {
            if panel.contentView !== classicVibrancyView {
                NSLayoutConstraint.deactivate(containerConstraints)
                containerConstraints.removeAll()
                contentContainer.removeFromSuperview()

                classicVibrancyView.frame = targetBounds
                panel.hasShadow = true
                panel.contentView = classicVibrancyView

                contentContainer.translatesAutoresizingMaskIntoConstraints = false
                classicVibrancyView.addSubview(contentContainer)
                containerConstraints = [
                    contentContainer.topAnchor.constraint(equalTo: classicVibrancyView.topAnchor),
                    contentContainer.bottomAnchor.constraint(equalTo: classicVibrancyView.bottomAnchor),
                    contentContainer.leadingAnchor.constraint(equalTo: classicVibrancyView.leadingAnchor),
                    contentContainer.trailingAnchor.constraint(equalTo: classicVibrancyView.trailingAnchor),
                ]
                NSLayoutConstraint.activate(containerConstraints)
                swappedContentView = true
            }
            // Observe the root classicVibrancyView (appearance == nil) so live Light <-> Dark switches
            // update contentContainer cleanly while blocking VibrantDark's electric-cyan switch flash!
            let isDark = classicVibrancyView.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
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
        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast

        if reduceTransparency {
            view.material = .windowBackground
            view.state = .inactive
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
                view.layer?.borderColor = NSColor.separatorColor.cgColor
                view.layer?.borderWidth = increaseContrast ? 1.0 : 0.75
            }
            return
        }

        view.state = .active
        if mode == .classicFrosted {
            view.material = .popover
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.clear.cgColor
                view.layer?.borderColor = NSColor.separatorColor.cgColor
                view.layer?.borderWidth = increaseContrast ? 1.0 : 0.5
            }
        } else {
            // Graceful macOS 13–15 fallback when `.liquidGlass` is chosen on pre-macOS 26 systems
            view.material = transparency > 0.5 ? .hudWindow : .popover
            let rimAlpha = CGFloat(0.14 + transparency * 0.22)
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                view.layer?.backgroundColor = NSColor.clear.cgColor
                let isDark = view.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                let rimColor = NSColor.white.withAlphaComponent(isDark ? rimAlpha : rimAlpha + 0.14)
                view.layer?.borderColor = (increaseContrast ? NSColor.separatorColor : rimColor).cgColor
                view.layer?.borderWidth = increaseContrast ? 1.0 : 0.75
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
