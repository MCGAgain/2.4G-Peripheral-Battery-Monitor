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

/// Keep the desktop sampler outside AppKit's material group. The native glass
/// controls composite above it and retain their own highlights and refraction.
internal final class ControlCenterBackdrop: NSView {
    static let clearBorder: CGFloat = 6
    static let featherWidth: CGFloat = 20
    static let gutter: CGFloat = clearBorder + featherWidth
    let maskImage: NSImage?
    private let group = CALayer()
    private let edge = CALayer()
    private var sampler: CALayer?
    private var strength = CGFloat(BatteryStore.defaultBackdropBlur)
    private var visibility: CGFloat = 1

    func setStrength(_ value: Double) {
        strength = CGFloat(min(1, max(0, value)))
        refreshMaterial()
    }

    func setVisibility(_ fraction: CGFloat) {
        visibility = min(1, max(0, fraction))
        updateVisibility()
    }

    private func updateVisibility() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sampler?.opacity = Float(visibility)
        let hide = visibility == 0 || strength == 0 || sampler?.filters?.isEmpty != false
        if isHidden != hide { isHidden = hide }
        CATransaction.commit()
    }

    // The two private classes are optional. Fail clear instead of adding a
    // tinted fallback material when this OS cannot sample behind the window.
    private func installSampler() {
        guard #available(macOS 26, *), let type = NSClassFromString("CABackdropLayer") as? CALayer.Type else { return }
        let source = type.init()
        let settings: [String: Any] = ["windowServerAware": true, "scale": 1.0,
            "groupName": "BatteryMonitor." + UUID().uuidString, "bleedAmount": 48.0]
        for key in settings.keys {
            let setter = "set" + key.prefix(1).uppercased() + key.dropFirst() + ":"
            guard source.responds(to: NSSelectorFromString(setter)) else { return }
        }
        source.setValuesForKeys(settings)
        group.addSublayer(source)
        sampler = source
    }

    func refreshMaterial() {
        defer { updateVisibility() }
        let factory = NSSelectorFromString("filterWithType:")
        guard let sampler, strength > 0,
              let cls = NSClassFromString("CAFilter") as? NSObject.Type, cls.responds(to: factory),
              let filter = cls.perform(factory, with: "gaussianBlur")?.takeUnretainedValue() as? NSObject,
              filter.responds(to: NSSelectorFromString("inputKeys")),
              let inputs = filter.value(forKey: "inputKeys") as? [String],
              inputs.contains("inputRadius"), inputs.contains("inputNormalizeEdges") else {
            sampler?.filters = nil
            return
        }
        // At 2x the reference transition spans about ten pixels. Reserve
        // the upper slider range for deliberately diffuse backgrounds.
        let extra = max(0, (strength - 0.70) / 0.30)
        let radius = 3 * strength + 15 * extra * extra
        filter.setValue(radius, forKey: "inputRadius")
        filter.setValue(true, forKey: "inputNormalizeEdges")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sampler.filters = [filter]
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        group.frame = bounds
        edge.frame = group.bounds
        sampler?.frame = group.bounds
        CATransaction.commit()
    }

    /// Clamp the whole material footprint, not just the visible card column.
    /// Keep the same anchor in classic mode so switching doesn't move the cards.
    static func originX(center: CGFloat, width: CGFloat, in screen: NSRect) -> CGFloat {
        let margin = min(4, max(0, (screen.width - width) / 2))
        return max(screen.minX + margin, min(center - width / 2, screen.maxX - width - margin))
    }

    // One reusable nine-slice image. Sample the distance to a rounded corner
    // directly instead of overpainting thin, antialiased, nested outlines.
    private static let featherMask = makeMask(topInset: 16)
    private static let compactMask = makeMask(topInset: 8)

    private static func makeMask(topInset: CGFloat) -> NSImage {
        let inset = gutter + 20
        let scale: CGFloat = 2
        let extent = Int((inset * 2 + 2) * scale)
        let size = NSSize(width: inset * 2 + 2, height: inset * 2 + 2)
        let image = NSImage(size: size)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: extent, pixelsHigh: extent,
            bitsPerSample: 8, samplesPerPixel: 2, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceWhite, bytesPerRow: 0, bitsPerPixel: 16),
            let data = bitmap.bitmapData else { return image }
        bitmap.size = size
        let ramp = featherWidth / (topInset - clearBorder)
        for y in 0..<extent {
            let top = (CGFloat(y) + 0.5) / scale
            let bottom = size.height - top
            let dy = max(0, inset - min(bottom, clearBorder + (top - clearBorder) * ramp))
            for x in 0..<extent {
                let dx = max(0, inset - (CGFloat(min(x, extent - 1 - x)) + 0.5) / scale)
                let distance = inset - hypot(dx, dy)
                let t = max(0, min(1, (distance - clearBorder) / featherWidth))
                // Smoothstep keeps the taper broad; no constant nonzero floor.
                let alpha = UInt8((255 * t * t * (3 - 2 * t)).rounded())
                let i = y * bitmap.bytesPerRow + x * 2
                data[i] = alpha
                data[i + 1] = alpha
            }
        }
        image.addRepresentation(bitmap)
        image.capInsets = NSEdgeInsets(top: inset, left: inset, bottom: inset, right: inset)
        image.resizingMode = .stretch
        return image
    }

    init(frame: NSRect, compact: Bool = false) {
        let image = compact ? Self.compactMask : Self.featherMask
        maskImage = image
        super.init(frame: frame)
        wantsLayer = true
        let cap = image.capInsets.left / image.size.width
        edge.contents = (image.representations.first as? NSBitmapImageRep)?.cgImage
        edge.contentsScale = 2
        edge.contentsCenter = CGRect(x: cap, y: cap, width: 1 - 2 * cap, height: 1 - 2 * cap)
        group.mask = edge
        layer?.addSublayer(group)
        installSampler()
        refreshMaterial()
        needsLayout = true
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    // Transparent gaps still dismiss the panel through the host's mouseDown.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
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

    var rimWidth: CGFloat {
        switch self {
        case .card: return 0.75
        case .capsule: return 0.75
        case .pill: return 0.65
        }
    }
}

