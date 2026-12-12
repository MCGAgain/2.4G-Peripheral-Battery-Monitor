import AppKit
import BatteryCore
import BatteryUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let store = BatteryStore()
    private let integrations = SystemIntegrations()
    private lazy var poller = PeripheralPoller(store: store, registry: .default)

    private var statusItem: NSStatusItem?
    private var panelController: FloatingPanelController?
    private var popoverContent: PopoverContentViewController?
    private var lastRenderKey: MenuBarRenderKey?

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

        store.onChange = { [weak self] in
            DispatchQueue.main.async {
                self?.updateMenuBarIconIfNeeded(force: false)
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
        poller.stop()
        panelController?.close()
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
        let visibleDevices = store.menuBarDevices
        let layout = store.layout
        let key = MenuBarRenderer.renderKey(devices: visibleDevices, layout: layout)
        guard force || key != lastRenderKey else { return }
        lastRenderKey = key

        let image = MenuBarRenderer.renderImage(devices: visibleDevices, layout: layout)
        statusItem?.button?.image = image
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
