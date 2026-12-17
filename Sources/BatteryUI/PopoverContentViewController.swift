import AppKit
import BatteryCore
import QuartzCore

/// Route presses on labels and icons to the same animated row as the padding.
private class GlassActionRowView: AdaptiveGlassModuleView {
    override func hitTest(_ point: NSPoint) -> NSView? {
        super.hitTest(point) == nil ? nil : self
    }
}

/// Interactive Control Center pill card for Dashboard Quick Drop entry.
/// Renders as a standalone interactive `NSGlassEffectView` in Liquid Glass mode, or a subtle
/// translucent card in Classic Frosted mode, with Apple Control Center Q-弹 spring press physics.
private final class InteractiveQuickDropRowView: GlassActionRowView {
    var onClick: (() -> Void)?

    private var isHovered: Bool = false
    private var isPressed: Bool = false
    private var trackingArea: NSTrackingArea?

    init(initialMode: AppearanceMode, initialTransparency: Double) {
        super.init(
            cornerRadius: 19,
            classicCornerRadius: 12,
            classicShowsCardChrome: true,
            interactiveGlass: false,
            opticsTier: .capsule,
            initialMode: initialMode,
            initialTransparency: initialTransparency
        )
        setupContent()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        onClick = nil
    }

    private func setupContent() {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 7
        row.translatesAutoresizingMaskIntoConstraints = false

        let iconConfig = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
        let iconImg = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: "隔空快传")?
            .withSymbolConfiguration(iconConfig)
        iconImg?.isTemplate = true
        let iconView = NSImageView()
        iconView.image = iconImg
        iconView.contentTintColor = .controlAccentColor

        let title = NSTextField(labelWithString: "隔空快传")
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = .labelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let actionHint = NSTextField(labelWithString: "选择文件")
        actionHint.font = .systemFont(ofSize: 10.5, weight: .regular)
        actionHint.textColor = .secondaryLabelColor

        let chevronConfig = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        let chevronImg = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(chevronConfig)
        chevronImg?.isTemplate = true
        let chevronView = NSImageView()
        chevronView.image = chevronImg
        chevronView.contentTintColor = .tertiaryLabelColor

        row.addArrangedSubview(iconView)
        row.addArrangedSubview(title)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(actionHint)
        row.addArrangedSubview(chevronView)

        bodyContainer.addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 38),
            row.centerYAnchor.constraint(equalTo: bodyContainer.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -12),
        ])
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
        setInteractiveHighlight(hovered: isHovered, pressed: isPressed)
    }

    override func mouseExited(with event: NSEvent) {
        let wasPressed = isPressed
        isHovered = false
        isPressed = false
        setInteractiveHighlight(hovered: false, pressed: false)
        if wasPressed {
            AppleSpringMotion.animateRebound(view: self, toScale: 1.0)
        }
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        setInteractiveHighlight(hovered: isHovered, pressed: true)
        AppleSpringMotion.animateSquish(view: self, scale: isUsingModuleGlassForTesting ? 0.972 : 0.968)
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        isPressed = false
        setInteractiveHighlight(hovered: isHovered, pressed: false)
        AppleSpringMotion.animateRebound(view: self, toScale: 1.0)
        if inside {
            onClick?()
        }
    }
}

/// Control Center drill-down pill card used on Settings Root (`设备管理`, `菜单栏与外观`, `隔空快传`).
private final class SettingsNavRowView: GlassActionRowView {
    var onClick: (() -> Void)?

    private let iconBadge = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let accentColor: NSColor

    private var isHovered: Bool = false
    private var isPressed: Bool = false
    private var trackingArea: NSTrackingArea?

    init(
        symbolName: String,
        title: String,
        accentColor: NSColor,
        initialMode: AppearanceMode,
        initialTransparency: Double
    ) {
        self.accentColor = accentColor
        super.init(
            cornerRadius: 22,
            classicCornerRadius: 12,
            classicShowsCardChrome: true,
            interactiveGlass: false,
            opticsTier: .capsule,
            initialMode: initialMode,
            initialTransparency: initialTransparency
        )
        setupContent(symbolName: symbolName, title: title)
        updateBadgeColor()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        onClick = nil
    }

    func setSummary(_ text: String) {
        summaryLabel.stringValue = text
    }

    private func setupContent(symbolName: String, title: String) {
        iconBadge.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.wantsLayer = true
        iconBadge.layer?.cornerRadius = 13
        iconBadge.layer?.masksToBounds = true

        let iconConfig = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .semibold)
        let iconImg = NSImage(systemSymbolName: symbolName, accessibilityDescription: title)?
            .withSymbolConfiguration(iconConfig)
        iconImg?.isTemplate = true
        iconView.image = iconImg
        iconView.contentTintColor = accentColor
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBadge.addSubview(iconView)

        titleLabel.stringValue = title
        titleLabel.font = .systemFont(ofSize: 12, weight: .medium)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        summaryLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.alignment = .right
        summaryLabel.lineBreakMode = .byTruncatingTail

        let chevronConfig = NSImage.SymbolConfiguration(pointSize: 9.5, weight: .semibold)
        let chevronImg = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
            .withSymbolConfiguration(chevronConfig)
        chevronImg?.isTemplate = true
        let chevronView = NSImageView()
        chevronView.image = chevronImg
        chevronView.contentTintColor = .tertiaryLabelColor
        chevronView.setContentHuggingPriority(.required, for: .horizontal)

        let row = NSStackView(views: [iconBadge, titleLabel, spacer, summaryLabel, chevronView])
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 9
        row.setCustomSpacing(5, after: summaryLabel)
        row.translatesAutoresizingMaskIntoConstraints = false
        bodyContainer.addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 44),
            iconBadge.widthAnchor.constraint(equalToConstant: 26),
            iconBadge.heightAnchor.constraint(equalToConstant: 26),
            iconView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
            row.centerYAnchor.constraint(equalTo: bodyContainer.centerYAnchor),
            row.leadingAnchor.constraint(equalTo: bodyContainer.leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: bodyContainer.trailingAnchor, constant: -12),
        ])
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
        updateBadgeColor()
    }

    private func updateBadgeColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            iconBadge.layer?.backgroundColor = accentColor.withAlphaComponent(isDark ? 0.26 : 0.16).cgColor
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        setInteractiveHighlight(hovered: isHovered, pressed: isPressed)
    }

    override func mouseExited(with event: NSEvent) {
        let wasPressed = isPressed
        isHovered = false
        isPressed = false
        setInteractiveHighlight(hovered: false, pressed: false)
        if wasPressed {
            AppleSpringMotion.animateRebound(view: self, toScale: 1.0)
        }
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        setInteractiveHighlight(hovered: isHovered, pressed: true)
        AppleSpringMotion.animateSquish(view: self, scale: isUsingModuleGlassForTesting ? 0.972 : 0.968)
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        isPressed = false
        setInteractiveHighlight(hovered: isHovered, pressed: false)
        AppleSpringMotion.animateRebound(view: self, toScale: 1.0)
        if inside {
            onClick?()
        }
    }
}

/// Apple macOS 27 Control Center inspired popover content:
/// - In **Liquid Glass mode**: every card is its own standalone `.regular` `NSGlassEffectView`
///   enhanced with 4-layer Retina Fresnel specular optics inside a plain transparent root panel.
/// - In **Classic Frosted mode**: every card renders cleanly inside a single rounded `BorderedVibrancyView`.
public final class PopoverContentViewController: NSViewController {
    private enum Page {
        case dashboard
        case settingsRoot
        case settingsDevices
        case settingsAppearance
        case settingsQuickDrop

        var title: String {
            switch self {
            case .dashboard: return "Peripherals"
            case .settingsRoot: return "设置"
            case .settingsDevices: return "设备管理"
            case .settingsAppearance: return "菜单栏与外观"
            case .settingsQuickDrop: return "隔空快传"
            }
        }

        var depth: Int {
            switch self {
            case .dashboard: return 0
            case .settingsRoot: return 1
            case .settingsDevices, .settingsAppearance, .settingsQuickDrop: return 2
            }
        }
    }

    public static let cardColumnWidth: CGFloat = 292
    public static let preferredWidth: CGFloat = 316 // 292 + 12*2
    internal static let liquidGlassShadowGutter = ControlCenterBackdrop.gutter
    internal static let classicPadding: CGFloat = 12

    private var isUsingModularGlassLayout: Bool {
        currentAppearanceMode == .liquidGlass
            && LiquidGlassSurfaceView.supportsNativeLiquidGlass
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    }

    /// Extra invisible shadow gutter beyond the classic panel outer edge.
    /// Guarantees visible cards stay locked to the EXACT same screen X, Y, and 292pt width across mode switches!
    public var transparentShadowInset: CGFloat {
        isUsingModularGlassLayout ? (Self.liquidGlassShadowGutter - Self.classicPadding) : 0
    }

    /// Exact gap between the menu bar bottom edge and the window top edge (`0pt` in Glass + `16pt` topInset = `16pt`;
    /// `5pt` in Classic + `11pt` topInset = `16pt` — exact 0.00pt vertical parity!).
    public var panelTopGap: CGFloat {
        isUsingModularGlassLayout ? 0 : 5
    }

    public var preferredPanelWidth: CGFloat {
        let sideInset: CGFloat = isUsingModularGlassLayout ? Self.liquidGlassShadowGutter : Self.classicPadding
        return Self.cardColumnWidth + sideInset * 2
    }

    private let store: BatteryStore
    private let onRefresh: () -> Void
    private let onToggleLoginItem: (Bool) -> Bool
    private let loginItemStatus: () -> (enabled: Bool, hint: String?)
    private let onQuit: () -> Void
    private let onPickFilesForQuickDrop: (() -> Void)?
    private let shareTargetAvailability: (ShareTargetID) -> ShareTargetAvailability
    private let onOpenSharingSettings: (() -> Void)?
    private let onOpenShareHostApp: ((ShareTargetID) -> Void)?

    public var onPreferredSizeChanged: (() -> Void)?
    public var onAnimatedSizeChanged: (() -> Void)?
    public var onAppearanceModeTransition: (() -> Void)?
    public var onPageTransition: ((PageTransitionDirection) -> Void)?

    private var currentPage: Page = .dashboard
    private var currentAppearanceMode: AppearanceMode
    private var currentTransparency: Double
    private var glassButtonsEnabled: Bool

    private var containerWidthConstraint: NSLayoutConstraint?
    private var rootTopConstraint: NSLayoutConstraint?
    private var rootBottomConstraint: NSLayoutConstraint?
    private var rootLeadingConstraint: NSLayoutConstraint?
    private var rootTrailingConstraint: NSLayoutConstraint?

