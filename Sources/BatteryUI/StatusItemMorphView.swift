import AppKit
import BatteryCore
import QuartzCore

/// Full-bounds overlay hosted inside `NSStatusBarButton` that handles file drag-and-drop and
/// renders the Apple-style fluid Battery <-> Paperplane + floating ellipsis wave animation.
///
/// Key invariants:
/// - Renders strictly with `NSImage(isTemplate: true)` inside `NSStatusBarButton` so macOS
///   automatically applies crisp Retina monochrome tinting across light/dark/vibrant wallpapers.
/// - Locks `NSStatusItem` width during morph so neighboring menu bar icons never jump.
/// - Uses AppKit-safe centered `CATransform3D` transforms (never mutates `NSView` `anchorPoint`).
/// - Zero idle overhead: all Core Animation layers & work items are removed immediately on exit
///   and `deinit` (0% idle GPU/CPU).
public final class StatusItemMorphView: NSView {
    public enum MorphMode: Equatable {
        case idle
        case quickDrop
    }

    public enum ExitStyle: Equatable {
        case cancel
        case takeoff
    }

    private enum AnimationKey {
        static let batteryEnter = "quickdrop.battery.enter"
        static let batteryExit = "quickdrop.battery.exit"
        static let planeEnter = "quickdrop.plane.enter"
        static let planeHover = "quickdrop.plane.hover"
        static let planeExit = "quickdrop.plane.exit"
        static let rippleLoop = "quickdrop.ripple.loop"
        static let dotEnter = "quickdrop.dot.enter"
        static let dotWave = "quickdrop.dot.wave"
        static let dotExit = "quickdrop.dot.exit"
    }

    public var onLockWidth: ((CGFloat) -> Void)?
    public var onDidFinishRestoreToBattery: (() -> Void)?
    public var onClicked: (() -> Void)?
    public var onDragEnteredFiles: (([URL]) -> Bool)?
    public var onDragExited: (() -> Void)?
    public var onDropFiles: (([URL]) -> Bool)?

    public var isDragEnabled: Bool = true {
        didSet {
            guard isDragEnabled != oldValue else { return }
            syncDraggedTypes()
            if !isDragEnabled {
                forceResetToIdle()
            }
        }
    }

    private let morphContainer = NSView()
    private let batterySnapshotView = NSImageView()
    private let rippleRingView = NSImageView()
    private let paperplaneView = NSImageView()
    private let dotViews: [NSImageView] = [NSImageView(), NSImageView(), NSImageView()]

    private var mode: MorphMode = .idle
    private var isExiting: Bool = false
    private var transitionGeneration: UInt64 = 0
    private var pendingCompletionWorkItem: DispatchWorkItem?
    private var isMousePressedInside: Bool = false

    private static let appleFluidOut = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
    private static let appleSmooth = CAMediaTimingFunction(controlPoints: 0.25, 0.1, 0.25, 1.0)
    private static let appleTakeoff = CAMediaTimingFunction(controlPoints: 0.42, 0.0, 0.20, 1.0)

    private static let paperplaneTemplateImage: NSImage = MenuBarRenderer.quickDropPaperplaneSymbol