/// Clear modules with a light foreground, independent of the window theme.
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
        view.setValue(NSNumber(value: 1), forKey: "style") // .clear (height-invariant Control Center translucency)
        if #available(macOS 27.0, *),
           view.responds(to: NSSelectorFromString("setEffectIsInteractive:")) {
            view.setValue(NSNumber(value: interactive), forKey: "effectIsInteractive")
        }
        return view
    }

    /// Neutral smoke on clear native glass. Keep the original slider endpoints.
    static func tintAlpha(transparency: Double, increaseContrast: Bool) -> CGFloat {
        let density = 1 - min(1, max(0, transparency))
        let alpha = 0.065 + density * (0.51 - 0.08 * density)
        return increaseContrast ? max(0.5, alpha) : alpha
    }

    /// Couples specular rim brilliance gently to transparency (`0.70` at 0% -> `0.76` at 75% -> `0.78` at 100%).
    static func specularGain(transparency: Double) -> CGFloat {
        let t = min(1.0, max(0.0, transparency))
        return CGFloat(0.70 + 0.08 * t)
    }

    static func configureGlass(_ glass: NSView, cornerRadius: CGFloat, transparency: Double) {
        glass.setValue(NSNumber(value: Double(cornerRadius)), forKey: "cornerRadius")
        glass.setValue(NSNumber(value: 1), forKey: "style")

        let increaseContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let alpha = tintAlpha(transparency: transparency, increaseContrast: increaseContrast)
        glass.setValue(NSColor(white: 0.08, alpha: alpha), forKey: "tintColor")
    }
}

/// Restrained, Retina-crisp 2-layer optical rim replicating macOS 27 Control Center's delicate
/// vertical top-and-bottom glass edge sheen inside `AdaptiveGlassModuleView.bodyContainer.layer`:
/// 1. Ultra-subtle `0.5pt` outer dark contact hairline framing the `0.0..0.5pt` boundary.
/// 2. Single whisper-thin (`0.65–0.75pt`) vertical top-and-bottom `.continuous` squircle specular rim
///    inset `0.5pt` inside the contact hairline — ZERO milky top wash, ZERO thick plastic bevel.
///
/// Zero timers, zero repeating animations, zero idle GPU cost; moves 100% locked with the glass card & text.
internal final class GlassSpecularOpticsLayer: CALayer {
    private let contactBorderLayer = CALayer()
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

