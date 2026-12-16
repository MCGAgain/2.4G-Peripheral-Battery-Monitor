import AppKit
import QuartzCore

/// Semantic direction for Control Center page navigation transitions.
public enum PageTransitionDirection: Equatable {
    case none
    case forward
    case backward
}

/// Pure QuartzCore motion helpers modeled after Apple Control Center spring physics.
///
/// Key invariants:
/// - **Never mutates `layer.anchorPoint`**: centered scaling uses affine `T(+c) * S(s) * T(-c)`
///   matrices, which decompose cleanly in Core Animation even during spring overshoot (> 1.0).
/// - **Interruptible**: reads the live `presentation()` transform when starting a new press or rebound.
/// - **Zero idle GPU**: sets the model value immediately and uses `isRemovedOnCompletion = true`
///   so zero animations remain on any layer once settled.
/// - **Reduce Motion aware**: respects `accessibilityDisplayShouldReduceMotion` across all helpers.
internal enum AppleSpringMotion {
    private static let scaleAnimationKey = "apple.spring.scale"
    private static let pageSlideAnimationKey = "apple.page.slide"
    private static let pageFadeAnimationKey = "apple.page.fade"

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static func centeredScaleTransform(for bounds: CGRect, scale: CGFloat) -> CATransform3D {
        guard abs(scale - 1.0) > 0.0001, bounds.width > 0, bounds.height > 0 else {
            return CATransform3DIdentity
        }
        let cx = bounds.width / 2.0
        let cy = bounds.height / 2.0
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, cx, cy, 0)
        t = CATransform3DScale(t, scale, scale, 1.0)
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        return t
    }

    /// Tactile elastic compression on pointer press.
    static func animateSquish(view: NSView, scale: CGFloat) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }

        if reduceMotion || view.bounds.width <= 0 || view.bounds.height <= 0 {
            resetScaleImmediately(view: view)
            return
        }

        let fromTransform = layer.presentation()?.transform ?? layer.transform
        let targetTransform = centeredScaleTransform(for: view.bounds, scale: scale)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = targetTransform
        CATransaction.commit()

        let anim = CABasicAnimation(keyPath: "transform")
        anim.fromValue = NSValue(caTransform3D: fromTransform)
        anim.toValue = NSValue(caTransform3D: targetTransform)
        anim.duration = 0.095
        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 1.0, 0.5, 1.0)
        anim.isRemovedOnCompletion = true
        layer.add(anim, forKey: scaleAnimationKey)
    }

    /// Lively Apple Control Center "Q-弹" spring rebound on release or drag-target hover pop.
    static func animateRebound(
        view: NSView,
        toScale targetScale: CGFloat = 1.0,
        mass: CGFloat = 0.78,
        stiffness: CGFloat = 380,
        damping: CGFloat = 15.5,
        initialVelocity: CGFloat = 2.0
    ) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }

        let targetTransform = centeredScaleTransform(for: view.bounds, scale: targetScale)

        if reduceMotion || view.bounds.width <= 0 || view.bounds.height <= 0 {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: scaleAnimationKey)
            layer.transform = targetTransform
            CATransaction.commit()
            return
        }

        let fromTransform = layer.presentation()?.transform ?? layer.transform
        if CATransform3DEqualToTransform(fromTransform, targetTransform) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: scaleAnimationKey)
            layer.transform = targetTransform
            CATransaction.commit()
            return
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.transform = targetTransform
        CATransaction.commit()

        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: fromTransform)
        spring.toValue = NSValue(caTransform3D: targetTransform)
        spring.mass = mass
        spring.stiffness = stiffness
        spring.damping = damping
        spring.initialVelocity = initialVelocity
        spring.duration = max(0.24, spring.settlingDuration)
        spring.isRemovedOnCompletion = true
        layer.add(spring, forKey: scaleAnimationKey)
    }

    static func resetScaleImmediately(view: NSView) {
        guard let layer = view.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: scaleAnimationKey)
        layer.transform = CATransform3DIdentity
        CATransaction.commit()
    }

    /// Synchronized directional slide + opacity crossfade for Control Center page navigation.
    /// Uses a critically damped spring (`damping: 32`) so text settles crisply with zero jitter.
    static func animatePageEntrance(
        view: NSView,
        titleView: NSView?,
        direction: PageTransitionDirection
    ) {
        clearPageAnimations(on: titleView.map { [view, $0] } ?? [view])
        guard direction != .none else { return }

        view.wantsLayer = true
        titleView?.wantsLayer = true
        guard let contentLayer = view.layer else { return }

        if reduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(0.0)
            fade.toValue = Float(1.0)
            fade.duration = 0.11
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.isRemovedOnCompletion = true
            contentLayer.add(fade, forKey: pageFadeAnimationKey)
            titleView?.layer?.add(fade, forKey: pageFadeAnimationKey)
            return
        }

        let dx: CGFloat = (direction == .forward) ? 16.0 : -16.0

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = Float(0.0)
        fade.toValue = Float(1.0)
        fade.duration = 0.16
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
        fade.isRemovedOnCompletion = true
        contentLayer.add(fade, forKey: pageFadeAnimationKey)

        let slide = CASpringAnimation(keyPath: "transform.translation.x")
        slide.fromValue = dx
        slide.toValue = CGFloat(0.0)
        slide.mass = 0.9
        slide.stiffness = 320
        slide.damping = 32
        slide.initialVelocity = 0.0
        slide.duration = max(0.20, slide.settlingDuration)
        slide.isRemovedOnCompletion = true
        contentLayer.add(slide, forKey: pageSlideAnimationKey)

        if let titleLayer = titleView?.layer {
            titleLayer.add(fade, forKey: pageFadeAnimationKey)

            let titleSlide = CABasicAnimation(keyPath: "transform.translation.x")
            titleSlide.fromValue = dx * 0.45
            titleSlide.toValue = CGFloat(0.0)
            titleSlide.duration = 0.19
            titleSlide.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
            titleSlide.isRemovedOnCompletion = true
            titleLayer.add(titleSlide, forKey: pageSlideAnimationKey)
        }
    }

    static func clearPageAnimations(on views: [NSView]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for view in views {
            guard let layer = view.layer else { continue }
            layer.removeAnimation(forKey: pageSlideAnimationKey)
            layer.removeAnimation(forKey: pageFadeAnimationKey)
            layer.opacity = 1.0
            layer.transform = CATransform3DIdentity
        }
        CATransaction.commit()
    }
}

