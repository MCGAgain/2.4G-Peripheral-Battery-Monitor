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
/// - **Never mutates `layer.anchorPoint`**: pivot/centered scaling uses affine `T(+p) * S(s) * T(-p)`
///   matrices, which decompose cleanly in Core Animation even during spring motion.
/// - **Interruptible**: reads the live `presentation()` transform when interrupting collapse, press, or rebound.
/// - **Zero idle GPU**: sets final model values immediately and uses `isRemovedOnCompletion = true`
///   so zero animations remain on any layer once settled.
/// - **Zero group-alpha darkening**: open/close/page transforms NEVER set `layer.opacity < 1` on containers
///   holding macOS 27 SwiftUI-hosted `NSSwitch` / `NSSegmentedControl`; window alpha fades atomically.
/// - **Reduce Motion aware**: respects `accessibilityDisplayShouldReduceMotion` across all helpers.
internal enum AppleSpringMotion {
    private static let scaleAnimationKey = "apple.spring.scale"
    private static let pageSlideAnimationKey = "apple.page.slide"
    private static let pageFadeAnimationKey = "apple.page.fade"
    private static let bloomTransformKey = "apple.bloom.transform"
    private static let headerPopTransformKey = "apple.header.pop.transform"
    private static let headerPopOpacityKey = "apple.header.pop.opacity"
    private static let sliderRevealKey = "apple.slider.reveal"

    static var reduceMotion: Bool {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    /// Distance-adaptive Control Center duration shared by panel height morph and page slide.
    static func sharedNavigationDuration(forHeightDelta delta: CGFloat) -> TimeInterval {
        if reduceMotion { return 0.12 }
        return min(0.26, max(0.20, 0.18 + Double(abs(delta)) / 1100.0))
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

    /// Unified Apple macOS 27 Control Center spring bloom emerging directly from the clicked
    /// menu bar icon pivot (`scale 0.915, dy +4 -> Identity`, damping ratio `ζ ≈ 0.88`, zero overshoot clip).
    /// Opacity is driven atomically at the `NSWindow` level (`panel.animator().alphaValue`).
    static func animateControlCenterBloom(
        view: NSView,
        pivot: CGPoint,
        interruptFromLive: Bool = false
    ) {
        view.wantsLayer = true
        guard let layer = view.layer else { return }

        let fromTransform: CATransform3D
        if interruptFromLive, let live = layer.presentation()?.transform {
            fromTransform = live
        } else {
            fromTransform = pivotScaleTranslateTransform(pivot: pivot, scale: 0.915, dy: 4.0)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: bloomTransformKey)
        layer.transform = CATransform3DIdentity
        layer.opacity = 1.0
        CATransaction.commit()

        guard !reduceMotion else { return }

        let spring = CASpringAnimation(keyPath: "transform")
        spring.fromValue = NSValue(caTransform3D: fromTransform)
        spring.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        spring.mass = 0.80
        spring.stiffness = 505
        spring.damping = 35.4 // ζ ≈ 0.88 -> crisp settle with zero shadow-clipping overshoot
        spring.initialVelocity = 0.0
        spring.duration = max(0.26, spring.settlingDuration)
        spring.isRemovedOnCompletion = true
        layer.add(spring, forKey: bloomTransformKey)
    }

    /// Symmetric Apple Control Center collapse retracting cleanly back into the menu bar anchor.
    /// Uses snappy `ease-out` (`(0.23, 1, 0.32, 1)`, `0.15s`) — NEVER sluggish `ease-in` — and sets
    /// the final model transform before committing so zero 1-frame flash occurs before `orderOut`.
    /// Opacity is driven atomically at the `NSWindow` level (`panel.animator().alphaValue`).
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

        if reduceMotion {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.removeAnimation(forKey: bloomTransformKey)
            layer.transform = CATransform3DIdentity
            CATransaction.commit()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.10, execute: completion)
            return
        }

        let fromTransform = layer.presentation()?.transform ?? layer.transform
        let endTransform = pivotScaleTranslateTransform(pivot: pivot, scale: 0.92, dy: 4.0)
        let timing = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)

