import AppKit
import BatteryCore
import QuartzCore

private final class SubtleCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.075 : 0.055).cgColor
            layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(0.13)
                : NSColor.labelColor.withAlphaComponent(0.075)).cgColor
        }
    }
}

/// Interactive pill card for the Dashboard Quick Drop entry with Apple Control Center Q-弹 spring press.
private final class InteractiveQuickDropRowView: NSView {
    var onClick: (() -> Void)?

    private var isHovered: Bool = false
    private var isPressed: Bool = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        translatesAutoresizingMaskIntoConstraints = false
        setupContent()
        updateColors()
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
        row.spacing = 6
        row.translatesAutoresizingMaskIntoConstraints = false

        let iconConfig = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
        let iconImg = NSImage(systemSymbolName: "paperplane.fill", accessibilityDescription: "隔空快传")?
            .withSymbolConfiguration(iconConfig)
        iconImg?.isTemplate = true
        let iconView = NSImageView()
        iconView.image = iconImg
        iconView.contentTintColor = .secondaryLabelColor

        let title = NSTextField(labelWithString: "隔空快传")
        title.font = .systemFont(ofSize: 11.5, weight: .medium)
        title.textColor = .labelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let actionHint = NSTextField(labelWithString: "选择文件")
        actionHint.font = .systemFont(ofSize: 10.5, weight: .regular)
        actionHint.textColor = .secondaryLabelColor

        let chevronConfig = NSImage.SymbolConfiguration(pointSize: 9, weight: .semibold)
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

        addSubview(row)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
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
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let alpha: CGFloat
            if isPressed {
                alpha = isDark ? 0.165 : 0.125
            } else if isHovered {
                alpha = isDark ? 0.115 : 0.09
            } else {
                alpha = isDark ? 0.075 : 0.055
            }
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
            layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(isHovered ? 0.22 : 0.13)
                : NSColor.labelColor.withAlphaComponent(isHovered ? 0.13 : 0.075)).cgColor
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateColors()
    }

    override func mouseExited(with event: NSEvent) {
        let wasPressed = isPressed
        isHovered = false
        isPressed = false
        updateColors()
        if wasPressed {
            AppleSpringMotion.animateRebound(view: self, toScale: 1.0)
        }
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateColors()
        AppleSpringMotion.animateSquish(view: self, scale: 0.962)
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        isPressed = false
        updateColors()
        AppleSpringMotion.animateRebound(view: self, toScale: 1.0)
        if inside {
            onClick?()
        }
    }
}

/// Control Center drill-down navigation card used on Settings Root (`设备管理`, `菜单栏与外观`, `隔空快传`).
private final class SettingsNavRowView: NSView {
    var onClick: (() -> Void)?

    private let iconBadge = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let accentColor: NSColor

    private var isHovered: Bool = false
    private var isPressed: Bool = false
    private var trackingArea: NSTrackingArea?

    init(symbolName: String, title: String, accentColor: NSColor) {
        self.accentColor = accentColor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 11
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        translatesAutoresizingMaskIntoConstraints = false

        setupContent(symbolName: symbolName, title: title)
        updateColors()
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
        iconBadge.layer?.cornerRadius = 12
        iconBadge.layer?.masksToBounds = true

        let iconConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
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
        row.spacing = 8
        row.setCustomSpacing(5, after: summaryLabel)
        row.translatesAutoresizingMaskIntoConstraints = false
        addSubview(row)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 40),
            iconBadge.widthAnchor.constraint(equalToConstant: 24),
            iconBadge.heightAnchor.constraint(equalToConstant: 24),
            iconView.centerXAnchor.constraint(equalTo: iconBadge.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBadge.centerYAnchor),
            row.centerYAnchor.constraint(equalTo: centerYAnchor),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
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
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let alpha: CGFloat
            if isPressed {
                alpha = isDark ? 0.165 : 0.125
            } else if isHovered {
                alpha = isDark ? 0.115 : 0.09
            } else {
                alpha = isDark ? 0.075 : 0.055
            }
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
            layer?.borderColor = (isDark
                ? NSColor.white.withAlphaComponent(isHovered ? 0.22 : 0.13)
                : NSColor.labelColor.withAlphaComponent(isHovered ? 0.13 : 0.075)).cgColor
            iconBadge.layer?.backgroundColor = accentColor.withAlphaComponent(isDark ? 0.22 : 0.14).cgColor
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateColors()
    }

    override func mouseExited(with event: NSEvent) {
        let wasPressed = isPressed
        isHovered = false
        isPressed = false
        updateColors()
        if wasPressed {
            AppleSpringMotion.animateRebound(view: self, toScale: 1.0)
        }
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateColors()
        AppleSpringMotion.animateSquish(view: self, scale: 0.962)
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        isPressed = false
        updateColors()
        AppleSpringMotion.animateRebound(view: self, toScale: 1.0)
        if inside {
            onClick?()
        }
    }
}

