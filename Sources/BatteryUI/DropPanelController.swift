import AppKit
import BatteryCore
import QuartzCore

// MARK: - Panel Drag Envelope View

private final class DropPanelContainerView: NSView {
    var onDragEntered: (() -> Void)?
    var onDragExited: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        unregisterDraggedTypes()
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        onDragEntered?()
        return sender.draggingSourceOperationMask.contains(.generic) ? .generic : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSourceOperationMask.contains(.generic) ? .generic : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragExited?()
    }
}

// MARK: - Subtle Experimental Capsule Badge

private final class ExperimentalBadgeView: NSView {
    private let label = NSTextField(labelWithString: "实验")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 3.5
        layer?.masksToBounds = true

        label.font = .systemFont(ofSize: 8.5, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)

        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -1),
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
        ])
        updateColors()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.085).cgColor
        }
    }
}

// MARK: - Reusable Target Drop Card

private final class DropTargetCardView: NSView {
    enum LayoutStyle {
        /// Standard tall vertical tile used for native macOS Share Extensions (AirDrop, 小米, 鸿蒙, 荣耀).
        case verticalTile
        /// Sleek horizontal pill card used for experimental desktop suites (vivo, OPPO).
        case compactHorizontal
    }

    let targetID: ShareTargetID
    private let layoutStyle: LayoutStyle

    var onDragEntered: ((ShareTargetID) -> Void)?
    var onDragExited: ((ShareTargetID) -> Void)?
    var onDropFiles: ((ShareTargetID, [URL]) -> Bool)?
    var onClick: ((ShareTargetID) -> Void)?

    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")
    private let experimentalBadge = ExperimentalBadgeView()

    private var availability: ShareTargetAvailability = .ready
    private var isDragHighlighted: Bool = false
    private var isPointerHovered: Bool = false
    private var isPressed: Bool = false
    private var trackingArea: NSTrackingArea?

    init(targetID: ShareTargetID, layoutStyle: LayoutStyle) {
        self.targetID = targetID
        self.layoutStyle = layoutStyle
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1.0

        setupContent()
        registerForDraggedTypes([.fileURL])
        updateVisualStyle(animated: false)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        unregisterDraggedTypes()
    }

    func configure(
        icon: NSImage,
        availability: ShareTargetAvailability,
        detailSubtitle: String?,
        shortcutNumber: Int?
    ) {
        self.availability = availability
        iconView.image = icon
        titleLabel.stringValue = targetID.displayName
        experimentalBadge.isHidden = !targetID.isExperimental

        switch availability {
        case .ready:
            subtitleLabel.stringValue = detailSubtitle ?? targetID.subtitle
            alphaValue = 1.0
        case .extensionDisabled:
            subtitleLabel.stringValue = "未启用 · 点击开启"
            alphaValue = 0.58
        case .appNotRunning:
            subtitleLabel.stringValue = "未启动 · 点击打开"
            alphaValue = 0.62
        case .deviceNotConnected:
            subtitleLabel.stringValue = "未连设备 · 点击打开"
            alphaValue = 0.68
        case .notInstalled:
            subtitleLabel.stringValue = "未安装"
            alphaValue = 0.42
        }

        if targetID.isExperimental {
            if targetID == .oppoConnect {
                toolTip = "实验性功能：通过 O+互联本机接口发送给当前已连接手机（仅支持单/多文件，暂不支持文件夹）"
            } else {
                toolTip = "实验性功能：通过 vivo 办公套件本机接口发送给已连接/可连接手机"
            }
        } else {
            toolTip = nil
        }

        if let shortcutNumber, availability == .ready {
            badgeLabel.stringValue = "\(shortcutNumber)"
            badgeLabel.isHidden = false
        } else {
            badgeLabel.isHidden = true
        }

        updateVisualStyle(animated: false)
    }

    func resetHighlight() {
        isDragHighlighted = false
        isPointerHovered = false
        isPressed = false
        AppleSpringMotion.resetScaleImmediately(view: self)
        AppleSpringMotion.resetScaleImmediately(view: iconView)
        updateVisualStyle(animated: false)
    }