        CATransaction.begin()
        CATransaction.setCompletionBlock(completion)
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: bloomTransformKey)
        layer.transform = endTransform
        CATransaction.setDisableActions(false)

        let scaleAnim = CABasicAnimation(keyPath: "transform")
        scaleAnim.fromValue = NSValue(caTransform3D: fromTransform)
        scaleAnim.toValue = NSValue(caTransform3D: endTransform)
        scaleAnim.duration = 0.15
        scaleAnim.timingFunction = timing
        scaleAnim.isRemovedOnCompletion = true
        layer.add(scaleAnim, forKey: bloomTransformKey)
        CATransaction.commit()
    }

    static func clearBloomAnimations(on view: NSView) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let layer = view.layer {
            layer.removeAnimation(forKey: bloomTransformKey)
            layer.transform = CATransform3DIdentity
            layer.opacity = 1.0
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
        anim.duration = 0.090
        anim.timingFunction = CAMediaTimingFunction(controlPoints: 0.25, 1.0, 0.5, 1.0)
        anim.isRemovedOnCompletion = true
        layer.add(anim, forKey: scaleAnimationKey)
    }

    /// Refined Apple Control Center "Q-弹" spring rebound (`ζ ≈ 0.70`, single crisp tactile pop).
    static func animateRebound(
        view: NSView,
        toScale targetScale: CGFloat = 1.0,
        mass: CGFloat = 0.72,
        stiffness: CGFloat = 460,
        damping: CGFloat = 25.5,
        initialVelocity: CGFloat = 1.4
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

    /// Synchronized directional horizontal slide for Control Center page navigation (BOTH Liquid Glass & Classic).
    /// Shares the exact duration and `(0.22, 1.0, 0.36, 1.0)` curve as `panel.animator().setFrame`.
    /// Never sets `opacity < 1` on `view` so macOS 27 `NSSegmentedControl`/`NSSwitch` stay crisp.
    static func animatePageEntrance(
        view: NSView,
        titleView: NSView?,
        direction: PageTransitionDirection,
        slideDistance: CGFloat = 18.0,
        duration: TimeInterval = 0.22
    ) {
        clearPageAnimations(on: titleView.map { [view, $0] } ?? [view])
        guard direction != .none else { return }

        view.wantsLayer = true
        titleView?.wantsLayer = true
        guard let contentLayer = view.layer else { return }

        if reduceMotion {
            if let titleLayer = titleView?.layer {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = Float(0.0)
                fade.toValue = Float(1.0)
                fade.duration = 0.11
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                fade.isRemovedOnCompletion = true
                titleLayer.add(fade, forKey: pageFadeAnimationKey)
            }
            return
        }

        let sharedCurve = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        let dx: CGFloat = (direction == .forward) ? slideDistance : -slideDistance

        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = dx
        slide.toValue = CGFloat(0.0)
        slide.duration = duration
        slide.timingFunction = sharedCurve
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
            titleSlide.fromValue = (direction == .forward) ? CGFloat(10.0) : CGFloat(-10.0)
            titleSlide.toValue = CGFloat(0.0)
            titleSlide.duration = 0.20
            titleSlide.timingFunction = sharedCurve
            titleSlide.isRemovedOnCompletion = true
            titleLayer.add(titleSlide, forKey: pageSlideAnimationKey)
        }
    }

    /// Subtle pop-in for header controls (`backButton`, `refreshButton`, `settingsButton`) ONLY when
    /// their visibility flips (`depth 0 <-> 1`). Keeps `backButton` rock-steady during `depth 1 <-> 2`.
    static func animateHeaderButtonReveal(button: NSView) {
        button.wantsLayer = true
        guard let layer = button.layer else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.removeAnimation(forKey: headerPopTransformKey)
        layer.removeAnimation(forKey: headerPopOpacityKey)
        layer.transform = CATransform3DIdentity
        layer.opacity = 1.0
        CATransaction.commit()

        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = Float(0.0)
        fade.toValue = Float(1.0)
        fade.duration = reduceMotion ? 0.10 : 0.16
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
        fade.isRemovedOnCompletion = true
        layer.add(fade, forKey: headerPopOpacityKey)

        guard !reduceMotion, button.bounds.width > 0, button.bounds.height > 0 else { return }

        let pop = CABasicAnimation(keyPath: "transform")
        pop.fromValue = NSValue(caTransform3D: centeredScaleTransform(for: button.bounds, scale: 0.86))
        pop.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        pop.duration = 0.16
        pop.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
        pop.isRemovedOnCompletion = true
        layer.add(pop, forKey: headerPopTransformKey)
    }

    /// Smooth downward glide for revealing the Liquid Glass transparency slider section
    /// (+6pt in unflipped AppKit Y-up coordinates starts tucked right under the segmented control).
    static func animateSliderReveal(view: NSView) {
        guard !reduceMotion else { return }
        view.wantsLayer = true
        guard let layer = view.layer else { return }
        layer.removeAnimation(forKey: sliderRevealKey)

        let slide = CABasicAnimation(keyPath: "transform.translation.y")
        slide.fromValue = CGFloat(6.0)
        slide.toValue = CGFloat(0.0)
        slide.duration = 0.20
        slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
        slide.isRemovedOnCompletion = true
        layer.add(slide, forKey: sliderRevealKey)
    }

    static func clearPageAnimations(on views: [NSView]) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for view in views {
            guard let layer = view.layer else { continue }
            layer.removeAnimation(forKey: pageSlideAnimationKey)
            layer.removeAnimation(forKey: pageFadeAnimationKey)
            layer.removeAnimation(forKey: headerPopTransformKey)
            layer.removeAnimation(forKey: headerPopOpacityKey)
            layer.removeAnimation(forKey: sliderRevealKey)
            layer.opacity = 1.0
            layer.transform = CATransform3DIdentity
        }
        CATransaction.commit()
    }
}

