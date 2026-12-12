import Foundation
import IOKit.hid

private final class WeakPollerBox {
    weak var poller: PeripheralPoller?

    init(_ poller: PeripheralPoller) {
        self.poller = poller
    }
}

/// Safe wrapper around `DispatchSourceTimer` preventing double-suspend, double-resume,
/// or releasing a suspended timer (which crashes libdispatch).
private final class ManagedTimer {
    private let source: DispatchSourceTimer
    private var isSuspended = true
    private var isCancelled = false

    init(queue: DispatchQueue, interval: TimeInterval, leeway: TimeInterval, handler: @escaping () -> Void) {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let intervalNs = max(1_000_000, Int(interval * 1_000_000_000))
        let leewayNs = max(0, Int(leeway * 1_000_000_000))
        timer.schedule(
            deadline: .now() + .nanoseconds(intervalNs),
            repeating: .nanoseconds(intervalNs),
            leeway: .nanoseconds(leewayNs)
        )
        timer.setEventHandler(handler: handler)
        self.source = timer
    }

    func resumeIfSuspended() {
        guard !isCancelled, isSuspended else { return }
        isSuspended = false
        source.resume()
    }

    func suspendIfRunning() {
        guard !isCancelled, !isSuspended else { return }
        isSuspended = true
        source.suspend()
    }

    func cancel() {
        guard !isCancelled else { return }
        isCancelled = true
        if isSuspended {
            isSuspended = false
            source.resume()
        }
        source.cancel()
    }

    deinit {
        cancel()
    }
}

/// Orchestrates ultra-low-power coalesced polling, USB HID hot-plug detection,
/// passive hardware sleep/wake push listening (e.g. Xiaomi 0x0A), lightweight dongle status checks
/// (e.g. Rongyuan 0xF7 every 30s), and zero-permission wake-edge detection for sleeping devices.
public final class PeripheralPoller {
    public static let defaultPollInterval: TimeInterval = 300
    public static let defaultLeeway: TimeInterval = 30
    public static let defaultFastDongleInterval: TimeInterval = 30
    public static let defaultFastDongleLeeway: TimeInterval = 10
    public static let defaultWakeWatchInterval: TimeInterval = 2.5

    internal let usesSafeWeakHotPlugContext = true

    private let store: BatteryStore
    private let registry: DriverRegistry
    private let scanner: PeripheralScanner
    private let activitySource: InputActivitySource
    private let wakeDetector = SleepingDeviceWakeDetector()

    private let pollInterval: TimeInterval
    private let leeway: TimeInterval
    private let fastDongleInterval: TimeInterval
    private let wakeWatchInterval: TimeInterval
    private let wakeSettleDelay: TimeInterval
    private let debounceInterval: TimeInterval
    private let enableHotPlugWatcher: Bool

    private let pollQueue = DispatchQueue(label: "io.github.batterymonitor.poller", qos: .background)
    private let stateLock = NSLock()

    private var mainTimer: ManagedTimer?
    private var fastDongleTimer: ManagedTimer?
    private var asleepWakeTimer: ManagedTimer?

    private var isPaused = false
    private var isStarted = false
    private var lastPollFinishedAt: Date = .distantPast
    private var hotPlugWorkItem: DispatchWorkItem?
    private var resumeWorkItem: DispatchWorkItem?
    private var wakeProbeWorkItem: DispatchWorkItem?
    private var pushBatteryRefreshWorkItem: DispatchWorkItem?

    private var hidManager: IOHIDManager?
    private var hidContextPtr: UnsafeMutableRawPointer?
    // Main-thread only: passive listeners for unsolicited hardware push devices (e.g. Xiaomi 0x0A).
    private var passiveListeners: [ObjectIdentifier: PassiveInputDeviceListener] = [:]

    public init(
        store: BatteryStore,
        registry: DriverRegistry = .default,
        scanner: PeripheralScanner = IOKitHIDScanner(),
        activitySource: InputActivitySource = CGEventInputActivitySource(),
        pollInterval: TimeInterval = PeripheralPoller.defaultPollInterval,
        leeway: TimeInterval = PeripheralPoller.defaultLeeway,
        fastDongleInterval: TimeInterval = PeripheralPoller.defaultFastDongleInterval,
        wakeWatchInterval: TimeInterval = PeripheralPoller.defaultWakeWatchInterval,
        wakeSettleDelay: TimeInterval = 0.4,
        debounceInterval: TimeInterval = 5,
        enableHotPlugWatcher: Bool = true
    ) {
        self.store = store
        self.registry = registry
        self.scanner = scanner
        self.activitySource = activitySource
        self.pollInterval = max(0.02, pollInterval)
        self.leeway = max(0.0, leeway)
        self.fastDongleInterval = max(0.02, fastDongleInterval)
        self.wakeWatchInterval = max(0.02, wakeWatchInterval)
        self.wakeSettleDelay = max(0.0, wakeSettleDelay)
        self.debounceInterval = max(0.0, debounceInterval)
        self.enableHotPlugWatcher = enableHotPlugWatcher
    }

