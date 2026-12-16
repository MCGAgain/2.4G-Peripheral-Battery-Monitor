import AppKit
import BatteryCore
import QuartzCore

private final class FlippedClipView: NSClipView {
    override var isFlipped: Bool { true }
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

    public var isShown: Bool {
        panel.isVisible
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
        contentViewController.onPageTransition = { [weak self] direction in
            self?.handlePageTransition(direction: direction)
        }
        contentViewController.onBackdropClick = { [weak self] in
            self?.close()
        }
    }

    deinit {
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
        anchorButton = button
        let frontmost = NSWorkspace.shared.frontmostApplication
        if frontmost?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousFrontmostApp = frontmost
        } else {
            previousFrontmostApp = nil
        }

        contentController.showDashboard(animated: false)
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

        AppleSpringMotion.animateControlCenterBloom(
            view: surfaceHost.animationRootView,
            pivot: anchorPivot,
            staggeredModules: contentController.dashboardBloomModules
        )
    }

    internal func showForTesting() {
        contentController.showDashboard(animated: false)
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
        AppleSpringMotion.clearBloomAnimations(
            on: surfaceHost.animationRootView,
            modules: contentController.dashboardBloomModules
        )
        contentController.setPopoverVisible(false)
        if panel.isVisible {
            panel.orderOut(nil)
        }
        let appToRestore = previousFrontmostApp
        previousFrontmostApp = nil
        if restoreFocus, let appToRestore, !appToRestore.isTerminated {
            appToRestore.activate(options: [])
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
        let shadowInset = contentController.transparentShadowInset

        let margin: CGFloat = 8
        let topGap: CGFloat = shadowInset > 0 ? 0 : 5
        let maxAvailableHeight = max(240, floor(buttonFrameInScreen.minY - screenFrame.minY + shadowInset - margin - topGap))
        let height = min(fittingHeight, maxAvailableHeight)

        // Position so the visible card edges align cleanly with the menu bar icon & screen margin,
        // letting the transparent shadow-breathing gutter bleed cleanly toward the edges.
        var originX = buttonFrameInScreen.midX - width / 2.0
        originX = min(originX, screenFrame.maxX - (width - shadowInset) - margin)
        originX = max(originX, screenFrame.minX - shadowInset + margin)

        let originY = max(screenFrame.minY - shadowInset + margin, buttonFrameInScreen.minY - height - topGap)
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