    private func setupContent() {
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true

        titleLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail

        subtitleLabel.font = .systemFont(ofSize: 9.5, weight: .regular)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail

        badgeLabel.translatesAutoresizingMaskIntoConstraints = false
        badgeLabel.font = .monospacedDigitSystemFont(ofSize: 9.0, weight: .medium)
        badgeLabel.textColor = .tertiaryLabelColor
        badgeLabel.alignment = .center
        badgeLabel.isHidden = true

        switch layoutStyle {
        case .verticalTile:
            titleLabel.alignment = .center
            subtitleLabel.alignment = .center

            let stack = NSStackView(views: [iconView, titleLabel, subtitleLabel])
            stack.orientation = .vertical
            stack.alignment = .centerX
            stack.spacing = 3
            stack.setCustomSpacing(5, after: iconView)
            stack.translatesAutoresizingMaskIntoConstraints = false

            addSubview(stack)
            addSubview(badgeLabel)

            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 86),
                iconView.widthAnchor.constraint(equalToConstant: 32),
                iconView.heightAnchor.constraint(equalToConstant: 32),
                stack.centerYAnchor.constraint(equalTo: centerYAnchor),
                stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 5),
                stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -5),
                badgeLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
                badgeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            ])

        case .compactHorizontal:
            titleLabel.alignment = .left
            subtitleLabel.alignment = .left

            let titleRow = NSStackView(views: [titleLabel, experimentalBadge])
            titleRow.orientation = .horizontal
            titleRow.alignment = .centerY
            titleRow.spacing = 4
            titleRow.translatesAutoresizingMaskIntoConstraints = false
            titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            experimentalBadge.setContentCompressionResistancePriority(.required, for: .horizontal)
            experimentalBadge.setContentHuggingPriority(.required, for: .horizontal)

            let textStack = NSStackView(views: [titleRow, subtitleLabel])
            textStack.orientation = .vertical
            textStack.alignment = .leading
            textStack.spacing = 2
            textStack.translatesAutoresizingMaskIntoConstraints = false

            let row = NSStackView(views: [iconView, textStack])
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false

            addSubview(row)
            addSubview(badgeLabel)

            NSLayoutConstraint.activate([
                heightAnchor.constraint(equalToConstant: 56),
                iconView.widthAnchor.constraint(equalToConstant: 28),
                iconView.heightAnchor.constraint(equalToConstant: 28),
                row.centerYAnchor.constraint(equalTo: centerYAnchor),
                row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
                row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
                badgeLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),
                badgeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -7),
            ])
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

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateVisualStyle(animated: false)
    }

    private func updateVisualStyle(animated: Bool) {
        let active = isDragHighlighted || (isPointerHovered && availability != .notInstalled)
        let emphasized = isDragHighlighted && availability == .ready

        effectiveAppearance.performAsCurrentDrawingAppearance {
            if emphasized {
                layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
                layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.78).cgColor
                layer?.borderWidth = 1.5
            } else if active {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.095).cgColor
                layer?.borderColor = NSColor.separatorColor.cgColor
                layer?.borderWidth = 0.75
            } else {
                layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.055).cgColor
                layer?.borderColor = NSColor.clear.cgColor
                layer?.borderWidth = 1.0
            }
        }

        let targetIconScale: CGFloat = isPressed ? 0.94 : (emphasized ? 1.09 : (active ? 1.03 : 1.0))
        if animated {
            if isPressed {
                AppleSpringMotion.animateSquish(view: self, scale: 0.94)
                AppleSpringMotion.animateSquish(view: iconView, scale: targetIconScale)
            } else if emphasized {
                AppleSpringMotion.animateRebound(view: self, toScale: 1.035, mass: 0.72, stiffness: 460, damping: 24.5, initialVelocity: 1.4)
                AppleSpringMotion.animateRebound(view: iconView, toScale: targetIconScale, mass: 0.72, stiffness: 460, damping: 24.5, initialVelocity: 1.4)
            } else {
                AppleSpringMotion.animateRebound(view: self, toScale: 1.0, mass: 0.72, stiffness: 460, damping: 24.5, initialVelocity: 1.2)
                AppleSpringMotion.animateRebound(view: iconView, toScale: targetIconScale, mass: 0.76, stiffness: 420, damping: 24.5, initialVelocity: 0.5)
            }
        } else {
            AppleSpringMotion.resetScaleImmediately(view: self)
            AppleSpringMotion.resetScaleImmediately(view: iconView)
        }
    }

    // MARK: - Pointer & Click Interaction

    override func mouseEntered(with event: NSEvent) {
        isPointerHovered = true
        updateVisualStyle(animated: true)
    }

    override func mouseExited(with event: NSEvent) {
        isPointerHovered = false
        isPressed = false
        updateVisualStyle(animated: true)
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateVisualStyle(animated: true)
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        isPressed = false
        updateVisualStyle(animated: true)
        guard inside else { return }
        onClick?(targetID)
    }

    // MARK: - Drag Destination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        isDragHighlighted = true
        updateVisualStyle(animated: true)
        if availability == .ready {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
        onDragEntered?(targetID)
        return sender.draggingSourceOperationMask.contains(.generic) ? .generic : .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSourceOperationMask.contains(.generic) ? .generic : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isDragHighlighted = false
        updateVisualStyle(animated: true)
        onDragExited?(targetID)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        !StatusItemMorphView.extractFileURLs(from: sender.draggingPasteboard).isEmpty
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isDragHighlighted = false
        updateVisualStyle(animated: false)
        let urls = StatusItemMorphView.extractFileURLs(from: sender.draggingPasteboard)
        guard !urls.isEmpty else { return false }
        return onDropFiles?(targetID, urls) ?? false
    }
}

// MARK: - Unified Drop Panel Controller

/// Manages the Stats-style frosted-glass Quick Drop panel shared by both menu-bar drag-and-drop
/// and the Dashboard bottom file picker.
///
/// Groups native macOS Share Extensions (AirDrop, 小米, 鸿蒙, 荣耀) in the primary row, with
/// experimental local-IPC suites (vivo, OPPO) cleanly separated underneath when installed/enabled.
///
/// Memory & zero-copy invariants:
/// - Reuses a single fixed set of `DropTargetCardView`s across sessions (no per-drag view churn).
/// - Clears `pendingFileURLs` synchronously on dispatch, cancel, close, and `deinit`.
/// - Global/local event monitors, leave-grace `DispatchWorkItem`, and hover-drag watchdog timer
///   exist strictly while a session is active and tear down unconditionally on close and `deinit`.
public final class DropPanelController {
    private let store: BatteryStore
    private let dispatcher: ShareServiceDispatching