/// Native macOS 26+ Liquid Glass action button (`NSButton.BezelStyle.glass`, `.circle` / `.capsule`)
/// with portable runtime bridging for macOS 15 CI compilation, seamless 0% classic fallback, and
/// Apple Control Center Q-弹 spring press/release physics.
internal final class GlassActionButton: NSButton {
    enum Shape {
        case circle(diameter: CGFloat)
        case capsule(controlSize: NSControl.ControlSize)
    }

    /// Raw value of public `NSBezelStyleGlass` introduced in macOS 26 AppKit.
    private static let nativeGlassBezelRawValue: UInt = 16
    /// Raw values of public `NSControlBorderShape` introduced in macOS 26 AppKit.
    private static let borderShapeCapsuleRawValue: Int = 1
    private static let borderShapeCircleRawValue: Int = 3

    static var supportsNativeGlassButton: Bool {
        if #available(macOS 26.0, *) {
            return NSButton.BezelStyle(rawValue: nativeGlassBezelRawValue) != nil
        }
        return false
    }

    private let shape: Shape
    private let isAccent: Bool
    private var glassEnabled: Bool

    internal var isUsingNativeGlassBezelForTesting: Bool {
        isBordered && bezelStyle.rawValue == Self.nativeGlassBezelRawValue
    }

    init(
        symbolName: String,
        accessibilityDescription: String,
        diameter: CGFloat = 26,
        pointSize: CGFloat = 11.5,
        weight: NSFont.Weight = .medium,
        glassEnabled: Bool = true,
        target: AnyObject?,
        action: Selector?
    ) {
        self.shape = .circle(diameter: diameter)
        self.isAccent = false
        self.glassEnabled = glassEnabled
        super.init(frame: NSRect(x: 0, y: 0, width: diameter, height: diameter))

        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        title = ""
        imagePosition = .imageOnly
        controlSize = .regular
        let config = NSImage.SymbolConfiguration(pointSize: pointSize, weight: weight)
        let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: accessibilityDescription)?
            .withSymbolConfiguration(config)
        img?.isTemplate = true
        image = img
        self.target = target
        self.action = action

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: diameter),
            heightAnchor.constraint(equalToConstant: diameter),
        ])
        applyBezelStyle()
    }

    init(
        title: String,
        controlSize: NSControl.ControlSize = .small,
        fontSize: CGFloat = 11,
        weight: NSFont.Weight = .medium,
        isAccent: Bool = false,
        glassEnabled: Bool = true,
        target: AnyObject?,
        action: Selector?
    ) {
        self.shape = .capsule(controlSize: controlSize)
        self.isAccent = isAccent
        self.glassEnabled = glassEnabled
        super.init(frame: .zero)

        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        self.title = title
        self.controlSize = controlSize
        self.font = .systemFont(ofSize: fontSize, weight: weight)
        self.target = target
        self.action = action

        applyBezelStyle()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isHidden: Bool {
        didSet {
            if isHidden {
                AppleSpringMotion.resetScaleImmediately(view: self)
            }
        }
    }

    func setGlassEnabled(_ enabled: Bool) {
        guard glassEnabled != enabled else { return }
        glassEnabled = enabled
        applyBezelStyle()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBezelStyle()
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled else {
            super.mouseDown(with: event)
            return
        }
        let squishScale: CGFloat
        switch shape {
        case .circle:
            squishScale = 0.89
        case .capsule:
            squishScale = 0.94
        }

        AppleSpringMotion.animateSquish(view: self, scale: squishScale)
        super.mouseDown(with: event)

        if !isHidden && window != nil {
            AppleSpringMotion.animateRebound(view: self, toScale: 1.0)
        } else {
            AppleSpringMotion.resetScaleImmediately(view: self)
        }
    }

    private func applyBezelStyle() {
        let reduceTransparency = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        let useGlass = glassEnabled && !reduceTransparency && Self.supportsNativeGlassButton

        if useGlass, let glassBezel = NSButton.BezelStyle(rawValue: Self.nativeGlassBezelRawValue) {
            bezelStyle = glassBezel
            isBordered = true
            let shapeRaw: Int
            switch shape {
            case .circle:
                shapeRaw = Self.borderShapeCircleRawValue
            case .capsule(let size):
                controlSize = size
                shapeRaw = Self.borderShapeCapsuleRawValue
            }
            if responds(to: NSSelectorFromString("setBorderShape:")) {
                setValue(NSNumber(value: shapeRaw), forKey: "borderShape")
            }
            // Nil tint lets Apple's native glass control adapt contrast dynamically against live glass.
            contentTintColor = isAccent ? .controlAccentColor : nil
        } else {
            isBordered = false
            bezelStyle = .inline
            contentTintColor = isAccent ? .controlAccentColor : .secondaryLabelColor
        }
    }
}
