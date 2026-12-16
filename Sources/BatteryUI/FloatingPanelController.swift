import AppKit
import BatteryCore
import QuartzCore

private final class FlippedClipView: NSClipView {
    override var isFlipped: Bool { true }

    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        if let doc = documentView, doc.frame.height <= rect.height + 0.5 {
            rect.origin.y = 0
        }
        return rect
    }
}

internal final class NonActivatingPanel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// Manages a native Apple-style borderless floating popover anchored cleanly beneath the menu bar item.
/// Mounts the active surface (`NSGlassEffectView` or `BorderedVibrancyView`) directly as `panel.contentView`
/// for pixel-accurate rounded shadows, synchronized Control Center page height morphing, and zero idle GPU.
public final class FloatingPanelController {
    internal let activatesOnOpenForEscHandling = true

    private let panel: NonActivatingPanel
    private let surfaceHost: PanelSurfaceHost
    private let scrollView: NSScrollView
    private let contentController: PopoverContentViewController
    private var anchorButton: NSStatusBarButton?
    private var previousFrontmostApp: NSRunningApplication?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var anchorWindowMoveObserver: NSObjectProtocol?
    private var anchorWindowResizeObserver: NSObjectProtocol?
    private var pendingAnchorRelayoutWorkItem: DispatchWorkItem?
    private var isClosing: Bool = false
    private var animationGeneration: UInt64 = 0
    private var lastAnchorPivot: CGPoint = CGPoint(x: 158, y: 260)
    private var lastAppliedShadowInset: CGFloat = 0

    internal var vibrancyMaskImageForTesting: NSImage? {
        surfaceHost.classicMaskImageForTesting
    }

    internal var isUsingNativeLiquidGlassForTesting: Bool {
        surfaceHost.isUsingNativeLiquidGlassForTesting
    }

    internal var panelContentViewIsSurfaceForTesting: Bool {
        surfaceHost.panelContentViewIsSurfaceForTesting
    }

    internal var contentContainerFrameForTesting: NSRect {
        panel.contentView?.layoutSubtreeIfNeeded()
        return surfaceHost.contentContainer.frame
    }

    internal var scrollViewFrameForTesting: NSRect {
        panel.contentView?.layoutSubtreeIfNeeded()
        return scrollView.frame
    }

    internal var panelFrameForTesting: NSRect {
        panel.frame
    }

    internal var contentContainerAppearanceNameForTesting: NSAppearance.Name? {
        surfaceHost.contentContainer.appearance?.name
    }

    public var isShown: Bool {
        panel.isVisible && !isClosing
    }