    public var onWillOpen: (() -> Void)?
    public var onSessionStateChanged: ((QuickDropSessionState, StatusItemMorphView.ExitStyle?) -> Void)?

    private let panel: NonActivatingPanel
    private let surfaceHost: PanelSurfaceHost
    private let dropGlassModule: AdaptiveGlassModuleView
    private var moduleTopConstraint: NSLayoutConstraint?
    private var moduleBottomConstraint: NSLayoutConstraint?
    private var moduleLeadingConstraint: NSLayoutConstraint?
    private var moduleTrailingConstraint: NSLayoutConstraint?
    private let containerView: DropPanelContainerView
    private let headerIcon = NSImageView()
    private let headerTitleLabel = NSTextField(labelWithString: "拖放至目标发送")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let nativeCardsStack = NSStackView()
    private let experimentalSectionHeader = NSStackView()
    private let experimentalCardsStack = NSStackView()
    private let hintLabel = NSTextField(labelWithString: "")

    private var cardsByTarget: [ShareTargetID: DropTargetCardView] = [:]
    private var visibleNativeTargetIDs: [ShareTargetID] = []
    private var visibleExperimentalTargetIDs: [ShareTargetID] = []
    private var visibleTargetIDs: [ShareTargetID] = []
    private var pendingFileURLs: [URL] = []
    private var state: QuickDropSessionState = .idle

    private weak var anchorButton: NSStatusBarButton?
    private var previousFrontmostApp: NSRunningApplication?
    private var isDraggingInsidePanel: Bool = false

    private var graceDismissWorkItem: DispatchWorkItem?
    private var hoverWatchdogTimer: Timer?
    private var globalClickMonitor: Any?
    private var localKeyMonitor: Any?
    private var resignActiveObserver: NSObjectProtocol?
    private var lastAnchorPivot: CGPoint?
    private var isClosing: Bool = false
    private var animationGeneration: UInt64 = 0

    private let isDragButtonHeld: () -> Bool

    public var isShown: Bool {
        panel.isVisible && !isClosing
    }

    // MARK: - Testing Hooks

    internal var stateForTesting: QuickDropSessionState { state }
    internal var pendingFileURLsForTesting: [URL] { pendingFileURLs }
    internal var visibleTargetIDsForTesting: [ShareTargetID] { visibleTargetIDs }
    internal var visibleNativeTargetIDsForTesting: [ShareTargetID] { visibleNativeTargetIDs }
    internal var visibleExperimentalTargetIDsForTesting: [ShareTargetID] { visibleExperimentalTargetIDs }
    internal var isExperimentalSectionVisibleForTesting: Bool { !experimentalCardsStack.isHidden }
    internal var panelSizeForTesting: NSSize {
        let inset = dropShadowGutter
        let topInset: CGFloat = inset > 0 ? 8 : 0
        return NSSize(
            width: panel.frame.size.width - inset * 2,
            height: panel.frame.size.height - inset - topInset
        )
    }

    private var dropShadowGutter: CGFloat {
        (surfaceHost.isUsingNativeLiquidGlassForTesting) ? 24 : 0
    }
    internal var vibrancyMaskImageForTesting: NSImage? { surfaceHost.classicMaskImageForTesting }
    internal var isUsingNativeLiquidGlassForTesting: Bool { surfaceHost.isUsingNativeLiquidGlassForTesting }
    internal var panelContentViewIsSurfaceForTesting: Bool { surfaceHost.panelContentViewIsSurfaceForTesting }

    internal func handlePanelDragEnteredForTesting() {
        handlePanelDragEntered()
    }

    internal func handleShortcutKeyForTesting(_ char: String) -> Bool {
        handleShortcutCharacter(char)
    }

    @discardableResult
    internal func handleGlobalClickForTesting(at screenPoint: NSPoint, anchorFrame: NSRect?) -> Bool {
        guard panel.isVisible, !isClosing else { return false }
        if let anchorFrame, anchorFrame.contains(screenPoint) {
            return false
        }
        cancelSession(restoreFocus: false)
        return true
    }

    internal func handleResignActiveForTesting(mouseInAnchor: Bool, mousePressed: Bool) {
        handleResignActiveDismissal(mouseInAnchor: mouseInAnchor, mousePressed: mousePressed)
    }

