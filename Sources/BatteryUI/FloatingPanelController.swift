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
/// Uses Approach A (Hybrid Native Architecture):
/// - **Liquid Glass (macOS 26+)**: standalone `NSGlassEffectView` modules inside a plain transparent root +
///   `animationRootView`, enabling 100%-locked anchor-pivot scale bloom/collapse, page slides, and Q-弹 presses.
/// - **Classic Frosted (and macOS 13–15)**: native `BorderedVibrancyView` (`maskImage` + WindowServer shadow)
///   with smooth atomic glide+fade open/close and exact `0.00pt` card parity across mode switches.
public final class FloatingPanelController {
    internal let activatesOnOpenForEscHandling = true

    private let panel: NonActivatingPanel
    private let surfaceHost: PanelSurfaceHost
    private let scrollView: NSScrollView
    private let contentController: PopoverContentViewController
    private weak var anchorButton: NSStatusBarButton?
    private var previousFrontmostApp: NSRunningApplication?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var resignKeyObserver: NSObjectProtocol?
    private var isClosing: Bool = false
    private var animationGeneration: UInt64 = 0
    private var lockedClassicOriginX: CGFloat?
    private var lastAnchorPivot: CGPoint?
    private var lastAppliedShadowInset: CGFloat = 0

    internal var vibrancyMaskImageForTesting: NSImage? {
        surfaceHost.classicMaskImageForTesting
    }

    internal var isUsingNativeLiquidGlassForTesting: Bool {
        surfaceHost.isUsingNativeLiquidGlassForTesting
    }

