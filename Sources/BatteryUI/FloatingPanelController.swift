import AppKit

internal final class BorderedVibrancyView: NSVisualEffectView {
    static let cornerRadius: CGFloat = 12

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

/// Manages a native Stats-style borderless floating popover anchored cleanly beneath the menu bar item.
/// Global & local event monitors exist ONLY while the panel is visible (zero idle overhead).
public final class FloatingPanelController {
    internal let activatesOnOpenForEscHandling = true

    private let panel: NonActivatingPanel
    private let vibrancyView: BorderedVibrancyView
    private let scrollView: NSScrollView
    private let contentController: PopoverContentViewController
    private var anchorButton: NSStatusBarButton?
    private var previousFrontmostApp: NSRunningApplication?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?

    internal var vibrancyMaskImageForTesting: NSImage? {
        vibrancyView.maskImage
    }

    public var isShown: Bool {
        panel.isVisible
    }

    public init(contentViewController: PopoverContentViewController) {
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

        let vibrancy = BorderedVibrancyView(frame: initialRect)
        vibrancy.autoresizingMask = [.width, .height]
        self.vibrancyView = vibrancy
        rootContainer.addSubview(vibrancy)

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
        vibrancy.addSubview(scroll)

        contentViewController.loadView()
        let contentView = contentViewController.view
        contentView.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = contentView

        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: vibrancy.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: vibrancy.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: vibrancy.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: vibrancy.trailingAnchor),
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
            self?.updateFrameIfVisible()
        }
    }

    deinit {
        removeEventMonitors()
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

        contentController.showDashboard()
        positionPanel(relativeTo: button, resetScroll: true)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        contentController.setPopoverVisible(true)
        installEventMonitors()
    }

    internal func showForTesting() {
        contentController.showDashboard()
        panel.contentView?.layoutSubtreeIfNeeded()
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

    private func updateFrameIfVisible() {
        guard panel.isVisible, let button = anchorButton else { return }
        positionPanel(relativeTo: button, resetScroll: false)
    }

    private func positionPanel(relativeTo button: NSStatusBarButton, resetScroll: Bool) {
        guard let buttonWindow = button.window else { return }
        let buttonFrameInScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screenFrame = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame ?? NSScreen.screens.first?.visibleFrame ?? .zero

        let width = PopoverContentViewController.preferredWidth
        let fittingHeight = contentController.fittingHeight()

        let margin: CGFloat = 8
        let maxAvailableHeight = max(240, floor(buttonFrameInScreen.minY - screenFrame.minY - margin - 5))
        let height = min(fittingHeight, maxAvailableHeight)

        var originX = buttonFrameInScreen.midX - width / 2.0
        originX = min(originX, screenFrame.maxX - width - margin)
        originX = max(originX, screenFrame.minX + margin)

        let originY = max(screenFrame.minY + margin, buttonFrameInScreen.minY - height - 5)
        panel.setFrame(NSRect(x: round(originX), y: round(originY), width: width, height: height), display: true)
        if resetScroll {
            scrollView.contentView.scroll(to: .zero)
            scrollView.reflectScrolledClipView(scrollView.contentView)
        }
        panel.invalidateShadow()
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