    public init(
        store: BatteryStore,
        dispatcher: ShareServiceDispatching = SystemFileShareDispatcher(),
        isDragButtonHeld: @escaping () -> Bool = { NSEvent.pressedMouseButtons != 0 }
    ) {
        self.store = store
        self.dispatcher = dispatcher
        self.isDragButtonHeld = isDragButtonHeld

        let initialRect = NSRect(x: 0, y: 0, width: 312, height: 152)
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

        let surface = PanelSurfaceHost(
            panel: panel,
            initialSize: initialRect.size,
            initialMode: store.appearanceMode,
            initialTransparency: store.liquidGlassTransparency
        )
        self.surfaceHost = surface

        let module = AdaptiveGlassModuleView(
            cornerRadius: 22,
            classicCornerRadius: 20,
            classicShowsCardChrome: false,
            interactiveGlass: false,
            opticsTier: .card,
            initialMode: store.appearanceMode,
            initialTransparency: store.liquidGlassTransparency
        )
        self.dropGlassModule = module
        surface.contentContainer.addSubview(module)
        let topC = module.topAnchor.constraint(equalTo: surface.contentContainer.topAnchor)
        let bottomC = module.bottomAnchor.constraint(equalTo: surface.contentContainer.bottomAnchor)
        let leadingC = module.leadingAnchor.constraint(equalTo: surface.contentContainer.leadingAnchor)
        let trailingC = module.trailingAnchor.constraint(equalTo: surface.contentContainer.trailingAnchor)
        moduleTopConstraint = topC
        moduleBottomConstraint = bottomC
        moduleLeadingConstraint = leadingC
        moduleTrailingConstraint = trailingC
        NSLayoutConstraint.activate([topC, bottomC, leadingC, trailingC])

        let dragEnvelope = DropPanelContainerView(frame: initialRect)
        dragEnvelope.translatesAutoresizingMaskIntoConstraints = false
        dragEnvelope.wantsLayer = true
        dragEnvelope.layer?.backgroundColor = NSColor.clear.cgColor
        self.containerView = dragEnvelope
        module.bodyContainer.addSubview(dragEnvelope)
        NSLayoutConstraint.activate([
            dragEnvelope.topAnchor.constraint(equalTo: module.bodyContainer.topAnchor),
            dragEnvelope.bottomAnchor.constraint(equalTo: module.bodyContainer.bottomAnchor),
            dragEnvelope.leadingAnchor.constraint(equalTo: module.bodyContainer.leadingAnchor),
            dragEnvelope.trailingAnchor.constraint(equalTo: module.bodyContainer.trailingAnchor),
        ])

        updateDropModuleShadowInsets()
        buildUI()
        wireCallbacks()
    }

    /// Updates surface mode and Liquid Glass transparency live in O(1) to stay unified with the main panel.
    public func setAppearance(mode: AppearanceMode, transparency: Double) {
        surfaceHost.update(mode: mode, transparency: transparency)
        dropGlassModule.setAppearance(mode: mode, transparency: transparency)
        updateDropModuleShadowInsets()
    }

    private func updateDropModuleShadowInsets() {
        let gutter = dropShadowGutter
        moduleLeadingConstraint?.constant = gutter
        moduleTrailingConstraint?.constant = -gutter
        moduleTopConstraint?.constant = gutter > 0 ? 8 : 0
        moduleBottomConstraint?.constant = -gutter
    }

    deinit {
        animationGeneration &+= 1
        AppleSpringMotion.clearBloomAnimations(on: surfaceHost.animationRootView)
        teardownActiveResources()
        pendingFileURLs.removeAll()
        panel.onCancel = nil
        surfaceHost.onBackdropClick = nil
        surfaceHost.onDisplayOptionsChanged = nil
        containerView.onDragEntered = nil
        containerView.onDragExited = nil
        for card in cardsByTarget.values {
            card.onDragEntered = nil
            card.onDragExited = nil
            card.onDropFiles = nil
            card.onClick = nil
        }
    }

    // MARK: - Public Unified Session API

    /// Begins a live hover-drag session when files are dragged over the menu bar item.
    @discardableResult
    public func beginHoverDrag(urls: [URL], relativeTo button: NSStatusBarButton?) -> Bool {
        guard store.quickDropEnabled else { return false }
        let valid = QuickDropFileValidator.sanitizeFileURLs(urls)
        guard !valid.isEmpty else { return false }

        cancelGraceDismiss()
        pendingFileURLs = valid
        anchorButton = button

        guard refreshVisibleTargets(showShortcutNumbers: false) else {
            pendingFileURLs.removeAll()
            return false
        }

        state = .hoveringDrag
        updateHeaderAndHint(for: valid, mode: .hoveringDrag)
        presentPanel(relativeTo: button, activateForKeys: false)
        onSessionStateChanged?(.hoveringDrag, nil)

        // Arm drag-abort watchdog ONLY if a mouse button is physically held during real drags
        // (guarantees panel closes if the user drags away to the desktop and releases outside).
        if isDragButtonHeld() {
            startHoverWatchdog()
        }
        return true
    }

    public func handleStatusItemDragExited() {
        guard state == .hoveringDrag else { return }
        scheduleGraceDismiss()
    }

    /// Invoked when the user releases dragged files directly on the menu bar icon itself.
    @discardableResult
    public func handleStatusItemDrop(urls: [URL], relativeTo button: NSStatusBarButton?) -> Bool {
        presentWaitingSession(with: urls, relativeTo: button)
    }

    /// Unified waiting-selection session used by BOTH menu-bar drop AND Dashboard file picker.
    /// Keeps the menu bar in paperplane waiting animation and opens the frosted drop panel.
    @discardableResult
    public func presentWaitingSession(with urls: [URL], relativeTo button: NSStatusBarButton?) -> Bool {
        guard store.quickDropEnabled else { return false }
        let valid = QuickDropFileValidator.sanitizeFileURLs(urls)
        guard !valid.isEmpty else { return false }

        cancelGraceDismiss()
        stopHoverWatchdog()
        isDraggingInsidePanel = false
        pendingFileURLs = valid
        anchorButton = button

        guard refreshVisibleTargets(showShortcutNumbers: true) else {
            pendingFileURLs.removeAll()
            return false
        }

        state = .awaitingSelection
        updateHeaderAndHint(for: valid, mode: .awaitingSelection)
        presentPanel(relativeTo: button, activateForKeys: true)
        onSessionStateChanged?(.awaitingSelection, nil)
        return true
    }

