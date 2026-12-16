import AppKit
import BatteryCore

private final class SubtleCardView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.055).cgColor
    }
}

private final class InteractiveQuickDropRowView: NSView {
    var onClick: (() -> Void)?

    private var isHovered: Bool = false
    private var isPressed: Bool = false
    private var trackingArea: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.masksToBounds = true
        translatesAutoresizingMaskIntoConstraints = false
        setupContent()
        updateBackground()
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

        let iconConfig = NSImage.SymbolConfiguration(pointSize: 11, weight: .medium)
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
            heightAnchor.constraint(equalToConstant: 32),
            row.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 9),
            row.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -9),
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
        updateBackground()
    }

    private func updateBackground() {
        let alpha: CGFloat
        if isPressed {
            alpha = 0.12
        } else if isHovered {
            alpha = 0.09
        } else {
            alpha = 0.055
        }
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
        }
    }

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateBackground()
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isPressed = false
        updateBackground()
    }

    override func mouseDown(with event: NSEvent) {
        isPressed = true
        updateBackground()
    }

    override func mouseUp(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = bounds.contains(pt)
        isPressed = false
        updateBackground()
        if inside {
            onClick?()
        }
    }
}

/// Stats-style frosted-glass popover content with a clean Dashboard view and an in-place
/// Settings & Multi-Device Management control page.
public final class PopoverContentViewController: NSViewController {
    private enum Page {
        case dashboard
        case settings
    }

    public static let preferredWidth: CGFloat = 288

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

    private var currentPage: Page = .dashboard

    private let rootStack = NSStackView()
    private let titleLabel = NSTextField(labelWithString: "Peripherals")
    private let refreshButton = NSButton()
    private let settingsButton = NSButton()
    private let backButton = NSButton()

    private let dashboardContainer = NSStackView()
    private let cardsGridStack = NSStackView()
    private let sparklineView = BatterySparklineView()
    private let detailsStack = NSStackView()
    private let quickDropActionRow = InteractiveQuickDropRowView()

    private let settingsContainer = NSStackView()
    private let managedDevicesStack = NSStackView()
    private let layoutStack = NSStackView()
    private let quickDropSwitch = NSSwitch()
    private let shareTargetsStack = NSStackView()
    private let loginSwitch = NSSwitch()
    private let loginHintLabel = NSTextField(labelWithString: "")
    private let lowBatterySwitch = NSSwitch()
    private let widgetSyncSwitch = NSSwitch()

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