    deinit {
        stop()
    }

    public func start() {
        stateLock.lock()
        guard !isStarted else {
            stateLock.unlock()
            return
        }
        isStarted = true
        isPaused = false
        stateLock.unlock()

        if enableHotPlugWatcher {
            startHotPlugWatcher()
        }
        startTimers()
        refreshNow(force: true)
    }

    public func stop() {
        stateLock.lock()
        let wasStarted = isStarted
        isStarted = false
        isPaused = true

        hotPlugWorkItem?.cancel()
        hotPlugWorkItem = nil
        resumeWorkItem?.cancel()
        resumeWorkItem = nil
        wakeProbeWorkItem?.cancel()
        wakeProbeWorkItem = nil
        pushBatteryRefreshWorkItem?.cancel()
        pushBatteryRefreshWorkItem = nil

        let mTimer = mainTimer
        let fTimer = fastDongleTimer
        let wTimer = asleepWakeTimer
        mainTimer = nil
        fastDongleTimer = nil
        asleepWakeTimer = nil
        stateLock.unlock()

        mTimer?.cancel()
        fTimer?.cancel()
        wTimer?.cancel()

        if wasStarted {
            stopHotPlugWatcher()
        }
    }

    public func pause() {
        stateLock.lock()
        isPaused = true
        resumeWorkItem?.cancel()
        resumeWorkItem = nil
        wakeProbeWorkItem?.cancel()
        wakeProbeWorkItem = nil
        mainTimer?.suspendIfRunning()
        fastDongleTimer?.suspendIfRunning()
        asleepWakeTimer?.suspendIfRunning()
        stateLock.unlock()
    }

    public func resume(after delay: TimeInterval = 2.0) {
        stateLock.lock()
        guard isStarted else {
            stateLock.unlock()
            return
        }
        isPaused = false
        wakeDetector.reset()
        mainTimer?.resumeIfSuspended()
        fastDongleTimer?.resumeIfSuspended()
        syncAsleepWakeTimerLocked()

        resumeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshNow(force: true)
        }
        resumeWorkItem = work
        stateLock.unlock()