    /// Dispatches currently held `pendingFileURLs` to the selected target (click or shortcut 1–6).
    @discardableResult
    public func selectTarget(_ target: ShareTargetID) -> Bool {
        let urls = pendingFileURLs
        return dispatch(target: target, urls: urls)
    }

    /// Dispatches files dropped directly onto a specific target card (single-gesture fast path).
    @discardableResult
    public func handleCardDrop(target: ShareTargetID, urls: [URL]) -> Bool {
        let valid = QuickDropFileValidator.sanitizeFileURLs(urls)
        let effectiveURLs = valid.isEmpty ? pendingFileURLs : valid
        return dispatch(target: target, urls: effectiveURLs)
    }

    public func cancelSession() {
        cancelSession(restoreFocus: state == .awaitingSelection)
    }

    private func cancelSession(restoreFocus: Bool) {
        let wasActive = (state != .idle || isShown)
        closeInternal(restoreFocus: restoreFocus)
        if wasActive {
            onSessionStateChanged?(.idle, .cancel)
        }
    }

    public func close() {
        closeInternal(restoreFocus: false)
    }

    // MARK: - Dispatch Core (Zero-Copy)

    private func dispatch(target: ShareTargetID, urls: [URL]) -> Bool {
        let valid = QuickDropFileValidator.sanitizeFileURLs(urls)
        let availability = dispatcher.availability(for: target)

        // Synchronously clear all held URLs & tear down panel/monitors before handing off to OS.
        let anchorWindow = anchorButton?.window
        closeInternal(restoreFocus: false)

        switch availability {
        case .ready:
            guard !valid.isEmpty else {
                onSessionStateChanged?(.idle, .cancel)
                return false
            }
            let launched = dispatcher.perform(target: target, with: valid, sourceWindow: anchorWindow)
            onSessionStateChanged?(.idle, launched ? .takeoff : .cancel)
            return launched

        case .extensionDisabled:
            dispatcher.openSharingExtensionSettings()
            onSessionStateChanged?(.idle, .cancel)
            return false

        case .appNotRunning:
            dispatcher.openHostApplication(for: target)
            dispatcher.onUserFeedback?(
                "已打开 \(target.displayName)",
                "请等待应用启动并连接手机后重试。"
            )
            onSessionStateChanged?(.idle, .cancel)
            return false

        case .deviceNotConnected:
            dispatcher.openHostApplication(for: target)
            dispatcher.onUserFeedback?(
                "请先连接 \(target.displayName) 设备",
                "已为您打开应用，连接手机后即可直接拖放发送。"
            )
            onSessionStateChanged?(.idle, .cancel)
            return false

        case .notInstalled:
            onSessionStateChanged?(.idle, .cancel)
            return false
        }
    }

    // MARK: - UI Construction (Static, Reusable Views)

