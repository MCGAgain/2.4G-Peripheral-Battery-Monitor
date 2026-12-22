import AppKit
import BatteryCore
import BatteryUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = BatteryStore(diagnosticLogger: .shared)
    private let integrations = SystemIntegrations()
    private let powerSourceBridge = SystemPowerSourceBridge()
    private let shareDispatcher = SystemFileShareDispatcher()
    private lazy var poller = PeripheralPoller(store: store, registry: .default)

    private var statusItem: NSStatusItem?
    private var statusMorphView: StatusItemMorphView?
    private var panelController: FloatingPanelController?
    private var dropPanelController: DropPanelController?
    private var popoverContent: PopoverContentViewController?
    private var lastRenderKey: MenuBarRenderKey?
    private var latestMenuBarImage: NSImage?
    private var swapAnimationTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if SystemIntegrations.isAlreadyRunningAnotherInstance() {
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.accessory)
        integrations.setupNotifications()

        shareDispatcher.onUserFeedback = { [weak self] title, body in
            DispatchQueue.main.async {
                self?.integrations.postQuickDropNotice(title: title, body: body)
            }
        }

        startMonitoring()
    }

    private func quickDropPanel() -> DropPanelController {
        if let dropPanelController { return dropPanelController }
        let dropController = DropPanelController(store: store, dispatcher: shareDispatcher)
        dropController.onWillOpen = { [weak self] in
            self?.panelController?.close()
        }
        dropController.onSessionStateChanged = { [weak self] state, exitStyle in
            guard let self else { return }
            let isPlaceholder = self.store.menuBarDevices.isEmpty
            switch state {
            case .hoveringDrag, .awaitingSelection:
                self.statusMorphView?.enterQuickDropMode(
                    batteryImage: self.latestMenuBarImage,
                    isPlaceholderPaperplane: isPlaceholder
                )
            case .idle:
                self.statusMorphView?.exitQuickDropMode(
                    style: exitStyle ?? .cancel,
                    latestBatteryImage: self.latestMenuBarImage,
                    restoringToPlaceholderPaperplane: isPlaceholder
                )
            case .takingOff:
                break
            }
        }
        dropPanelController = dropController
        return dropController
    }

    private func dashboardPanel() -> FloatingPanelController {
        if let panelController { return panelController }
        let contentVC = PopoverContentViewController(
            store: store,
            onRefresh: { [weak self] in
                self?.poller.refreshNow(force: true)
            },
            onToggleLoginItem: { [weak self] enabled in
                self?.integrations.setLoginItemEnabled(enabled) ?? false
            },
            loginItemStatus: { [weak self] in
                self?.integrations.loginItemState() ?? (false, nil)
            },
            onQuit: {
                NSApp.terminate(nil)
            },
            onPickFilesForQuickDrop: { [weak self] in
                self?.presentFilePickerForQuickDrop()
            },
            shareTargetAvailability: { [weak self] target in
                self?.shareDispatcher.availability(for: target) ?? .notInstalled
            },
            onOpenSharingSettings: { [weak self] in
                self?.shareDispatcher.openSharingExtensionSettings()
            },
            onOpenShareHostApp: { [weak self] target in
                self?.shareDispatcher.openHostApplication(for: target)
            }
        )
        popoverContent = contentVC
        let controller = FloatingPanelController(
            contentViewController: contentVC,
            initialAppearanceMode: store.appearanceMode,
            initialGlassTransparency: store.liquidGlassTransparency
        )
        panelController = controller
        return controller
    }

    private func startMonitoring() {
        store.onBackdropBlurChange = { [weak self] amount in
            let apply = { [weak self] in
                guard let self else { return }
                self.panelController?.setBackdropBlur(amount)
                self.dropPanelController?.setBackdropBlur(amount)
            }
            if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
        }
        store.onAppearanceChange = { [weak self] mode, transparency in
            let apply = {
                self?.panelController?.setAppearance(mode: mode, transparency: transparency)
                self?.dropPanelController?.setAppearance(mode: mode, transparency: transparency)
            }
            if Thread.isMainThread {
                apply()
            } else {
                DispatchQueue.main.async(execute: apply)
            }
        }

        setupStatusItem()
        updateMenuBarIconIfNeeded(force: true)
        syncSystemPowerSources()

        store.onChange = { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                let enabled = self.store.quickDropEnabled
                if self.statusMorphView?.isDragEnabled != enabled {
                    self.statusMorphView?.isDragEnabled = enabled
                    if !enabled {
                        self.dropPanelController?.close()
                        self.statusMorphView?.forceResetToIdle()
                    }
                }
                self.updateMenuBarIconIfNeeded(force: false)
                self.syncSystemPowerSources()
                if self.panelController?.isShown == true {
                    self.popoverContent?.reloadData()
                }
            }
        }

        store.onAlert = { [weak self] alert in
            DispatchQueue.main.async {
                self?.integrations.postLowBatteryAlert(alert)
            }
        }

        store.onBatteryReplaced = { [weak self] event in
            DispatchQueue.main.async {
                guard let self else { return }
                self.playMenuBarBatterySwapAnimation(event: event)
                if self.panelController?.isShown == true {
                    self.popoverContent?.playBatterySwapAnimation(
                        deviceID: event.deviceID,
                        from: event.previousLevel,
                        to: event.newLevel
                    )
                }
                if self.store.lowBatteryAlertsEnabled {
                    self.integrations.postBatteryReplacedNotice(event)
                }
            }
        }

        integrations.observePowerEvents(
            onSleep: { [weak self] in
                self?.store.pauseActiveTracking()
                self?.poller.pause()
            },
            onWake: { [weak self] in
                self?.poller.resume(after: 2.0)
            }
        )

        poller.start()
    }

    func applicationWillTerminate(_ notification: Notification) {
        swapAnimationTimer?.invalidate()
        swapAnimationTimer = nil
        store.pauseActiveTracking()
        poller.stop()
        powerSourceBridge.unpublishAll()
        dropPanelController?.close()
        statusMorphView?.forceResetToIdle()
        panelController?.close()
    }

    private func syncSystemPowerSources() {
        powerSourceBridge.sync(
            devices: store.devices,
            enabled: store.syncToMacOSBatteryWidget
        )
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.imagePosition = .imageOnly
            button.toolTip = "BatteryMonitor · 拖拽文件可隔空快传"

            let morphView = StatusItemMorphView(frame: button.bounds)
            morphView.isDragEnabled = store.quickDropEnabled
            morphView.onClicked = { [weak self] in
                self?.handleStatusItemClicked()
            }
            morphView.onLockWidth = { [weak self] lockedWidth in
                guard let self, let statusItem = self.statusItem else { return }
                statusItem.length = lockedWidth
                let placeholderWidth = self.latestMenuBarImage?.size.width ?? lockedWidth
                // Hide native button image cleanly while preserving exact button geometry.
                statusItem.button?.image = Self.transparentPlaceholderImage(width: placeholderWidth)
                if let button = statusItem.button {
                    self.statusMorphView?.frame = button.bounds
                }
            }
            morphView.onDidFinishRestoreToBattery = { [weak self] in
                guard let self, let statusItem = self.statusItem else { return }
                statusItem.length = NSStatusItem.variableLength
                statusItem.button?.image = self.latestMenuBarImage
            }
            morphView.onDragEnteredFiles = { [weak self] urls in
                guard let self, let button = self.statusItem?.button else { return false }
                return self.quickDropPanel().beginHoverDrag(urls: urls, relativeTo: button)
            }
            morphView.onDragExited = { [weak self] in
                self?.dropPanelController?.handleStatusItemDragExited()
            }
            morphView.onDropFiles = { [weak self] urls in
                guard let self, let button = self.statusItem?.button else { return false }
                return self.quickDropPanel().handleStatusItemDrop(urls: urls, relativeTo: button)
            }

            button.addSubview(morphView)
            statusMorphView = morphView
        }
        statusItem = item
    }

    private static func transparentPlaceholderImage(width: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: max(1, width), height: MenuBarRenderer.barHeight))
        image.isTemplate = true
        return image
    }

    private func applyMenuBarImage(_ image: NSImage) {
        latestMenuBarImage = image
        if statusMorphView?.isQuickDropActive != true {
            statusItem?.button?.image = image
            if let button = statusItem?.button {
                statusMorphView?.frame = button.bounds
            }
        }
    }

    private func updateMenuBarIconIfNeeded(force: Bool) {
        if swapAnimationTimer != nil && !force {
            lastRenderKey = nil
            return
        }
        let visibleDevices = store.menuBarDevices
        let layout = store.layout
        let key = MenuBarRenderer.renderKey(devices: visibleDevices, layout: layout)
        guard force || key != lastRenderKey else { return }
        lastRenderKey = key

        let image = MenuBarRenderer.renderImage(devices: visibleDevices, layout: layout)
        applyMenuBarImage(image)
    }

    /// Plays a one-shot ~1.2s (8-frame) smooth ring-fill animation in the menu bar when a dry-cell
    /// battery is replaced, then invalidates the timer permanently (0% idle CPU/GPU).
    private func playMenuBarBatterySwapAnimation(event: BatteryReplacedEvent) {
        swapAnimationTimer?.invalidate()
        swapAnimationTimer = nil

        let initialDevices = store.menuBarDevices
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion,
              initialDevices.contains(where: { $0.descriptor.id == event.deviceID }) else {
            updateMenuBarIconIfNeeded(force: false)
            return
        }
        let initialLayout = store.layout
        applyMenuBarImage(
            MenuBarRenderer.renderImage(
                devices: initialDevices,
                layout: initialLayout,
                overrideLevels: [event.deviceID: event.previousLevel]
            )
        )

        let totalSteps = 8
        var step = 0
        swapAnimationTimer = Timer.scheduledTimer(withTimeInterval: 0.14, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            step += 1
            let visibleDevices = self.store.menuBarDevices
            let layout = self.store.layout

            if step >= totalSteps {
                timer.invalidate()
                self.swapAnimationTimer = nil
                self.lastRenderKey = MenuBarRenderer.renderKey(devices: visibleDevices, layout: layout)
                self.applyMenuBarImage(MenuBarRenderer.renderImage(devices: visibleDevices, layout: layout))
                return
            }

            let t = Double(step) / Double(totalSteps)
            let eased = 1.0 - pow(1.0 - t, 2.0)
            let interpolated = Int(round(Double(event.previousLevel) + Double(event.newLevel - event.previousLevel) * eased))
            self.applyMenuBarImage(
                MenuBarRenderer.renderImage(
                    devices: visibleDevices,
                    layout: layout,
                    overrideLevels: [event.deviceID: interpolated]
                )
            )
        }
    }

    private func handleStatusItemClicked() {
        guard let button = statusItem?.button else { return }
        if dropPanelController?.isShown == true {
            dropPanelController?.cancelSession()
            return
        }
        let panelController = dashboardPanel()
        let opening = !panelController.isShown
        panelController.toggle(relativeTo: button)
        if opening {
            poller.refreshNow(force: false)
        }
    }

    /// Dashboard Quick Drop entry: opens native macOS file browser (zero copy) and hands the
    /// selected URLs directly into the exact same Quick Drop waiting session as menu-bar drag-drop.
    private func presentFilePickerForQuickDrop() {
        guard store.quickDropEnabled else { return }
        panelController?.close()

        let openPanel = NSOpenPanel()
        openPanel.title = "隔空快传"
        openPanel.message = "选择要发送的文件或文件夹"
        openPanel.prompt = "选择"
        openPanel.canChooseFiles = true
        openPanel.canChooseDirectories = true
        openPanel.allowsMultipleSelection = true
        openPanel.resolvesAliases = true

        NSApp.activate(ignoringOtherApps: true)
        openPanel.begin { [weak self] response in
            guard let self, response == .OK else { return }
            let selectedURLs = openPanel.urls
            guard !selectedURLs.isEmpty else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                _ = self.quickDropPanel().presentWaitingSession(
                    with: selectedURLs,
                    relativeTo: self.statusItem?.button
                )
            }
        }
    }
}
