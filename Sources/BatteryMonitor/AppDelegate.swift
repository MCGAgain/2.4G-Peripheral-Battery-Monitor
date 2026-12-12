import AppKit
import BatteryCore
import BatteryUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = BatteryStore()
    private let integrations = SystemIntegrations()
    private let powerSourceBridge = SystemPowerSourceBridge()
    private lazy var poller = PeripheralPoller(store: store, registry: .default)

    private var statusItem: NSStatusItem?
    private var panelController: FloatingPanelController?
    private var popoverContent: PopoverContentViewController?
    private var lastRenderKey: MenuBarRenderKey?
    private var swapAnimationTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        if SystemIntegrations.isAlreadyRunningAnotherInstance() {
            NSApp.terminate(nil)
            return
        }

        NSApp.setActivationPolicy(.accessory)
        integrations.setupNotifications()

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
            }
        )
        popoverContent = contentVC
        panelController = FloatingPanelController(contentViewController: contentVC)

        setupStatusItem()
        updateMenuBarIconIfNeeded(force: true)
        syncSystemPowerSources()

        store.onChange = { [weak self] in
            DispatchQueue.main.async {
                self?.updateMenuBarIconIfNeeded(force: false)
                self?.syncSystemPowerSources()
                if self?.panelController?.isShown == true {
                    self?.popoverContent?.reloadData()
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
        poller.stop()
        powerSourceBridge.unpublishAll()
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
            button.target = self
            button.action = #selector(handleStatusItemClicked)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.toolTip = "BatteryMonitor"
        }
        statusItem = item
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
        statusItem?.button?.image = image
    }

    /// Plays a one-shot ~1.2s (8-frame) smooth ring-fill animation in the menu bar when a dry-cell
    /// battery is replaced, then invalidates the timer permanently (0% idle CPU/GPU).
    private func playMenuBarBatterySwapAnimation(event: BatteryReplacedEvent) {
        swapAnimationTimer?.invalidate()
        swapAnimationTimer = nil

        let initialDevices = store.menuBarDevices
        let initialLayout = store.layout
        statusItem?.button?.image = MenuBarRenderer.renderImage(
            devices: initialDevices,
            layout: initialLayout,
            overrideLevels: [event.deviceID: event.previousLevel]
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
                self.statusItem?.button?.image = MenuBarRenderer.renderImage(devices: visibleDevices, layout: layout)
                return
            }

            let t = Double(step) / Double(totalSteps)
            let eased = 1.0 - pow(1.0 - t, 2.0)
            let interpolated = Int(round(Double(event.previousLevel) + Double(event.newLevel - event.previousLevel) * eased))
            self.statusItem?.button?.image = MenuBarRenderer.renderImage(
                devices: visibleDevices,
                layout: layout,
                overrideLevels: [event.deviceID: interpolated]
            )
        }
    }

    @objc private func handleStatusItemClicked() {
        guard let button = statusItem?.button, let panelController else { return }
        let opening = !panelController.isShown
        panelController.toggle(relativeTo: button)
        if opening {
            poller.refreshNow(force: false)
        }
    }
}