    private func buildUI() {
        let rootStack = NSStackView()
        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 8
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        containerView.addSubview(rootStack)

        NSLayoutConstraint.activate([
            rootStack.topAnchor.constraint(equalTo: containerView.topAnchor, constant: 12),
            rootStack.bottomAnchor.constraint(equalTo: containerView.bottomAnchor, constant: -10),
            rootStack.leadingAnchor.constraint(equalTo: containerView.leadingAnchor, constant: 12),
            rootStack.trailingAnchor.constraint(equalTo: containerView.trailingAnchor, constant: -12),
        ])

        // Header Row
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        let planeConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        let planeImg = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(planeConfig)
        planeImg?.isTemplate = true
        headerIcon.image = planeImg
        headerIcon.contentTintColor = .secondaryLabelColor
        headerIcon.translatesAutoresizingMaskIntoConstraints = false

        headerTitleLabel.font = .systemFont(ofSize: 11.5, weight: .semibold)
        headerTitleLabel.textColor = .labelColor
        headerTitleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        summaryLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingMiddle
        summaryLabel.alignment = .right
        summaryLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        headerRow.addArrangedSubview(headerIcon)
        headerRow.addArrangedSubview(headerTitleLabel)
        headerRow.addArrangedSubview(spacer)
        headerRow.addArrangedSubview(summaryLabel)

        // Primary Row: Native macOS Share Extensions (AirDrop, 小米, 鸿蒙, 荣耀)
        nativeCardsStack.orientation = .horizontal
        nativeCardsStack.distribution = .fillEqually
        nativeCardsStack.spacing = 7
        nativeCardsStack.translatesAutoresizingMaskIntoConstraints = false

        for targetID in ShareTargetID.nativeTargets {
            let card = DropTargetCardView(targetID: targetID, layoutStyle: .verticalTile)
            cardsByTarget[targetID] = card
            nativeCardsStack.addArrangedSubview(card)
        }

        // Subtle Divider Header for Experimental Local-IPC Targets
        experimentalSectionHeader.orientation = .horizontal
        experimentalSectionHeader.alignment = .centerY
        experimentalSectionHeader.spacing = 6
        experimentalSectionHeader.translatesAutoresizingMaskIntoConstraints = false

        let expLabel = NSTextField(labelWithString: "实验性")
        expLabel.font = .systemFont(ofSize: 9.5, weight: .medium)
        expLabel.textColor = .tertiaryLabelColor
        expLabel.setContentHuggingPriority(.required, for: .horizontal)
        expLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let line = NSBox()
        line.boxType = .separator
        line.translatesAutoresizingMaskIntoConstraints = false
        line.setContentHuggingPriority(.defaultLow, for: .horizontal)

        experimentalSectionHeader.addArrangedSubview(expLabel)
        experimentalSectionHeader.addArrangedSubview(line)

        // Secondary Row: Experimental Desktop Suites (vivo, OPPO)
        experimentalCardsStack.orientation = .horizontal
        experimentalCardsStack.distribution = .fillEqually
        experimentalCardsStack.spacing = 7
        experimentalCardsStack.translatesAutoresizingMaskIntoConstraints = false

        for targetID in ShareTargetID.experimentalTargets {
            let card = DropTargetCardView(targetID: targetID, layoutStyle: .compactHorizontal)
            cardsByTarget[targetID] = card
            experimentalCardsStack.addArrangedSubview(card)
        }

        // Subtle Footer Hint
        hintLabel.font = .systemFont(ofSize: 10, weight: .regular)
        hintLabel.textColor = .tertiaryLabelColor
        hintLabel.alignment = .center
        hintLabel.translatesAutoresizingMaskIntoConstraints = false

        rootStack.addArrangedSubview(headerRow)
        rootStack.addArrangedSubview(nativeCardsStack)
        rootStack.addArrangedSubview(experimentalSectionHeader)
        rootStack.addArrangedSubview(experimentalCardsStack)
        rootStack.addArrangedSubview(hintLabel)

        rootStack.setCustomSpacing(6, after: experimentalSectionHeader)

        NSLayoutConstraint.activate([
            headerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            nativeCardsStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            experimentalSectionHeader.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            experimentalCardsStack.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            hintLabel.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
        ])
    }

    private func wireCallbacks() {
        panel.onCancel = { [weak self] in
            self?.cancelSession()
        }

        surfaceHost.onBackdropClick = { [weak self] in
            guard let self, self.state == .awaitingSelection else { return }
            self.cancelSession(restoreFocus: false)
        }

        surfaceHost.onDisplayOptionsChanged = { [weak self] in
            guard let self else { return }
            self.dropGlassModule.setAppearance(
                mode: self.surfaceHost.mode,
                transparency: self.surfaceHost.transparency,
                force: true
            )
            self.updateDropModuleShadowInsets()
        }

        containerView.onDragEntered = { [weak self] in
            self?.handlePanelDragEntered()
        }

        containerView.onDragExited = { [weak self] in
            self?.handlePanelDragExited()
        }

        for card in cardsByTarget.values {
            card.onDragEntered = { [weak self] _ in
                self?.handlePanelDragEntered()
            }
            card.onDragExited = { [weak self] _ in
                self?.handlePanelDragExited()
            }
            card.onDropFiles = { [weak self] target, urls in
                self?.handleCardDrop(target: target, urls: urls) ?? false
            }
            card.onClick = { [weak self] target in
                _ = self?.selectTarget(target)
            }
        }
    }

    // MARK: - Target Configuration & Presentation

    @discardableResult
    private func refreshVisibleTargets(showShortcutNumbers: Bool) -> Bool {
        var visibleNative: [ShareTargetID] = []
        var visibleExperimental: [ShareTargetID] = []
        var availCache: [ShareTargetID: ShareTargetAvailability] = [:]

        for targetID in ShareTargetID.allCases {
            guard store.isShareTargetEnabled(targetID) else {
                cardsByTarget[targetID]?.isHidden = true
                continue
            }
            let avail = dispatcher.availability(for: targetID)
            guard avail != .notInstalled else {
                cardsByTarget[targetID]?.isHidden = true
                continue
            }
            availCache[targetID] = avail
            if targetID.isExperimental {
                visibleExperimental.append(targetID)
            } else {
                visibleNative.append(targetID)
            }
        }

        visibleNativeTargetIDs = visibleNative
        visibleExperimentalTargetIDs = visibleExperimental
        visibleTargetIDs = visibleNative + visibleExperimental
        guard !visibleTargetIDs.isEmpty else { return false }

        nativeCardsStack.isHidden = visibleNative.isEmpty
        experimentalSectionHeader.isHidden = visibleExperimental.isEmpty
        experimentalCardsStack.isHidden = visibleExperimental.isEmpty

        for (index, targetID) in visibleTargetIDs.enumerated() {
            guard let card = cardsByTarget[targetID] else { continue }
            let avail = availCache[targetID] ?? .notInstalled
            let icon = dispatcher.cachedIcon(for: targetID)
            let detail = (avail == .ready) ? dispatcher.detailSubtitle(for: targetID) : nil
            card.configure(
                icon: icon,
                availability: avail,
                detailSubtitle: detail,
                shortcutNumber: showShortcutNumbers ? (index + 1) : nil
            )
            card.resetHighlight()
            card.isHidden = false
        }
        return true
    }

