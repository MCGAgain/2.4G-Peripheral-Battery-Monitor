import Foundation
import IOKit.hid

/// Orchestrates low-power coalesced polling and USB HID hot-plug detection for all registered drivers.
public final class PeripheralPoller {
    private let store: BatteryStore
    private let registry: DriverRegistry
    private let scanner: PeripheralScanner
    private let pollInterval: TimeInterval
    private let leeway: TimeInterval
    private let debounceInterval: TimeInterval
    private let enableHotPlugWatcher: Bool

    private let pollQueue = DispatchQueue(label: "io.github.batterymonitor.poller", qos: .utility)
    private let stateLock = NSLock()

    private var timer: DispatchSourceTimer?
    private var isTimerSuspended = false
    private var isPaused = false
    private var isStarted = false
    private var lastPollFinishedAt: Date = .distantPast
    private var hotPlugWorkItem: DispatchWorkItem?
    private var resumeWorkItem: DispatchWorkItem?

    private var hidManager: IOHIDManager?

    public init(
        store: BatteryStore,
        registry: DriverRegistry = .default,
        scanner: PeripheralScanner = IOKitHIDScanner(),
        pollInterval: TimeInterval = 60,
        leeway: TimeInterval = 10,
        debounceInterval: TimeInterval = 5,
        enableHotPlugWatcher: Bool = true
    ) {
        self.store = store
        self.registry = registry
        self.scanner = scanner
        self.pollInterval = max(0.02, pollInterval)
        self.leeway = max(0.0, leeway)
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
        startTimer()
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
        let existingTimer = timer
        let wasSuspended = isTimerSuspended
        timer = nil
        isTimerSuspended = false
        stateLock.unlock()

        if let existingTimer {
            if wasSuspended {
                existingTimer.resume()
            }
            existingTimer.cancel()
        }

        if wasStarted {
            stopHotPlugWatcher()
        }
    }

    public func pause() {
        stateLock.lock()
        isPaused = true
        resumeWorkItem?.cancel()
        resumeWorkItem = nil
        if let timer, !isTimerSuspended {
            timer.suspend()
            isTimerSuspended = true
        }
        stateLock.unlock()
    }

    public func resume(after delay: TimeInterval = 2.0) {
        stateLock.lock()
        guard isStarted else {
            stateLock.unlock()
            return
        }
        isPaused = false
        if let timer, isTimerSuspended {
            timer.resume()
            isTimerSuspended = false
        }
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
        }
    }

    private func startTimer() {
        let t = DispatchSource.makeTimerSource(queue: pollQueue)
        let intervalNs = Int(pollInterval * 1_000_000_000)
        let leewayNs = Int(leeway * 1_000_000_000)
        t.schedule(
            deadline: .now() + .nanoseconds(intervalNs),
            repeating: .nanoseconds(intervalNs),
            leeway: .nanoseconds(leewayNs)
        )
        t.setEventHandler { [weak self] in
            self?.refreshNow(force: false)
        }

        stateLock.lock()
        timer = t
        isTimerSuspended = false
        stateLock.unlock()

        t.resume()
    }

    private func startHotPlugWatcher() {
        let criteria = registry.allMatchCriteria
        guard !criteria.isEmpty else { return }

        let attachWatcher = { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stillStarted = self.isStarted
            self.stateLock.unlock()
            guard stillStarted else { return }

            let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
            IOHIDManagerSetDeviceMatchingMultiple(manager, IOKitHIDHelpers.matchingDictionaries(for: criteria))

            let ctx = Unmanaged.passUnretained(self).toOpaque()
            IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, _ in
                guard let context else { return }
                let poller = Unmanaged<PeripheralPoller>.fromOpaque(context).takeUnretainedValue()
                poller.scheduleHotPlugRefresh()
            }, ctx)

            IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
                guard let context else { return }
                let poller = Unmanaged<PeripheralPoller>.fromOpaque(context).takeUnretainedValue()
                if let vid = IOKitHIDHelpers.intProperty(device, kIOHIDVendorIDKey),
                   let pid = IOKitHIDHelpers.intProperty(device, kIOHIDProductIDKey) {
                    poller.store.markReceiverDisconnected(vendorID: vid, productID: pid)
                }
            }, ctx)

            IOHIDManagerScheduleWithRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerOpen(manager, IOOptionBits(kIOHIDOptionsTypeNone))

            self.stateLock.lock()
            self.hidManager = manager
            self.stateLock.unlock()
        }

        if Thread.isMainThread {
            attachWatcher()
        } else {
            DispatchQueue.main.async(execute: attachWatcher)
        }
    }

    private func stopHotPlugWatcher() {
        stateLock.lock()
        let manager = hidManager
        hidManager = nil
        stateLock.unlock()

        guard let manager else { return }
        let cleanup = {
            IOHIDManagerRegisterDeviceMatchingCallback(manager, nil, nil)
            IOHIDManagerRegisterDeviceRemovalCallback(manager, nil, nil)
            IOHIDManagerUnscheduleFromRunLoop(manager, CFRunLoopGetMain(), CFRunLoopMode.defaultMode.rawValue)
            IOHIDManagerClose(manager, IOOptionBits(kIOHIDOptionsTypeNone))
        }

        if Thread.isMainThread {
            cleanup()
        } else {
            DispatchQueue.main.async(execute: cleanup)
        }
    }

    private func scheduleHotPlugRefresh() {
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

        pollQueue.asyncAfter(deadline: .now() + 0.6, execute: work)
    }
}