/// Native macOS 26+ Liquid Glass action button (`NSButton.BezelStyle.glass`, `.circle` / `.capsule`)
/// with portable runtime bridging for macOS 15 CI compilation, subtle Classic Frosted hover pill,
/// and refined Apple Control Center Q-弹 spring press/release physics.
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
    private var isHovered: Bool = false
    private var trackingArea: NSTrackingArea?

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

    deinit {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
    }

    override var isHidden: Bool {
        didSet {
            if isHidden {
                isHovered = false
                AppleSpringMotion.resetScaleImmediately(view: self)
                updateClassicHoverBackdrop()
            }
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingArea {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateClassicHoverBackdrop()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        updateClassicHoverBackdrop()
    }

    func setGlassEnabled(_ enabled: Bool, force: Bool = false) {
        guard force || glassEnabled != enabled else { return }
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
        let reboundMass: CGFloat
        let reboundStiffness: CGFloat
        let reboundDamping: CGFloat
        let reboundVelocity: CGFloat
        switch shape {
        case .circle:
            squishScale = 0.935
            reboundMass = 0.68
            reboundStiffness = 480
            reboundDamping = 23.8 // ζ ≈ 0.66
            reboundVelocity = 1.6
        case .capsule:
            squishScale = 0.960
            reboundMass = 0.72
            reboundStiffness = 460
            reboundDamping = 25.0 // ζ ≈ 0.69
            reboundVelocity = 1.4
        }

        AppleSpringMotion.animateSquish(view: self, scale: squishScale)
        super.mouseDown(with: event)

        if !isHidden && window != nil {
            AppleSpringMotion.animateRebound(
                view: self,
                toScale: 1.0,
                mass: reboundMass,
                stiffness: reboundStiffness,
                damping: reboundDamping,
                initialVelocity: reboundVelocity
            )
        } else {
            AppleSpringMotion.resetScaleImmediately(view: self)
        }
    }

    private func updateClassicHoverBackdrop() {
        guard !isUsingNativeGlassBezelForTesting else {
            layer?.backgroundColor = NSColor.clear.cgColor
            return
        }
        layer?.cornerRadius = min(bounds.width, bounds.height) / 2.0
        layer?.cornerCurve = .continuous
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = isHovered
                ? NSColor.labelColor.withAlphaComponent(0.075).cgColor
                : NSColor.clear.cgColor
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
            layer?.backgroundColor = NSColor.clear.cgColor
        } else {
            isBordered = false
            bezelStyle = .inline
            contentTintColor = isAccent ? .controlAccentColor : .secondaryLabelColor
            updateClassicHoverBackdrop()
        }
    }
}