    private func updateHeaderAndHint(for urls: [URL], mode: QuickDropSessionState) {
        summaryLabel.stringValue = QuickDropFileValidator.summaryTitle(for: urls)
        switch mode {
        case .hoveringDrag:
            headerTitleLabel.stringValue = "拖放至目标发送"
            hintLabel.stringValue = "移至下方目标松手即可发送"
        case .awaitingSelection:
            headerTitleLabel.stringValue = "选择发送目标"
            let shortcutHint = visibleTargetIDs.count > 1 ? "1–\(visibleTargetIDs.count)" : "1"
            hintLabel.stringValue = "点击或按 \(shortcutHint) 发送 · Esc 取消"
        case .idle, .takingOff:
            break
        }
    }

    private func panelSize() -> NSSize {
        let nativeCount = visibleNativeTargetIDs.count
        let expCount = visibleExperimentalTargetIDs.count

        let nativeWidth: CGFloat
        switch nativeCount {
        case 0: nativeWidth = 0
        case 1: nativeWidth = 156
        case 2: nativeWidth = 234
        case 3: nativeWidth = 312
        default: nativeWidth = 352
        }

        let expWidth: CGFloat
        switch expCount {
        case 0: expWidth = 0
        case 1: expWidth = 200
        default: expWidth = 340
        }

        let width = max(156, max(nativeWidth, expWidth))
        let height: CGFloat
        if nativeCount > 0 && expCount > 0 {
            height = 240
        } else if expCount > 0 {
            height = 144
        } else {
            height = 152
        }
        return NSSize(width: width, height: height)
    }