    private let rootStack = NSStackView()
    private let headerRow = NSStackView()
    private lazy var titlePillModule = AdaptiveGlassModuleView(
        cornerRadius: 14,
        classicCornerRadius: 8,
        classicShowsCardChrome: false,
        interactiveGlass: false,
        opticsTier: .pill,
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )
    private let titleLabel = NSTextField(labelWithString: "Peripherals")
    private lazy var backButton = GlassActionButton(
        symbolName: "chevron.left",
        accessibilityDescription: "返回",
        diameter: 28,
        pointSize: 12,
        weight: .semibold,
        glassEnabled: glassButtonsEnabled,
        initialTransparency: currentTransparency,
        target: self,
        action: #selector(handleBackClicked)
    )
    private lazy var refreshButton = GlassActionButton(
        symbolName: "arrow.clockwise",
        accessibilityDescription: "刷新",
        diameter: 28,
        pointSize: 12,
        weight: .medium,
        glassEnabled: glassButtonsEnabled,
        initialTransparency: currentTransparency,
        target: self,
        action: #selector(handleRefreshClicked)
    )
    private lazy var settingsButton = GlassActionButton(
        symbolName: "gearshape",
        accessibilityDescription: "设置",
        diameter: 28,
        pointSize: 12.5,
        weight: .medium,
        glassEnabled: glassButtonsEnabled,
        initialTransparency: currentTransparency,
        target: self,
        action: #selector(handleSettingsClicked)
    )
    private lazy var dashboardQuitButton = GlassActionButton(
        title: "退出",
        controlSize: .small,
        fontSize: 11,
        weight: .medium,
        isAccent: false,
        glassEnabled: glassButtonsEnabled,
        initialTransparency: currentTransparency,
        target: self,
        action: #selector(handleQuitClicked)
    )
    private lazy var settingsQuitButton = GlassActionButton(
        title: "退出 BatteryMonitor",
        controlSize: .regular,
        fontSize: 11.5,
        weight: .medium,
        isAccent: false,
        glassEnabled: glassButtonsEnabled,
        initialTransparency: currentTransparency,
        target: self,
        action: #selector(handleQuitClicked)
    )

    // Page 1: Dashboard
    private let dashboardContainer = NSStackView()
    private let cardsGridStack = NSStackView()
    private lazy var activityCard = AdaptiveGlassModuleView(
        cornerRadius: 24,
        classicCornerRadius: 12,
        classicShowsCardChrome: true,
        interactiveGlass: false,
        opticsTier: .card,
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )
    private let usageRowsStack = NSStackView()
    private let sparklineView = BatterySparklineView()
    private lazy var emptyDetailsCard = AdaptiveGlassModuleView(
        cornerRadius: 18,
        classicCornerRadius: 12,
        classicShowsCardChrome: false,
        interactiveGlass: false,
        opticsTier: .card,
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )
    private let emptyDetailsStack = NSStackView()
    private lazy var quickDropActionRow = InteractiveQuickDropRowView(
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )
    private let dashboardFooterSeparator = NSBox()
    private let dashboardFooterRow = NSStackView()
    private lazy var footerStatusModule = AdaptiveGlassModuleView(
        cornerRadius: 13,
        classicCornerRadius: 8,
        classicShowsCardChrome: false,
        interactiveGlass: false,
        opticsTier: .pill,
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )
    private let footerStatusLabel = NSTextField(labelWithString: "BatteryMonitor")

    // Page 2: Settings Root (Compact Control Center menu + General switches card)
    private let settingsRootContainer = NSStackView()
    private lazy var devicesNavRow = SettingsNavRowView(
        symbolName: "dot.radiowaves.left.and.right",
        title: "设备管理",
        accentColor: .controlAccentColor,
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )
    private lazy var appearanceNavRow = SettingsNavRowView(
        symbolName: "sparkles",
        title: "菜单栏与外观",
        accentColor: .systemIndigo,
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )
    private lazy var quickDropNavRow = SettingsNavRowView(
        symbolName: "paperplane.fill",
        title: "隔空快传",
        accentColor: .systemTeal,
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )
    private lazy var generalCard = AdaptiveGlassModuleView(
        cornerRadius: 22,
        classicCornerRadius: 12,
        classicShowsCardChrome: true,
        interactiveGlass: false,
        opticsTier: .card,
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )
    private let loginSwitch = NSSwitch()
    private let loginHintLabel = NSTextField(labelWithString: "")
    private let lowBatterySwitch = NSSwitch()
    private let widgetSyncSwitch = NSSwitch()

    // Page 3: Subpage — Device Management
    private let devicesSettingsContainer = NSStackView()
    private let managedDevicesStack = NSStackView()
    private lazy var devicesFootnoteModule = AdaptiveGlassModuleView(
        cornerRadius: 14,
        classicCornerRadius: 8,
        classicShowsCardChrome: false,
        interactiveGlass: false,
        opticsTier: .pill,
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )

    // Page 4: Subpage — Menu Bar & Appearance
    private let appearanceSettingsContainer = NSStackView()
    private lazy var appearanceCard = AdaptiveGlassModuleView(
        cornerRadius: 22,
        classicCornerRadius: 12,
        classicShowsCardChrome: true,
        interactiveGlass: false,
        opticsTier: .card,
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )
    private lazy var layoutCard = AdaptiveGlassModuleView(
        cornerRadius: 22,
        classicCornerRadius: 12,
        classicShowsCardChrome: true,
        interactiveGlass: false,
        opticsTier: .card,
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )
    private let appearanceModeControl = NSSegmentedControl()
    private let transparencySliderSection = NSStackView()
    private let layoutStack = NSStackView()
    private let glassSlider = NSSlider()
    private let glassValueLabel = NSTextField(labelWithString: "")
    private let blurSlider = NSSlider()
    private let blurValueLabel = NSTextField(labelWithString: "")
    private let blurRow = NSStackView()
    var backdropBlur: Double { store.backdropBlur }

    // Page 5: Subpage — Quick Drop
    private let quickDropSettingsContainer = NSStackView()
    private lazy var quickDropMasterCard = AdaptiveGlassModuleView(
        cornerRadius: 20,
        classicCornerRadius: 12,
        classicShowsCardChrome: true,
        interactiveGlass: false,
        opticsTier: .card,
        initialMode: currentAppearanceMode,
        initialTransparency: currentTransparency
    )
    private let quickDropSwitch = NSSwitch()
    private let shareTargetsStack = NSStackView()

    private var staticModules: [AdaptiveGlassModuleView] = []
    private var dashboardDynamicModules: [AdaptiveGlassModuleView] = []
    private var devicesDynamicModules: [AdaptiveGlassModuleView] = []
    private var quickDropDynamicModules: [AdaptiveGlassModuleView] = []
    private var devicesDynamicGlassButtons: [GlassActionButton] = []
    private var quickDropDynamicGlassButtons: [GlassActionButton] = []

    private var renderedManagedDevicesFingerprint: [String] = []
    private var renderedShareTargetsFingerprint: [String] = []
    private var deviceSwitchByID: [String: NSSwitch] = [:]
    private var shareTargetSwitchByID: [ShareTargetID: NSSwitch] = [:]

