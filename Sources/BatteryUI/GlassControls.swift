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
    private static let bloomTransformKey = "apple.bloom.transform"
    private static let bloomOpacityKey = "apple.bloom.opacity"
    private static let moduleStaggerKey = "apple.bloom.stagger"

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    static func centeredScaleTransform(for bounds: CGRect, scale: CGFloat) -> CATransform3D {
        guard abs(scale - 1.0) > 0.0001, bounds.width > 0, bounds.height > 0 else {
            return CATransform3DIdentity
        }
        return pivotScaleTranslateTransform(
            pivot: CGPoint(x: bounds.width / 2.0, y: bounds.height / 2.0),
            scale: scale,
            dy: 0
        )
    }

    /// Scales and vertically shifts around an arbitrary pivot (e.g. menu bar anchor at top edge)
    /// without ever mutating AppKit's `layer.anchorPoint`.
    static func pivotScaleTranslateTransform(pivot: CGPoint, scale: CGFloat, dy: CGFloat) -> CATransform3D {
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, pivot.x, pivot.y + dy, 0)
        t = CATransform3DScale(t, scale, scale, 1.0)
        t = CATransform3DTranslate(t, -pivot.x, -pivot.y, 0)
        return t
    }

    /// Apple macOS 27 Control Center spring bloom emerging directly from the menu bar anchor point.
    static func animateControlCenterBloom(
        view: NSView,
        pivot: CGPoint,
        staggeredModules: [NSView] = []
    ) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: bloomTransformKey)
        layer.removeAnimation(forKey: bloomOpacityKey)
        layer.transform = CATransform3DIdentity
        layer.opacity = 1.0
        CATransaction.commit()

        if reduceMotion {
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(0.0)
            fade.toValue = Float(1.0)
            fade.duration = 0.11
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.isRemovedOnCompletion = true
            layer.add(fade, forKey: bloomOpacityKey)
            return
        }

        let startTransform = pivotScaleTranslateTransform(pivot: pivot, scale: 0.85, dy: 14)

        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: startTransform)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = 0.72
        spring.stiffness = 380
        spring.damping = 23.5
        spring.initialVelocity = 1.8
        spring.duration = max(0.28, spring.settlingDuration)
        spring.isRemovedOnCompletion = true
        layer.add(spring, forKey: bloomTransformKey)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = Float(0.0)
        fade.toValue = Float(1.0)
        fade.duration = 0.15
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
        fade.isRemovedOnCompletion = true
        layer.add(fade, forKey: bloomOpacityKey)

        // Subtle Control Center staggered unfurl across top-level floating modules (< 60ms total stagger)
        let now = CACurrentMediaTime()
        let visibleModules = staggeredModules.filter { !$0.isHidden }
        for (index, module) in visibleModules.prefix(5).enumerated() where index > 0 {
            module.wantsLayer = true
            guard let mLayer = module.layer else { continue }
            mLayer.removeAnimation(forKey: moduleStaggerKey)

            let delay = CFTimeInterval(index) * 0.015
            let slide = CASpringAnimation(keyPath: "transform.translation.y")
            slide.fromValue = CGFloat(8.0)
            slide.toValue = CGFloat(0.0)
            slide.mass = 0.75
            slide.stiffness = 360
            slide.damping = 26
            slide.beginTime = now + delay
            slide.fillMode = .backwards
            slide.duration = max(0.24, slide.settlingDuration)
            slide.isRemovedOnCompletion = true
            mLayer.add(slide, forKey: moduleStaggerKey)
        }
    }

    /// Apple macOS 27 Control Center collapse animation retracting cleanly back into the menu bar anchor.
    /// Sets model `opacity = 0` & `transform = endTransform` before running so there is ZERO 1-frame flash
    /// before `completion` orders the panel out.
    static func animateControlCenterCollapse(
        view: NSView,
        pivot: CGPoint,
        completion: @escaping () -> Void
    ) {
        view.wantsLayer = true
        guard let layer = view.layer else {
            completion()
            return
        }

        let fromTransform = layer.presentation()?.transform ?? layer.transform
        let fromOpacity = layer.presentation()?.opacity ?? layer.opacity

        if reduceMotion {
            CATransaction.begin()
            CATransaction.setCompletionBlock(completion)
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: bloomTransformKey)
            layer.removeAnimation(forKey: bloomOpacityKey)
            layer.opacity = 0.0
            CATransaction.setDisableActions(false)

            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(fromOpacity)
            fade.toValue = Float(0.0)
            fade.duration = 0.10
            fade.timingFunction = CAMediaTimingFunction(name: .easeIn)
            fade.isRemovedOnCompletion = true
            layer.add(fade, forKey: bloomOpacityKey)
            CATransaction.commit()
            return
        }

        let endTransform = pivotScaleTranslateTransform(pivot: pivot, scale: 0.88, dy: 10)
        let timing = CAMediaTimingFunction(controlPoints: 0.32, 0.0, 0.67, 0.0)

        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: bloomTransformKey)
        layer.removeAnimation(forKey: bloomOpacityKey)
        layer.transform = endTransform
        layer.opacity = 0.0
        CATransaction.setDisableActions(false)

        let scaleAnim = CABasicAnimation(keyPath: "transform")
        scaleAnim.fromValue = NSValue(caTransform3D: fromTransform)
        scaleAnim.toValue = NSValue(caTransform3D: endTransform)
        scaleAnim.duration = 0.15
        scaleAnim.timingFunction = timing
        scaleAnim.isRemovedOnCompletion = true
        layer.add(scaleAnim, forKey: bloomTransformKey)

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = Float(fromOpacity)
        fade.toValue = Float(0.0)
        fade.duration = 0.14
        fade.timingFunction = timing
        fade.isRemovedOnCompletion = true
        layer.add(fade, forKey: bloomOpacityKey)
        CATransaction.commit()
    }

    static func clearBloomAnimations(on view: NSView, modules: [NSView] = []) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let layer = view.layer {
            layer.removeAnimation(forKey: bloomTransformKey)
            layer.removeAnimation(forKey: bloomOpacityKey)
            layer.transform = CATransform3DIdentity
            layer.opacity = 1.0
        }
        for module in modules {
            if let mLayer = module.layer {
                mLayer.removeAnimation(forKey: moduleStaggerKey)
                mLayer.transform = CATransform3DIdentity
            }
        }
        CATransaction.commit()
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

        // Avoid layer-level `opacity < 1.0` over the content container because macOS 27 SwiftUI-hosted
        // glass controls (`AppKitSegmentedControl`, `AppKitSwitch`) darken transiently under group alpha.
        // Pure critically-damped horizontal slide keeps native glass controls crisp on every single frame.
        let slide = CASpringAnimation(keyPath: "transform.translation.x")
        slide.fromValue = dx
        slide.toValue = CGFloat(0.0)
        slide.mass = 0.85
        slide.stiffness = 360
        slide.damping = 32
        slide.initialVelocity = 0.0
        slide.duration = max(0.20, slide.settlingDuration)
        slide.isRemovedOnCompletion = true
        contentLayer.add(slide, forKey: pageSlideAnimationKey)

        if let titleLayer = titleView?.layer {
            let titleFade = CABasicAnimation(keyPath: "opacity")
            titleFade.fromValue = Float(0.0)
            titleFade.toValue = Float(1.0)
            titleFade.duration = 0.15
            titleFade.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
            titleFade.isRemovedOnCompletion = true
            titleLayer.add(titleFade, forKey: pageFadeAnimationKey)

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
        diameter: CGFloat = 28,
        pointSize: CGFloat = 12,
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
            squishScale = 0.91
        case .capsule:
            squishScale = 0.95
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
