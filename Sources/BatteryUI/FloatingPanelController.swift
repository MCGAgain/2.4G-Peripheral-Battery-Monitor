import AppKit
import QuartzCore

internal final class BorderedVibrancyView: NSVisualEffectView {
    static let cornerRadius: CGFloat = 16

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        maskImage = Self.makeRoundedMaskImage(cornerRadius: Self.cornerRadius)
        wantsLayer = true
        layer?.cornerRadius = Self.cornerRadius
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
/// Supports both Apple's native Liquid Glass (`NSGlassEffectView` on macOS 26+) and classic frosted
/// vibrancy (`NSVisualEffectView`), with smooth origin-aware entrance and zero idle GPU overhead.
public final class FloatingPanelController {
    internal let activatesOnOpenForEscHandling = true

    private let panel: NonActivatingPanel
    private let glassSurface: LiquidGlassSurfaceView
    private let scrollView: NSScrollView
    private let contentController: PopoverContentViewController
    private var anchorButton: NSStatusBarButton?
    private var previousFrontmostApp: NSRunningApplication?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?

    internal var vibrancyMaskImageForTesting: NSImage? {
        glassSurface.classicMaskImageForTesting
    }

    internal var isUsingNativeLiquidGlassForTesting: Bool {
        glassSurface.isUsingNativeLiquidGlassForTesting
    }

    public var isShown: Bool {
        panel.isVisible
    }

    public init(
        contentViewController: PopoverContentViewController,
        initialGlassIntensity: Double = 0.65
    ) {
        self.contentController = contentViewController

        let width = PopoverContentViewController.preferredWidth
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

        let rootContainer = NSView(frame: initialRect)
        rootContainer.wantsLayer = true
        rootContainer.layer?.backgroundColor = NSColor.clear.cgColor
        rootContainer.autoresizingMask = [.width, .height]

        let surface = LiquidGlassSurfaceView(
            frame: initialRect,
            initialIntensity: initialGlassIntensity,
            interactiveGlass: false
        )
        surface.autoresizingMask = [.width, .height]
        self.glassSurface = surface
        rootContainer.addSubview(surface)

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
        surface.contentContainer.addSubview(scroll)

        contentViewController.loadView()
        let contentView = contentViewController.view
        contentView.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = contentView

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: surface.contentContainer.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: surface.contentContainer.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: surface.contentContainer.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: surface.contentContainer.trailingAnchor),
            contentView.topAnchor.constraint(equalTo: clipView.topAnchor),
            contentView.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            contentView.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            contentView.widthAnchor.constraint(equalTo: scroll.widthAnchor),
        ])

        panel.contentView = rootContainer
        panel.onCancel = { [weak self] in
            self?.handleCancelOperation()
        }

        contentViewController.onPreferredSizeChanged = { [weak self] in
            self?.updateFrameIfVisible(animated: false)
        }
        contentViewController.onPageTransition = { [weak self] direction in
            self?.handlePageTransition(direction: direction)
        }
    }

    deinit {
        removeEventMonitors()
    }

    /// Updates Liquid Glass intensity live in O(1) without rebuilding any content views.
    public func setLiquidGlassIntensity(_ intensity: Double) {
        glassSurface.intensity = intensity
        contentController.setLiquidGlassIntensity(intensity)
        panel.invalidateShadow()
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
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion

        if reduceMotion {
            panel.setFrame(finalFrame, display: true)
            panel.alphaValue = 0.0
        } else {
            let startFrame = NSRect(
                x: finalFrame.origin.x,
                y: finalFrame.origin.y + 5,
                width: finalFrame.width,
                height: finalFrame.height
            )
            panel.setFrame(startFrame, display: true)
            panel.alphaValue = 0.0
        }

        scrollView.contentView.scroll(to: .zero)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        panel.invalidateShadow()

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        contentController.setPopoverVisible(true)
        installEventMonitors()

        // Emil Kowalski / Apple strong ease-out origin-aware entrance (180ms, zero overshoot)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduceMotion ? 0.10 : 0.18
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
            panel.animator().alphaValue = 1.0
            if !reduceMotion {
                panel.animator().setFrame(finalFrame, display: true)
            }
        }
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
        let deltaHeight = abs(targetFrame.height - panel.frame.height)

        guard animated, deltaHeight > 0.5 else {
            panel.setFrame(targetFrame, display: true)
            panel.invalidateShadow()
            return
        }

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let duration: TimeInterval = reduceMotion
            ? 0.11
            : min(0.26, max(0.19, Double(deltaHeight) / 600.0))

        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = duration
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.23, 1.0, 0.32, 1.0)
            ctx.allowsImplicitAnimation = true
            panel.animator().setFrame(targetFrame, display: true)
        }, completionHandler: { [weak self] in
            self?.panel.invalidateShadow()
        })
    }

    private func computeFrame(relativeTo button: NSStatusBarButton) -> NSRect {
        guard let buttonWindow = button.window else { return panel.frame }
        let buttonFrameInScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screenFrame = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame
            ?? NSScreen.screens.first?.visibleFrame
            ?? .zero

        let width = PopoverContentViewController.preferredWidth
        let fittingHeight = contentController.fittingHeight()

        let margin: CGFloat = 8
        let maxAvailableHeight = max(240, floor(buttonFrameInScreen.minY - screenFrame.minY - margin - 5))
        let height = min(fittingHeight, maxAvailableHeight)

        var originX = buttonFrameInScreen.midX - width / 2.0
        originX = min(originX, screenFrame.maxX - width - margin)
        originX = max(originX, screenFrame.minX + margin)

        let originY = max(screenFrame.minY + margin, buttonFrameInScreen.minY - height - 5)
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