    public init(
        contentViewController: PopoverContentViewController,
        initialAppearanceMode: AppearanceMode = .liquidGlass,
        initialGlassTransparency: Double = 0.75
    ) {
        self.contentController = contentViewController

        let width = contentViewController.preferredPanelWidth
        let initialRect = NSRect(x: 0, y: 0, width: width, height: 260)
        self.panel = NonActivatingPanel(
            contentRect: initialRect,
            styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]

        self.surfaceHost = PanelSurfaceHost(
            panel: panel,
            initialSize: initialRect.size,
            initialMode: initialAppearanceMode,
            initialTransparency: initialGlassTransparency,
            glassSpacing: 10
        )

        let scroll = NSScrollView(frame: initialRect)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        let clipView = FlippedClipView()
        clipView.drawsBackground = false
        clipView.automaticallyAdjustsContentInsets = false
        scroll.contentView = clipView
        self.scrollView = scroll
        surfaceHost.contentContainer.addSubview(scroll)

        contentViewController.loadView()
        let contentView = contentViewController.view
        contentView.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = contentView

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: surfaceHost.contentContainer.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: surfaceHost.contentContainer.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: surfaceHost.contentContainer.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: surfaceHost.contentContainer.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: clipView.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            contentView.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        ])

        panel.onCancel = { [weak self] in
            self?.handleCancelOperation()
        }

        contentViewController.onPreferredSizeChanged = { [weak self] in
            self?.updateFrameIfVisible(animated: true)
        }
        contentViewController.onAnimatedSizeChanged = { [weak self] in
            self?.updateFrameIfVisible(animated: true)
        }
        contentViewController.onAppearanceModeTransition = { [weak self] in
            self?.handleAppearanceModeTransition()
        }
        contentViewController.onPageTransition = { [weak self] direction in
            self?.handlePageTransition(direction: direction)
        }
        contentViewController.onBackdropClick = { [weak self] in
            self?.close()
        }
        lastAppliedShadowInset = contentViewController.transparentShadowInset
    }

    deinit {
        animationGeneration &+= 1
        removeEventMonitors()
        removeAnchorWindowObservers()
    }

    /// Updates surface mode and Liquid Glass transparency live in O(1) without rebuilding content views.
    public func setAppearance(mode: AppearanceMode, transparency: Double) {
        surfaceHost.update(mode: mode, transparency: transparency)
        contentController.setAppearance(mode: mode, transparency: transparency)
    }

    public func toggle(relativeTo button: NSStatusBarButton) {
        if isShown {
            close()
        } else {
            open(relativeTo: button)
        }
    }

    public func open(relativeTo button: NSStatusBarButton) {
        animationGeneration &+= 1
        isClosing = false
        anchorButton = button
        let frontmost = NSWorkspace.shared.frontmostApplication
        if frontmost?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousFrontmostApp = frontmost
        } else {
            previousFrontmostApp = nil
        }

        contentController.showDashboard(animated: false)
        lastAppliedShadowInset = contentController.transparentShadowInset
        let finalFrame = computeFrame(relativeTo: button)
        panel.setFrame(finalFrame, display: true)
        panel.alphaValue = 1.0

        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.invalidateShadow()

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        contentController.setPopoverVisible(true)
        installEventMonitors()
        installAnchorWindowObservers(for: button)

        // Compute exact pivot at top edge directly beneath the menu bar icon for Control Center spring bloom
        let anchorPivot: CGPoint
        if let buttonWindow = button.window {
            let buttonScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            let localX = min(finalFrame.width - 24, max(24, buttonScreen.midX - finalFrame.minX))
            anchorPivot = CGPoint(x: localX, y: finalFrame.height)
        } else {
            anchorPivot = CGPoint(x: finalFrame.width / 2.0, y: finalFrame.height)
        }
        lastAnchorPivot = anchorPivot

        AppleSpringMotion.animateControlCenterBloom(
            view: surfaceHost.animationRootView,
            pivot: anchorPivot,
            staggeredModules: contentController.dashboardBloomModules
        )
    }

    internal func showForTesting() {
        animationGeneration &+= 1
        isClosing = false
        contentController.showDashboard(animated: false)
        lastAppliedShadowInset = contentController.transparentShadowInset
        AppleSpringMotion.clearBloomAnimations(
            on: surfaceHost.animationRootView,
            modules: contentController.dashboardBloomModules
        )
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
        contentController.setPopoverVisible(true)
        installEventMonitors()
    }

    internal func handleCancelOperation() {
        close(restoreFocus: true)
    }

    public func close() {
        close(restoreFocus: false)
    }

    private func close(restoreFocus: Bool) {
        removeEventMonitors()
        removeAnchorWindowObservers()
        contentController.setPopoverVisible(false)

        let appToRestore = previousFrontmostApp
        previousFrontmostApp = nil

        guard panel.isVisible, !isClosing else {
            if restoreFocus, let appToRestore, !appToRestore.isTerminated {
                appToRestore.activate(options: [])
            }
            return
        }

        // Only animate close when opened interactively (anchorButton != nil); headless unit tests dismiss synchronously
        guard let button = anchorButton else {
            AppleSpringMotion.clearBloomAnimations(
                on: surfaceHost.animationRootView,
                modules: contentController.dashboardBloomModules
            )
            panel.orderOut(nil)
            if restoreFocus, let appToRestore, !appToRestore.isTerminated {
                appToRestore.activate(options: [])
            }
            return
        }

        isClosing = true
        animationGeneration &+= 1
        let gen = animationGeneration

        let pivot: CGPoint
        if let buttonWindow = button.window {
            let buttonScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            let localX = min(panel.frame.width - 24, max(24, buttonScreen.midX - panel.frame.minX))
            pivot = CGPoint(x: localX, y: panel.frame.height)
        } else {
            pivot = CGPoint(x: lastAnchorPivot.x, y: panel.frame.height)
        }
        lastAnchorPivot = pivot

        let rootView = surfaceHost.animationRootView
        AppleSpringMotion.animateControlCenterCollapse(view: rootView, pivot: pivot) { [weak self] in
            guard let self, self.animationGeneration == gen else { return }
            self.isClosing = false
            self.panel.orderOut(nil)
            AppleSpringMotion.clearBloomAnimations(
                on: self.surfaceHost.animationRootView,
                modules: self.contentController.dashboardBloomModules
            )
            if restoreFocus, let appToRestore, !appToRestore.isTerminated {
                appToRestore.activate(options: [])
            }
        }
    }

    /// Transitions cleanly between Classic Frosted and Modular Liquid Glass with 0.00pt visible card shift:
    /// adjusts invisible shadow gutter frame synchronously (cards stay pixel-locked), then smoothly animates
    /// ONLY the vertical height change (revealing/collapsing the transparency slider) + subtle material settle.
    private func handleAppearanceModeTransition() {
        let newShadowInset = contentController.transparentShadowInset
        let insetDelta = newShadowInset - lastAppliedShadowInset
        lastAppliedShadowInset = newShadowInset

        guard panel.isVisible, !isClosing, let button = anchorButton else { return }
        let oldHeight = panel.frame.height
        let targetFrame = computeFrame(relativeTo: button)

        // Exact vertical inset difference: Liquid Glass (16 top + 26 bottom = 42) vs Classic (11 top + 12 bottom = 23) = ±19pt
        let verticalInsetDelta: CGFloat = insetDelta > 0 ? 19 : (insetDelta < 0 ? -19 : 0)
        let startHeight = max(160, oldHeight + verticalInsetDelta)
        let startFrame = NSRect(
            x: targetFrame.origin.x,
            y: round(targetFrame.maxY - startHeight),
            width: targetFrame.width,
            height: startHeight
        )
        panel.setFrame(startFrame, display: true)
        panel.contentView?.layoutSubtreeIfNeeded()

        let deltaHeight = abs(targetFrame.height - startFrame.height)
        if deltaHeight > 0.5 {
            let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = reduceMotion ? 0.11 : 0.22
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
                ctx.allowsImplicitAnimation = true
                panel.animator().setFrame(targetFrame, display: true)
            }, completionHandler: { [weak self] in
                self?.panel.invalidateShadow()
            })
        } else {
            panel.invalidateShadow()
        }

        // Subtle crisp material settle (0.988 -> 1.0) with zero horizontal/vertical displacement
        if !AppleSpringMotion.reduceMotion {
            let animView = surfaceHost.animationRootView
            animView.wantsLayer = true
            if let layer = animView.layer, animView.bounds.width > 0, animView.bounds.height > 0 {
                let startT = AppleSpringMotion.centeredScaleTransform(for: animView.bounds, scale: 0.988)
                let settle = CASpringAnimation(keyPath: "transform")
                settle.fromValue = NSValue(caTransform3D: startT)
                settle.toValue = NSValue(caTransform3D: CATransform3DIdentity)
                settle.mass = 0.75
                settle.stiffness = 380
                settle.damping = 26
                settle.duration = max(0.22, settle.settlingDuration)
                settle.isRemovedOnCompletion = true
                layer.add(settle, forKey: "apple.mode.settle")
            }
        }
    }

    private func handlePageTransition(direction: PageTransitionDirection) {
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        updateFrameIfVisible(animated: direction != .none)
    }

    private func updateFrameIfVisible(animated: Bool) {
        guard panel.isVisible, let button = anchorButton else { return }
        let targetFrame = computeFrame(relativeTo: button)
        let deltaSize = max(
            abs(targetFrame.height - panel.frame.height),
            max(abs(targetFrame.width - panel.frame.width), abs(targetFrame.origin.x - panel.frame.origin.x))
        )

        guard deltaSize > 0.5 else { return }

        guard animated else {
            panel.setFrame(targetFrame, display: true)
            panel.invalidateShadow()
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration: TimeInterval = reduceMotion
            ? 0.11
            : min(0.26, max(0.20, Double(deltaSize) / 560.0))

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
            ctx.allowsImplicitAnimation = true
            panel.animator().setFrame(targetFrame, display: true)
        }, completionHandler: { [weak self] in
            self?.panel.invalidateShadow()
        })
    }

    /// Observes the status bar button window so when menu bar width changes (device toggle, layout switch,
    /// or neighboring status items shifting), we coalesce NSStatusBar's multi-frame layout jitter and glide
    /// the open panel smoothly to the settled anchor position with zero teleport or overshoot twitch.
    private func installAnchorWindowObservers(for button: NSStatusBarButton) {
        removeAnchorWindowObservers()
        guard let buttonWindow = button.window else { return }
        let center = NotificationCenter.default
        anchorWindowMoveObserver = center.addObserver(
            forName: NSWindow.didMoveNotification,
            object: buttonWindow,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleAnimatedAnchorRelayout()
        }
        anchorWindowResizeObserver = center.addObserver(
            forName: NSWindow.didResizeNotification,
            object: buttonWindow,
            queue: .main
        ) { [weak self] _ in
            self?.scheduleAnimatedAnchorRelayout()
        }
    }

    private func scheduleAnimatedAnchorRelayout() {
        pendingAnchorRelayoutWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingAnchorRelayoutWorkItem = nil
            self.updateFrameIfVisible(animated: true)
        }
        pendingAnchorRelayoutWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045, execute: work)
    }

    private func removeAnchorWindowObservers() {
        pendingAnchorRelayoutWorkItem?.cancel()
        pendingAnchorRelayoutWorkItem = nil
        let center = NotificationCenter.default
        if let observer = anchorWindowMoveObserver {
            center.removeObserver(observer)
            anchorWindowMoveObserver = nil
        }
        if let observer = anchorWindowResizeObserver {
            center.removeObserver(observer)
            anchorWindowResizeObserver = nil
        }
    }

    private func computeFrame(relativeTo button: NSStatusBarButton) -> NSRect {
        guard let buttonWindow = button.window else { return panel.frame }
        let buttonFrameInScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screenFrame = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame
            ?? NSScreen.screens.first?.visibleFrame
            ?? .zero

        let width = contentController.preferredPanelWidth
        let fittingHeight = contentController.fittingHeight()
        let extraShadowGutter = contentController.transparentShadowInset
        let topGap = contentController.panelTopGap

        // Compute canonical classic panel width (316pt = 292pt cards + 12pt classic padding on each side)
        // first, then expand symmetrically by `extraShadowGutter` (14pt in Liquid Glass, 0pt in Classic).
        // Guarantees 0.00pt horizontal & vertical card displacement across mode switches!
        let classicWidth = PopoverContentViewController.preferredWidth
        let margin: CGFloat = 8
        var classicOriginX = buttonFrameInScreen.midX - classicWidth / 2.0
        classicOriginX = min(classicOriginX, screenFrame.maxX - classicWidth - margin)
        classicOriginX = max(classicOriginX, screenFrame.minX + margin)

        let originX = classicOriginX - extraShadowGutter
        let maxAvailableHeight = max(240, floor(buttonFrameInScreen.minY - screenFrame.minY + extraShadowGutter - margin - topGap))
        let height = min(fittingHeight, maxAvailableHeight)
        let originY = max(screenFrame.minY - extraShadowGutter + margin, buttonFrameInScreen.minY - height - topGap)
        return NSRect(x: round(originX), y: round(originY), width: width, height: height)
    }

    private func installEventMonitors() {
        removeEventMonitors()

        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible else { return }
            let mouseLocation = NSEvent.mouseLocation
            if self.panel.frame.contains(mouseLocation) {
                return
            }
            if let button = self.anchorButton, let buttonWindow = button.window {
                let anchorFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
                if anchorFrame.contains(mouseLocation) {
                    return
                }
            }
            self.close()
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.handleCancelOperation()
                return nil
            }
            return event
        }
    }

    private func removeEventMonitors() {
        if let monitor = globalClickMonitor {
            NSEvent.removeMonitor(monitor)
            globalClickMonitor = nil
        }
        if let monitor = localKeyMonitor {
            NSEvent.removeMonitor(monitor)
            localKeyMonitor = nil
        }
    }
}