/// Apple Control Center inspired popover content with compact dual-horizon device cards,
/// unified daily active usage + sparkline card, Quick Drop entry, native Liquid Glass buttons
/// with Q-弹 spring physics, and a compact 2-level Control Center Settings hierarchy.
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

    public static let preferredWidth: CGFloat = 308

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
    public var onPageTransition: ((PageTransitionDirection) -> Void)?

    private var currentPage: Page = .dashboard
    private var glassButtonsEnabled: Bool

    private let rootStack = NSStackView()
    private let titleLabel = NSTextField(labelWithString: "Peripherals")
    private lazy var backButton = GlassActionButton(
        symbolName: "chevron.left",
        accessibilityDescription: "返回",
        diameter: 28,
        pointSize: 12,
        weight: .semibold,
        glassEnabled: glassButtonsEnabled,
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
        target: self,
        action: #selector(handleQuitClicked)
    )

    // Page 1: Dashboard
    private let dashboardContainer = NSStackView()
    private let cardsGridStack = NSStackView()
    private let activityCard = SubtleCardView()
    private let usageRowsStack = NSStackView()
    private let sparklineView = BatterySparklineView()
    private let emptyDetailsStack = NSStackView()
    private let quickDropActionRow = InteractiveQuickDropRowView()
    private let footerStatusLabel = NSTextField(labelWithString: "BatteryMonitor")

    // Page 2: Settings Root (Compact Control Center menu + General switches)
    private let settingsRootContainer = NSStackView()
    private let devicesNavRow = SettingsNavRowView(
        symbolName: "dot.radiowaves.left.and.right",
        title: "设备管理",
        accentColor: .controlAccentColor
    )
    private let appearanceNavRow = SettingsNavRowView(
        symbolName: "sparkles",
        title: "菜单栏与外观",
        accentColor: .systemIndigo
    )
    private let quickDropNavRow = SettingsNavRowView(
        symbolName: "paperplane.fill",
        title: "隔空快传",
        accentColor: .systemTeal
    )
    private let loginSwitch = NSSwitch()
    private let loginHintLabel = NSTextField(labelWithString: "")
    private let lowBatterySwitch = NSSwitch()
    private let widgetSyncSwitch = NSSwitch()

    // Page 3: Subpage — Device Management
    private let devicesSettingsContainer = NSStackView()
    private let managedDevicesStack = NSStackView()

    // Page 4: Subpage — Menu Bar & Appearance
    private let appearanceSettingsContainer = NSStackView()
    private let appearanceModeControl = NSSegmentedControl()
    private let transparencySliderSection = NSStackView()
    private let layoutStack = NSStackView()
    private let glassSlider = NSSlider()
    private let glassValueLabel = NSTextField(labelWithString: "75%")

    // Page 5: Subpage — Quick Drop
    private let quickDropSettingsContainer = NSStackView()
    private let quickDropSwitch = NSSwitch()
    private let shareTargetsStack = NSStackView()

    private var dynamicGlassButtons: [GlassActionButton] = []
    private var switchToDeviceID: [ObjectIdentifier: String] = [:]
    private var removeButtonToDeviceID: [ObjectIdentifier: String] = [:]
    private var layoutButtonToLayout: [ObjectIdentifier: MenuBarLayout] = [:]
    private var switchToShareTarget: [ObjectIdentifier: ShareTargetID] = [:]
    private var openAppButtonToShareTarget: [ObjectIdentifier: ShareTargetID] = [:]
    private var gaugesByDeviceID: [String: CircularGaugeView] = [:]
    private var isPopoverVisible: Bool = false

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

    // MARK: - Testing Hooks

    internal var currentPageTitleForTesting: String {
        currentPage.title
    }

    internal var isHeaderUsingNativeGlassButtonsForTesting: Bool {
        settingsButton.isUsingNativeGlassBezelForTesting && refreshButton.isUsingNativeGlassBezelForTesting
    }

    internal var isQuitButtonUsingNativeGlassForTesting: Bool {
        dashboardQuitButton.isUsingNativeGlassBezelForTesting && settingsQuitButton.isUsingNativeGlassBezelForTesting
    }

    internal func triggerQuickDropPickerForTesting() {
        onPickFilesForQuickDrop?()
    }

    internal func setAppearanceModeForTesting(_ mode: AppearanceMode) {
        appearanceModeControl.selectedSegment = (mode == .classicFrosted) ? 0 : 1
        handleAppearanceModeChanged(appearanceModeControl)
    }

    internal func setGlassSliderForTesting(_ value: Double) {
        glassSlider.doubleValue = value
        handleGlassSliderChanged(glassSlider)
    }

    internal var isTransparencySliderVisibleForTesting: Bool {
        !transparencySliderSection.isHidden
    }

    // MARK: - Lifecycle

    public override func loadView() {
        let container = NSView(frame: NSRect(x: 0, y: 0, width: Self.preferredWidth, height: 260))
        container.translatesAutoresizingMaskIntoConstraints = false
        self.view = container

        rootStack.orientation = .vertical
        rootStack.alignment = .leading
        rootStack.spacing = 10
        rootStack.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(rootStack)

        NSLayoutConstraint.activate([
            container.widthAnchor.constraint(equalToConstant: Self.preferredWidth),
            rootStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 13),
            rootStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            rootStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
        ])

        buildHeader()

        for pageView in allPageContainers {
            pageView.wantsLayer = true
            rootStack.addArrangedSubview(pageView)
        }

        buildDashboardContainer()
        buildSettingsRootContainer()
        buildDevicesSettingsContainer()
        buildAppearanceSettingsContainer()
        buildQuickDropSettingsContainer()

        applyPageVisibility()
        applyGlassButtonStyles()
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

        AppleSpringMotion.clearPageAnimations(on: allPageContainers + [titleLabel])
        currentPage = targetPage
        applyPageVisibility()
        rebuildAllContent()
        view.layoutSubtreeIfNeeded()

        if let onPageTransition {
            onPageTransition(direction)
        } else {
            onPreferredSizeChanged?()
        }

        if direction != .none {
            AppleSpringMotion.animatePageEntrance(
                view: container(for: targetPage),
                titleView: titleLabel,
                direction: direction
            )
        }
    }

    // MARK: - Live Appearance & Data API

    /// Updates native `.glass` button styling & appearance labels live in O(1) without rebuilding views.
    public func setAppearance(mode: AppearanceMode, transparency: Double) {
        let clamped = min(1.0, max(0.0, transparency))
        let targetSegment = (mode == .classicFrosted) ? 0 : 1
        if appearanceModeControl.segmentCount == 2 && appearanceModeControl.selectedSegment != targetSegment {
            appearanceModeControl.selectedSegment = targetSegment
        }
        updateGlassValueLabel(for: clamped)
        appearanceNavRow.setSummary(formatAppearanceSummary(mode: mode, transparency: clamped))

        let shouldHideSlider = (mode != .liquidGlass)
        if transparencySliderSection.isHidden != shouldHideSlider {
            transparencySliderSection.isHidden = shouldHideSlider
            view.layoutSubtreeIfNeeded()
            onAnimatedSizeChanged?()
        }

        let shouldUseGlass = (mode == .liquidGlass)
        if glassButtonsEnabled != shouldUseGlass {
            glassButtonsEnabled = shouldUseGlass
            applyGlassButtonStyles()
        }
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
        for gauge in gaugesByDeviceID.values {
            gauge.setAnimationsActive(visible)
        }
        if visible {
            applyGlassButtonStyles()
        } else {
            AppleSpringMotion.clearPageAnimations(on: allPageContainers + [titleLabel])
        }
    }

    public func playBatterySwapAnimation(deviceID: String, from oldLevel: Int, to newLevel: Int) {
        gaugesByDeviceID[deviceID]?.playBatterySwapSweep(from: oldLevel, to: newLevel)
    }

    public func reloadData() {
        rebuildAllContent()
        view.layoutSubtreeIfNeeded()
        onPreferredSizeChanged?()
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
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 7
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.wantsLayer = true
        titleLabel.font = .systemFont(ofSize: 13.5, weight: .semibold)
        titleLabel.textColor = .labelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        refreshButton.toolTip = "立即刷新"
        settingsButton.toolTip = "设置"

        headerRow.addArrangedSubview(backButton)
        headerRow.addArrangedSubview(titleLabel)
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
        dashboardContainer.spacing = 9
        dashboardContainer.translatesAutoresizingMaskIntoConstraints = false

        cardsGridStack.orientation = .vertical
        cardsGridStack.alignment = .leading
        cardsGridStack.spacing = 8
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
        usageTitle.font = .systemFont(ofSize: 10.5, weight: .semibold)
        usageTitle.textColor = .secondaryLabelColor

        let usageSpacer = NSView()
        usageSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let usageSub = NSTextField(labelWithString: "活跃时长")
        usageSub.font = .systemFont(ofSize: 9.5, weight: .regular)
        usageSub.textColor = .tertiaryLabelColor

        usageHeader.addArrangedSubview(usageTitle)
        usageHeader.addArrangedSubview(usageSpacer)
        usageHeader.addArrangedSubview(usageSub)

        usageRowsStack.orientation = .vertical
        usageRowsStack.alignment = .leading
        usageRowsStack.spacing = 4
        usageRowsStack.translatesAutoresizingMaskIntoConstraints = false

        let innerDivider = NSBox()
        innerDivider.boxType = .separator
        innerDivider.translatesAutoresizingMaskIntoConstraints = false

        sparklineView.drawsOwnBackground = false

        activityInner.addArrangedSubview(usageHeader)
        activityInner.addArrangedSubview(usageRowsStack)
        activityInner.addArrangedSubview(innerDivider)
        activityInner.addArrangedSubview(sparklineView)

        activityCard.addSubview(activityInner)
        NSLayoutConstraint.activate([
            activityInner.topAnchor.constraint(equalTo: activityCard.topAnchor, constant: 8),
            activityInner.bottomAnchor.constraint(equalTo: activityCard.bottomAnchor, constant: -6),
            activityInner.leadingAnchor.constraint(equalTo: activityCard.leadingAnchor, constant: 10),
            activityInner.trailingAnchor.constraint(equalTo: activityCard.trailingAnchor, constant: -10),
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

        let footerRow = NSStackView()
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.translatesAutoresizingMaskIntoConstraints = false

        footerStatusLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        footerStatusLabel.textColor = .tertiaryLabelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        footerRow.addArrangedSubview(footerStatusLabel)
        footerRow.addArrangedSubview(spacer)
        footerRow.addArrangedSubview(dashboardQuitButton)

        quickDropActionRow.onClick = { [weak self] in
            self?.onPickFilesForQuickDrop?()
        }

        dashboardContainer.addArrangedSubview(cardsGridStack)
        dashboardContainer.addArrangedSubview(activityCard)
        dashboardContainer.addArrangedSubview(emptyDetailsStack)
        dashboardContainer.addArrangedSubview(quickDropActionRow)
        dashboardContainer.addArrangedSubview(makeSeparator())
        dashboardContainer.addArrangedSubview(footerRow)

        NSLayoutConstraint.activate([
            dashboardContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            cardsGridStack.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            activityCard.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            emptyDetailsStack.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            quickDropActionRow.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
        ])
    }

    private func buildSettingsRootContainer() {
        settingsRootContainer.orientation = .vertical
        settingsRootContainer.alignment = .leading
        settingsRootContainer.spacing = 9
        settingsRootContainer.translatesAutoresizingMaskIntoConstraints = false

        // 1. Control Center Drill-Down Module Cards
        let navGroup = NSStackView(views: [devicesNavRow, appearanceNavRow, quickDropNavRow])
        navGroup.orientation = .vertical
        navGroup.alignment = .leading
        navGroup.spacing = 6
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

        // 2. Grouped General Toggles Card
        let generalHeader = makeSectionHeader("通用")

        let generalCard = SubtleCardView()
        let generalStack = NSStackView()
        generalStack.orientation = .vertical
        generalStack.alignment = .leading
        generalStack.spacing = 7
        generalStack.translatesAutoresizingMaskIntoConstraints = false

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

        generalStack.addArrangedSubview(loginRow)
        generalStack.addArrangedSubview(loginHintLabel)
        generalStack.addArrangedSubview(div1)
        generalStack.addArrangedSubview(lowBatteryRow)
        generalStack.addArrangedSubview(div2)
        generalStack.addArrangedSubview(widgetSyncRow)

        generalCard.addSubview(generalStack)
        NSLayoutConstraint.activate([
            generalStack.topAnchor.constraint(equalTo: generalCard.topAnchor, constant: 8),
            generalStack.bottomAnchor.constraint(equalTo: generalCard.bottomAnchor, constant: -8),
            generalStack.leadingAnchor.constraint(equalTo: generalCard.leadingAnchor, constant: 10),
            generalStack.trailingAnchor.constraint(equalTo: generalCard.trailingAnchor, constant: -10),
            loginRow.widthAnchor.constraint(equalTo: generalStack.widthAnchor),
            loginHintLabel.widthAnchor.constraint(equalTo: generalStack.widthAnchor),
            div1.widthAnchor.constraint(equalTo: generalStack.widthAnchor),
            lowBatteryRow.widthAnchor.constraint(equalTo: generalStack.widthAnchor),
            div2.widthAnchor.constraint(equalTo: generalStack.widthAnchor),
            widgetSyncRow.widthAnchor.constraint(equalTo: generalStack.widthAnchor),
        ])

        // 3. Footer Quit Action Pill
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
        settingsRootContainer.addArrangedSubview(generalHeader)
        settingsRootContainer.addArrangedSubview(generalCard)
        settingsRootContainer.addArrangedSubview(quitRow)
        settingsRootContainer.setCustomSpacing(5, after: generalHeader)

        NSLayoutConstraint.activate([
            settingsRootContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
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
        managedDevicesStack.spacing = 6
        managedDevicesStack.translatesAutoresizingMaskIntoConstraints = false

        let footnote = NSTextField(wrappingLabelWithString: "关闭菜单栏开关后仍可在面板内查看实时电量。")
        footnote.font = .systemFont(ofSize: 9.5, weight: .regular)
        footnote.textColor = .tertiaryLabelColor
        footnote.translatesAutoresizingMaskIntoConstraints = false

        devicesSettingsContainer.addArrangedSubview(managedDevicesStack)
        devicesSettingsContainer.addArrangedSubview(footnote)

        NSLayoutConstraint.activate([
            devicesSettingsContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            managedDevicesStack.widthAnchor.constraint(equalTo: devicesSettingsContainer.widthAnchor),
            footnote.widthAnchor.constraint(equalTo: devicesSettingsContainer.widthAnchor),
        ])
    }

    private func buildAppearanceSettingsContainer() {
        appearanceSettingsContainer.orientation = .vertical
        appearanceSettingsContainer.alignment = .leading
        appearanceSettingsContainer.spacing = 9
        appearanceSettingsContainer.translatesAutoresizingMaskIntoConstraints = false

        // 1. Appearance: Liquid Glass intensity slider at the top for live wallpaper preview
        let appearanceHeader = makeSectionHeader("外观")
        let glassCard = makeGlassIntensityCard()

        // 2. Menu Bar Style inside a clean grouped card
        let layoutHeader = makeSectionHeader("菜单栏样式")
        let layoutCard = SubtleCardView()

        layoutStack.orientation = .vertical
        layoutStack.alignment = .leading
        layoutStack.spacing = 6
        layoutStack.translatesAutoresizingMaskIntoConstraints = false
        layoutCard.addSubview(layoutStack)

        NSLayoutConstraint.activate([
            layoutStack.topAnchor.constraint(equalTo: layoutCard.topAnchor, constant: 8),
            layoutStack.bottomAnchor.constraint(equalTo: layoutCard.bottomAnchor, constant: -8),
            layoutStack.leadingAnchor.constraint(equalTo: layoutCard.leadingAnchor, constant: 10),
            layoutStack.trailingAnchor.constraint(equalTo: layoutCard.trailingAnchor, constant: -10),
        ])

        appearanceSettingsContainer.addArrangedSubview(appearanceHeader)
        appearanceSettingsContainer.addArrangedSubview(glassCard)
        appearanceSettingsContainer.addArrangedSubview(layoutHeader)
        appearanceSettingsContainer.addArrangedSubview(layoutCard)

        appearanceSettingsContainer.setCustomSpacing(5, after: appearanceHeader)
        appearanceSettingsContainer.setCustomSpacing(5, after: layoutHeader)

        NSLayoutConstraint.activate([
            appearanceSettingsContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            glassCard.widthAnchor.constraint(equalTo: appearanceSettingsContainer.widthAnchor),
            layoutCard.widthAnchor.constraint(equalTo: appearanceSettingsContainer.widthAnchor),
        ])
    }

    private func buildQuickDropSettingsContainer() {
        quickDropSettingsContainer.orientation = .vertical
        quickDropSettingsContainer.alignment = .leading
        quickDropSettingsContainer.spacing = 8
        quickDropSettingsContainer.translatesAutoresizingMaskIntoConstraints = false

        let masterCard = SubtleCardView()
        quickDropSwitch.controlSize = .small
        quickDropSwitch.target = self
        quickDropSwitch.action = #selector(handleQuickDropSwitchChanged)
        let masterRow = makeCardSwitchRow(label: "菜单栏拖拽与快传", toggle: quickDropSwitch)
        masterCard.addSubview(masterRow)

        NSLayoutConstraint.activate([
            masterRow.topAnchor.constraint(equalTo: masterCard.topAnchor, constant: 8),
            masterRow.bottomAnchor.constraint(equalTo: masterCard.bottomAnchor, constant: -8),
            masterRow.leadingAnchor.constraint(equalTo: masterCard.leadingAnchor, constant: 10),
            masterRow.trailingAnchor.constraint(equalTo: masterCard.trailingAnchor, constant: -10),
        ])

        shareTargetsStack.orientation = .vertical
        shareTargetsStack.alignment = .leading
        shareTargetsStack.spacing = 6
        shareTargetsStack.translatesAutoresizingMaskIntoConstraints = false

        quickDropSettingsContainer.addArrangedSubview(masterCard)
        quickDropSettingsContainer.addArrangedSubview(shareTargetsStack)

        NSLayoutConstraint.activate([
            quickDropSettingsContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            masterCard.widthAnchor.constraint(equalTo: quickDropSettingsContainer.widthAnchor),
            shareTargetsStack.widthAnchor.constraint(equalTo: quickDropSettingsContainer.widthAnchor),
        ])
    }

    private func makeGlassIntensityCard() -> NSView {
        let card = SubtleCardView()

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false

        // 1. Clean 2-mode native macOS 26/27 segmented control: Classic Frosted vs Pure Liquid Glass
        appearanceModeControl.segmentCount = 2
        appearanceModeControl.trackingMode = .selectOne
        appearanceModeControl.segmentDistribution = .fillEqually
        appearanceModeControl.controlSize = .regular
        appearanceModeControl.setLabel("经典磨砂", forSegment: 0)
        appearanceModeControl.setLabel(
            LiquidGlassSurfaceView.supportsNativeLiquidGlass ? "液态玻璃" : "通透磨砂",
            forSegment: 1
        )
        appearanceModeControl.selectedSegment = (store.appearanceMode == .classicFrosted) ? 0 : 1
        appearanceModeControl.target = self
        appearanceModeControl.action = #selector(handleAppearanceModeChanged(_:))
        appearanceModeControl.translatesAutoresizingMaskIntoConstraints = false

        // 2. Smooth Liquid Glass transparency slider (visible ONLY in Liquid Glass mode, zero cliff)
        transparencySliderSection.orientation = .vertical
        transparencySliderSection.alignment = .leading
        transparencySliderSection.spacing = 6
        transparencySliderSection.translatesAutoresizingMaskIntoConstraints = false

        let divider = makeInlineDivider()

        let topRow = NSStackView()
        topRow.orientation = .horizontal
        topRow.alignment = .centerY
        topRow.translatesAutoresizingMaskIntoConstraints = false

        let label = NSTextField(labelWithString: "玻璃透明度")
        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = .labelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        glassValueLabel.font = .monospacedDigitSystemFont(ofSize: 10.5, weight: .medium)
        glassValueLabel.textColor = .secondaryLabelColor
        glassValueLabel.alignment = .right

        topRow.addArrangedSubview(label)
        topRow.addArrangedSubview(spacer)
        topRow.addArrangedSubview(glassValueLabel)

        // Regular controlSize unlocks macOS 26/27's full Liquid Glass morphing pill slider thumb
        glassSlider.minValue = 0.0
        glassSlider.maxValue = 1.0
        glassSlider.doubleValue = store.liquidGlassTransparency
        glassSlider.isContinuous = true
        glassSlider.controlSize = .regular
        glassSlider.target = self
        glassSlider.action = #selector(handleGlassSliderChanged(_:))
        glassSlider.translatesAutoresizingMaskIntoConstraints = false

        let scaleRow = NSStackView()
        scaleRow.orientation = .horizontal
        scaleRow.alignment = .centerY
        scaleRow.translatesAutoresizingMaskIntoConstraints = false

        let leftHint = NSTextField(labelWithString: "更清晰")
        leftHint.font = .systemFont(ofSize: 9.5, weight: .regular)
        leftHint.textColor = .tertiaryLabelColor

        let scaleSpacer = NSView()
        scaleSpacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let rightHint = NSTextField(labelWithString: "更通透")
        rightHint.font = .systemFont(ofSize: 9.5, weight: .regular)
        rightHint.textColor = .tertiaryLabelColor

        scaleRow.addArrangedSubview(leftHint)
        scaleRow.addArrangedSubview(scaleSpacer)
        scaleRow.addArrangedSubview(rightHint)

        transparencySliderSection.addArrangedSubview(divider)
        transparencySliderSection.addArrangedSubview(topRow)
        transparencySliderSection.addArrangedSubview(glassSlider)
        transparencySliderSection.addArrangedSubview(scaleRow)
        transparencySliderSection.isHidden = (store.appearanceMode != .liquidGlass)

        stack.addArrangedSubview(appearanceModeControl)
        stack.addArrangedSubview(transparencySliderSection)

        card.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 9),
            stack.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -9),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 10),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -10),
            appearanceModeControl.widthAnchor.constraint(equalTo: stack.widthAnchor),
            transparencySliderSection.widthAnchor.constraint(equalTo: stack.widthAnchor),
            divider.widthAnchor.constraint(equalTo: transparencySliderSection.widthAnchor),
            topRow.widthAnchor.constraint(equalTo: transparencySliderSection.widthAnchor),
            glassSlider.widthAnchor.constraint(equalTo: transparencySliderSection.widthAnchor),
            scaleRow.widthAnchor.constraint(equalTo: transparencySliderSection.widthAnchor),
        ])
        updateGlassValueLabel(for: store.liquidGlassTransparency)
        return card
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
            return LiquidGlassSurfaceView.supportsNativeLiquidGlass ? "液态玻璃 · \(pct)%" : "通透 · \(pct)%"
        }
    }

    private func applyGlassButtonStyles() {
        let enabled = glassButtonsEnabled
        backButton.setGlassEnabled(enabled)
        refreshButton.setGlassEnabled(enabled)
        settingsButton.setGlassEnabled(enabled)
        dashboardQuitButton.setGlassEnabled(enabled)
        settingsQuitButton.setGlassEnabled(enabled)
        for btn in dynamicGlassButtons {
            btn.setGlassEnabled(enabled)
        }
    }

    // MARK: - Dynamic Rebuild

    private func rebuildAllContent() {
        let allDevices = store.devices
        rebuildDashboard(devices: allDevices)
        rebuildSettings(devices: allDevices)
    }

    private func rebuildDashboard(devices: [DeviceSnapshot]) {
        clearStack(cardsGridStack)
        clearStack(usageRowsStack)
        clearStack(emptyDetailsStack)
        gaugesByDeviceID.removeAll()
        quickDropActionRow.isHidden = !store.quickDropEnabled || onPickFilesForQuickDrop == nil

        if devices.isEmpty {
            let emptyCard = SubtleCardView()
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
            emptyCard.addSubview(emptyStack)
            NSLayoutConstraint.activate([
                emptyStack.topAnchor.constraint(equalTo: emptyCard.topAnchor, constant: 16),
                emptyStack.bottomAnchor.constraint(equalTo: emptyCard.bottomAnchor, constant: -16),
                emptyStack.leadingAnchor.constraint(equalTo: emptyCard.leadingAnchor, constant: 10),
                emptyStack.trailingAnchor.constraint(equalTo: emptyCard.trailingAnchor, constant: -10),
            ])
            cardsGridStack.addArrangedSubview(emptyCard)
            emptyCard.widthAnchor.constraint(equalTo: cardsGridStack.widthAnchor).isActive = true

            activityCard.isHidden = true
            emptyDetailsStack.isHidden = false
            let driverRow = makeDetailRow(label: "支持驱动", value: "Rongyuan 2.4G / Xiaomi 4 Pro")
            emptyDetailsStack.addArrangedSubview(driverRow)
            driverRow.widthAnchor.constraint(equalTo: emptyDetailsStack.widthAnchor).isActive = true
            footerStatusLabel.stringValue = "BatteryMonitor"
            return
        }

        // Pair cards into balanced 2-column rows
        var idx = 0
        while idx < devices.count {
            let row = NSStackView()
            row.orientation = .horizontal
            row.distribution = .fillEqually
            row.spacing = 8
            row.translatesAutoresizingMaskIntoConstraints = false

            let leftCard = makeDeviceCard(for: devices[idx])
            row.addArrangedSubview(leftCard)
            if idx + 1 < devices.count {
                let rightCard = makeDeviceCard(for: devices[idx + 1])
                row.addArrangedSubview(rightCard)
            }
            cardsGridStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: cardsGridStack.widthAnchor).isActive = true
            idx += 2
        }

        // Unified Activity Card: per-device today's active usage + sparkline
        activityCard.isHidden = false
        emptyDetailsStack.isHidden = true
        for device in devices {
            let row = makeUsageRow(for: device)
            usageRowsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: usageRowsStack.widthAnchor).isActive = true
        }
        sparklineView.update(devices: devices)

        let latestUpdate = devices.compactMap(\.lastUpdated).max()
        footerStatusLabel.stringValue = "上次更新 \(formatLastUpdated(latestUpdate))"
    }

    private func rebuildSettings(devices: [DeviceSnapshot]) {
        clearStack(managedDevicesStack)
        clearStack(layoutStack)
        clearStack(shareTargetsStack)
        dynamicGlassButtons.removeAll()
        switchToDeviceID.removeAll()
        removeButtonToDeviceID.removeAll()
        layoutButtonToLayout.removeAll()
        switchToShareTarget.removeAll()
        openAppButtonToShareTarget.removeAll()

        // Settings Root live summaries
        devicesNavRow.setSummary(devices.isEmpty ? "无设备" : "\(devices.count) 台设备")
        appearanceNavRow.setSummary(formatAppearanceSummary(mode: store.appearanceMode, transparency: store.liquidGlassTransparency))
        if !store.quickDropEnabled {
            quickDropNavRow.setSummary("已关闭")
        } else {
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

        // Subpage 1: Devices
        if devices.isEmpty {
            let emptyCard = SubtleCardView()
            let empty = NSTextField(labelWithString: "插入 2.4G 接收器后自动发现设备")
            empty.font = .systemFont(ofSize: 11, weight: .regular)
            empty.textColor = .secondaryLabelColor
            empty.alignment = .center
            empty.translatesAutoresizingMaskIntoConstraints = false
            emptyCard.addSubview(empty)
            NSLayoutConstraint.activate([
                empty.topAnchor.constraint(equalTo: emptyCard.topAnchor, constant: 14),
                empty.bottomAnchor.constraint(equalTo: emptyCard.bottomAnchor, constant: -14),
                empty.leadingAnchor.constraint(equalTo: emptyCard.leadingAnchor, constant: 10),
                empty.trailingAnchor.constraint(equalTo: emptyCard.trailingAnchor, constant: -10),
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

        // Subpage 2: Menu Bar & Appearance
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

        appearanceModeControl.selectedSegment = (store.appearanceMode == .classicFrosted) ? 0 : 1
        transparencySliderSection.isHidden = (store.appearanceMode != .liquidGlass)
        glassSlider.doubleValue = store.liquidGlassTransparency
        updateGlassValueLabel(for: store.liquidGlassTransparency)

        // General switches on Settings Root
        let loginState = loginItemStatus()
        loginSwitch.state = loginState.enabled ? .on : .off
        if let hint = loginState.hint, !hint.isEmpty {
            loginHintLabel.stringValue = hint
            loginHintLabel.isHidden = false
        } else {
            loginHintLabel.isHidden = true
        }

        lowBatterySwitch.state = store.lowBatteryAlertsEnabled ? .on : .off
        widgetSyncSwitch.state = store.syncToMacOSBatteryWidget ? .on : .off

        // Subpage 3: Quick Drop targets
        quickDropSwitch.state = store.quickDropEnabled ? .on : .off
        shareTargetsStack.isHidden = !store.quickDropEnabled
        if store.quickDropEnabled {
            for target in ShareTargetID.nativeTargets {
                let row = makeShareTargetSettingRow(for: target)
                shareTargetsStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: shareTargetsStack.widthAnchor).isActive = true
            }

            let expHeader = NSTextField(labelWithString: "实验性")
            expHeader.font = .systemFont(ofSize: 10, weight: .semibold)
            expHeader.textColor = .tertiaryLabelColor
            shareTargetsStack.addArrangedSubview(expHeader)
            shareTargetsStack.setCustomSpacing(4, after: expHeader)

            for target in ShareTargetID.experimentalTargets {
                let row = makeShareTargetSettingRow(for: target)
                shareTargetsStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: shareTargetsStack.widthAnchor).isActive = true
            }

            let expFootnote = NSTextField(wrappingLabelWithString: "需先打开对应软件并连接手机；OPPO 暂不支持文件夹。")
            expFootnote.font = .systemFont(ofSize: 9.5, weight: .regular)
            expFootnote.textColor = .tertiaryLabelColor
            expFootnote.translatesAutoresizingMaskIntoConstraints = false
            shareTargetsStack.addArrangedSubview(expFootnote)
            expFootnote.widthAnchor.constraint(equalTo: shareTargetsStack.widthAnchor).isActive = true
        }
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
        idLabel.textColor = .tertiaryLabelColor
        idLabel.setContentHuggingPriority(.required, for: .horizontal)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let durationText: String
        if snapshot.todayActiveSeconds >= 60 {
            durationText = DeviceUsageFormatter.formatDuration(snapshot.todayActiveSeconds)
        } else if snapshot.state == .online {
            durationText = "< 1分钟"
        } else {
            durationText = "--"
        }

        let valueLabel = NSTextField(labelWithString: durationText)
        valueLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .medium)
        valueLabel.textColor = snapshot.todayActiveSeconds >= 60 ? .labelColor : .tertiaryLabelColor
        valueLabel.alignment = .right
        valueLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        row.addArrangedSubview(iconView)
        row.addArrangedSubview(nameLabel)
        row.addArrangedSubview(idLabel)
        row.addArrangedSubview(spacer)
        row.addArrangedSubview(valueLabel)

        var tips = ["今日活跃使用：\(snapshot.todayActiveSeconds >= 60 ? DeviceUsageFormatter.formatDuration(snapshot.todayActiveSeconds) : (snapshot.state == .online ? "不足 1 分钟" : "暂无记录"))"]
        if snapshot.yesterdayActiveSeconds >= 60 {
            tips.append("昨日活跃使用：\(DeviceUsageFormatter.formatDuration(snapshot.yesterdayActiveSeconds))")
        }
        tips.append("仅基于设备在线状态 O(1) 统计，不监听键鼠输入")
        row.toolTip = tips.joined(separator: "\n")

        return row
    }

    private func makeShareTargetSettingRow(for target: ShareTargetID) -> NSView {
        let card = SubtleCardView()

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
                target: self,
                action: #selector(handleOpenSharingSettingsClicked)
            )
            dynamicGlassButtons.append(enableBtn)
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
                target: self,
                action: #selector(handleOpenShareHostAppClicked(_:))
            )
            dynamicGlassButtons.append(openBtn)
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
        row.addArrangedSubview(toggle)

        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -9),
        ])
        return card
    }

    private func makeExperimentalTagView() -> NSView {
        let pill = SubtleCardView()
        pill.layer?.cornerRadius = 3.5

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
        let card = SubtleCardView()

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 4
        stack.translatesAutoresizingMaskIntoConstraints = false

        let gauge = CircularGaugeView()
        gauge.update(
            level: snapshot.level,
            state: snapshot.state,
            isCharging: snapshot.isCharging,
            isWired: snapshot.isWired
        )
        gauge.setAnimationsActive(isPopoverVisible)
        gaugesByDeviceID[snapshot.descriptor.id] = gauge

        let nameLabel = NSTextField(labelWithString: snapshot.descriptor.name)
        nameLabel.font = .systemFont(ofSize: 12, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        nameLabel.alignment = .center

        let statusLabel = NSTextField(labelWithString: snapshot.localizedStatusLabel)
        statusLabel.font = .systemFont(ofSize: 10, weight: .regular)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center

        stack.addArrangedSubview(gauge)
        stack.addArrangedSubview(nameLabel)
        stack.addArrangedSubview(statusLabel)

        if let estimate = snapshot.drainEstimate {
            let runtimeStack = NSStackView()
            runtimeStack.orientation = .vertical
            runtimeStack.alignment = .centerX
            runtimeStack.spacing = 1.5
            if let continuousText = estimate.compactContinuousLabel {
                let continuousLabel = NSTextField(labelWithString: continuousText)
                continuousLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
                continuousLabel.textColor = .tertiaryLabelColor
                continuousLabel.lineBreakMode = .byTruncatingTail
                continuousLabel.alignment = .center
                runtimeStack.addArrangedSubview(continuousLabel)
            }
            if let realWorldText = estimate.compactRealWorldLabel {
                let realWorldLabel = NSTextField(labelWithString: realWorldText)
                realWorldLabel.font = .monospacedDigitSystemFont(ofSize: 9.5, weight: .regular)
                realWorldLabel.textColor = .tertiaryLabelColor
                realWorldLabel.lineBreakMode = .byTruncatingTail
                realWorldLabel.alignment = .center
                runtimeStack.addArrangedSubview(realWorldLabel)
            }
            stack.addArrangedSubview(runtimeStack)
            card.toolTip = "\(snapshot.descriptor.transportLabel) · \(snapshot.descriptor.usbIdentifier)\n\(estimate.tooltipText)"
        } else if snapshot.state == .online && !snapshot.isCharging {
            let learningLabel = NSTextField(labelWithString: "统计耗电中")
            learningLabel.font = .systemFont(ofSize: 9.5, weight: .regular)
            learningLabel.textColor = .tertiaryLabelColor
            learningLabel.alignment = .center
            stack.addArrangedSubview(learningLabel)
            card.toolTip = "\(snapshot.descriptor.transportLabel) · \(snapshot.descriptor.usbIdentifier)\n收集到有效电量下降后将估算连续使用时长，跨日后自动估算实际待机时长"
        }

        card.addSubview(stack)
        NSLayoutConstraint.activate([
            gauge.widthAnchor.constraint(equalToConstant: 64),
            gauge.heightAnchor.constraint(equalToConstant: 64),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 11),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: card.bottomAnchor, constant: -10),
            stack.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            stack.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
        ])
        return card
    }

    private func makeManagedDeviceRow(for snapshot: DeviceSnapshot) -> NSView {
        let card = SubtleCardView()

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
                target: self,
                action: #selector(handleRemoveDeviceClicked(_:))
            )
            dynamicGlassButtons.append(removeBtn)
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

        row.addArrangedSubview(barLabel)
        row.addArrangedSubview(toggle)

        card.addSubview(row)
        NSLayoutConstraint.activate([
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 7),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -7),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -9),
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

    private func makeSeparator() -> NSBox {
        let box = NSBox()
        box.boxType = .separator
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: Self.preferredWidth - 28).isActive = true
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
        store.layout = layout
        reloadData()
    }

    @objc private func handleAppearanceModeChanged(_ sender: NSSegmentedControl) {
        let mode: AppearanceMode = (sender.selectedSegment == 0) ? .classicFrosted : .liquidGlass
        store.appearanceMode = mode
        setAppearance(mode: mode, transparency: store.liquidGlassTransparency)
    }

    @objc private func handleGlassSliderChanged(_ sender: NSSlider) {
        let value = min(1.0, max(0.0, sender.doubleValue))
        // Live 1:1 update without calling reloadData() -> silky smooth 120fps drag preview
        store.liquidGlassTransparency = value
        setAppearance(mode: store.appearanceMode, transparency: value)
    }

    @objc private func handleDeviceVisibilitySwitchChanged(_ sender: NSSwitch) {
        guard let id = switchToDeviceID[ObjectIdentifier(sender)] else { return }
        setDeviceMenuBarVisibility(deviceID: id, visible: sender.state == .on)
    }

    @objc private func handleRemoveDeviceClicked(_ sender: NSButton) {
        guard let id = removeButtonToDeviceID[ObjectIdentifier(sender)] else { return }
        removeManagedDevice(deviceID: id)
    }

    @objc private func handleLoginSwitchChanged() {
        let desired = (loginSwitch.state == .on)
        let ok = onToggleLoginItem(desired)
        if !ok {
            loginSwitch.state = desired ? .off : .on
        }
        reloadData()
    }

    @objc private func handleLowBatterySwitchChanged() {
        store.lowBatteryAlertsEnabled = (lowBatterySwitch.state == .on)
    }

    @objc private func handleWidgetSyncSwitchChanged() {
        store.syncToMacOSBatteryWidget = (widgetSyncSwitch.state == .on)
    }

    @objc private func handleQuickDropSwitchChanged() {
        store.quickDropEnabled = (quickDropSwitch.state == .on)
        reloadData()
    }

    @objc private func handleShareTargetSwitchChanged(_ sender: NSSwitch) {
        guard let target = switchToShareTarget[ObjectIdentifier(sender)] else { return }
        store.setShareTargetEnabled(sender.state == .on, for: target)
        reloadData()
    }

    @objc private func handleOpenSharingSettingsClicked() {
        onOpenSharingSettings?()
    }

    @objc private func handleOpenShareHostAppClicked(_ sender: NSButton) {
        guard let target = openAppButtonToShareTarget[ObjectIdentifier(sender)] else { return }
        onOpenShareHostApp?(target)
    }
}