    private var switchToDeviceID: [ObjectIdentifier: String] = [:]
    private var removeButtonToDeviceID: [ObjectIdentifier: String] = [:]
    private var layoutButtonToLayout: [ObjectIdentifier: MenuBarLayout] = [:]
    private var switchToShareTarget: [ObjectIdentifier: ShareTargetID] = [:]
    private var openAppButtonToShareTarget: [ObjectIdentifier: ShareTargetID] = [:]
    private var gaugesByDeviceID: [String: CircularGaugeView] = [:]
    private var lastReportedFittingHeight: CGFloat = 0
    private var isPopoverVisible: Bool = false
    private var pendingAppearanceSwapWorkItem: DispatchWorkItem?
    private var pendingAppearanceMode: AppearanceMode?

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "HH:mm"
        return f
    }()

    public init(
        store: BatteryStore,
        onRefresh: @escaping () -> Void,
        onToggleLoginItem: @escaping (Bool) -> Bool,
        loginItemStatus: @escaping () -> (enabled: Bool, hint: String?),
        onQuit: @escaping () -> Void,
        onPickFilesForQuickDrop: (() -> Void)? = nil,
        shareTargetAvailability: @escaping (ShareTargetID) -> ShareTargetAvailability = { _ in .ready },
        onOpenSharingSettings: (() -> Void)? = nil,
        onOpenShareHostApp: ((ShareTargetID) -> Void)? = nil
    ) {
        self.store = store
        self.currentAppearanceMode = store.appearanceMode
        self.currentTransparency = store.liquidGlassTransparency
        self.glassButtonsEnabled = (store.appearanceMode == .liquidGlass)
        self.onRefresh = onRefresh
        self.onToggleLoginItem = onToggleLoginItem
        self.loginItemStatus = loginItemStatus
        self.onQuit = onQuit
        self.onPickFilesForQuickDrop = onPickFilesForQuickDrop
        self.shareTargetAvailability = shareTargetAvailability
        self.onOpenSharingSettings = onOpenSharingSettings
        self.onOpenShareHostApp = onOpenShareHostApp
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        pendingAppearanceSwapWorkItem?.cancel()
        pendingAppearanceSwapWorkItem = nil
        pendingAppearanceMode = nil
    }

    // MARK: - Internal Accessors & Testing Hooks

    internal var currentPageTitleForTesting: String {
        currentPage.title
    }

    internal var isHeaderUsingNativeGlassButtonsForTesting: Bool {
        settingsButton.isUsingNativeGlassBezelForTesting && refreshButton.isUsingNativeGlassBezelForTesting
    }

    internal var isQuitButtonUsingNativeGlassForTesting: Bool {
        dashboardQuitButton.isUsingNativeGlassBezelForTesting && settingsQuitButton.isUsingNativeGlassBezelForTesting
    }

    internal var areModuleCardsUsingNativeGlassForTesting: Bool {
        activityCard.isUsingModuleGlassForTesting && appearanceCard.isUsingModuleGlassForTesting
    }

    internal var areModuleCardsUsingSpecularOpticsForTesting: Bool {
        activityCard.isSpecularOpticsActiveForTesting && appearanceCard.isSpecularOpticsActiveForTesting
    }

    internal var moduleOpticsContentsScaleForTesting: CGFloat {
        activityCard.opticsContentsScaleForTesting
    }

    internal var isTransparencySliderVisibleForTesting: Bool {
        !transparencySliderSection.isHidden
    }

    internal func deviceSwitchForTesting(deviceID: String) -> NSSwitch? {
        deviceSwitchByID[deviceID]
    }

    internal func shareTargetSwitchForTesting(target: ShareTargetID) -> NSSwitch? {
        shareTargetSwitchByID[target]
    }

    internal func triggerQuickDropPickerForTesting() {
        onPickFilesForQuickDrop?()
    }

    internal func setAppearanceModeForTesting(_ mode: AppearanceMode) {
        appearanceModeControl.selectedSegment = (mode == .classicFrosted) ? 0 : 1
        applyAppearanceModeSelection(mode, deferSurfaceSwap: false)
    }

    internal func setGlassSliderForTesting(_ value: Double) {
        glassSlider.doubleValue = value
        handleGlassSliderChanged(glassSlider)
    }

    // MARK: - Lifecycle

    public override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: preferredPanelWidth, height: 260))
        container.translatesAutoresizingMaskIntoConstraints = false
        self.view = container

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 8
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(rootStack)

        let widthC = container.widthAnchor.constraint(equalToConstant: preferredPanelWidth)
        let topC = rootStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 12)
        let bottomC = rootStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12)
        let leadingC = rootStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 12)
        let trailingC = rootStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -12)
        containerWidthConstraint = widthC
        rootTopConstraint = topC
        rootBottomConstraint = bottomC
        rootLeadingConstraint = leadingC
        rootTrailingConstraint = trailingC

        NSLayoutConstraint.activate([widthC, topC, bottomC, leadingC, trailingC])

        buildHeader()

        for pageView in allPageContainers {
            pageView.wantsLayer = true
        }

        buildDashboardContainer()
        buildSettingsRootContainer()
        buildDevicesSettingsContainer()
        buildAppearanceSettingsContainer()
        buildQuickDropSettingsContainer()

        staticModules = [
            titlePillModule,
            activityCard,
            emptyDetailsCard,
            quickDropActionRow,
            footerStatusModule,
            devicesNavRow,
            appearanceNavRow,
            quickDropNavRow,
            generalCard,
            devicesFootnoteModule,
            appearanceCard,
            layoutCard,
            quickDropMasterCard,
        ]

        applyPageVisibility()
        applyAllAppearanceStyles()
        reloadData()
    }

    // MARK: - Navigation API

    public func showDashboard(animated: Bool = true) {
        navigate(to: .dashboard, animated: animated)
    }

    public func showSettings(animated: Bool = true) {
        navigate(to: .settingsRoot, animated: animated)
    }

    public func showDevicesSettings(animated: Bool = true) {
        navigate(to: .settingsDevices, animated: animated)
    }

    public func showAppearanceSettings(animated: Bool = true) {
        navigate(to: .settingsAppearance, animated: animated)
    }

    public func showQuickDropSettings(animated: Bool = true) {
        navigate(to: .settingsQuickDrop, animated: animated)
    }

    public func navigateBack(animated: Bool = true) {
        switch currentPage {
        case .dashboard:
            return
        case .settingsRoot:
            navigate(to: .dashboard, animated: animated)
        case .settingsDevices, .settingsAppearance, .settingsQuickDrop:
            navigate(to: .settingsRoot, animated: animated)
        }
    }

    private func navigate(to targetPage: Page, animated: Bool) {
        let oldPage = currentPage
        guard targetPage != oldPage else {
            applyPageVisibility()
            reloadData()
            return
        }

        let direction: PageTransitionDirection
        if !animated || !isPopoverVisible {
            direction = .none
        } else if targetPage.depth > oldPage.depth {
            direction = .forward
        } else if targetPage.depth < oldPage.depth {
            direction = .backward
        } else {
            direction = .forward
        }

        let wasBackHidden = backButton.isHidden
        let wasRefreshHidden = refreshButton.isHidden
        let wasSettingsHidden = settingsButton.isHidden
        let previousHeight = lastReportedFittingHeight > 0 ? lastReportedFittingHeight : fittingHeight()

        AppleSpringMotion.clearPageAnimations(on: allPageContainers + [titleLabel, backButton, refreshButton, settingsButton, transparencySliderSection])
        currentPage = targetPage
        applyPageVisibility()
        refreshCurrentPage()
        view.layoutSubtreeIfNeeded()
        let newHeight = fittingHeight()
        lastReportedFittingHeight = newHeight

        let sharedDuration = AppleSpringMotion.sharedNavigationDuration(forHeightDelta: newHeight - previousHeight)
        if let onPageTransition {
            onPageTransition(direction)
        } else {
            onPreferredSizeChanged?()
        }

        if direction != .none {
            let slideDistance: CGFloat = isUsingModularGlassLayout ? 34 : 18
            AppleSpringMotion.animatePageEntrance(
                view: container(for: targetPage),
                titleView: titleLabel,
                direction: direction,
                slideDistance: slideDistance,
                heightDelta: newHeight - previousHeight,
                duration: sharedDuration
            )
            // Pop header controls ONLY when visibility flips (depth 0 <-> 1); keep backButton steady during depth 1 <-> 2.
            if wasBackHidden && !backButton.isHidden {
                AppleSpringMotion.animateHeaderButtonReveal(button: backButton)
            }
            if wasRefreshHidden && !refreshButton.isHidden {
                AppleSpringMotion.animateHeaderButtonReveal(button: refreshButton)
            }
            if wasSettingsHidden && !settingsButton.isHidden {
                AppleSpringMotion.animateHeaderButtonReveal(button: settingsButton)
            }
        }
    }

    // MARK: - Live Appearance & Data API

    /// Updates all floating glass modules, native `.glass` buttons & labels live in O(1) without rebuilding views.
    public func setAppearance(mode: AppearanceMode, transparency: Double, forceRefresh: Bool = false) {
        let clamped = min(1.0, max(0.0, transparency))
        currentAppearanceMode = mode
        currentTransparency = clamped

        let targetSegment = (mode == .classicFrosted) ? 0 : 1
        if appearanceModeControl.segmentCount == 2 && appearanceModeControl.selectedSegment != targetSegment {
            appearanceModeControl.selectedSegment = targetSegment
        }
        updateGlassValueLabel(for: clamped)
        appearanceNavRow.setSummary(formatAppearanceSummary(mode: mode, transparency: clamped))

        blurRow.isHidden = !isUsingModularGlassLayout
        let shouldHideSlider = (mode != .liquidGlass)
        let sliderVisibilityChanged = (transparencySliderSection.isHidden != shouldHideSlider)
        if sliderVisibilityChanged {
            transparencySliderSection.isHidden = shouldHideSlider
        }

        let prevWidth = containerWidthConstraint?.constant ?? preferredPanelWidth
        let prevBottom = rootBottomConstraint?.constant ?? -12

        glassButtonsEnabled = (mode == .liquidGlass)
        applyAllAppearanceStyles(force: forceRefresh)
        if forceRefresh { updateGaugeVisibility() }

        let geometryChanged = abs((containerWidthConstraint?.constant ?? prevWidth) - prevWidth) > 0.5
            || abs((rootBottomConstraint?.constant ?? prevBottom) - prevBottom) > 0.5

        if sliderVisibilityChanged || geometryChanged {
            view.layoutSubtreeIfNeeded()
            lastReportedFittingHeight = fittingHeight()
            if geometryChanged, let onAppearanceModeTransition {
                onAppearanceModeTransition()
            } else {
                onAnimatedSizeChanged?()
            }
            if sliderVisibilityChanged && !transparencySliderSection.isHidden && isPopoverVisible {
                AppleSpringMotion.animateSliderReveal(view: transparencySliderSection)
            }
        }
    }

    /// Cancels any deferred appearance surface-swap timer when the panel starts closing so
    /// `panel.contentView` is never swapped mid-collapse; pending mode choice flushes cleanly once ordered out.
    internal func prepareForClose() {
        pendingAppearanceSwapWorkItem?.cancel()
        pendingAppearanceSwapWorkItem = nil
    }

    public func setDeviceMenuBarVisibility(deviceID: String, visible: Bool) {
        store.setShowInMenuBar(visible, for: deviceID)
        reloadData()
    }

    public func removeManagedDevice(deviceID: String) {
        store.removeDevice(id: deviceID)
        reloadData()
    }

    public func setPopoverVisible(_ visible: Bool) {
        isPopoverVisible = visible
        updateGaugeVisibility()
        if visible {
            applyAllAppearanceStyles(force: false)
        } else {
            pendingAppearanceSwapWorkItem?.cancel()
            pendingAppearanceSwapWorkItem = nil
            AppleSpringMotion.clearPageAnimations(on: allPageContainers + [titleLabel, backButton, refreshButton, settingsButton, transparencySliderSection])
            if let pending = pendingAppearanceMode {
                pendingAppearanceMode = nil
                store.appearanceMode = pending
                setAppearance(mode: pending, transparency: store.liquidGlassTransparency, forceRefresh: false)
            }
        }
    }

    public func playBatterySwapAnimation(deviceID: String, from oldLevel: Int, to newLevel: Int) {
        gaugesByDeviceID[deviceID]?.playBatterySwapSweep(from: oldLevel, to: newLevel)
    }

    public func reloadData() {
        refreshCurrentPage()
        view.layoutSubtreeIfNeeded()
        let newHeight = fittingHeight()
        if abs(newHeight - lastReportedFittingHeight) > 0.5 {
            lastReportedFittingHeight = newHeight
            onPreferredSizeChanged?()
        }
    }

    public func fittingHeight() -> CGFloat {
        view.layoutSubtreeIfNeeded()
        return max(160, ceil(view.fittingSize.height))
    }

    // MARK: - Build Static Chrome

    private var allPageContainers: [NSView] {
        [
            dashboardContainer,
            settingsRootContainer,
            devicesSettingsContainer,
            appearanceSettingsContainer,
            quickDropSettingsContainer,
        ]
    }

    private func container(for page: Page) -> NSView {
        switch page {
        case .dashboard: return dashboardContainer
        case .settingsRoot: return settingsRootContainer
        case .settingsDevices: return devicesSettingsContainer
        case .settingsAppearance: return appearanceSettingsContainer
        case .settingsQuickDrop: return quickDropSettingsContainer
        }
    }

    private func buildHeader() {
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 7
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titlePillModule.bodyContainer.addSubview(titleLabel)
        NSLayoutConstraint.activate([
            titleLabel.topAnchor.constraint(equalTo: titlePillModule.bodyContainer.topAnchor, constant: 5),
            titleLabel.bottomAnchor.constraint(equalTo: titlePillModule.bodyContainer.bottomAnchor, constant: -5),
            titleLabel.leadingAnchor.constraint(equalTo: titlePillModule.bodyContainer.leadingAnchor, constant: 11),
            titleLabel.trailingAnchor.constraint(equalTo: titlePillModule.bodyContainer.trailingAnchor, constant: -11),
        ])

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        refreshButton.toolTip = "立即刷新"
        settingsButton.toolTip = "设置"

        headerRow.addArrangedSubview(backButton)
        headerRow.addArrangedSubview(titlePillModule)
        headerRow.addArrangedSubview(spacer)
        headerRow.addArrangedSubview(refreshButton)
        headerRow.addArrangedSubview(settingsButton)

        rootStack.addArrangedSubview(headerRow)
        NSLayoutConstraint.activate([
            headerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            headerRow.heightAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ])
    }

    private func buildDashboardContainer() {
        dashboardContainer.orientation = .vertical
        dashboardContainer.alignment = .leading
        dashboardContainer.spacing = Self.tileSpacing
        dashboardContainer.translatesAutoresizingMaskIntoConstraints = false

        cardsGridStack.orientation = .vertical
        cardsGridStack.alignment = .leading
        cardsGridStack.spacing = Self.tileSpacing
        cardsGridStack.translatesAutoresizingMaskIntoConstraints = false

        // Unified Activity Card: Today's Active Usage + Embedded Battery Sparkline
        let activityInner = NSStackView()
        activityInner.orientation = .vertical
        activityInner.alignment = .leading
        activityInner.spacing = 6
        activityInner.translatesAutoresizingMaskIntoConstraints = false

        let usageHeader = NSStackView()
        usageHeader.orientation = .horizontal
        usageHeader.alignment = .centerY
        usageHeader.translatesAutoresizingMaskIntoConstraints = false

        let usageTitle = NSTextField(labelWithString: "今日使用")
        usageTitle.font = .systemFont(ofSize: 11.5, weight: .semibold)
        usageTitle.textColor = .labelColor

        let usageSpacer = NSView()
        usageSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let usageSub = NSTextField(labelWithString: "活跃时长")
        usageSub.font = .systemFont(ofSize: 10.5, weight: .regular)
        usageSub.textColor = .secondaryLabelColor

        usageHeader.addArrangedSubview(usageTitle)
        usageHeader.addArrangedSubview(usageSpacer)
        usageHeader.addArrangedSubview(usageSub)

        usageRowsStack.orientation = .vertical
        usageRowsStack.alignment = .leading
        usageRowsStack.spacing = 4
        usageRowsStack.translatesAutoresizingMaskIntoConstraints = false

        let innerDivider = makeInlineDivider()
        sparklineView.drawsOwnBackground = false

        activityInner.addArrangedSubview(usageHeader)
        activityInner.addArrangedSubview(usageRowsStack)
        activityInner.addArrangedSubview(innerDivider)
        activityInner.addArrangedSubview(sparklineView)

        activityCard.bodyContainer.addSubview(activityInner)
        NSLayoutConstraint.activate([
            activityInner.topAnchor.constraint(equalTo: activityCard.bodyContainer.topAnchor, constant: 10),
            activityInner.bottomAnchor.constraint(equalTo: activityCard.bodyContainer.bottomAnchor, constant: -8),
            activityInner.leadingAnchor.constraint(equalTo: activityCard.bodyContainer.leadingAnchor, constant: 14),
            activityInner.trailingAnchor.constraint(equalTo: activityCard.bodyContainer.trailingAnchor, constant: -14),
            usageHeader.widthAnchor.constraint(equalTo: activityInner.widthAnchor),
            usageRowsStack.widthAnchor.constraint(equalTo: activityInner.widthAnchor),
            innerDivider.widthAnchor.constraint(equalTo: activityInner.widthAnchor),
            sparklineView.widthAnchor.constraint(equalTo: activityInner.widthAnchor),
            sparklineView.heightAnchor.constraint(equalToConstant: 44),
        ])

        emptyDetailsStack.orientation = .vertical
        emptyDetailsStack.alignment = .leading
        emptyDetailsStack.spacing = 4
        emptyDetailsStack.translatesAutoresizingMaskIntoConstraints = false
        emptyDetailsCard.bodyContainer.addSubview(emptyDetailsStack)
        NSLayoutConstraint.activate([
            emptyDetailsStack.topAnchor.constraint(equalTo: emptyDetailsCard.bodyContainer.topAnchor, constant: 8),
            emptyDetailsStack.bottomAnchor.constraint(equalTo: emptyDetailsCard.bodyContainer.bottomAnchor, constant: -8),
            emptyDetailsStack.leadingAnchor.constraint(equalTo: emptyDetailsCard.bodyContainer.leadingAnchor, constant: 12),
            emptyDetailsStack.trailingAnchor.constraint(equalTo: emptyDetailsCard.bodyContainer.trailingAnchor, constant: -12),
        ])

        dashboardFooterSeparator.boxType = .separator
        dashboardFooterSeparator.translatesAutoresizingMaskIntoConstraints = false

        dashboardFooterRow.orientation = .horizontal
        dashboardFooterRow.alignment = .centerY
        dashboardFooterRow.translatesAutoresizingMaskIntoConstraints = false

        footerStatusLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        footerStatusLabel.textColor = .secondaryLabelColor
        footerStatusLabel.translatesAutoresizingMaskIntoConstraints = false
        footerStatusModule.bodyContainer.addSubview(footerStatusLabel)
        NSLayoutConstraint.activate([
            footerStatusLabel.topAnchor.constraint(equalTo: footerStatusModule.bodyContainer.topAnchor, constant: 4),
            footerStatusLabel.bottomAnchor.constraint(equalTo: footerStatusModule.bodyContainer.bottomAnchor, constant: -4),
            footerStatusLabel.leadingAnchor.constraint(equalTo: footerStatusModule.bodyContainer.leadingAnchor, constant: 10),
            footerStatusLabel.trailingAnchor.constraint(equalTo: footerStatusModule.bodyContainer.trailingAnchor, constant: -10),
        ])

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        dashboardFooterRow.addArrangedSubview(footerStatusModule)
        dashboardFooterRow.addArrangedSubview(spacer)
        dashboardFooterRow.addArrangedSubview(dashboardQuitButton)

        quickDropActionRow.onClick = { [weak self] in
            self?.onPickFilesForQuickDrop?()
        }

        dashboardContainer.addArrangedSubview(cardsGridStack)
        dashboardContainer.addArrangedSubview(activityCard)
        dashboardContainer.addArrangedSubview(emptyDetailsCard)
        dashboardContainer.addArrangedSubview(quickDropActionRow)
        dashboardContainer.addArrangedSubview(dashboardFooterSeparator)
        dashboardContainer.addArrangedSubview(dashboardFooterRow)

        NSLayoutConstraint.activate([
            cardsGridStack.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            activityCard.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            emptyDetailsCard.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            quickDropActionRow.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            dashboardFooterSeparator.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            dashboardFooterRow.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
        ])
    }

    private func buildSettingsRootContainer() {
        settingsRootContainer.orientation = .vertical
        settingsRootContainer.alignment = .leading
        settingsRootContainer.spacing = 9
        settingsRootContainer.translatesAutoresizingMaskIntoConstraints = false

        // 1. Control Center Drill-Down Module Pills
        let navGroup = NSStackView(views: [devicesNavRow, appearanceNavRow, quickDropNavRow])
        navGroup.orientation = .vertical
        navGroup.alignment = .leading
        navGroup.spacing = 7
        navGroup.translatesAutoresizingMaskIntoConstraints = false

        devicesNavRow.onClick = { [weak self] in
            self?.showDevicesSettings()
        }
        appearanceNavRow.onClick = { [weak self] in
            self?.showAppearanceSettings()
        }
        quickDropNavRow.onClick = { [weak self] in
            self?.showQuickDropSettings()
        }

        // 2. Grouped General Toggles Glass Module (section title inside top-left like Control Center)
        let generalStack = NSStackView()
        generalStack.orientation = .vertical
        generalStack.alignment = .leading
        generalStack.spacing = 7
        generalStack.translatesAutoresizingMaskIntoConstraints = false

        let generalHeader = makeSectionHeader("通用")

        loginSwitch.controlSize = .small
        loginSwitch.target = self
        loginSwitch.action = #selector(handleLoginSwitchChanged)
        let loginRow = makeCardSwitchRow(label: "登录时启动", toggle: loginSwitch)

        loginHintLabel.font = .systemFont(ofSize: 9.5, weight: .regular)
        loginHintLabel.textColor = .tertiaryLabelColor
        loginHintLabel.lineBreakMode = .byWordWrapping
        loginHintLabel.maximumNumberOfLines = 2
        loginHintLabel.isHidden = true

        lowBatterySwitch.controlSize = .small
        lowBatterySwitch.target = self
        lowBatterySwitch.action = #selector(handleLowBatterySwitchChanged)
        let lowBatteryRow = makeCardSwitchRow(label: "低电量提醒 (20% / 10% / 5%)", toggle: lowBatterySwitch)

        widgetSyncSwitch.controlSize = .small
        widgetSyncSwitch.target = self
        widgetSyncSwitch.action = #selector(handleWidgetSyncSwitchChanged)
        let widgetSyncRow = makeCardSwitchRow(label: "同步到 macOS 电池小组件", toggle: widgetSyncSwitch)

        let div1 = makeInlineDivider()
        let div2 = makeInlineDivider()

        generalStack.addArrangedSubview(generalHeader)
        generalStack.addArrangedSubview(loginRow)
        generalStack.addArrangedSubview(loginHintLabel)
        generalStack.addArrangedSubview(div1)
        generalStack.addArrangedSubview(lowBatteryRow)
        generalStack.addArrangedSubview(div2)
        generalStack.addArrangedSubview(widgetSyncRow)
        generalStack.setCustomSpacing(6, after: generalHeader)

        generalCard.bodyContainer.addSubview(generalStack)
        NSLayoutConstraint.activate([
            generalStack.topAnchor.constraint(equalTo: generalCard.bodyContainer.topAnchor, constant: 10),
            generalStack.bottomAnchor.constraint(equalTo: generalCard.bodyContainer.bottomAnchor, constant: -10),
            generalStack.leadingAnchor.constraint(equalTo: generalCard.bodyContainer.leadingAnchor, constant: 12),
            generalStack.trailingAnchor.constraint(equalTo: generalCard.bodyContainer.trailingAnchor, constant: -12),
            loginRow.widthAnchor.constraint(equalTo: generalStack.widthAnchor),
            loginHintLabel.widthAnchor.constraint(equalTo: generalStack.widthAnchor),
            div1.widthAnchor.constraint(equalTo: generalStack.widthAnchor),
            lowBatteryRow.widthAnchor.constraint(equalTo: generalStack.widthAnchor),
            div2.widthAnchor.constraint(equalTo: generalStack.widthAnchor),
            widgetSyncRow.widthAnchor.constraint(equalTo: generalStack.widthAnchor),
        ])

        // 3. Footer Quit Action Capsule
        let quitRow = NSStackView()
        quitRow.orientation = .horizontal
        quitRow.alignment = .centerY
        quitRow.translatesAutoresizingMaskIntoConstraints = false

        let leftSpacer = NSView()
        leftSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let rightSpacer = NSView()
        rightSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        quitRow.addArrangedSubview(leftSpacer)
        quitRow.addArrangedSubview(settingsQuitButton)
        quitRow.addArrangedSubview(rightSpacer)

        settingsRootContainer.addArrangedSubview(navGroup)
        settingsRootContainer.addArrangedSubview(generalCard)
        settingsRootContainer.addArrangedSubview(quitRow)

        NSLayoutConstraint.activate([
            navGroup.widthAnchor.constraint(equalTo: settingsRootContainer.widthAnchor),
            devicesNavRow.widthAnchor.constraint(equalTo: navGroup.widthAnchor),
            appearanceNavRow.widthAnchor.constraint(equalTo: navGroup.widthAnchor),
            quickDropNavRow.widthAnchor.constraint(equalTo: navGroup.widthAnchor),
            generalCard.widthAnchor.constraint(equalTo: settingsRootContainer.widthAnchor),
            quitRow.widthAnchor.constraint(equalTo: settingsRootContainer.widthAnchor),
            leftSpacer.widthAnchor.constraint(equalTo: rightSpacer.widthAnchor),
        ])
    }

    private func buildDevicesSettingsContainer() {
        devicesSettingsContainer.orientation = .vertical
        devicesSettingsContainer.alignment = .leading
        devicesSettingsContainer.spacing = 8
        devicesSettingsContainer.translatesAutoresizingMaskIntoConstraints = false

        managedDevicesStack.orientation = .vertical
        managedDevicesStack.alignment = .leading
        managedDevicesStack.spacing = 7
        managedDevicesStack.translatesAutoresizingMaskIntoConstraints = false

        let footnote = NSTextField(wrappingLabelWithString: "隐藏菜单栏图标后，面板内仍可见电量")
        footnote.font = .systemFont(ofSize: 10, weight: .regular)
        footnote.textColor = .secondaryLabelColor
        footnote.translatesAutoresizingMaskIntoConstraints = false
        devicesFootnoteModule.bodyContainer.addSubview(footnote)
        NSLayoutConstraint.activate([
            footnote.topAnchor.constraint(equalTo: devicesFootnoteModule.bodyContainer.topAnchor, constant: 6),
            footnote.bottomAnchor.constraint(equalTo: devicesFootnoteModule.bodyContainer.bottomAnchor, constant: -6),
            footnote.leadingAnchor.constraint(equalTo: devicesFootnoteModule.bodyContainer.leadingAnchor, constant: 11),
            footnote.trailingAnchor.constraint(equalTo: devicesFootnoteModule.bodyContainer.trailingAnchor, constant: -11),
        ])

        devicesSettingsContainer.addArrangedSubview(managedDevicesStack)
        devicesSettingsContainer.addArrangedSubview(devicesFootnoteModule)

        NSLayoutConstraint.activate([
            managedDevicesStack.widthAnchor.constraint(equalTo: devicesSettingsContainer.widthAnchor),
            devicesFootnoteModule.widthAnchor.constraint(equalTo: devicesSettingsContainer.widthAnchor),
        ])
    }

    private func buildAppearanceSettingsContainer() {
        appearanceSettingsContainer.orientation = .vertical
        appearanceSettingsContainer.alignment = .leading
        appearanceSettingsContainer.spacing = 9
        appearanceSettingsContainer.translatesAutoresizingMaskIntoConstraints = false

        // 1. Appearance Glass Module (Mode Segmented Control + Smooth Transparency Slider)
        populateAppearanceCard()

        // 2. Menu Bar Style Glass Module
        let layoutInner = NSStackView()
        layoutInner.orientation = .vertical
        layoutInner.alignment = .leading
        layoutInner.spacing = 7
        layoutInner.translatesAutoresizingMaskIntoConstraints = false

        let layoutHeader = makeSectionHeader("菜单栏样式")

        layoutStack.orientation = .vertical
        layoutStack.alignment = .leading
        layoutStack.spacing = 6
        layoutStack.translatesAutoresizingMaskIntoConstraints = false

        // Build static radio buttons once so clicking never destroys/recreates them mid-interaction
        let currentLayout = store.layout
        for layout in MenuBarLayout.allCases {
            let btn = NSButton(
                radioButtonWithTitle: layout.displayTitle,
                target: self,
                action: #selector(handleLayoutRadioSelected(_:))
            )
            btn.font = .systemFont(ofSize: 11.5, weight: .regular)
            btn.state = (layout == currentLayout) ? .on : .off
            layoutButtonToLayout[ObjectIdentifier(btn)] = layout
            layoutStack.addArrangedSubview(btn)
        }

        layoutInner.addArrangedSubview(layoutHeader)
        layoutInner.addArrangedSubview(layoutStack)

        layoutCard.bodyContainer.addSubview(layoutInner)
        NSLayoutConstraint.activate([
            layoutInner.topAnchor.constraint(equalTo: layoutCard.bodyContainer.topAnchor, constant: 10),
            layoutInner.bottomAnchor.constraint(equalTo: layoutCard.bodyContainer.bottomAnchor, constant: -10),
            layoutInner.leadingAnchor.constraint(equalTo: layoutCard.bodyContainer.leadingAnchor, constant: 12),
            layoutInner.trailingAnchor.constraint(equalTo: layoutCard.bodyContainer.trailingAnchor, constant: -12),
            layoutStack.widthAnchor.constraint(equalTo: layoutInner.widthAnchor),
        ])

        appearanceSettingsContainer.addArrangedSubview(appearanceCard)
        appearanceSettingsContainer.addArrangedSubview(layoutCard)

        NSLayoutConstraint.activate([
            appearanceCard.widthAnchor.constraint(equalTo: appearanceSettingsContainer.widthAnchor),
            layoutCard.widthAnchor.constraint(equalTo: appearanceSettingsContainer.widthAnchor),
        ])
    }

    private func buildQuickDropSettingsContainer() {
        quickDropSettingsContainer.orientation = .vertical
        quickDropSettingsContainer.alignment = .leading
        quickDropSettingsContainer.spacing = 8
        quickDropSettingsContainer.translatesAutoresizingMaskIntoConstraints = false

        quickDropSwitch.controlSize = .small
        quickDropSwitch.target = self
        quickDropSwitch.action = #selector(handleQuickDropSwitchChanged)
        let masterRow = makeCardSwitchRow(label: "菜单栏拖拽与快传", toggle: quickDropSwitch)
        quickDropMasterCard.bodyContainer.addSubview(masterRow)

        NSLayoutConstraint.activate([
            masterRow.topAnchor.constraint(equalTo: quickDropMasterCard.bodyContainer.topAnchor, constant: 9),
            masterRow.bottomAnchor.constraint(equalTo: quickDropMasterCard.bodyContainer.bottomAnchor, constant: -9),
            masterRow.leadingAnchor.constraint(equalTo: quickDropMasterCard.bodyContainer.leadingAnchor, constant: 12),
            masterRow.trailingAnchor.constraint(equalTo: quickDropMasterCard.bodyContainer.trailingAnchor, constant: -12),
        ])

        shareTargetsStack.orientation = .vertical
        shareTargetsStack.alignment = .leading
        shareTargetsStack.spacing = 8
        shareTargetsStack.translatesAutoresizingMaskIntoConstraints = false

        quickDropSettingsContainer.addArrangedSubview(quickDropMasterCard)
        quickDropSettingsContainer.addArrangedSubview(shareTargetsStack)

        NSLayoutConstraint.activate([
            quickDropMasterCard.widthAnchor.constraint(equalTo: quickDropSettingsContainer.widthAnchor),
            shareTargetsStack.widthAnchor.constraint(equalTo: quickDropSettingsContainer.widthAnchor),
        ])
    }

    private func populateAppearanceCard() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        let sectionHeader = makeSectionHeader("外观")

        // Native macOS 26/27 segmented control with Liquid Glass capsule tab indicator
        appearanceModeControl.segmentCount = 2
        appearanceModeControl.trackingMode = .selectOne
        appearanceModeControl.segmentDistribution = .fillEqually
        appearanceModeControl.controlSize = .regular
        if #available(macOS 26.0, *),
           appearanceModeControl.responds(to: NSSelectorFromString("setBorderShape:")) {
            // NSControlBorderShapeCapsule = 1
            appearanceModeControl.setValue(NSNumber(value: 1), forKey: "borderShape")
        }
        if #available(macOS 27.0, *),
           appearanceModeControl.responds(to: NSSelectorFromString("setRole:")) {
            // NSSegmentedControlRoleTabs = 1 (enables native Liquid Glass sliding tab pill)
            appearanceModeControl.setValue(NSNumber(value: 1), forKey: "role")
        }
        appearanceModeControl.setLabel("经典磨砂", forSegment: 0)
        appearanceModeControl.setLabel(
            LiquidGlassSurfaceView.supportsNativeLiquidGlass ? "液态玻璃" : "通透磨砂",
            forSegment: 1
        )
        appearanceModeControl.selectedSegment = (store.appearanceMode == .classicFrosted) ? 0 : 1
        appearanceModeControl.target = self
        appearanceModeControl.action = #selector(handleAppearanceModeChanged(_:))
        appearanceModeControl.translatesAutoresizingMaskIntoConstraints = false

        // Smooth Liquid Glass transparency slider (visible ONLY in Liquid Glass mode, zero cliff)
        transparencySliderSection.orientation = .vertical
        transparencySliderSection.alignment = .leading
        transparencySliderSection.spacing = 6
        transparencySliderSection.translatesAutoresizingMaskIntoConstraints = false

        let divider = makeInlineDivider()

        func configureRow(_ row: NSStackView, title: String, slider: NSSlider,
                          valueLabel: NSTextField, value: Double, action: Selector, hint: String) {
            row.orientation = .horizontal
            row.alignment = .centerY
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11.5, weight: .medium)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
            valueLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
            valueLabel.textColor = .secondaryLabelColor
            valueLabel.alignment = .right
            valueLabel.widthAnchor.constraint(equalToConstant: 36).isActive = true
            slider.minValue = 0
            slider.maxValue = 1
            slider.doubleValue = value
            slider.isContinuous = true
            slider.controlSize = .regular
            slider.target = self
            slider.action = action
            slider.toolTip = hint
            slider.setAccessibilityLabel(title)
            slider.setAccessibilityHelp(hint)
            slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
            row.addArrangedSubview(label)
            row.addArrangedSubview(slider)
            row.addArrangedSubview(valueLabel)
            transparencySliderSection.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: transparencySliderSection.widthAnchor).isActive = true
        }

        transparencySliderSection.addArrangedSubview(divider)
        let native = LiquidGlassSurfaceView.supportsNativeLiquidGlass
        configureRow(NSStackView(), title: native ? "玻璃颜色" : "磨砂外观", slider: glassSlider,
                     valueLabel: glassValueLabel, value: store.liquidGlassTransparency,
                     action: #selector(handleGlassSliderChanged(_:)), hint: native ? "左深右浅，不改变背景模糊" : "调节磨砂材质")
        if native {
            configureRow(blurRow, title: "背景模糊", slider: blurSlider, valueLabel: blurValueLabel,
                         value: store.backdropBlur, action: #selector(handleBlurSliderChanged(_:)),
                         hint: "左清晰，右模糊。调节系统模糊的混合强度，不改变玻璃颜色。")
            blurRow.isHidden = !isUsingModularGlassLayout
            blurValueLabel.stringValue = "\(Int((store.backdropBlur * 100).rounded()))%"
        }
        transparencySliderSection.isHidden = (store.appearanceMode != .liquidGlass)

        stack.addArrangedSubview(sectionHeader)
        stack.addArrangedSubview(appearanceModeControl)
        stack.addArrangedSubview(transparencySliderSection)
        stack.setCustomSpacing(7, after: sectionHeader)

        appearanceCard.bodyContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: appearanceCard.bodyContainer.topAnchor, constant: 10),
            stack.bottomAnchor.constraint(equalTo: appearanceCard.bodyContainer.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: appearanceCard.bodyContainer.leadingAnchor, constant: 12),
            stack.trailingAnchor.constraint(equalTo: appearanceCard.bodyContainer.trailingAnchor, constant: -12),
            appearanceModeControl.widthAnchor.constraint(equalTo: stack.widthAnchor),
            transparencySliderSection.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: transparencySliderSection.widthAnchor),
        ])
        updateGlassValueLabel(for: store.liquidGlassTransparency)
    }

    private func updateGlassValueLabel(for transparency: Double) {
        let pct = Int(round(min(1.0, max(0.0, transparency)) * 100))
        glassValueLabel.stringValue = "\(pct)%"
    }

    private func formatAppearanceSummary(mode: AppearanceMode, transparency: Double) -> String {
        switch mode {
        case .classicFrosted:
            return "经典磨砂"
        case .liquidGlass:
            let pct = Int(round(min(1.0, max(0.0, transparency)) * 100))
            return LiquidGlassSurfaceView.supportsNativeLiquidGlass ? "颜色 \(pct)% · 模糊 \(Int((store.backdropBlur * 100).rounded()))%" : "通透 · \(pct)%"
        }
    }

    private func applyAllAppearanceStyles(force: Bool = false) {
        let mode = currentAppearanceMode
        let transparency = currentTransparency
        let useModularGlass = isUsingModularGlassLayout

        // Reserve the full backdrop feather outside the cards in Liquid Glass mode
        // while keeping visible card column width (292pt) and top offset below menu bar (16pt)
        // 100% identical between Liquid Glass and Classic Frosted -> ZERO pixel displacement on switch!
        let sideInset: CGFloat = useModularGlass ? Self.liquidGlassShadowGutter : Self.classicPadding
        let topInset: CGFloat = useModularGlass ? 16 : 11
        let bottomInset: CGFloat = useModularGlass ? Self.liquidGlassShadowGutter : 12
        containerWidthConstraint?.constant = preferredPanelWidth
        rootLeadingConstraint?.constant = sideInset
        rootTrailingConstraint?.constant = -sideInset
        rootTopConstraint?.constant = topInset
        rootBottomConstraint?.constant = -bottomInset

        dashboardFooterSeparator.isHidden = useModularGlass

        for module in staticModules {
            module.setAppearance(mode: mode, transparency: transparency, force: force)
        }
        for module in dashboardDynamicModules {
            module.setAppearance(mode: mode, transparency: transparency, force: force)
        }
        for module in devicesDynamicModules {
            module.setAppearance(mode: mode, transparency: transparency, force: force)
        }
        for module in quickDropDynamicModules {
            module.setAppearance(mode: mode, transparency: transparency, force: force)
        }

        let buttonMode: AppearanceMode = glassButtonsEnabled ? .liquidGlass : .classicFrosted
        backButton.setAppearance(mode: buttonMode, transparency: transparency, force: force)
        refreshButton.setAppearance(mode: buttonMode, transparency: transparency, force: force)
        settingsButton.setAppearance(mode: buttonMode, transparency: transparency, force: force)
        dashboardQuitButton.setAppearance(mode: buttonMode, transparency: transparency, force: force)
        settingsQuitButton.setAppearance(mode: buttonMode, transparency: transparency, force: force)
        for btn in devicesDynamicGlassButtons {
            btn.setAppearance(mode: buttonMode, transparency: transparency, force: force)
        }
        for btn in quickDropDynamicGlassButtons {
            btn.setAppearance(mode: buttonMode, transparency: transparency, force: force)
        }
    }

    // MARK: - Dynamic Rebuild

    private func updateGaugeVisibility() {
        let active = isPopoverVisible && currentPage == .dashboard && !AppleSpringMotion.reduceMotion
        for gauge in gaugesByDeviceID.values { gauge.setAnimationsActive(active) }
    }

    private func refreshCurrentPage() {
        switch currentPage {
        case .dashboard: rebuildDashboard(devices: store.devices)
        case .settingsRoot: refreshGeneralSettings()
        case .settingsDevices: refreshManagedDevices(store.devices)
        case .settingsAppearance: refreshAppearanceControls()
        case .settingsQuickDrop: refreshShareTargets()
        }
        updateGaugeVisibility()
    }

    private func makeModule(
        cornerRadius: CGFloat = 22,
        classicCornerRadius: CGFloat = 12,
        classicShowsCardChrome: Bool = true,
        interactiveGlass: Bool = false,
        opticsTier: GlassOpticsTier = .card
    ) -> AdaptiveGlassModuleView {
        AdaptiveGlassModuleView(
            cornerRadius: cornerRadius,
            classicCornerRadius: classicCornerRadius,
            classicShowsCardChrome: classicShowsCardChrome,
            interactiveGlass: interactiveGlass,
            opticsTier: opticsTier,
            initialMode: currentAppearanceMode,
            initialTransparency: currentTransparency
        )
    }

    // The 292 pt reference grid consists of two 140 pt tiles and a 12 pt gap.
    private static let tileSpacing: CGFloat = 12

    // Only the current grid is retained. Poll ticks update its controls in place.
    private struct DeviceTile {
        let descriptor: DeviceDescriptor
        let card: AdaptiveGlassModuleView
        let status: NSTextField
        let runtime: NSStackView
        let primary: NSTextField
        let secondary: NSTextField
    }
    private var tiles: [DeviceTile] = []
    private var usageValues: [(row: NSView, value: NSTextField)] = []

    private func rebuildDashboard(devices: [DeviceSnapshot]) {
        quickDropActionRow.isHidden = !store.quickDropEnabled || onPickFilesForQuickDrop == nil
        if !dashboardDynamicModules.isEmpty, tiles.count == devices.count,
           zip(tiles, devices).allSatisfy({ $0.descriptor == $1.descriptor }) {
            if !devices.isEmpty { updateDashboardValues(devices) }
            return
        }
        tiles.removeAll()
        usageValues.removeAll()
        clearStack(cardsGridStack)
        clearStack(usageRowsStack)
        clearStack(emptyDetailsStack)
        dashboardDynamicModules.removeAll()
        gaugesByDeviceID.removeAll()

        if devices.isEmpty {
            let emptyCard = makeModule(cornerRadius: 20)
            dashboardDynamicModules.append(emptyCard)
            let emptyStack = NSStackView()
            emptyStack.orientation = .vertical
            emptyStack.alignment = .centerX
            emptyStack.spacing = 4
            emptyStack.translatesAutoresizingMaskIntoConstraints = false

            let title = NSTextField(labelWithString: "未检测到受支持的 2.4G 设备")
            title.font = .systemFont(ofSize: 12, weight: .medium)
            title.textColor = .labelColor

            let sub = NSTextField(labelWithString: "请插入 2.4G 接收器并轻触唤醒设备")
            sub.font = .systemFont(ofSize: 10.5, weight: .regular)
            sub.textColor = .secondaryLabelColor

            emptyStack.addArrangedSubview(title)
            emptyStack.addArrangedSubview(sub)
            emptyCard.bodyContainer.addSubview(emptyStack)
            NSLayoutConstraint.activate([
                emptyStack.topAnchor.constraint(equalTo: emptyCard.bodyContainer.topAnchor, constant: 16),
                emptyStack.bottomAnchor.constraint(equalTo: emptyCard.bodyContainer.bottomAnchor, constant: -16),
                emptyStack.leadingAnchor.constraint(equalTo: emptyCard.bodyContainer.leadingAnchor, constant: 10),
                emptyStack.trailingAnchor.constraint(equalTo: emptyCard.bodyContainer.trailingAnchor, constant: -10),
            ])
            cardsGridStack.addArrangedSubview(emptyCard)
            emptyCard.widthAnchor.constraint(equalTo: cardsGridStack.widthAnchor).isActive = true

            activityCard.isHidden = true
            emptyDetailsCard.isHidden = false
            let driverRow = makeDetailRow(label: "支持驱动", value: "Rongyuan 2.4G / Xiaomi 4 Pro")
            emptyDetailsStack.addArrangedSubview(driverRow)
            driverRow.widthAnchor.constraint(equalTo: emptyDetailsStack.widthAnchor).isActive = true
            footerStatusLabel.stringValue = "BatteryMonitor"
            return
        }

        // Pair cards into balanced 2-column Control Center glass tiles with strictly matched heights
        var idx = 0
        while idx < devices.count {
            let row = NSStackView()
            row.orientation = .horizontal
            row.alignment = .top
            row.distribution = .fillEqually
            row.spacing = Self.tileSpacing
            row.translatesAutoresizingMaskIntoConstraints = false

            let leftCard = makeDeviceCard(for: devices[idx])
            row.addArrangedSubview(leftCard)
            if idx + 1 < devices.count {
                let rightCard = makeDeviceCard(for: devices[idx + 1])
                row.addArrangedSubview(rightCard)
                NSLayoutConstraint.activate([
                    leftCard.heightAnchor.constraint(equalTo: rightCard.heightAnchor),
                    leftCard.topAnchor.constraint(equalTo: row.topAnchor),
                    leftCard.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                    rightCard.topAnchor.constraint(equalTo: row.topAnchor),
                    rightCard.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                ])
            } else {
                NSLayoutConstraint.activate([
                    leftCard.topAnchor.constraint(equalTo: row.topAnchor),
                    leftCard.bottomAnchor.constraint(equalTo: row.bottomAnchor),
                ])
            }
            cardsGridStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: cardsGridStack.widthAnchor).isActive = true
            idx += 2
        }

        // Unified Activity Card: per-device today's active usage + sparkline
        activityCard.isHidden = false
        emptyDetailsCard.isHidden = true
        for device in devices {
            let row = makeUsageRow(for: device)
            usageRowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: usageRowsStack.widthAnchor).isActive = true
        }
        updateDashboardValues(devices)
    }

    private func updateDashboardValues(_ devices: [DeviceSnapshot]) {
        for (i, device) in devices.enumerated() {
            let tile = tiles[i]
            gaugesByDeviceID[device.descriptor.id]?.update(level: device.level, state: device.state,
                isCharging: device.isCharging, isWired: device.isWired)
            let status = device.localizedStatusLabel
            if tile.status.stringValue != status { tile.status.stringValue = status }
            let estimate = device.drainEstimate
            let learning = estimate == nil && device.state == .online && !device.isCharging
            let first = estimate?.compactContinuousLabel ?? (learning ? "统计耗电中" : "")
            let second = estimate?.compactRealWorldLabel ?? ""
            if tile.primary.stringValue != first { tile.primary.stringValue = first }
            if tile.secondary.stringValue != second { tile.secondary.stringValue = second }
            tile.primary.isHidden = first.isEmpty
            tile.secondary.isHidden = second.isEmpty
            tile.runtime.isHidden = first.isEmpty && second.isEmpty
            let detail = estimate?.tooltipText ?? first
            let tip = detail.isEmpty ? nil : "\(device.descriptor.transportLabel) · \(device.descriptor.usbIdentifier)\n\(detail)"
            if tile.card.toolTip != tip { tile.card.toolTip = tip }
            updateUsage(usageValues[i].row, valueLabel: usageValues[i].value, snapshot: device)
        }
        sparklineView.update(devices: devices)

        let latestUpdate = devices.compactMap(\.lastUpdated).max()
        footerStatusLabel.stringValue = "上次更新 \(formatLastUpdated(latestUpdate))"
    }

    private func refreshManagedDevices(_ devices: [DeviceSnapshot]) {
        // Subpage 1: Devices — preserve live NSSwitch views when device IDs & connection states are unchanged
        // so Apple's native macOS 27 Liquid Glass switch sliding animation is NEVER interrupted!
        let devicesFingerprint = devices.map { "\($0.descriptor.id)|\($0.descriptor.name)|\($0.state.rawValue)|\($0.localizedStatusLabel)" }
        if devicesFingerprint != renderedManagedDevicesFingerprint || managedDevicesStack.arrangedSubviews.isEmpty {
            renderedManagedDevicesFingerprint = devicesFingerprint
            clearStack(managedDevicesStack)
            devicesDynamicModules.removeAll()
            devicesDynamicGlassButtons.removeAll()
            switchToDeviceID.removeAll()
            deviceSwitchByID.removeAll()
            removeButtonToDeviceID.removeAll()

            if devices.isEmpty {
                let emptyCard = makeModule(cornerRadius: 18)
                devicesDynamicModules.append(emptyCard)
                let empty = NSTextField(labelWithString: "插入 2.4G 接收器后自动发现设备")
                empty.font = .systemFont(ofSize: 11, weight: .regular)
                empty.textColor = .secondaryLabelColor
                empty.alignment = .center
                empty.translatesAutoresizingMaskIntoConstraints = false
                emptyCard.bodyContainer.addSubview(empty)
                NSLayoutConstraint.activate([
                    empty.topAnchor.constraint(equalTo: emptyCard.bodyContainer.topAnchor, constant: 14),
                    empty.bottomAnchor.constraint(equalTo: emptyCard.bodyContainer.bottomAnchor, constant: -14),
                    empty.leadingAnchor.constraint(equalTo: emptyCard.bodyContainer.leadingAnchor, constant: 10),
                    empty.trailingAnchor.constraint(equalTo: emptyCard.bodyContainer.trailingAnchor, constant: -10),
                ])
                managedDevicesStack.addArrangedSubview(emptyCard)
                emptyCard.widthAnchor.constraint(equalTo: managedDevicesStack.widthAnchor).isActive = true
            } else {
                for device in devices {
                    let row = makeManagedDeviceRow(for: device)
                    managedDevicesStack.addArrangedSubview(row)
                    row.widthAnchor.constraint(equalTo: managedDevicesStack.widthAnchor).isActive = true
                }
            }
        } else {
            for device in devices {
                if let toggle = deviceSwitchByID[device.descriptor.id] {
                    let desired: NSControl.StateValue = device.showInMenuBar ? .on : .off
                    if toggle.state != desired {
                        toggle.state = desired
                    }
                }
            }
        }
    }

    private func refreshAppearanceControls() {
        let currentLayout = store.layout
        for case let btn as NSButton in layoutStack.arrangedSubviews {
            if let layout = layoutButtonToLayout[ObjectIdentifier(btn)] {
                let desired: NSControl.StateValue = (layout == currentLayout) ? .on : .off
                if btn.state != desired {
                    btn.state = desired
                }
            }
        }

        let targetSeg = (store.appearanceMode == .classicFrosted) ? 0 : 1
        if appearanceModeControl.selectedSegment != targetSeg {
            appearanceModeControl.selectedSegment = targetSeg
        }
        transparencySliderSection.isHidden = (store.appearanceMode != .liquidGlass)
        if abs(glassSlider.doubleValue - store.liquidGlassTransparency) > 0.001 {
            glassSlider.doubleValue = store.liquidGlassTransparency
        }
        updateGlassValueLabel(for: store.liquidGlassTransparency)

    }

    private func refreshGeneralSettings() {
        let devices = store.devices
        devicesNavRow.setSummary(devices.isEmpty ? "无设备" : "\(devices.count) 台设备")
        appearanceNavRow.setSummary(formatAppearanceSummary(mode: store.appearanceMode, transparency: store.liquidGlassTransparency))
        updateQuickDropNavSummary()
        let loginState = loginItemStatus()
        let desiredLogin: NSControl.StateValue = loginState.enabled ? .on : .off
        if loginSwitch.state != desiredLogin {
            loginSwitch.state = desiredLogin
        }
        if let hint = loginState.hint, !hint.isEmpty {
            loginHintLabel.stringValue = hint
            loginHintLabel.isHidden = false
        } else {
            loginHintLabel.isHidden = true
        }

        let desiredLowBatt: NSControl.StateValue = store.lowBatteryAlertsEnabled ? .on : .off
        if lowBatterySwitch.state != desiredLowBatt {
            lowBatterySwitch.state = desiredLowBatt
        }
        let desiredWidgetSync: NSControl.StateValue = store.syncToMacOSBatteryWidget ? .on : .off
        if widgetSyncSwitch.state != desiredWidgetSync {
            widgetSyncSwitch.state = desiredWidgetSync
        }
    }

    private func refreshShareTargets() {
        let desiredQuickDrop: NSControl.StateValue = store.quickDropEnabled ? .on : .off
        if quickDropSwitch.state != desiredQuickDrop {
            quickDropSwitch.state = desiredQuickDrop
        }
        shareTargetsStack.isHidden = !store.quickDropEnabled

        let targetsFingerprint = ShareTargetID.allCases.map { "\($0.rawValue)|\(shareTargetAvailability($0))" }
        if targetsFingerprint != renderedShareTargetsFingerprint || shareTargetsStack.arrangedSubviews.isEmpty {
            renderedShareTargetsFingerprint = targetsFingerprint
            clearStack(shareTargetsStack)
            quickDropDynamicModules.removeAll()
            quickDropDynamicGlassButtons.removeAll()
            switchToShareTarget.removeAll()
            shareTargetSwitchByID.removeAll()
            openAppButtonToShareTarget.removeAll()

            let nativeCard = makeGroupedShareTargetsModule(
                headerTitle: nil,
                targets: ShareTargetID.nativeTargets,
                footnote: nil
            )
            shareTargetsStack.addArrangedSubview(nativeCard)
            nativeCard.widthAnchor.constraint(equalTo: shareTargetsStack.widthAnchor).isActive = true

            let expCard = makeGroupedShareTargetsModule(
                headerTitle: "实验性",
                targets: ShareTargetID.experimentalTargets,
                footnote: "需连接手机；OPPO 暂不支持文件夹"
            )
            shareTargetsStack.addArrangedSubview(expCard)
            expCard.widthAnchor.constraint(equalTo: shareTargetsStack.widthAnchor).isActive = true
        } else {
            for target in ShareTargetID.allCases {
                if let toggle = shareTargetSwitchByID[target] {
                    let desired: NSControl.StateValue = store.isShareTargetEnabled(target) ? .on : .off
                    if toggle.state != desired {
                        toggle.state = desired
                    }
                }
            }
        }
    }

    private func updateQuickDropNavSummary() {
        if !store.quickDropEnabled {
            quickDropNavRow.setSummary("已关闭")
            return
        }
        var installedCount = 0
        var readyCount = 0
        for target in ShareTargetID.allCases where store.isShareTargetEnabled(target) {
            let avail = shareTargetAvailability(target)
            if avail != .notInstalled {
                installedCount += 1
                if avail == .ready {
                    readyCount += 1
                }
            }
        }
        quickDropNavRow.setSummary(installedCount > 0 ? "已开启 · \(readyCount)/\(installedCount)" : "已开启")
    }

    private func makeGroupedShareTargetsModule(
        headerTitle: String?,
        targets: [ShareTargetID],
        footnote: String?
    ) -> NSView {
        let card = makeModule(cornerRadius: 22, opticsTier: .card)
        quickDropDynamicModules.append(card)
        let inner = NSStackView()
        inner.orientation = .vertical
        inner.alignment = .leading
        inner.spacing = 7
        inner.translatesAutoresizingMaskIntoConstraints = false

        if let headerTitle {
            let hdr = makeSectionHeader(headerTitle)
            inner.addArrangedSubview(hdr)
            inner.setCustomSpacing(5, after: hdr)
        }

        for (index, target) in targets.enumerated() {
            if index > 0 {
                let div = makeInlineDivider()
                inner.addArrangedSubview(div)
                div.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
            }
            let row = makeShareTargetRowContent(for: target)
            inner.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        if let footnote {
            let note = NSTextField(wrappingLabelWithString: footnote)
            note.font = .systemFont(ofSize: 9.5, weight: .regular)
            note.textColor = .tertiaryLabelColor
            note.translatesAutoresizingMaskIntoConstraints = false
            inner.addArrangedSubview(note)
            note.widthAnchor.constraint(equalTo: inner.widthAnchor).isActive = true
        }

        card.bodyContainer.addSubview(inner)
        NSLayoutConstraint.activate([
            inner.topAnchor.constraint(equalTo: card.bodyContainer.topAnchor, constant: 10),
            inner.bottomAnchor.constraint(equalTo: card.bodyContainer.bottomAnchor, constant: -10),
            inner.leadingAnchor.constraint(equalTo: card.bodyContainer.leadingAnchor, constant: 12),
            inner.trailingAnchor.constraint(equalTo: card.bodyContainer.trailingAnchor, constant: -12),
        ])
        return card
    }

    private func makeUsageRow(for snapshot: DeviceSnapshot) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 5
        row.translatesAutoresizingMaskIntoConstraints = false

        let symbolName: String
        switch snapshot.descriptor.kind {
        case .keyboard: symbolName = "keyboard"
        case .mouse: symbolName = "computermouse"
        case .headset: symbolName = "headphones"
        case .gamepad: symbolName = "gamecontroller"
        }
        let iconConfig = NSImage.SymbolConfiguration(pointSize: 10, weight: .medium)
        let iconImg = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(iconConfig)
        iconImg?.isTemplate = true
        let iconView = NSImageView()
        iconView.image = iconImg
        iconView.contentTintColor = .secondaryLabelColor
        iconView.setContentHuggingPriority(.required, for: .horizontal)

        let nameLabel = NSTextField(labelWithString: snapshot.descriptor.name)
        nameLabel.font = .systemFont(ofSize: 11, weight: .medium)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail

        let idLabel = NSTextField(labelWithString: snapshot.descriptor.usbIdentifier)
        idLabel.font = .monospacedSystemFont(ofSize: 9.0, weight: .regular)
        idLabel.textColor = .secondaryLabelColor
        idLabel.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let valueLabel = NSTextField(labelWithString: "")
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        valueLabel.textColor = snapshot.todayActiveSeconds >= 60 ? .labelColor : .tertiaryLabelColor
        valueLabel.alignment = .right
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.addArrangedSubview(iconView)
        row.addArrangedSubview(nameLabel)
        row.addArrangedSubview(idLabel)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(valueLabel)

        usageValues.append((row, valueLabel))
        return row
    }

    private func updateUsage(_ row: NSView, valueLabel: NSTextField, snapshot: DeviceSnapshot) {
        let tracked = snapshot.todayActiveSeconds >= 60
        let text = tracked ? DeviceUsageFormatter.formatDuration(snapshot.todayActiveSeconds) : (snapshot.state == .online ? "< 1分钟" : "--")
        if valueLabel.stringValue != text {
            valueLabel.stringValue = text
            valueLabel.textColor = tracked ? .labelColor : .secondaryLabelColor
        }
        var tips = ["今日：\(text)"]
        if snapshot.yesterdayActiveSeconds >= 60 {
            tips.append("昨日：\(DeviceUsageFormatter.formatDuration(snapshot.yesterdayActiveSeconds))")
        }
        let tip = tips.joined(separator: "\n")
        if row.toolTip != tip { row.toolTip = tip }
    }

    private func makeShareTargetRowContent(for target: ShareTargetID) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false

        let availability = shareTargetAvailability(target)

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        let nameLabel = NSTextField(labelWithString: target.displayName)
        nameLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        nameLabel.textColor = .labelColor

        let titleContainer: NSView
        if target.isExperimental {
            let titleRow = NSStackView()
            titleRow.orientation = .horizontal
            titleRow.alignment = .centerY
            titleRow.spacing = 4

            let badge = makeExperimentalTagView()
            titleRow.addArrangedSubview(nameLabel)
            titleRow.addArrangedSubview(badge)
            titleContainer = titleRow
        } else {
            titleContainer = nameLabel
        }

        let statusLabel = NSTextField(labelWithString: "\(target.subtitle) · \(availability.localizedStatusLabel)")
        statusLabel.font = .systemFont(ofSize: 10, weight: .regular)
        statusLabel.textColor = .secondaryLabelColor

        textStack.addArrangedSubview(titleContainer)
        textStack.addArrangedSubview(statusLabel)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        row.addArrangedSubview(textStack)
        row.addArrangedSubview(spacer)

        if availability == .extensionDisabled {
            let enableBtn = GlassActionButton(
                title: "去开启",
                controlSize: .small,
                fontSize: 10.5,
                weight: .medium,
                isAccent: true,
                glassEnabled: glassButtonsEnabled,
                initialTransparency: currentTransparency,
                target: self,
                action: #selector(handleOpenSharingSettingsClicked)
            )
            quickDropDynamicGlassButtons.append(enableBtn)
            row.addArrangedSubview(enableBtn)
        } else if (availability == .appNotRunning || availability == .deviceNotConnected),
                  onOpenShareHostApp != nil {
            let openBtn = GlassActionButton(
                title: "打开",
                controlSize: .small,
                fontSize: 10.5,
                weight: .medium,
                isAccent: true,
                glassEnabled: glassButtonsEnabled,
                initialTransparency: currentTransparency,
                target: self,
                action: #selector(handleOpenShareHostAppClicked(_:))
            )
            quickDropDynamicGlassButtons.append(openBtn)
            openAppButtonToShareTarget[ObjectIdentifier(openBtn)] = target
            row.addArrangedSubview(openBtn)
        }

        let toggle = NSSwitch()
        toggle.controlSize = .mini
        toggle.state = store.isShareTargetEnabled(target) ? .on : .off
        toggle.isEnabled = (availability != .notInstalled)
        toggle.target = self
        toggle.action = #selector(handleShareTargetSwitchChanged(_:))
        switchToShareTarget[ObjectIdentifier(toggle)] = target
        shareTargetSwitchByID[target] = toggle
        row.addArrangedSubview(toggle)

        return row
    }

    private func makeExperimentalTagView() -> NSView {
        let pill = NSView()
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 4
        pill.layer?.masksToBounds = true
        pill.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.10).cgColor

        let label = NSTextField(labelWithString: "实验")
        label.font = .systemFont(ofSize: 8.5, weight: .medium)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(label)
        NSLayoutConstraint.activate([
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 1),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -1),
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -4),
        ])
        return pill
    }

    private func makeDeviceCard(for snapshot: DeviceSnapshot) -> NSView {
        let card = makeModule(cornerRadius: 34, opticsTier: .card)
        dashboardDynamicModules.append(card)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        let gauge = CircularGaugeView()
        gaugesByDeviceID[snapshot.descriptor.id] = gauge

        let nameLabel = NSTextField(labelWithString: snapshot.descriptor.name)
        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.alignment = .center

        let statusLabel = NSTextField(labelWithString: snapshot.localizedStatusLabel)
        statusLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center

        stack.addArrangedSubview(gauge)
        stack.addArrangedSubview(nameLabel)
        stack.addArrangedSubview(statusLabel)

        let runtime = NSStackView()
        runtime.orientation = .vertical
        runtime.alignment = .centerX
        runtime.spacing = 1.5
        let primary = NSTextField(labelWithString: "")
        let secondary = NSTextField(labelWithString: "")
        for label in [primary, secondary] {
            label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.lineBreakMode = .byTruncatingTail
            label.alignment = .center
            runtime.addArrangedSubview(label)
        }
        stack.addArrangedSubview(runtime)
        tiles.append(DeviceTile(descriptor: snapshot.descriptor, card: card, status: statusLabel,
                                runtime: runtime, primary: primary, secondary: secondary))

        card.bodyContainer.addSubview(stack)
        NSLayoutConstraint.activate([
            gauge.widthAnchor.constraint(equalToConstant: 64),
            gauge.heightAnchor.constraint(equalToConstant: 64),
            stack.topAnchor.constraint(equalTo: card.bodyContainer.topAnchor, constant: 12),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: card.bodyContainer.bottomAnchor, constant: -11),
            stack.leadingAnchor.constraint(equalTo: card.bodyContainer.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: card.bodyContainer.trailingAnchor, constant: -8),
        ])
        return card
    }

    private func makeManagedDeviceRow(for snapshot: DeviceSnapshot) -> NSView {
        let card = makeModule(cornerRadius: 20, opticsTier: .card)
        devicesDynamicModules.append(card)

        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 1

        let nameLabel = NSTextField(labelWithString: snapshot.descriptor.name)
        nameLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail

        let subLabel = NSTextField(labelWithString: "\(snapshot.descriptor.usbIdentifier) · \(snapshot.localizedStatusLabel)")
        subLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        subLabel.textColor = .secondaryLabelColor
        subLabel.lineBreakMode = .byTruncatingTail

        textStack.addArrangedSubview(nameLabel)
        textStack.addArrangedSubview(subLabel)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        row.addArrangedSubview(textStack)
        row.addArrangedSubview(spacer)

        if snapshot.state == .disconnected {
            let removeBtn = GlassActionButton(
                title: "移除",
                controlSize: .small,
                fontSize: 10.5,
                weight: .regular,
                isAccent: false,
                glassEnabled: glassButtonsEnabled,
                initialTransparency: currentTransparency,
                target: self,
                action: #selector(handleRemoveDeviceClicked(_:))
            )
            devicesDynamicGlassButtons.append(removeBtn)
            removeButtonToDeviceID[ObjectIdentifier(removeBtn)] = snapshot.descriptor.id
            row.addArrangedSubview(removeBtn)
        }

        let barLabel = NSTextField(labelWithString: "菜单栏")
        barLabel.font = .systemFont(ofSize: 10, weight: .regular)
        barLabel.textColor = .secondaryLabelColor

        let toggle = NSSwitch()
        toggle.controlSize = .mini
        toggle.state = snapshot.showInMenuBar ? .on : .off
        toggle.target = self
        toggle.action = #selector(handleDeviceVisibilitySwitchChanged(_:))
        switchToDeviceID[ObjectIdentifier(toggle)] = snapshot.descriptor.id
        deviceSwitchByID[snapshot.descriptor.id] = toggle

        row.addArrangedSubview(barLabel)
        row.addArrangedSubview(toggle)

        card.bodyContainer.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.bodyContainer.topAnchor, constant: 9),
            row.bottomAnchor.constraint(equalTo: card.bodyContainer.bottomAnchor, constant: -9),
            row.leadingAnchor.constraint(equalTo: card.bodyContainer.leadingAnchor, constant: 12),
            row.trailingAnchor.constraint(equalTo: card.bodyContainer.trailingAnchor, constant: -12),
        ])
        return card
    }

    // MARK: - Helpers

    private func applyPageVisibility() {
        let isDashboard = (currentPage == .dashboard)
        titleLabel.stringValue = currentPage.title
        backButton.isHidden = isDashboard
        refreshButton.isHidden = !isDashboard
        settingsButton.isHidden = !isDashboard

        // Only the current page participates in the window's layer tree. The
        // controller retains the controls and reinstalls their width on return.
        let activePage = container(for: currentPage)
        if activePage.superview !== rootStack {
            for old in allPageContainers where old.superview === rootStack {
                rootStack.removeArrangedSubview(old)
                old.removeFromSuperview()
            }
            rootStack.addArrangedSubview(activePage)
            activePage.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
        }
        dashboardContainer.isHidden = (currentPage != .dashboard)
        settingsRootContainer.isHidden = (currentPage != .settingsRoot)
        devicesSettingsContainer.isHidden = (currentPage != .settingsDevices)
        appearanceSettingsContainer.isHidden = (currentPage != .settingsAppearance)
        quickDropSettingsContainer.isHidden = (currentPage != .settingsQuickDrop)
    }

    private func makeSectionHeader(_ text: String) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 11, weight: .semibold)
        label.textColor = .secondaryLabelColor
        return label
    }

    private func makeDetailRow(label: String, value: String) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false

        let left = NSTextField(labelWithString: label)
        left.font = .systemFont(ofSize: 11, weight: .regular)
        left.textColor = .secondaryLabelColor
        left.lineBreakMode = .byTruncatingTail

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let right = NSTextField(labelWithString: value)
        right.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        right.textColor = .labelColor
        right.alignment = .right

        row.addArrangedSubview(left)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(right)
        return row
    }

    private func makeCardSwitchRow(label: String, toggle: NSSwitch) -> NSView {
        let row = NSStackView()
        row.orientation = .horizontal
        row.alignment = .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false

        let tf = NSTextField(labelWithString: label)
        tf.font = .systemFont(ofSize: 11.5, weight: .regular)
        tf.textColor = .labelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        row.addArrangedSubview(tf)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(toggle)
        return row
    }

    private func makeInlineDivider() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        return box
    }

    private func clearStack(_ stack: NSStackView) {
        for view in stack.arrangedSubviews {
            stack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }
    }

    private func formatLastUpdated(_ date: Date?) -> String {
        guard let date else { return "--" }
        let delta = Date().timeIntervalSince(date)
        if delta < 45 {
            return "刚刚"
        }
        return Self.timeFormatter.string(from: date)
    }

    // MARK: - Actions

    @objc private func handleRefreshClicked() {
        onRefresh()
    }

    @objc private func handleSettingsClicked() {
        showSettings()
    }

    @objc private func handleBackClicked() {
        navigateBack()
    }

    @objc private func handleQuitClicked() {
        onQuit()
    }

    @objc private func handleLayoutRadioSelected(_ sender: NSButton) {
        guard let layout = layoutButtonToLayout[ObjectIdentifier(sender)] else { return }
        // Update store directly without destroying radio buttons so native press animation stays intact
        store.layout = layout
    }

    @objc private func handleAppearanceModeChanged(_ sender: NSSegmentedControl) {
        let mode: AppearanceMode = (sender.selectedSegment == 0) ? .classicFrosted : .liquidGlass
        applyAppearanceModeSelection(mode, deferSurfaceSwap: isPopoverVisible && !AppleSpringMotion.reduceMotion)
    }

    private func applyAppearanceModeSelection(_ mode: AppearanceMode, deferSurfaceSwap: Bool) {
        pendingAppearanceSwapWorkItem?.cancel()
        pendingAppearanceSwapWorkItem = nil

        guard deferSurfaceSwap else {
            pendingAppearanceMode = nil
            store.appearanceMode = mode
            setAppearance(mode: mode, transparency: store.liquidGlassTransparency)
            return
        }

        // Persist intent in `pendingAppearanceMode` so closing before 160ms never loses the click;
        // let Apple's native macOS 27 NSSegmentedControl sliding glass pill complete (~160ms) before swap.
        pendingAppearanceMode = mode
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingAppearanceSwapWorkItem = nil
            guard let targetMode = self.pendingAppearanceMode else { return }
            self.pendingAppearanceMode = nil
            self.store.appearanceMode = targetMode
            self.setAppearance(mode: targetMode, transparency: self.store.liquidGlassTransparency)
        }
        pendingAppearanceSwapWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.16, execute: work)
    }

    @objc private func handleBlurSliderChanged(_ sender: NSSlider) {
        store.backdropBlur = sender.doubleValue
        blurValueLabel.stringValue = "\(Int((store.backdropBlur * 100).rounded()))%"
    }

    @objc private func handleGlassSliderChanged(_ sender: NSSlider) {
        let value = min(1.0, max(0.0, sender.doubleValue))
        // Live 1:1 update without calling reloadData() -> silky smooth 120fps drag preview
        store.liquidGlassTransparency = value
        setAppearance(mode: store.appearanceMode, transparency: value)
    }

    @objc private func handleDeviceVisibilitySwitchChanged(_ sender: NSSwitch) {
        guard let id = switchToDeviceID[ObjectIdentifier(sender)] else { return }
        // Update store directly WITHOUT rebuilding rows so NSSwitch's native macOS 27 sliding animation completes smoothly
        store.setShowInMenuBar(sender.state == .on, for: id)
    }

    @objc private func handleRemoveDeviceClicked(_ sender: AnyObject) {
        guard let id = removeButtonToDeviceID[ObjectIdentifier(sender)] else { return }
        removeManagedDevice(deviceID: id)
    }

    @objc private func handleLoginSwitchChanged() {
        let desired = (loginSwitch.state == .on)
        let ok = onToggleLoginItem(desired)
        if !ok {
            loginSwitch.state = desired ? .off : .on
        }
        let loginState = loginItemStatus()
        let wasHidden = loginHintLabel.isHidden
        if let hint = loginState.hint, !hint.isEmpty {
            loginHintLabel.stringValue = hint
            loginHintLabel.isHidden = false
        } else {
            loginHintLabel.isHidden = true
        }
        if wasHidden != loginHintLabel.isHidden {
            view.layoutSubtreeIfNeeded()
            lastReportedFittingHeight = fittingHeight()
            onAnimatedSizeChanged?()
        }
    }

    @objc private func handleLowBatterySwitchChanged() {
        store.lowBatteryAlertsEnabled = (lowBatterySwitch.state == .on)
    }

    @objc private func handleWidgetSyncSwitchChanged() {
        store.syncToMacOSBatteryWidget = (widgetSyncSwitch.state == .on)
    }

    @objc private func handleQuickDropSwitchChanged() {
        let enabled = (quickDropSwitch.state == .on)
        store.quickDropEnabled = enabled
        quickDropActionRow.isHidden = !enabled || onPickFilesForQuickDrop == nil
        let wasHidden = shareTargetsStack.isHidden
        shareTargetsStack.isHidden = !enabled
        updateQuickDropNavSummary()
        if wasHidden != shareTargetsStack.isHidden {
            view.layoutSubtreeIfNeeded()
            lastReportedFittingHeight = fittingHeight()
            onAnimatedSizeChanged?()
        }
    }

    @objc private func handleShareTargetSwitchChanged(_ sender: NSSwitch) {
        guard let target = switchToShareTarget[ObjectIdentifier(sender)] else { return }
        // Update store & summary in place so NSSwitch's native sliding animation is never interrupted
        store.setShareTargetEnabled(sender.state == .on, for: target)
        updateQuickDropNavSummary()
    }

    @objc private func handleOpenSharingSettingsClicked() {
        onOpenSharingSettings?()
    }

    @objc private func handleOpenShareHostAppClicked(_ sender: AnyObject) {
        guard let target = openAppButtonToShareTarget[ObjectIdentifier(sender)] else { return }
        onOpenShareHostApp?(target)
    }
}