        pollQueue.asyncAfter(deadline: .now() + max(0, delay), execute: work)
    }

    public func refreshNow(force: Bool = false) {
        pollQueue.async { [weak self] in
            guard let self else { return }

            self.stateLock.lock()
            let paused = self.isPaused && self.isStarted
            let elapsed = Date().timeIntervalSince(self.lastPollFinishedAt)
            self.stateLock.unlock()

            if paused && !force {
                return
            }
            if !force && elapsed < self.debounceInterval {
                return
            }

            let scan = self.scanner.scanAndPoll(registry: self.registry)
            let now = Date()

            self.stateLock.lock()
            self.lastPollFinishedAt = now
            self.stateLock.unlock()

            self.store.applyPollResults(
                scan.results,
                attachedReceiverKeys: scan.attachedReceiverKeys,
                at: now
            )
            self.syncAsleepWakeTimer()
        }
    }

    // MARK: - Timers (Main 5m + Fast Dongle 30s + Asleep-Only 2.5s Wake Watcher)

    private func startTimers() {
        let mTimer = ManagedTimer(queue: pollQueue, interval: pollInterval, leeway: leeway) { [weak self] in
            self?.refreshNow(force: false)
        }

        let hasFastDrivers = registry.drivers.contains { $0.prefersFastDongleStatusCheck }
        let fTimer: ManagedTimer?
        if hasFastDrivers && fastDongleInterval < pollInterval {
            let fastLeeway = min(Self.defaultFastDongleLeeway, fastDongleInterval * 0.3)
            fTimer = ManagedTimer(queue: pollQueue, interval: fastDongleInterval, leeway: fastLeeway) { [weak self] in
                self?.refreshFastDongleStatus()
            }
        } else {
            fTimer = nil
        }

        let wLeeway = min(0.5, wakeWatchInterval * 0.25)
        let wTimer = ManagedTimer(queue: pollQueue, interval: wakeWatchInterval, leeway: wLeeway) { [weak self] in
            self?.checkSleepingDevicesForWakeActivity()
        }

        stateLock.lock()
        mainTimer = mTimer
        fastDongleTimer = fTimer
        asleepWakeTimer = wTimer
        mTimer.resumeIfSuspended()
        fTimer?.resumeIfSuspended()
        syncAsleepWakeTimerLocked()
        stateLock.unlock()
    }

    private func refreshFastDongleStatus() {
        stateLock.lock()
        let paused = isPaused || !isStarted
        stateLock.unlock()
        guard !paused else { return }

        let scan = scanner.scanAndPoll(
            registry: registry,
            driverFilter: { $0.prefersFastDongleStatusCheck },
            receiverKeys: nil
        )
        if !scan.results.isEmpty {
            store.applyDeviceUpdates(scan.results, at: Date())
        }
        syncAsleepWakeTimer()
    }

    private func checkSleepingDevicesForWakeActivity() {
        stateLock.lock()
        let paused = isPaused || !isStarted
        stateLock.unlock()
        guard !paused else { return }

        let snapshots = store.devices
        guard wakeDetector.hasSleepingDevices(snapshots) else {
            syncAsleepWakeTimer()
            return
        }

        let wakingIDs = Set(
            wakeDetector.deviceIDsNeedingWakeProbe(
                devices: snapshots,
                activitySource: activitySource,
                now: Date()
            )
        )
        guard !wakingIDs.isEmpty else { return }

        let receiverKeys = Set(
            snapshots
                .filter { wakingIDs.contains($0.descriptor.id) }
                .map(\.descriptor.receiverKey)
        )
        guard !receiverKeys.isEmpty else { return }

        scheduleTargetedRefresh(receiverKeys: receiverKeys, delay: wakeSettleDelay)
    }

    private func scheduleTargetedRefresh(receiverKeys: Set<String>, delay: TimeInterval) {
        stateLock.lock()
        guard isStarted, !isPaused else {
            stateLock.unlock()
            return
        }
        wakeProbeWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let scan = self.scanner.scanAndPoll(
                registry: self.registry,
                driverFilter: nil,
                receiverKeys: receiverKeys
            )
            if !scan.results.isEmpty {
                self.store.applyDeviceUpdates(scan.results, at: Date())
            }
            self.syncAsleepWakeTimer()
        }
        wakeProbeWorkItem = work
        stateLock.unlock()

        pollQueue.asyncAfter(deadline: .now() + max(0, delay), execute: work)
    }

    private func syncAsleepWakeTimer() {
        stateLock.lock()
        syncAsleepWakeTimerLocked()
        stateLock.unlock()
    }

    private func syncAsleepWakeTimerLocked() {
        guard let asleepWakeTimer else { return }
        if isStarted && !isPaused && wakeDetector.hasSleepingDevices(store.devices) {
            asleepWakeTimer.resumeIfSuspended()
        } else {
            asleepWakeTimer.suspendIfRunning()
        }
    }

    // MARK: - USB Hot-Plug & Passive Hardware Push Listener (Main RunLoop, Zero Extra Threads)

    private func startHotPlugWatcher() {
        let criteria = registry.allMatchCriteria
        guard !criteria.isEmpty else { return }

        let attachWatcher = { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stillStarted = self.isStarted
            let existingManager = self.hidManager
            let existingCtx = self.hidContextPtr
            self.hidManager = nil
            self.hidContextPtr = nil
            self.stateLock.unlock()

            self.teardownAllPassiveListenersOnMain()
            if let existingManager {
                Self.teardownHIDManager(existingManager, contextPtr: existingCtx)
            }
            guard stillStarted else { return }

            let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerSetDeviceMatchingMultiple(manager, IOKitHIDHelpers.matchingDictionaries(for: criteria))

            let box = WeakPollerBox(self)
            let ctx = Unmanaged.passRetained(box).toOpaque()

            IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
                guard let context else { return }
                let weakBox = Unmanaged<WeakPollerBox>.fromOpaque(context).takeUnretainedValue()
                weakBox.poller?.handleDeviceAttachedOnMain(device)
            }, ctx)

            IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
                guard let context else { return }
                let weakBox = Unmanaged<WeakPollerBox>.fromOpaque(context).takeUnretainedValue()
                weakBox.poller?.handleDeviceRemovedOnMain(device)
            }, ctx)

            IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

            self.stateLock.lock()
            let stillActiveAfterOpen = self.isStarted
            if stillActiveAfterOpen {
                self.hidManager = manager
                self.hidContextPtr = ctx
            }
            self.stateLock.unlock()

            if !stillActiveAfterOpen {
                self.teardownAllPassiveListenersOnMain()
                Self.teardownHIDManager(manager, contextPtr: ctx)
            }
        }

        if Thread.isMainThread {
            attachWatcher()
        } else {
            DispatchQueue.main.async(execute: attachWatcher)
        }
    }

    private func handleDeviceAttachedOnMain(_ device: IOHIDDevice) {
        if let info = IOKitHIDHelpers.interfaceInfo(from: device),
           let driver = registry.driver(for: info),
           driver.supportsUnsolicitedInputEvents {
            let key = ObjectIdentifier(device)
            stateLock.lock()
            let alreadyListening = (passiveListeners[key] != nil)
            stateLock.unlock()
            if !alreadyListening {
                let listener = PassiveInputDeviceListener(device: device, info: info, driver: driver) { [weak self] results, sourceInfo in
                    self?.handlePassiveHardwarePush(results, info: sourceInfo)
                }
                listener.start()
                stateLock.lock()
                passiveListeners[key] = listener
                stateLock.unlock()
            }
        }
        scheduleHotPlugRefresh()
    }

    private func handleDeviceRemovedOnMain(_ device: IOHIDDevice) {
        let key = ObjectIdentifier(device)
        stateLock.lock()
        let listener = passiveListeners.removeValue(forKey: key)
        stateLock.unlock()
        listener?.stop()
        if let vid = IOKitHIDHelpers.intProperty(device, kIOHIDVendorIDKey),
           let pid = IOKitHIDHelpers.intProperty(device, kIOHIDProductIDKey) {
            let detachedWiredCharging = store.markReceiverDisconnected(vendorID: vid, productID: pid)
            syncAsleepWakeTimer()
            if detachedWiredCharging {
                // Switching keyboard from USB wired back to 2.4G reconnects RF within ~1s;
                // trigger a prompt refresh so the fresh post-charge battery % appears immediately.
                scheduleHotPlugRefresh(delay: 1.0)
            }
        }
    }

    private func handlePassiveHardwarePush(_ results: [DriverPollResult], info: HIDInterfaceInfo) {
        store.applyDeviceUpdates(results, at: Date())
        syncAsleepWakeTimer()

        // If hardware reported instant wake (.onlinePendingLevel), grab fresh battery % right away.
        let wokeUp = results.contains { $0.reading == .onlinePendingLevel }
        if wokeUp {
            stateLock.lock()
            guard isStarted, !isPaused else {
                stateLock.unlock()
                return
            }
            pushBatteryRefreshWorkItem?.cancel()
            let receiverKey = info.receiverKey
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                let scan = self.scanner.scanAndPoll(
                    registry: self.registry,
                    driverFilter: nil,
                    receiverKeys: [receiverKey]
                )
                if !scan.results.isEmpty {
                    self.store.applyDeviceUpdates(scan.results, at: Date())
                }
                self.syncAsleepWakeTimer()
            }
            pushBatteryRefreshWorkItem = work
            stateLock.unlock()

            pollQueue.asyncAfter(deadline: .now() + 0.25, execute: work)
        }
    }

    private func teardownAllPassiveListenersOnMain() {
        stateLock.lock()
        let listeners = Array(passiveListeners.values)
        passiveListeners.removeAll()
        stateLock.unlock()
        for listener in listeners {
            listener.stop()
        }
    }

    private func stopHotPlugWatcher() {
        stateLock.lock()
        let manager = hidManager
        let ctx = hidContextPtr
        let listeners = Array(passiveListeners.values)
        hidManager = nil
        hidContextPtr = nil
        passiveListeners.removeAll()
        stateLock.unlock()

        let cleanup = {
            for listener in listeners {
                listener.stop()
            }
            if let manager {
                Self.teardownHIDManager(manager, contextPtr: ctx)
            }
        }

        if Thread.isMainThread {
            cleanup()
        } else {
            DispatchQueue.main.async(execute: cleanup)
        }
    }

    private static func teardownHIDManager(_ manager: IOHIDManager, contextPtr: UnsafeMutableRawPointer?) {
        IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
        IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
        IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        if let contextPtr {
            Unmanaged<WeakPollerBox>.fromOpaque(contextPtr).release()
        }
    }

    private func scheduleHotPlugRefresh(delay: TimeInterval = 0.3) {
        stateLock.lock()
        guard isStarted, !isPaused else {
            stateLock.unlock()
            return
        }
        hotPlugWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.refreshNow(force: true)
        }
        hotPlugWorkItem = work
        stateLock.unlock()

        pollQueue.asyncAfter(deadline: .now() + max(0, delay), execute: work)
    }
}