    private static let rippleRingTemplateImage: NSImage = {
        let side: CGFloat = 18.0
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let insetRect = rect.insetBy(dx: 1.5, dy: 1.5)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(1.15)
            ctx.strokeEllipse(in: insetRect)
            return true
        }
        image.isTemplate = true
        return image
    }()

    private static let dotTemplateImage: NSImage = {
        let side: CGFloat = 6.0
        let dotDiameter: CGFloat = 3.2
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let circleRect = CGRect(
                x: (rect.width - dotDiameter) / 2.0,
                y: (rect.height - dotDiameter) / 2.0,
                width: dotDiameter,
                height: dotDiameter
            )
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fillEllipse(in: circleRect)
            return true
        }
        image.isTemplate = true
        return image
    }()

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        autoresizingMask = [.width, .height]
        wantsLayer = true
        layer?.masksToBounds = false

        setupMorphHierarchy()
        syncDraggedTypes()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        pendingCompletionWorkItem?.cancel()
        pendingCompletionWorkItem = nil
        stopAllLayerAnimations()
        unregisterDraggedTypes()
    }

    public var isQuickDropActive: Bool {
        mode != .idle
    }

    // MARK: - Testing Hooks

    internal var modeForTesting: MorphMode { mode }

    internal var floatingDotCountForTesting: Int { dotViews.count }

    internal var floatingDotsAreTemplateForTesting: Bool {
        !dotViews.isEmpty && dotViews.allSatisfy { $0.image?.isTemplate == true }
    }

    internal var isWaitingAnimationActiveForTesting: Bool {
        mode == .quickDrop &&
        paperplaneView.layer?.animation(forKey: AnimationKey.planeHover) != nil &&
        rippleRingView.layer?.animation(forKey: AnimationKey.rippleLoop) != nil &&
        dotViews.allSatisfy { $0.layer?.animation(forKey: AnimationKey.dotWave) != nil }
    }

    internal var areFloatingDotsAnimatingWithStaggerForTesting: Bool {
        guard mode == .quickDrop, dotViews.count == 3 else { return false }
        let beginTimes = dotViews.compactMap { $0.layer?.animation(forKey: AnimationKey.dotWave)?.beginTime }
        guard beginTimes.count == 3 else { return false }
        return beginTimes[0] < beginTimes[1] && beginTimes[1] < beginTimes[2]
    }

    internal var hasAnyActiveLayerAnimationsForTesting: Bool {
        if !(batterySnapshotView.layer?.animationKeys()?.isEmpty ?? true) { return true }
        if !(paperplaneView.layer?.animationKeys()?.isEmpty ?? true) { return true }
        if !(rippleRingView.layer?.animationKeys()?.isEmpty ?? true) { return true }
        for dot in dotViews {
            if !(dot.layer?.animationKeys()?.isEmpty ?? true) { return true }
        }
        return false
    }

    internal var paperplaneImageIsTemplateForTesting: Bool {
        paperplaneView.image?.isTemplate == true
    }

    internal var rippleImageIsTemplateForTesting: Bool {
        rippleRingView.image?.isTemplate == true
    }

    internal var isBatterySnapshotAnimatingForTesting: Bool {
        !(batterySnapshotView.layer?.animationKeys()?.isEmpty ?? true)
    }

    // MARK: - Setup & Layout

    private func setupMorphHierarchy() {
        morphContainer.wantsLayer = true
        morphContainer.layer?.masksToBounds = false
        morphContainer.isHidden = true
        addSubview(morphContainer)

        batterySnapshotView.imageScaling = .scaleNone
        batterySnapshotView.imageAlignment = .alignCenter
        batterySnapshotView.wantsLayer = true
        morphContainer.addSubview(batterySnapshotView)

        rippleRingView.image = Self.rippleRingTemplateImage
        rippleRingView.imageScaling = .scaleNone
        rippleRingView.imageAlignment = .alignCenter
        rippleRingView.wantsLayer = true
        morphContainer.addSubview(rippleRingView)

        paperplaneView.image = Self.paperplaneTemplateImage
        paperplaneView.imageScaling = .scaleNone
        paperplaneView.imageAlignment = .alignCenter
        paperplaneView.wantsLayer = true
        morphContainer.addSubview(paperplaneView)

        for dot in dotViews {
            dot.image = Self.dotTemplateImage
            dot.imageScaling = .scaleNone
            dot.imageAlignment = .alignCenter
            dot.wantsLayer = true
            morphContainer.addSubview(dot)
        }

        layoutSublayersCentered()
    }

    private func syncDraggedTypes() {
        unregisterDraggedTypes()
        if isDragEnabled {
            registerForDraggedTypes([.fileURL])
        }
    }

    public override func layout() {
        super.layout()
        layoutSublayersCentered()
    }

    private func layoutSublayersCentered() {
        morphContainer.frame = bounds
        let midY = bounds.midY

        configureCenteredView(batterySnapshotView, size: bounds.size, center: CGPoint(x: bounds.midX, y: midY))

        // Balanced Apple cluster: [ ✈️   •  •  • ] centered inside the locked menu bar width.
        let planeSize = NSSize(width: 20, height: 20)
        let dotSize = NSSize(width: 6, height: 6)
        let planeToFirstDot: CGFloat = 11.5
        let dotStep: CGFloat = 5.6
        let clusterSpan = planeToFirstDot + dotStep * 2.0

        let planeCenterX = bounds.midX - clusterSpan / 2.0 + 1.0
        let planeCenter = CGPoint(x: planeCenterX, y: midY)

        configureCenteredView(rippleRingView, size: NSSize(width: 20, height: 20), center: planeCenter)
        configureCenteredView(paperplaneView, size: planeSize, center: planeCenter)

        let firstDotX = planeCenterX + planeToFirstDot
        let dotBaseY = midY - 0.6
        for (idx, dot) in dotViews.enumerated() {
            let dotCenter = CGPoint(x: firstDotX + CGFloat(idx) * dotStep, y: dotBaseY)
            configureCenteredView(dot, size: dotSize, center: dotCenter)
        }
    }

    private func configureCenteredView(_ view: NSView, size: NSSize, center: CGPoint) {
        let safeSize = NSSize(width: max(1, size.width), height: max(1, size.height))
        view.frame = NSRect(
            x: round(center.x - safeSize.width / 2.0),
            y: round(center.y - safeSize.height / 2.0),
            width: safeSize.width,
            height: safeSize.height
        )
    }

    /// Computes a `CATransform3D` that scales, rotates, and translates cleanly around the view's
    /// geometric center while preserving AppKit's native `(0, 0)` layer `anchorPoint`.
    private static func centeredTransform(
        scale: CGFloat = 1.0,
        tx: CGFloat = 0,
        ty: CGFloat = 0,
        rotationDegrees: CGFloat = 0,
        size: CGSize
    ) -> CATransform3D {
        let cx = size.width / 2.0
        let cy = size.height / 2.0
        var t = CATransform3DIdentity
        t = CATransform3DTranslate(t, cx + tx, cy + ty, 0)
        if rotationDegrees != 0 {
            t = CATransform3DRotate(t, rotationDegrees * .pi / 180.0, 0, 0, 1)
        }
        if scale != 1.0 {
            t = CATransform3DScale(t, scale, scale, 1.0)
        }
        t = CATransform3DTranslate(t, -cx, -cy, 0)
        return t
    }

    private static func makeSpring(
        keyPath: String,
        from: Any,
        to: Any,
        stiffness: CGFloat = 230,
        damping: CGFloat = 22
    ) -> CASpringAnimation {
        let spring = CASpringAnimation(keyPath: keyPath)
        spring.fromValue = from
        spring.toValue = to
        spring.mass = 1.0
        spring.stiffness = stiffness
        spring.damping = damping
        spring.initialVelocity = 0.0
        spring.duration = spring.settlingDuration
        return spring
    }

    // MARK: - Morph Transitions

    /// Smoothly morphs the menu bar slot into a fluid paperplane + staggered 3-dot floating
    /// waiting wave using Apple spring physics.
    ///
    /// When `isPlaceholderPaperplane` is true (no peripherals currently shown in menu bar), the
    /// single existing paperplane glides smoothly left into the cluster as the 3 dots cascade out,
    /// completely avoiding double-plane ghosting.
    public func enterQuickDropMode(batteryImage: NSImage?, isPlaceholderPaperplane: Bool = false) {
        pendingCompletionWorkItem?.cancel()
        pendingCompletionWorkItem = nil
        transitionGeneration &+= 1

        let alreadySteadyQuickDrop = (mode == .quickDrop && !isExiting)
        let alreadyLockedWidth = (mode == .quickDrop)
        mode = .quickDrop
        isExiting = false

        let rawWidth = bounds.width > 0 ? bounds.width : (batteryImage?.size.width ?? 50.0)
        let lockedWidth = max(50.0, ceil(rawWidth))
        if !alreadyLockedWidth {
            onLockWidth?(lockedWidth)
        }

        layoutSublayersCentered()
        morphContainer.isHidden = false

        if alreadySteadyQuickDrop {
            ensureWaitingAnimationsRunning()
            return
        }

        stopAllLayerAnimations()

        let now = CACurrentMediaTime()
        let planeSize = paperplaneView.bounds.size

        if isPlaceholderPaperplane {
            batterySnapshotView.image = nil

            let centerOffsetX = bounds.midX - paperplaneView.frame.midX
            let planeStart = Self.centeredTransform(scale: 1.0, tx: centerOffsetX, ty: 0, rotationDegrees: 0, size: planeSize)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            batterySnapshotView.layer?.opacity = 0.0
            batterySnapshotView.layer?.transform = CATransform3DIdentity
            paperplaneView.layer?.opacity = 1.0
            paperplaneView.layer?.transform = CATransform3DIdentity
            rippleRingView.layer?.opacity = 0.0
            rippleRingView.layer?.transform = CATransform3DIdentity
            for dot in dotViews {
                dot.layer?.opacity = 0.42
                dot.layer?.transform = CATransform3DIdentity
            }
            CATransaction.commit()

            // Single paperplane smoothly glides left from exact center into the cluster
            let planeSlide = Self.makeSpring(
                keyPath: "transform",
                from: NSValue(caTransform3D: planeStart),
                to: NSValue(caTransform3D: CATransform3DIdentity),
                stiffness: 240,
                damping: 23
            )
            paperplaneView.layer?.add(planeSlide, forKey: AnimationKey.planeEnter)

            // 3 floating dots cascade out gracefully to the right of the plane
            for (idx, dot) in dotViews.enumerated() {
                let dotStart = Self.centeredTransform(scale: 0.30, tx: -6.0, ty: -1.5, size: dot.bounds.size)
                let dotSpring = Self.makeSpring(
                    keyPath: "transform",
                    from: NSValue(caTransform3D: dotStart),
                    to: NSValue(caTransform3D: CATransform3DIdentity),
                    stiffness: 260,
                    damping: 20
                )
                let dotOpacity = CABasicAnimation(keyPath: "opacity")
                dotOpacity.fromValue = 0.0
                dotOpacity.toValue = 0.42
                dotOpacity.duration = 0.18
                dotOpacity.timingFunction = Self.appleFluidOut

                let dotGroup = CAAnimationGroup()
                dotGroup.animations = [dotSpring, dotOpacity]
                dotGroup.beginTime = now + 0.05 + Double(idx) * 0.045
                dotGroup.duration = max(0.22, dotSpring.settlingDuration)
                dotGroup.fillMode = .backwards
                dot.layer?.add(dotGroup, forKey: AnimationKey.dotEnter)
            }

            ensureWaitingAnimationsRunning(delay: 0.20)
            return
        }

        batterySnapshotView.image = batteryImage
        let batterySize = batterySnapshotView.bounds.size
        let batteryExitTransform = Self.centeredTransform(scale: 0.85, tx: 0, ty: -3.2, size: batterySize)
        let planeStartTransform = Self.centeredTransform(scale: 0.66, tx: -1.5, ty: -4.2, rotationDegrees: -8, size: planeSize)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        batterySnapshotView.layer?.opacity = 0.0
        batterySnapshotView.layer?.transform = batteryExitTransform
        paperplaneView.layer?.opacity = 1.0
        paperplaneView.layer?.transform = CATransform3DIdentity
        rippleRingView.layer?.opacity = 0.0
        rippleRingView.layer?.transform = CATransform3DIdentity
        for dot in dotViews {
            dot.layer?.opacity = 0.42
            dot.layer?.transform = CATransform3DIdentity
        }
        CATransaction.commit()

        // 1. Battery gracefully glides down & dissolves
        let batteryDur: CFTimeInterval = 0.25
        let batteryOpacity = CABasicAnimation(keyPath: "opacity")
        batteryOpacity.fromValue = 1.0
        batteryOpacity.toValue = 0.0
        batteryOpacity.duration = batteryDur

        let batteryTransform = CABasicAnimation(keyPath: "transform")
        batteryTransform.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        batteryTransform.toValue = NSValue(caTransform3D: batteryExitTransform)
        batteryTransform.duration = batteryDur

        let batteryGroup = CAAnimationGroup()
        batteryGroup.animations = [batteryOpacity, batteryTransform]
        batteryGroup.duration = batteryDur
        batteryGroup.timingFunction = Self.appleSmooth
        batterySnapshotView.layer?.add(batteryGroup, forKey: AnimationKey.batteryEnter)

        // 2. Paperplane springs smoothly upward into position
        let planeSpring = Self.makeSpring(
            keyPath: "transform",
            from: NSValue(caTransform3D: planeStartTransform),
            to: NSValue(caTransform3D: CATransform3DIdentity),
            stiffness: 235,
            damping: 22
        )
        let planeOpacity = CABasicAnimation(keyPath: "opacity")
        planeOpacity.fromValue = 0.0
        planeOpacity.toValue = 1.0
        planeOpacity.duration = 0.22
        planeOpacity.timingFunction = Self.appleFluidOut

        let planeEnterGroup = CAAnimationGroup()
        planeEnterGroup.animations = [planeSpring, planeOpacity]
        planeEnterGroup.beginTime = now + 0.04
        planeEnterGroup.duration = max(0.24, planeSpring.settlingDuration)
        planeEnterGroup.fillMode = .backwards
        paperplaneView.layer?.add(planeEnterGroup, forKey: AnimationKey.planeEnter)

        // 3. Staggered pop-in for the 3 floating ellipsis dots
        for (idx, dot) in dotViews.enumerated() {
            let dotSize = dot.bounds.size
            let dotStart = Self.centeredTransform(scale: 0.35, tx: 0, ty: -3.2, size: dotSize)
            let dotSpring = Self.makeSpring(
                keyPath: "transform",
                from: NSValue(caTransform3D: dotStart),
                to: NSValue(caTransform3D: CATransform3DIdentity),
                stiffness: 260,
                damping: 20
            )
            let dotOpacity = CABasicAnimation(keyPath: "opacity")
            dotOpacity.fromValue = 0.0
            dotOpacity.toValue = 0.42
            dotOpacity.duration = 0.18
            dotOpacity.timingFunction = Self.appleFluidOut

            let dotGroup = CAAnimationGroup()
            dotGroup.animations = [dotSpring, dotOpacity]
            dotGroup.beginTime = now + 0.09 + Double(idx) * 0.045
            dotGroup.duration = max(0.22, dotSpring.settlingDuration)
            dotGroup.fillMode = .backwards
            dot.layer?.add(dotGroup, forKey: AnimationKey.dotEnter)
        }

        // 4. Continuous fluid waiting animations (paperplane float + halo + staggered dot wave)
        ensureWaitingAnimationsRunning(delay: 0.22)
    }

    /// Transitions smoothly back from the paperplane + dots waiting state to either the battery
    /// indicator or the static centered idle paperplane, then tears down all animations (0% idle GPU).
    public func exitQuickDropMode(
        style: ExitStyle,
        latestBatteryImage: NSImage?,
        restoringToPlaceholderPaperplane: Bool = false
    ) {
        guard mode == .quickDrop, !isExiting else { return }

        pendingCompletionWorkItem?.cancel()
        pendingCompletionWorkItem = nil
        transitionGeneration &+= 1
        let generation = transitionGeneration
        isExiting = true

        stopWaitingAnimations()
        layoutSublayersCentered()

        let now = CACurrentMediaTime()
        let planeSize = paperplaneView.bounds.size

        // Cancel back to static idle paperplane: dots tuck away while the SAME single plane
        // glides smoothly back to exact horizontal center (zero double-plane ghosting).
        if restoringToPlaceholderPaperplane && style == .cancel {
            batterySnapshotView.image = nil
            let centerOffsetX = bounds.midX - paperplaneView.frame.midX
            let centeredEnd = Self.centeredTransform(scale: 1.0, tx: centerOffsetX, ty: 0, size: planeSize)

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            batterySnapshotView.layer?.opacity = 0.0
            rippleRingView.layer?.opacity = 0.0
            paperplaneView.layer?.opacity = 1.0
            paperplaneView.layer?.transform = centeredEnd
            for dot in dotViews {
                dot.layer?.opacity = 0.0
                dot.layer?.transform = Self.centeredTransform(scale: 0.35, tx: -5.0, ty: 0, size: dot.bounds.size)
            }
            CATransaction.commit()

            let dotExitDur: CFTimeInterval = 0.15
            for (idx, dot) in dotViews.enumerated() {
                let dotEnd = Self.centeredTransform(scale: 0.35, tx: -5.0, ty: 0, size: dot.bounds.size)
                let op = CABasicAnimation(keyPath: "opacity")
                op.fromValue = 0.72
                op.toValue = 0.0
                op.duration = dotExitDur

                let tr = CABasicAnimation(keyPath: "transform")
                tr.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
                tr.toValue = NSValue(caTransform3D: dotEnd)
                tr.duration = dotExitDur

                let group = CAAnimationGroup()
                group.animations = [op, tr]
                group.beginTime = now + Double(dotViews.count - 1 - idx) * 0.02
                group.duration = dotExitDur
                group.fillMode = .backwards
                group.timingFunction = Self.appleFluidOut
                dot.layer?.add(group, forKey: AnimationKey.dotExit)
            }

            let glideBack = Self.makeSpring(
                keyPath: "transform",
                from: NSValue(caTransform3D: CATransform3DIdentity),
                to: NSValue(caTransform3D: centeredEnd),
                stiffness: 245,
                damping: 24
            )
            let slideDur = min(0.28, max(0.22, glideBack.settlingDuration * 0.6))
            glideBack.duration = slideDur
            paperplaneView.layer?.add(glideBack, forKey: AnimationKey.planeExit)

            let work = DispatchWorkItem { [weak self] in
                guard let self, self.transitionGeneration == generation else { return }
                self.pendingCompletionWorkItem = nil
                self.mode = .idle
                self.isExiting = false
                self.stopAllLayerAnimations()
                self.morphContainer.isHidden = true
                self.batterySnapshotView.image = nil
                self.onDidFinishRestoreToBattery?()
            }
            pendingCompletionWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + slideDur + 0.02, execute: work)
            return
        }

        batterySnapshotView.image = latestBatteryImage

        let planeDuration: CFTimeInterval = (style == .takeoff) ? 0.24 : 0.20
        let batteryDelay: CFTimeInterval = (style == .takeoff) ? 0.09 : 0.05

        let batterySize = batterySnapshotView.bounds.size
        let batteryStart = Self.centeredTransform(
            scale: restoringToPlaceholderPaperplane ? 0.80 : 0.87,
            tx: 0,
            ty: (style == .takeoff) ? -2.8 : 2.5,
            size: batterySize
        )
        let planeEnd: CATransform3D = (style == .takeoff)
            ? Self.centeredTransform(scale: 0.88, tx: 7.0, ty: 5.5, rotationDegrees: 9, size: planeSize)
            : Self.centeredTransform(scale: 0.80, tx: 0, ty: -3.0, rotationDegrees: -4, size: planeSize)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        paperplaneView.layer?.opacity = 0.0
        paperplaneView.layer?.transform = planeEnd
        rippleRingView.layer?.opacity = 0.0
        rippleRingView.layer?.transform = CATransform3DIdentity
        for dot in dotViews {
            dot.layer?.opacity = 0.0
            dot.layer?.transform = Self.centeredTransform(scale: 0.45, tx: 0, ty: -2.0, size: dot.bounds.size)
        }
        batterySnapshotView.layer?.opacity = 1.0
        batterySnapshotView.layer?.transform = CATransform3DIdentity
        CATransaction.commit()

        // 1. Paperplane takeoff or soft retreat
        let planeOpacity = CABasicAnimation(keyPath: "opacity")
        planeOpacity.fromValue = 1.0
        planeOpacity.toValue = 0.0
        planeOpacity.duration = planeDuration

        let planeTransform = CABasicAnimation(keyPath: "transform")
        planeTransform.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
        planeTransform.toValue = NSValue(caTransform3D: planeEnd)
        planeTransform.duration = planeDuration

        let planeExitGroup = CAAnimationGroup()
        planeExitGroup.animations = [planeOpacity, planeTransform]
        planeExitGroup.duration = planeDuration
        planeExitGroup.timingFunction = (style == .takeoff) ? Self.appleTakeoff : Self.appleFluidOut
        paperplaneView.layer?.add(planeExitGroup, forKey: AnimationKey.planeExit)

        // 2. Floating dots contract & dissolve smoothly
        let dotExitDur: CFTimeInterval = 0.16
        for (idx, dot) in dotViews.enumerated() {
            let dotEnd = Self.centeredTransform(scale: 0.45, tx: 0, ty: -2.0, size: dot.bounds.size)
            let op = CABasicAnimation(keyPath: "opacity")
            op.fromValue = 0.75
            op.toValue = 0.0
            op.duration = dotExitDur

            let tr = CABasicAnimation(keyPath: "transform")
            tr.fromValue = NSValue(caTransform3D: CATransform3DIdentity)
            tr.toValue = NSValue(caTransform3D: dotEnd)
            tr.duration = dotExitDur

            let group = CAAnimationGroup()
            group.animations = [op, tr]
            group.beginTime = now + Double(idx) * 0.02
            group.duration = dotExitDur
            group.fillMode = .backwards
            group.timingFunction = Self.appleFluidOut
            dot.layer?.add(group, forKey: AnimationKey.dotExit)
        }

        // 3. Battery returns with a subtle Apple spring
        let batterySpring = Self.makeSpring(
            keyPath: "transform",
            from: NSValue(caTransform3D: batteryStart),
            to: NSValue(caTransform3D: CATransform3DIdentity),
            stiffness: 245,
            damping: 25
        )
        let batteryOpacity = CABasicAnimation(keyPath: "opacity")
        batteryOpacity.fromValue = 0.0
        batteryOpacity.toValue = 1.0
        batteryOpacity.duration = 0.24
        batteryOpacity.timingFunction = Self.appleFluidOut

        let batteryReturnDur = min(0.34, max(0.26, batterySpring.settlingDuration * 0.65))
        let batteryReturnGroup = CAAnimationGroup()
        batteryReturnGroup.animations = [batterySpring, batteryOpacity]
        batteryReturnGroup.beginTime = now + batteryDelay
        batteryReturnGroup.duration = batteryReturnDur
        batteryReturnGroup.fillMode = .backwards
        batterySnapshotView.layer?.add(batteryReturnGroup, forKey: AnimationKey.batteryExit)

        let totalDuration = max(planeDuration, batteryDelay + batteryReturnDur)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.transitionGeneration == generation else { return }
            self.pendingCompletionWorkItem = nil
            self.mode = .idle
            self.isExiting = false
            self.stopAllLayerAnimations()
            self.morphContainer.isHidden = true
            self.batterySnapshotView.image = nil
            self.onDidFinishRestoreToBattery?()
        }
        pendingCompletionWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + totalDuration + 0.02, execute: work)
    }

    /// Immediately resets to idle with zero lingering animations or retained images.
    public func forceResetToIdle() {
        pendingCompletionWorkItem?.cancel()
        pendingCompletionWorkItem = nil
        transitionGeneration &+= 1
        let wasActive = (mode != .idle)
        mode = .idle
        isExiting = false
        stopAllLayerAnimations()
        morphContainer.isHidden = true
        batterySnapshotView.image = nil
        if wasActive {
            onDidFinishRestoreToBattery?()
        }
    }

    private func ensureWaitingAnimationsRunning(delay: CFTimeInterval = 0) {
        let baseTime = CACurrentMediaTime() + delay

        // 1. Paperplane fluid floating glide + gentle bank rock
        if paperplaneView.layer?.animation(forKey: AnimationKey.planeHover) == nil {
            let hoverDuration: CFTimeInterval = 1.45
            let planeSize = paperplaneView.bounds.size
            let lowPose = Self.centeredTransform(scale: 0.97, tx: -0.9, ty: -1.5, rotationDegrees: -3.5, size: planeSize)
            let highPose = Self.centeredTransform(scale: 1.04, tx: 1.1, ty: 1.6, rotationDegrees: 4.5, size: planeSize)

            let glide = CABasicAnimation(keyPath: "transform")
            glide.fromValue = NSValue(caTransform3D: lowPose)
            glide.toValue = NSValue(caTransform3D: highPose)
            glide.duration = hoverDuration

            let breath = CABasicAnimation(keyPath: "opacity")
            breath.fromValue = 0.80
            breath.toValue = 1.0
            breath.duration = hoverDuration

            let hoverGroup = CAAnimationGroup()
            hoverGroup.animations = [glide, breath]
            hoverGroup.duration = hoverDuration
            hoverGroup.autoreverses = true
            hoverGroup.repeatCount = .infinity
            hoverGroup.isRemovedOnCompletion = false
            hoverGroup.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            hoverGroup.beginTime = baseTime
            paperplaneView.layer?.add(hoverGroup, forKey: AnimationKey.planeHover)
        }

        // 2. Subtle expanding radar halo behind paperplane
        if rippleRingView.layer?.animation(forKey: AnimationKey.rippleLoop) == nil {
            let rippleDuration: CFTimeInterval = 1.70
            let rippleSize = rippleRingView.bounds.size
            let rippleFrom = Self.centeredTransform(scale: 0.72, size: rippleSize)
            let rippleTo = Self.centeredTransform(scale: 1.46, size: rippleSize)

            let scale = CABasicAnimation(keyPath: "transform")
            scale.fromValue = NSValue(caTransform3D: rippleFrom)
            scale.toValue = NSValue(caTransform3D: rippleTo)
            scale.duration = rippleDuration

            let opacity = CAKeyframeAnimation(keyPath: "opacity")
            opacity.values = [0.0, 0.46, 0.0]
            opacity.keyTimes = [0.0, 0.26, 1.0]
            opacity.duration = rippleDuration

            let rippleGroup = CAAnimationGroup()
            rippleGroup.animations = [scale, opacity]
            rippleGroup.duration = rippleDuration
            rippleGroup.repeatCount = .infinity
            rippleGroup.isRemovedOnCompletion = false
            rippleGroup.timingFunction = Self.appleFluidOut
            rippleGroup.beginTime = baseTime
            rippleRingView.layer?.add(rippleGroup, forKey: AnimationKey.rippleLoop)
        }

        // 3. Staggered 3-dot floating ellipsis wave (Apple iMessage / AirDrop pulse aesthetic)
        let waveDuration: CFTimeInterval = 1.15
        let dotStagger: CFTimeInterval = 0.15
        for (idx, dot) in dotViews.enumerated() {
            guard dot.layer?.animation(forKey: AnimationKey.dotWave) == nil else { continue }
            let dotSize = dot.bounds.size
            let restPose = Self.centeredTransform(scale: 0.86, tx: 0, ty: -1.1, size: dotSize)
            let peakPose = Self.centeredTransform(scale: 1.22, tx: 0, ty: 2.6, size: dotSize)

            let bounce = CAKeyframeAnimation(keyPath: "transform")
            bounce.values = [
                NSValue(caTransform3D: restPose),
                NSValue(caTransform3D: peakPose),
                NSValue(caTransform3D: restPose),
                NSValue(caTransform3D: restPose),
            ]
            bounce.keyTimes = [0.0, 0.30, 0.62, 1.0]
            bounce.timingFunctions = [
                CAMediaTimingFunction(name: .easeOut),
                CAMediaTimingFunction(name: .easeIn),
                CAMediaTimingFunction(name: .linear),
            ]
            bounce.duration = waveDuration

            let pulse = CAKeyframeAnimation(keyPath: "opacity")
            pulse.values = [0.38, 1.0, 0.38, 0.38]
            pulse.keyTimes = [0.0, 0.30, 0.62, 1.0]
            pulse.duration = waveDuration

            let waveGroup = CAAnimationGroup()
            waveGroup.animations = [bounce, pulse]
            waveGroup.duration = waveDuration
            waveGroup.repeatCount = .infinity
            waveGroup.isRemovedOnCompletion = false
            waveGroup.beginTime = baseTime + Double(idx) * dotStagger
            dot.layer?.add(waveGroup, forKey: AnimationKey.dotWave)
        }
    }

    private func stopWaitingAnimations() {
        paperplaneView.layer?.removeAnimation(forKey: AnimationKey.planeHover)
        rippleRingView.layer?.removeAnimation(forKey: AnimationKey.rippleLoop)
        for dot in dotViews {
            dot.layer?.removeAnimation(forKey: AnimationKey.dotWave)
        }
    }

    private func stopAllLayerAnimations() {
        batterySnapshotView.layer?.removeAllAnimations()
        paperplaneView.layer?.removeAllAnimations()
        rippleRingView.layer?.removeAllAnimations()
        for dot in dotViews {
            dot.layer?.removeAllAnimations()
        }
    }

    // MARK: - Click Forwarding

    public override func mouseDown(with event: NSEvent) {
        isMousePressedInside = true
        (superview as? NSStatusBarButton)?.highlight(true)
    }

    public override func mouseDragged(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        if inside != isMousePressedInside {
            isMousePressedInside = inside
            (superview as? NSStatusBarButton)?.highlight(inside)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let shouldFire = isMousePressedInside && bounds.contains(pt)
        isMousePressedInside = false
        (superview as? NSStatusBarButton)?.highlight(false)
        if shouldFire {
            onClicked?()
        }
    }

    public override func rightMouseDown(with event: NSEvent) {
        onClicked?()
    }

    // MARK: - NSDraggingDestination (Zero-Copy URL Extraction)

    public static func extractFileURLs(from pasteboard: NSPasteboard) -> [URL] {
        guard let rawURLs = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] else {
            return []
        }
        return QuickDropFileValidator.sanitizeFileURLs(rawURLs)
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isDragEnabled else { return [] }
        let urls = Self.extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return [] }
        guard onDragEnteredFiles?(urls) ?? false else { return [] }
        return sender.draggingSourceOperationMask.contains(.generic) ? .generic : .copy
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isDragEnabled else { return [] }
        return sender.draggingSourceOperationMask.contains(.generic) ? .generic : .copy
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragExited?()
    }

    public override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard isDragEnabled else { return false }
        return !Self.extractFileURLs(from: sender.draggingPasteboard).isEmpty
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard isDragEnabled else { return false }
        let urls = Self.extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        return onDropFiles?(urls) ?? false
    }
}