        contactBorderLayer.backgroundColor = NSColor.clear.cgColor
        contactBorderLayer.cornerCurve = .continuous
        addSublayer(contactBorderLayer)

        outerRimMask.backgroundColor = NSColor.clear.cgColor
        outerRimMask.borderColor = NSColor.white.cgColor
        outerRimMask.cornerCurve = .continuous
        outerRimGradient.cornerCurve = .continuous
        outerRimGradient.locations = [0.00, 0.12, 0.50, 0.88, 1.00]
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

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        frame = rect
        contentsScale = effectiveScale
        contactBorderLayer.contentsScale = effectiveScale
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
            outerRimGradient.isHidden = true
            contactBorderLayer.borderWidth = 1.0
            contactBorderLayer.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.55)
                : NSColor.black.withAlphaComponent(0.38)).cgColor
            CATransaction.commit()
            return
        }

        outerRimGradient.isHidden = false

        // Layer 1: Ultra-subtle 0.5pt outer dark contact hairline at 0.0..0.5pt
        contactBorderLayer.borderWidth = 0.5
        let lightContactAlpha: CGFloat = 0.08
        contactBorderLayer.borderColor = (isDark
            ? NSColor.black.withAlphaComponent(0.16)
            : NSColor.black.withAlphaComponent(lightContactAlpha)).cgColor

        // Layer 2: Delicate pure-vertical top-and-bottom Fresnel specular hairline (inset 0.5pt)
        let rimInsetRect = localBounds.insetBy(dx: 0.5, dy: 0.5)
        outerRimGradient.frame = localBounds
        outerRimGradient.cornerRadius = effectiveRadius
        outerRimGradient.startPoint = CGPoint(x: 0.5, y: topY)
        outerRimGradient.endPoint = CGPoint(x: 0.5, y: bottomY)
        outerRimMask.frame = rimInsetRect
        outerRimMask.cornerRadius = max(0, effectiveRadius - 0.5)
        outerRimMask.borderWidth = tier.rimWidth

        CATransaction.commit()

        let baseGain = ControlCenterGlassStyle.specularGain(transparency: transparency) * tier.sizeScale
        let interactionMultiplier: CGFloat = pressed ? 1.35 : (hovered ? 1.22 : 1.0)
        let rimGain = baseGain * interactionMultiplier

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

        outerRimGradient.colors = isDark
            ? whiteColors([0.88, 0.10, 0.025, 0.08, 0.80], scale: rimGain)
            : whiteColors([0.94, 0.14, 0.06, 0.10, 0.86], scale: rimGain)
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
/// - **Liquid Glass mode**: a standalone native `NSGlassEffectView` (`.clear` height-invariant glass)
///   calibrated with `ControlCenterGlassStyle` and `GlassSpecularOpticsLayer` locked inside `bodyContainer.layer`
///   so glass, Retina specular rim, and text transform together with 0.00px detachment.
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
        initialTransparency: Double = BatteryStore.defaultGlassTransparency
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

            // Only the foreground uses white labels. Native glass inherits the window appearance.
            let name: NSAppearance.Name = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
                ? .accessibilityHighContrastDarkAqua : .darkAqua
            if bodyContainer.appearance?.name != name { bodyContainer.appearance = NSAppearance(named: name) }
            glass.isHidden = false
            let currentContent = glass.value(forKey: "contentView") as? NSView
            if currentContent !== bodyContainer {
                bodyContainer.removeFromSuperview()
                bodyContainer.translatesAutoresizingMaskIntoConstraints = false
                glass.setValue(bodyContainer, forKey: "contentView")
            }
            ControlCenterGlassStyle.configureGlass(glass, cornerRadius: glassCornerRadius, transparency: currentTransparency)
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
            bodyContainer.appearance = nil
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
        didApplyAppearance()
    }

    internal func didApplyAppearance() {}
}