    private func presentPanel(relativeTo button: NSStatusBarButton?, activateForKeys: Bool) {
        animationGeneration &+= 1
        let wasVisible = panel.isVisible && !isClosing
        let wasClosing = isClosing
        isClosing = false
        if !wasVisible {
            onWillOpen?()
        }
        if !wasVisible && !wasClosing {
            let frontmost = NSWorkspace.shared.frontmostApplication
            if frontmost?.processIdentifier != ProcessInfo.processInfo.processIdentifier {
                previousFrontmostApp = frontmost
            } else {
                previousFrontmostApp = nil
            }
        }

        updateDropModuleShadowInsets()
        let contentSize = panelSize()
        let gutter = dropShadowGutter
        let topGutter: CGFloat = gutter > 0 ? 8 : 0
        let width = contentSize.width + gutter * 2
        let height = contentSize.height + gutter + topGutter
        let size = NSSize(width: width, height: height)
        var targetFrame: NSRect?
        let reduceMotion = AppleSpringMotion.reduceMotion
        let isGlass = surfaceHost.isUsingNativeLiquidGlassForTesting

        if let button, let buttonWindow = button.window {
            let buttonFrameInScreen = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            let screenFrame = (buttonWindow.screen ?? NSScreen.main)?.visibleFrame
                ?? NSScreen.screens.first?.visibleFrame
                ?? .zero
            let margin: CGFloat = 8
            var originX = buttonFrameInScreen.midX - width / 2.0
            originX = min(originX, screenFrame.maxX - (width - gutter) - margin)
            originX = max(originX, screenFrame.minX - gutter + margin)
            let topGap: CGFloat = gutter > 0 ? 0 : 6
            let originY = max(screenFrame.minY - gutter + margin, buttonFrameInScreen.minY - height - topGap)
            let finalFrame = NSRect(x: round(originX), y: round(originY), width: width, height: height)
            targetFrame = finalFrame

            let rawLocalX = buttonFrameInScreen.midX - finalFrame.minX
            let clampedX = min(max(24.0, finalFrame.width - 24.0), max(24.0, rawLocalX))
            lastAnchorPivot = CGPoint(x: clampedX, y: finalFrame.height)

            if isGlass || wasVisible || reduceMotion {
                panel.setFrame(finalFrame, display: true)
            } else if wasClosing && panel.frame.size == finalFrame.size {
                // Keep live mid-retract Y so Classic Frosted glides back smoothly
            } else {
                panel.setFrame(finalFrame.offsetBy(dx: 0, dy: 10), display: true)
            }
        } else {
            lastAnchorPivot = CGPoint(x: size.width / 2.0, y: size.height)
            panel.setContentSize(size)
        }

        if !isGlass {
            AppleSpringMotion.clearBloomAnimations(on: surfaceHost.animationRootView)
        }

        panel.contentView?.layoutSubtreeIfNeeded()
        panel.invalidateShadow()

        if button == nil {
            panel.alphaValue = 1.0
        } else if !wasVisible && !wasClosing {
            panel.alphaValue = 0.0
        }

        if activateForKeys {
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKeyAndOrderFront(nil)
        } else {
            panel.orderFrontRegardless()
        }

        if !wasVisible, button != nil {
            if isGlass {
                let pivot = lastAnchorPivot ?? CGPoint(x: panel.frame.width / 2.0, y: panel.frame.height)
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
                    if !reduceMotion, let finalFrame = targetFrame {
                        panel.animator().setFrame(finalFrame, display: true)
                    }
                }, completionHandler: { [weak self] in
                    self?.panel.invalidateShadow()
                })
            }
        }

        installEventMonitors()
    }

    private func closeInternal(restoreFocus: Bool) {
        teardownActiveResources()
        pendingFileURLs.removeAll()
        state = .idle
        isDraggingInsidePanel = false

        for card in cardsByTarget.values {
            card.resetHighlight()
        }

        let appToRestore = previousFrontmostApp
        previousFrontmostApp = nil

        guard panel.isVisible, !isClosing else {
            if restoreFocus, let appToRestore, !appToRestore.isTerminated {
                appToRestore.activate(options: [])
            }
            return
        }

        // Animate smoothly back into the menu bar anchor when opened from a real status bar button
        guard anchorButton != nil else {
            AppleSpringMotion.clearBloomAnimations(on: surfaceHost.animationRootView)
            panel.orderOut(nil)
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
            self.panel.orderOut(nil)
            AppleSpringMotion.clearBloomAnimations(on: self.surfaceHost.animationRootView)
            self.panel.alphaValue = 1.0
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

    // MARK: - Drag Grace Handoff & Watchdog

    private func handlePanelDragEntered() {
        isDraggingInsidePanel = true
        cancelGraceDismiss()
    }

    private func handlePanelDragExited() {
        isDraggingInsidePanel = false
        guard state == .hoveringDrag else { return }
        scheduleGraceDismiss()
    }

    private func scheduleGraceDismiss() {
        cancelGraceDismiss()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.state == .hoveringDrag, !self.isDraggingInsidePanel else { return }
            let mouse = NSEvent.mouseLocation
            if self.panel.frame.contains(mouse) {
                return
            }
            if let button = self.anchorButton, let buttonWindow = button.window {
                let anchorFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
                if anchorFrame.contains(mouse) {
                    return
                }
            }
            self.cancelSession()
        }
        graceDismissWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    private func cancelGraceDismiss() {
        graceDismissWorkItem?.cancel()
        graceDismissWorkItem = nil
    }

    private func startHoverWatchdog() {
        stopHoverWatchdog()
        hoverWatchdogTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] timer in
            guard let self, self.state == .hoveringDrag else {
                timer.invalidate()
                self?.hoverWatchdogTimer = nil
                return
            }
            if !self.isDragButtonHeld() {
                // Mouse button was released outside our drop zones -> clean dismissal
                self.cancelSession()
            }
        }
    }

    private func stopHoverWatchdog() {
        hoverWatchdogTimer?.invalidate()
        hoverWatchdogTimer = nil
    }

    // MARK: - Event Monitors (Active ONLY while visible)

    private func handleResignActiveDismissal(mouseInAnchor: Bool, mousePressed: Bool) {
        // NEVER auto-dismiss during `.hoveringDrag` (Finder/source app stays active during drag!)
        guard panel.isVisible, !isClosing, state == .awaitingSelection else { return }
        if mouseInAnchor && mousePressed {
            return
        }
        cancelSession(restoreFocus: false)
    }

    private func installEventMonitors() {
        removeEventMonitors()

        // Global monitor ONLY fires for clicks delivered to OTHER apps — including clicks through
        // alpha == 0 transparent shadow gutters. Exempt ONLY anchorButton!
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            guard let self, self.panel.isVisible, !self.isClosing else { return }
            let mouseLocation = NSEvent.mouseLocation
            if let button = self.anchorButton, let buttonWindow = button.window {
                let anchorFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
                if anchorFrame.contains(mouseLocation) {
                    return
                }
            }
            self.cancelSession(restoreFocus: false)
        }

        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.panel.isVisible else { return event }
            if event.keyCode == 53 { // Escape
                self.cancelSession()
                return nil
            }
            if self.state == .awaitingSelection,
               let chars = event.charactersIgnoringModifiers,
               self.handleShortcutCharacter(chars) {
                return nil
            }
            return event
        }

        // Only observe didResignActive in `.awaitingSelection` with an interactive anchor (skips didResignKey
        // so NSOpenPanel / Finder post-drop key bounces never prematurely close the target chooser).
        // Uses `queue: nil` so Tap-to-Click mouseDown on anchorButton is detected synchronously!
        if anchorButton != nil && state == .awaitingSelection {
            resignActiveObserver = NotificationCenter.default.addObserver(
                forName: NSApplication.didResignActiveNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                guard let self else { return }
                var mouseInAnchor = false
                if let button = self.anchorButton, let buttonWindow = button.window {
                    let anchorFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
                    mouseInAnchor = anchorFrame.contains(NSEvent.mouseLocation)
                }
                let eventType = NSApp.currentEvent?.type
                let pressed = (NSEvent.pressedMouseButtons != 0)
                    || eventType == .leftMouseDown
                    || eventType == .rightMouseDown
                self.handleResignActiveDismissal(mouseInAnchor: mouseInAnchor, mousePressed: pressed)
            }
        }
    }

    @discardableResult
    private func handleShortcutCharacter(_ chars: String) -> Bool {
        guard state == .awaitingSelection,
              chars.count == 1,
              let digit = Int(chars),
              digit >= 1,
              digit <= visibleTargetIDs.count else {
            return false
        }
        let target = visibleTargetIDs[digit - 1]
        _ = selectTarget(target)
        return true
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
    }

    private func teardownActiveResources() {
        cancelGraceDismiss()
        stopHoverWatchdog()
        removeEventMonitors()
    }
}