    internal var usesGlassContainerForTesting: Bool {
        surfaceHost.usesGlassContainerForTesting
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

    internal var isVerticalScrollerEnabledForTesting: Bool {
        scrollView.hasVerticalScroller
    }

    internal var transparentHostViewForTesting: TransparentSurfaceHostView {
        surfaceHost.transparentHostViewForTesting
    }

    internal var classicVibrancyViewForTesting: BorderedVibrancyView {
        surfaceHost.classicVibrancyViewForTesting
    }

    internal var isClosingForTesting: Bool {
        isClosing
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
            initialTransparency: initialGlassTransparency
        )

        let scroll = NSScrollView(frame: initialRect)
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = false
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

        surfaceHost.onBackdropClick = { [weak self] in
            self?.close(restoreFocus: false)
        }

        surfaceHost.onDisplayOptionsChanged = { [weak self] in
            guard let self else { return }
            self.contentController.setAppearance(
                mode: self.surfaceHost.mode,
                transparency: self.surfaceHost.transparency,
                forceRefresh: true
            )
            self.updateFrameIfVisible(animated: false)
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
        lastAppliedShadowInset = contentViewController.transparentShadowInset
    }

    deinit {
        animationGeneration &+= 1
        AppleSpringMotion.clearBloomAnimations(on: surfaceHost.animationRootView)
        removeEventMonitors()
        surfaceHost.onBackdropClick = nil
        surfaceHost.onDisplayOptionsChanged = nil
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
        let wasClosing = isClosing
        animationGeneration &+= 1
        isClosing = false
        anchorButton = button
        lockedClassicOriginX = nil

        if !wasClosing {
            let frontmost = NSWorkspace.shared.frontmostApplication
            if frontmost?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousFrontmostApp = frontmost
            } else {
                previousFrontmostApp = nil
            }
        }

        contentController.showDashboard(animated: false)
        lastAppliedShadowInset = contentController.transparentShadowInset
        let finalFrame = computeFrame(relativeTo: button, lockOriginX: true)
        let pivot = computeAnchorPivot(relativeTo: button, panelFrame: finalFrame)
        lastAnchorPivot = pivot
        let reduceMotion = AppleSpringMotion.reduceMotion
        let isGlass = surfaceHost.isUsingNativeLiquidGlassForTesting

        if isGlass {
            panel.setFrame(finalFrame, display: true)
            if !wasClosing {
                panel.alphaValue = 0.0
            }
        } else {
            AppleSpringMotion.clearBloomAnimations(on: surfaceHost.animationRootView)
            if reduceMotion {
                panel.setFrame(finalFrame, display: true)
            } else if wasClosing && panel.frame.size == finalFrame.size {
                // Keep live mid-retract Y position so panel.animator().setFrame glides back smoothly
            } else {
                panel.setFrame(finalFrame.offsetBy(dx: 0, dy: 10), display: true)
            }
            if !wasClosing {
                panel.alphaValue = 0.0
            }
        }

        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.invalidateShadow()

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        contentController.setPopoverVisible(true)
        installEventMonitors()

        if isGlass {
            AppleSpringMotion.animateControlCenterBloom(
                view: surfaceHost.animationRootView,
                pivot: pivot,
                interruptFromLive: wasClosing
            )
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = reduceMotion ? 0.11 : 0.14
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
                panel.animator().alphaValue = 1.0
            })
        } else {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = reduceMotion ? 0.11 : 0.18
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
                ctx.allowsImplicitAnimation = true
                panel.animator().alphaValue = 1.0
                if !reduceMotion {
                    panel.animator().setFrame(finalFrame, display: true)
                }
            }, completionHandler: { [weak self] in
                self?.panel.invalidateShadow()
            })
        }
    }

    internal func showForTesting() {
        animationGeneration &+= 1
        isClosing = false
        lockedClassicOriginX = nil
        AppleSpringMotion.clearBloomAnimations(on: surfaceHost.animationRootView)
        contentController.showDashboard(animated: false)
        lastAppliedShadowInset = contentController.transparentShadowInset
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
        contentController.setPopoverVisible(true)
        installEventMonitors()
    }

    internal func handleCancelOperation() {
        close(restoreFocus: true)
    }

    @discardableResult
    internal func handleGlobalClickForTesting(at screenPoint: NSPoint, anchorFrame: NSRect?) -> Bool {
        guard panel.isVisible, !isClosing else { return false }
        if let anchorFrame, anchorFrame.contains(screenPoint) {
            return false
        }
        close(restoreFocus: false)
        return true
    }

    internal func handleResignEventForTesting(mouseInAnchor: Bool, mousePressed: Bool) {
        handleResignDismissal(mouseInAnchor: mouseInAnchor, mousePressed: mousePressed)
    }

    internal func triggerBackdropClickForTesting() {
        surfaceHost.onBackdropClick?()
    }

    public func close() {
        close(restoreFocus: false)
    }

    private func close(restoreFocus: Bool) {
        removeEventMonitors()
        contentController.prepareForClose()

        let appToRestore = previousFrontmostApp
        previousFrontmostApp = nil

        guard panel.isVisible, !isClosing else {
            contentController.setPopoverVisible(false)
            if restoreFocus, let appToRestore, !appToRestore.isTerminated {
                appToRestore.activate(options: [])
            }
            return
        }

        // Only animate close when opened interactively (anchorButton != nil); headless unit tests dismiss synchronously
        guard anchorButton != nil else {
            contentController.setPopoverVisible(false)
            AppleSpringMotion.clearBloomAnimations(on: surfaceHost.animationRootView)
            panel.orderOut(nil)
            lockedClassicOriginX = nil
            if restoreFocus, let appToRestore, !appToRestore.isTerminated {
                appToRestore.activate(options: [])
            }
            return
        }

        isClosing = true
        animationGeneration &+= 1
        let gen = animationGeneration
        let reduceMotion = AppleSpringMotion.reduceMotion
        let isGlass = surfaceHost.isUsingNativeLiquidGlassForTesting

        let finishClose: () -> Void = { [weak self] in
            guard let self, self.animationGeneration == gen else { return }
            self.isClosing = false
            self.lockedClassicOriginX = nil
            self.panel.orderOut(nil)
            AppleSpringMotion.clearBloomAnimations(on: self.surfaceHost.animationRootView)
            self.panel.alphaValue = 1.0
            self.contentController.setPopoverVisible(false)
            if restoreFocus, let appToRestore, !appToRestore.isTerminated {
                appToRestore.activate(options: [])
            }
        }

        if isGlass {
            let pivot = lastAnchorPivot ?? CGPoint(x: panel.frame.width / 2.0, y: panel.frame.height)
            AppleSpringMotion.animateControlCenterCollapse(
                view: surfaceHost.animationRootView,
                pivot: pivot,
                completion: finishClose
            )
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = reduceMotion ? 0.10 : 0.13
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
                panel.animator().alphaValue = 0.0
            })
        } else {
            let retractedFrame = panel.frame.offsetBy(dx: 0, dy: 8)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = reduceMotion ? 0.10 : 0.14
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
                ctx.allowsImplicitAnimation = true
                panel.animator().alphaValue = 0.0
                if !reduceMotion {
                    panel.animator().setFrame(retractedFrame, display: true)
                }
            }, completionHandler: finishClose)
        }
    }

    /// Transitions cleanly between Classic Frosted and Modular Liquid Glass with 0.00pt visible card shift:
    /// adjusts invisible shadow gutter frame synchronously (cards stay pixel-locked), then smoothly animates
    /// ONLY the vertical height change (revealing/collapsing the transparency slider) at the window level.
    private func handleAppearanceModeTransition() {
        let newShadowInset = contentController.transparentShadowInset
        let insetDelta = newShadowInset - lastAppliedShadowInset
        lastAppliedShadowInset = newShadowInset

        guard panel.isVisible, !isClosing, let button = anchorButton else { return }
        let oldHeight = panel.frame.height
        let targetFrame = computeFrame(relativeTo: button, lockOriginX: false)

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

        let heightDiff = targetFrame.height - startFrame.height
        if abs(heightDiff) > 0.5 {
            let reduceMotion = AppleSpringMotion.reduceMotion
            let duration: TimeInterval = reduceMotion ? 0.11 : (heightDiff > 0 ? 0.22 : 0.18)
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = duration
                ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
                ctx.allowsImplicitAnimation = true
                panel.animator().setFrame(targetFrame, display: true)
            }, completionHandler: { [weak self] in
                self?.panel.invalidateShadow()
            })
        } else {
            panel.invalidateShadow()
        }
    }

    private func handlePageTransition(direction: PageTransitionDirection) {
        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        updateFrameIfVisible(animated: direction != .none)
    }

    private func updateFrameIfVisible(animated: Bool) {
        guard panel.isVisible, !isClosing, let button = anchorButton else { return }
        let targetFrame = computeFrame(relativeTo: button, lockOriginX: false)
        let deltaHeight = abs(targetFrame.height - panel.frame.height)
        let deltaSize = max(
            deltaHeight,
            max(abs(targetFrame.width - panel.frame.width), abs(targetFrame.origin.x - panel.frame.origin.x))
        )

        guard deltaSize > 0.5 else { return }

        guard animated else {
            panel.setFrame(targetFrame, display: true)
            panel.invalidateShadow()
            return
        }

        let duration = AppleSpringMotion.sharedNavigationDuration(forHeightDelta: deltaHeight)

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            ctx.allowsImplicitAnimation = true
            panel.animator().setFrame(targetFrame, display: true)
        }, completionHandler: { [weak self] in
            self?.panel.invalidateShadow()
        })
    }

    private func computeAnchorPivot(relativeTo button: NSStatusBarButton, panelFrame: NSRect) -> CGPoint {
        guard let buttonWindow = button.window else {
            return CGPoint(x: panelFrame.width / 2.0, y: panelFrame.height)
        }
        let buttonFrameInScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let rawLocalX = buttonFrameInScreen.midX - panelFrame.minX
        let clampedX = min(max(24.0, panelFrame.width - 24.0), max(24.0, rawLocalX))
        return CGPoint(x: clampedX, y: panelFrame.height)
    }

    private func currentAnchorScreenFrame() -> NSRect? {
        guard let button = anchorButton, let buttonWindow = button.window else { return nil }
        return buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func computeFrame(relativeTo button: NSStatusBarButton, lockOriginX: Bool) -> NSRect {
        guard let buttonWindow = button.window else { return panel.frame }
        let buttonFrameInScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screenFrame = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame
            ?? NSScreen.screens.first?.visibleFrame
            ?? .zero

        let width = contentController.preferredPanelWidth
        let fittingHeight = contentController.fittingHeight()
        let extraShadowGutter = contentController.transparentShadowInset
        let topGap = contentController.panelTopGap

        // Compute horizontal origin ONCE when opening and keep it locked while open so menu bar width
        // fluctuations (Stats counters, device toggles, layout changes) never twitch the open panel.
        let classicWidth = PopoverContentViewController.preferredWidth
        let margin: CGFloat = 8
        let classicOriginX: CGFloat
        if !lockOriginX, let locked = lockedClassicOriginX {
            classicOriginX = locked
        } else {
            var computed = buttonFrameInScreen.midX - classicWidth / 2.0
            computed = min(computed, screenFrame.maxX - classicWidth - margin)
            computed = max(computed, screenFrame.minX + margin)
            lockedClassicOriginX = computed
            classicOriginX = computed
        }

        let originX = classicOriginX - extraShadowGutter
        let maxAvailableHeight = max(240, floor(buttonFrameInScreen.minY - screenFrame.minY + extraShadowGutter - margin - topGap))
        let needsVerticalScroll = fittingHeight > (maxAvailableHeight + 1.0)
        if scrollView.hasVerticalScroller != needsVerticalScroll {
            scrollView.hasVerticalScroller = needsVerticalScroll
        }

        let height = min(fittingHeight, maxAvailableHeight)
        let originY = max(screenFrame.minY - extraShadowGutter + margin, buttonFrameInScreen.minY - height - topGap)
        return NSRect(x: round(originX), y: round(originY), width: width, height: height)
    }

    private func handleResignDismissal(mouseInAnchor: Bool, mousePressed: Bool) {
        guard panel.isVisible, !isClosing else { return }
        // Exempt mouseDown directly on the menu bar status item because StatusItemMorphView fires
        // toggle() on mouseUp — closing on mouseDown would cause mouseUp to immediately re-open!
        if mouseInAnchor && mousePressed {
            return
        }
        close(restoreFocus: false)
    }

    private func installEventMonitors() {
        removeEventMonitors()

        // Global monitor ONLY fires for clicks delivered to OTHER apps — including clicks that passed
        // through alpha == 0 transparent gaps inside panel.frame. Never ignore panel.frame here!
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible, !self.isClosing else { return }
            let mouseLocation = NSEvent.mouseLocation
            if let anchorFrame = self.currentAnchorScreenFrame(), anchorFrame.contains(mouseLocation) {
                return
            }
            self.close(restoreFocus: false)
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            if event.keyCode == 53 { // Escape
                self?.handleCancelOperation()
                return nil
            }
            return event
        }

        // Only arm resign observers during real interactive presentation (keeps headless tests deterministic).
        // Use `queue: nil` so observers fire synchronously on the main thread inside AppKit's notification post
        // (avoids Tap-to-Click async race where pressedMouseButtons already returned to 0 before queue: .main runs!).
        if anchorButton != nil {
            let isClickInAnchor: () -> Bool = { [weak self] in
                guard let self else { return false }
                let mouseInAnchor = self.currentAnchorScreenFrame()?.contains(NSEvent.mouseLocation) ?? false
                guard mouseInAnchor else { return false }
                let eventType = NSApp.currentEvent?.type
                return (NSEvent.pressedMouseButtons != 0)
                    || eventType == .leftMouseDown
                    || eventType == .rightMouseDown
            }

            resignActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                let exempt = isClickInAnchor()
                self.handleResignDismissal(mouseInAnchor: exempt, mousePressed: exempt)
            }

            resignKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification,
                object: panel,
                queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                let exempt = isClickInAnchor()
                self.handleResignDismissal(mouseInAnchor: exempt, mousePressed: exempt)
            }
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
        if let observer = resignActiveObserver {
            NotificationCenter.default.removeObserver(observer)
            resignActiveObserver = nil
        }
        if let observer = resignKeyObserver {
            NotificationCenter.default.removeObserver(observer)
            resignKeyObserver = nil
        }
    }
}