/// NSAnimation can stop advancing when the display clock is unavailable.
/// This is the sole transition clock, never scheduled while idle.
private final class PanelVisibilityAnimation {
    var update: ((CGFloat) -> Void)?
    private var timer: Timer?

    func start(duration: TimeInterval) {
        let start = CACurrentMediaTime()
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            let time = min(1, (CACurrentMediaTime() - start) / duration)
            if time >= 1 { self.stop() }
            self.update?(CGFloat(time))
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    deinit { stop() }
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
    private let backdrop: ControlCenterBackdrop

    func setBackdropBlur(_ amount: Double) {
        backdrop.setStrength(amount)
    }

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
    private var transition: PanelVisibilityAnimation?

    func cancelTransition() {
        transition?.update = nil
        transition?.stop()
        transition = nil
    }

    func resetTransition() {
        cancelTransition()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        animationRootView.layer?.transform = CATransform3DIdentity
        CATransaction.commit()
        // Leave a dismissed window transparent until it is presented again.
        // Restoring alpha in the same turn as orderOut can flash the backdrop.
        if let panel, panel.isVisible { panel.alphaValue = 1 }
        backdrop.setVisibility(1)
    }

    /// One short-lived clock owns the entire window, including behind-window
    /// effects. No animator proxy or separate layer completion can outlive it.
    func animateVisibility(opening: Bool, pivot: CGPoint, targetFrame: NSRect? = nil,
                           completion: @escaping () -> Void = {}) {
        guard let panel else { return }
        cancelTransition()
        let glass = panel.contentView === transparentHostView
        let reduce = AppleSpringMotion.reduceMotion
        if glass { backdrop.refreshMaterial() }
        let from = panel.alphaValue
        let to: CGFloat = opening ? 1 : 0
        let duration: TimeInterval = reduce ? 0.11 : (opening ? 0.235 : 0.175)
        let animation = PanelVisibilityAnimation()
        transition = animation
        let origin = panel.frame.origin
        let dest = targetFrame?.origin ?? NSPoint(x: origin.x, y: origin.y + (opening ? 0 : 14 * from))
        animation.update = { [weak self, weak panel] time in
            guard let self, let panel else { return }
            let progress = opening ? 1 - pow(1 - time, 3) : time * time * (3 - 2 * time)
            let visible = from + (to - from) * progress
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Same reversible progress as the window. In the last half of
            // dismissal the sampler is off, even if glass loses key status.
            if glass {
                // Allow a full frame before halfway, including reduced motion.
                let cutoff: CGFloat = reduce ? 0.75 : 0.66
                let t = max(0, (visible - cutoff) / (1 - cutoff))
                self.backdrop.setVisibility(t * t * (3 - 2 * t))
            }
            if glass && !reduce {
                let anchor = CGPoint(x: pivot.x, y: self.animationRootView.bounds.height)
                self.animationRootView.layer?.transform = AppleSpringMotion.pivotScaleTranslateTransform(
                    pivot: anchor, scale: 0.915 + 0.085 * visible, dy: 4 * (1 - visible))
            } else if !reduce {
                // Move the intact frosted window, including its mask and shadow.
                panel.setFrameOrigin(NSPoint(x: origin.x, y: origin.y + (dest.y - origin.y) * progress))
            }
            panel.alphaValue = visible
            CATransaction.commit()
            if time >= 1 {
                self.transition?.update = nil
                self.transition = nil
                completion()
            }
        }
        animation.update?(0)
        animation.start(duration: duration)
    }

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
        initialTransparency: Double = BatteryStore.defaultGlassTransparency,
        compactBackdrop: Bool = false
    ) {
        self.panel = panel
        panel.animationBehavior = .none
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

        // The shared feather must move with the modules, not stay on the
        // window as a sibling while the modules retract.
        backdrop = ControlCenterBackdrop(frame: animRoot.bounds, compact: compactBackdrop)
        animRoot.addSubview(backdrop)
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
        cancelTransition()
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
            // A live accessibility change may replace the surface during
            // dismissal. Finish the existing operation, including orderOut.
            transition?.update?(1)
            resetTransition()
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