    internal func triggerQuickDropPickerForTesting() {
        onPickFilesForQuickDrop?()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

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
            rootStack.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
            rootStack.bottomAnchor.constraint(equalTo: container.bottomAnchor, constant: -12),
            rootStack.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 14),
            rootStack.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -14),
        ])

        buildHeader()
        rootStack.addArrangedSubview(makeSeparator())
        rootStack.addArrangedSubview(dashboardContainer)
        rootStack.addArrangedSubview(settingsContainer)
        buildDashboardContainer()
        buildSettingsContainer()

        applyPageVisibility()
        reloadData()
    }

    public func showDashboard() {
        currentPage = .dashboard
        applyPageVisibility()
        reloadData()
    }

    public func showSettings() {
        currentPage = .settings
        applyPageVisibility()
        reloadData()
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
    }

    public func playBatterySwapAnimation(deviceID: String, from oldLevel: Int, to newLevel: Int) {
        gaugesByDeviceID[deviceID]?.playBatterySwapSweep(from: oldLevel, to: newLevel)
    }

    public func reloadData() {
        let allDevices = store.devices
        rebuildDashboard(devices: allDevices)
        rebuildSettings(devices: allDevices)
        view.layoutSubtreeIfNeeded()
        onPreferredSizeChanged?()
    }

    public func fittingHeight() -> CGFloat {
        view.layoutSubtreeIfNeeded()
        return max(160, ceil(view.fittingSize.height))
    }

    // MARK: - Build Static Chrome

    private func buildHeader() {
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.spacing = 6
        headerRow.translatesAutoresizingMaskIntoConstraints = false

        backButton.bezelStyle = .inline
        backButton.isBordered = false
        backButton.image = NSImage(systemSymbolName: "chevron.left", accessibilityDescription: "返回")
        backButton.contentTintColor = .secondaryLabelColor
        backButton.target = self
        backButton.action = #selector(handleBackClicked)

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.textColor = .labelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        refreshButton.bezelStyle = .inline
        refreshButton.isBordered = false
        refreshButton.image = NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "刷新")
        refreshButton.contentTintColor = .secondaryLabelColor
        refreshButton.toolTip = "立即刷新"
        refreshButton.target = self
        refreshButton.action = #selector(handleRefreshClicked)

        settingsButton.bezelStyle = .inline
        settingsButton.isBordered = false
        settingsButton.image = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "设置")
        settingsButton.contentTintColor = .secondaryLabelColor
        settingsButton.toolTip = "设备与设置"
        settingsButton.target = self
        settingsButton.action = #selector(handleSettingsClicked)

        headerRow.addArrangedSubview(backButton)
        headerRow.addArrangedSubview(titleLabel)
        headerRow.addArrangedSubview(spacer)
        headerRow.addArrangedSubview(refreshButton)
        headerRow.addArrangedSubview(settingsButton)

        rootStack.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: rootStack.widthAnchor).isActive = true
    }

    private func buildDashboardContainer() {
        dashboardContainer.orientation = .vertical
        dashboardContainer.alignment = .leading
        dashboardContainer.spacing = 10
        dashboardContainer.translatesAutoresizingMaskIntoConstraints = false

        cardsGridStack.orientation = .vertical
        cardsGridStack.alignment = .leading
        cardsGridStack.spacing = 8
        cardsGridStack.translatesAutoresizingMaskIntoConstraints = false

        detailsStack.orientation = .vertical
        detailsStack.alignment = .leading
        detailsStack.spacing = 5
        detailsStack.translatesAutoresizingMaskIntoConstraints = false

        let footerRow = NSStackView()
        footerRow.orientation = .horizontal
        footerRow.alignment = .centerY
        footerRow.translatesAutoresizingMaskIntoConstraints = false

        let versionLabel = NSTextField(labelWithString: "BatteryMonitor")
        versionLabel.font = .systemFont(ofSize: 10.5, weight: .regular)
        versionLabel.textColor = .tertiaryLabelColor

        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let quitBtn = makeMinimalTextButton(title: "退出", action: #selector(handleQuitClicked))

        footerRow.addArrangedSubview(versionLabel)
        footerRow.addArrangedSubview(spacer)
        footerRow.addArrangedSubview(quitBtn)

        quickDropActionRow.onClick = { [weak self] in
            self?.onPickFilesForQuickDrop?()
        }

        dashboardContainer.addArrangedSubview(cardsGridStack)
        dashboardContainer.addArrangedSubview(sparklineView)
        dashboardContainer.addArrangedSubview(makeSeparator())
        dashboardContainer.addArrangedSubview(detailsStack)
        dashboardContainer.addArrangedSubview(quickDropActionRow)
        dashboardContainer.addArrangedSubview(makeSeparator())
        dashboardContainer.addArrangedSubview(footerRow)

        NSLayoutConstraint.activate([
            dashboardContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            cardsGridStack.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            sparklineView.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            sparklineView.heightAnchor.constraint(equalToConstant: 48),
            detailsStack.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            quickDropActionRow.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
            footerRow.widthAnchor.constraint(equalTo: dashboardContainer.widthAnchor),
        ])
    }

    private func buildSettingsContainer() {
        settingsContainer.orientation = .vertical
        settingsContainer.alignment = .leading
        settingsContainer.spacing = 10
        settingsContainer.translatesAutoresizingMaskIntoConstraints = false

        // 1. Multi-device management section
        settingsContainer.addArrangedSubview(makeSectionHeader("设备管理"))
        managedDevicesStack.orientation = .vertical
        managedDevicesStack.alignment = .leading
        managedDevicesStack.spacing = 6
        managedDevicesStack.translatesAutoresizingMaskIntoConstraints = false
        settingsContainer.addArrangedSubview(managedDevicesStack)
        settingsContainer.addArrangedSubview(makeSeparator())

        // 2. Menu bar layout picker
        settingsContainer.addArrangedSubview(makeSectionHeader("菜单栏样式"))
        layoutStack.orientation = .vertical
        layoutStack.alignment = .leading
        layoutStack.spacing = 4
        layoutStack.translatesAutoresizingMaskIntoConstraints = false
        settingsContainer.addArrangedSubview(layoutStack)
        settingsContainer.addArrangedSubview(makeSeparator())

        // 3. General toggles (Login item + 20/10/5% Low battery notifications)
        settingsContainer.addArrangedSubview(makeSectionHeader("通用"))

        loginSwitch.controlSize = .mini
        loginSwitch.target = self
        loginSwitch.action = #selector(handleLoginSwitchChanged)
        settingsContainer.addArrangedSubview(makeSwitchRow(label: "登录时启动", toggle: loginSwitch))

        loginHintLabel.font = .systemFont(ofSize: 10, weight: .regular)
        loginHintLabel.textColor = .tertiaryLabelColor
        loginHintLabel.lineBreakMode = .byWordWrapping
        loginHintLabel.maximumNumberOfLines = 2
        loginHintLabel.isHidden = true
        settingsContainer.addArrangedSubview(loginHintLabel)

        lowBatterySwitch.controlSize = .mini
        lowBatterySwitch.target = self
        lowBatterySwitch.action = #selector(handleLowBatterySwitchChanged)
        settingsContainer.addArrangedSubview(makeSwitchRow(label: "低电量提醒 (20% / 10% / 5%)", toggle: lowBatterySwitch))

        widgetSyncSwitch.controlSize = .mini
        widgetSyncSwitch.target = self
        widgetSyncSwitch.action = #selector(handleWidgetSyncSwitchChanged)
        settingsContainer.addArrangedSubview(makeSwitchRow(label: "同步到 macOS 电池小组件", toggle: widgetSyncSwitch))

        settingsContainer.addArrangedSubview(makeSeparator())

        // 4. Cross-Device Quick Drop settings
        settingsContainer.addArrangedSubview(makeSectionHeader("隔空快传"))

        quickDropSwitch.controlSize = .mini
        quickDropSwitch.target = self
        quickDropSwitch.action = #selector(handleQuickDropSwitchChanged)
        settingsContainer.addArrangedSubview(makeSwitchRow(label: "菜单栏拖拽与快传", toggle: quickDropSwitch))

        shareTargetsStack.orientation = .vertical
        shareTargetsStack.alignment = .leading
        shareTargetsStack.spacing = 6
        shareTargetsStack.translatesAutoresizingMaskIntoConstraints = false
        settingsContainer.addArrangedSubview(shareTargetsStack)

        settingsContainer.addArrangedSubview(makeSeparator())

        let quitBtn = makeMinimalTextButton(title: "退出 BatteryMonitor", action: #selector(handleQuitClicked))
        settingsContainer.addArrangedSubview(quitBtn)

        NSLayoutConstraint.activate([
            settingsContainer.widthAnchor.constraint(equalTo: rootStack.widthAnchor),
            managedDevicesStack.widthAnchor.constraint(equalTo: settingsContainer.widthAnchor),
            layoutStack.widthAnchor.constraint(equalTo: settingsContainer.widthAnchor),
            shareTargetsStack.widthAnchor.constraint(equalTo: settingsContainer.widthAnchor),
        ])
    }

    // MARK: - Dynamic Rebuild

    private func rebuildDashboard(devices: [DeviceSnapshot]) {
        clearStack(cardsGridStack)
        clearStack(detailsStack)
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

            sparklineView.isHidden = true
            detailsStack.addArrangedSubview(makeDetailRow(label: "支持驱动", value: "Rongyuan 2.4G / Xiaomi 4 Pro"))
            return
        }

        // Pair cards into 2-column rows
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

        sparklineView.isHidden = false
        sparklineView.update(devices: devices)

        for device in devices {
            let valueText: String
            if device.state == .disconnected {
                valueText = "未连接"
            } else if device.state == .online && device.isWired {
                valueText = "USB 有线 · \(device.descriptor.usbIdentifier)"
            } else {
                valueText = "\(device.descriptor.transportLabel) · \(device.descriptor.usbIdentifier)"
            }
            let row = makeDetailRow(label: device.descriptor.name, value: valueText)
            detailsStack.addArrangedSubview(row)
            row.widthAnchor.constraint(equalTo: detailsStack.widthAnchor).isActive = true
        }

        let latestUpdate = devices.compactMap(\.lastUpdated).max()
        let updateRow = makeDetailRow(label: "上次更新", value: formatLastUpdated(latestUpdate))
        detailsStack.addArrangedSubview(updateRow)
        updateRow.widthAnchor.constraint(equalTo: detailsStack.widthAnchor).isActive = true
    }

    private func rebuildSettings(devices: [DeviceSnapshot]) {
        clearStack(managedDevicesStack)
        clearStack(layoutStack)
        clearStack(shareTargetsStack)
        switchToDeviceID.removeAll()
        removeButtonToDeviceID.removeAll()
        layoutButtonToLayout.removeAll()
        switchToShareTarget.removeAll()
        openAppButtonToShareTarget.removeAll()

        if devices.isEmpty {
            let empty = NSTextField(labelWithString: "插入 2.4G 接收器后自动发现设备")
            empty.font = .systemFont(ofSize: 11, weight: .regular)
            empty.textColor = .secondaryLabelColor
            managedDevicesStack.addArrangedSubview(empty)
        } else {
            for device in devices {
                let row = makeManagedDeviceRow(for: device)
                managedDevicesStack.addArrangedSubview(row)
                row.widthAnchor.constraint(equalTo: managedDevicesStack.widthAnchor).isActive = true
            }
        }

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
            let enableBtn = NSButton()
            enableBtn.bezelStyle = .inline
            enableBtn.isBordered = false
            enableBtn.title = "去开启"
            enableBtn.font = .systemFont(ofSize: 10.5, weight: .medium)
            enableBtn.contentTintColor = .controlAccentColor
            enableBtn.target = self
            enableBtn.action = #selector(handleOpenSharingSettingsClicked)
            row.addArrangedSubview(enableBtn)
        } else if (availability == .appNotRunning || availability == .deviceNotConnected),
                  onOpenShareHostApp != nil {
            let openBtn = NSButton()
            openBtn.bezelStyle = .inline
            openBtn.isBordered = false
            openBtn.title = "打开"
            openBtn.font = .systemFont(ofSize: 10.5, weight: .medium)
            openBtn.contentTintColor = .controlAccentColor
            openBtn.target = self
            openBtn.action = #selector(handleOpenShareHostAppClicked(_:))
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
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 5),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -5),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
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
        nameLabel.font = .systemFont(ofSize: 11.5, weight: .medium)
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
            card.toolTip = estimate.tooltipText
        } else if snapshot.state == .online && !snapshot.isCharging {
            let learningLabel = NSTextField(labelWithString: "统计耗电中")
            learningLabel.font = .systemFont(ofSize: 9.5, weight: .regular)
            learningLabel.textColor = .tertiaryLabelColor
            learningLabel.alignment = .center
            stack.addArrangedSubview(learningLabel)
            card.toolTip = "收集到有效电量下降后将估算连续使用时长，跨日后自动估算实际可用天数"
        }

        card.addSubview(stack)
        NSLayoutConstraint.activate([
            gauge.widthAnchor.constraint(equalToConstant: 64),
            gauge.heightAnchor.constraint(equalToConstant: 64),
            stack.topAnchor.constraint(equalTo: card.topAnchor, constant: 10),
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
            let removeBtn = NSButton()
            removeBtn.bezelStyle = .inline
            removeBtn.isBordered = false
            removeBtn.title = "移除"
            removeBtn.font = .systemFont(ofSize: 10.5, weight: .regular)
            removeBtn.contentTintColor = .secondaryLabelColor
            removeBtn.target = self
            removeBtn.action = #selector(handleRemoveDeviceClicked(_:))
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
            row.topAnchor.constraint(equalTo: card.topAnchor, constant: 6),
            row.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -6),
            row.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 8),
            row.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -8),
        ])
        return card
    }

    // MARK: - Helpers

    private func applyPageVisibility() {
        let isDashboard = (currentPage == .dashboard)
        titleLabel.stringValue = isDashboard ? "Peripherals" : "设备与设置"
        backButton.isHidden = isDashboard
        refreshButton.isHidden = !isDashboard
        settingsButton.isHidden = !isDashboard
        dashboardContainer.isHidden = !isDashboard
        settingsContainer.isHidden = isDashboard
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

    private func makeSwitchRow(label: String, toggle: NSSwitch) -> NSView {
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
        row.widthAnchor.constraint(equalToConstant: Self.preferredWidth - 28).isActive = true
        return row
    }

    private func makeMinimalTextButton(title: String, action: Selector) -> NSButton {
        let btn = NSButton(title: title, target: self, action: action)
        btn.isBordered = false
        btn.font = .systemFont(ofSize: 11, weight: .regular)
        btn.contentTintColor = .secondaryLabelColor
        return btn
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
        showDashboard()
    }

    @objc private func handleQuitClicked() {
        onQuit()
    }

    @objc private func handleLayoutRadioSelected(_ sender: NSButton) {
        guard let layout = layoutButtonToLayout[ObjectIdentifier(sender)] else { return }
        store.layout = layout
        reloadData()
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
