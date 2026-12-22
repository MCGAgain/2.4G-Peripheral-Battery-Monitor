import Foundation

public final class BatteryStore {
    /// Match the midpoint of the existing Control Center transparency curve.
    public static let defaultGlassTransparency = 0.50
    public static let defaultBackdropBlur = 0.70

    private struct PersistedDevice: Codable {
        let descriptor: DeviceDescriptor
        let lastLevel: Int?
        let lastUpdated: Date?
        let showInMenuBar: Bool
        let history: [BatterySample]?
        let drainState: BatteryDrainState?
    }

    private struct DeviceRecord {
        var descriptor: DeviceDescriptor
        var state: ConnectionState
        var level: Int?
        var lastUpdated: Date?
        var history: [BatterySample]
        var showInMenuBar: Bool
        var wiredReceiverKey: String? = nil
        var wiredLevel: Int? = nil
        var preWiredLevel: Int? = nil
        var hadWiredChargingSession: Bool = false
        var drainState: BatteryDrainState = BatteryDrainState()

        func snapshot(at now: Date = Date()) -> DeviceSnapshot {
            let todaySec = drainState.activeUsageSecondsToday(at: now)
            let yesterdaySec = drainState.activeUsageSecondsYesterday(at: now)
            if wiredReceiverKey != nil {
                return DeviceSnapshot(
                    descriptor: descriptor,
                    state: .online,
                    level: wiredLevel,
                    lastUpdated: lastUpdated,
                    history: history,
                    showInMenuBar: showInMenuBar,
                    isCharging: true,
                    isWired: true,
                    lastKnownLevel: wiredLevel ?? level,
                    drainEstimate: nil,
                    todayActiveSeconds: todaySec,
                    yesterdayActiveSeconds: yesterdaySec
                )
            }
            let estimate: BatteryDrainEstimate?
            switch state {
            case .online:
                estimate = drainState.currentEstimate(isAsleep: false)
            case .asleep:
                estimate = drainState.currentEstimate(isAsleep: true)
            case .disconnected:
                estimate = nil
            }
            return DeviceSnapshot(
                descriptor: descriptor,
                state: state,
                level: level,
                lastUpdated: lastUpdated,
                history: history,
                showInMenuBar: showInMenuBar,
                isCharging: false,
                isWired: false,
                lastKnownLevel: level,
                drainEstimate: estimate,
                todayActiveSeconds: todaySec,
                yesterdayActiveSeconds: yesterdaySec
            )
        }

        var snapshot: DeviceSnapshot {
            snapshot(at: lastUpdated ?? Date())
        }
    }

    public static let batterySwapMinJump: Int = 15

    private enum Keys {
        static let layout = "batterymonitor.menuBarLayout"
        static let alertsEnabled = "batterymonitor.lowBatteryAlertsEnabled"
        static let widgetSyncEnabled = "batterymonitor.syncToMacOSBatteryWidget"
        static let cachedDevices = "batterymonitor.cachedDevices"
        static let quickDropEnabled = "batterymonitor.quickDropEnabled"
        static let enabledShareTargets = "batterymonitor.enabledShareTargets"
        static let configuredShareTargets = "batterymonitor.configuredShareTargets"
        static let appearanceMode = "batterymonitor.appearanceMode"
        static let liquidGlassTransparency = "batterymonitor.liquidGlassTransparency"
        static let backdropBlur = "batterymonitor.backdropBlur"
        static let legacyLiquidGlassIntensity = "batterymonitor.liquidGlassIntensity"
    }

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let historyLimit: Int
    private let sampleMinInterval: TimeInterval
    private let historyRetentionInterval: TimeInterval
    private let drainStateTTL: TimeInterval
    private let alertEvaluator = LowBatteryEvaluator()
    private let diagnosticLogger: BatteryDiagnosticLogger?

    private var records: [String: DeviceRecord] = [:]
    private var _layout: MenuBarLayout
    private var _lowBatteryAlertsEnabled: Bool
    private var _syncToMacOSBatteryWidget: Bool
    private var _quickDropEnabled: Bool
    private var _enabledShareTargets: Set<ShareTargetID>
    private var _appearanceMode: AppearanceMode
    private var _liquidGlassTransparency: Double
    private var _backdropBlur: Double
    public var onBackdropBlurChange: ((Double) -> Void)?

    public var onChange: (() -> Void)?
    public var onAppearanceChange: ((AppearanceMode, Double) -> Void)?
    public var onAlert: ((LowBatteryAlert) -> Void)?
    public var onBatteryReplaced: ((BatteryReplacedEvent) -> Void)?

    public init(
        defaults: UserDefaults = .standard,
        historyLimit: Int = 48,
        sampleMinInterval: TimeInterval = 300,
        historyRetentionInterval: TimeInterval = 24 * 3600,
        drainStateTTL: TimeInterval = BatteryDrainState.defaultStaleTTL,
        diagnosticLogger: BatteryDiagnosticLogger? = nil,
        now: Date = Date()
    ) {
        self.defaults = defaults
        self.historyLimit = max(1, historyLimit)
        self.sampleMinInterval = sampleMinInterval
        self.historyRetentionInterval = max(60, historyRetentionInterval)
        self.drainStateTTL = max(60, drainStateTTL)
        self.diagnosticLogger = diagnosticLogger
        diagnosticLogger?.pruneOldLogs(relativeTo: now)

        if let rawLayout = defaults.string(forKey: Keys.layout),
           let parsedLayout = MenuBarLayout(rawValue: rawLayout) {
            self._layout = parsedLayout
        } else {
            self._layout = .ringWithIconAndPercent
        }

        if defaults.object(forKey: Keys.alertsEnabled) != nil {
            self._lowBatteryAlertsEnabled = defaults.bool(forKey: Keys.alertsEnabled)
        } else {
            self._lowBatteryAlertsEnabled = true
        }

        if defaults.object(forKey: Keys.widgetSyncEnabled) != nil {
            self._syncToMacOSBatteryWidget = defaults.bool(forKey: Keys.widgetSyncEnabled)
        } else {
            self._syncToMacOSBatteryWidget = true
        }

        if defaults.object(forKey: Keys.quickDropEnabled) != nil {
            self._quickDropEnabled = defaults.bool(forKey: Keys.quickDropEnabled)
        } else {
            self._quickDropEnabled = true
        }

        if let rawTargets = defaults.stringArray(forKey: Keys.enabledShareTargets) {
            var enabled = Set(rawTargets.compactMap(ShareTargetID.init(rawValue:)))
            let configured: Set<ShareTargetID>
            if let rawConfigured = defaults.stringArray(forKey: Keys.configuredShareTargets) {
                configured = Set(rawConfigured.compactMap(ShareTargetID.init(rawValue:)))
            } else {
                // Legacy v1.1/v1.2 installs only persisted the original 3 targets; auto-enable
                // newly introduced targets on upgrade without overriding explicit user toggles.
                configured = [.airDrop, .xiaomiHyperConnect, .harmonyInterconnect]
            }
            let newlyIntroduced = Set(ShareTargetID.allCases).subtracting(configured)
            if !newlyIntroduced.isEmpty {
                enabled.formUnion(newlyIntroduced)
                defaults.set(
                    ShareTargetID.allCases.filter { enabled.contains($0) }.map(\.rawValue),
                    forKey: Keys.enabledShareTargets
                )
                defaults.set(
                    ShareTargetID.allCases.map(\.rawValue),
                    forKey: Keys.configuredShareTargets
                )
            }
            self._enabledShareTargets = enabled
        } else {
            self._enabledShareTargets = Set(ShareTargetID.allCases)
        }

        if let rawMode = defaults.string(forKey: Keys.appearanceMode),
           let parsedMode = AppearanceMode(rawValue: rawMode) {
            self._appearanceMode = parsedMode
        } else if defaults.object(forKey: Keys.legacyLiquidGlassIntensity) != nil {
            let legacy = defaults.double(forKey: Keys.legacyLiquidGlassIntensity)
            self._appearanceMode = (legacy <= 0.005) ? .classicFrosted : .liquidGlass
        } else {
            self._appearanceMode = .liquidGlass
        }

        if defaults.object(forKey: Keys.liquidGlassTransparency) != nil {
            self._liquidGlassTransparency = min(1.0, max(0.0, defaults.double(forKey: Keys.liquidGlassTransparency)))
        } else if defaults.object(forKey: Keys.legacyLiquidGlassIntensity) != nil {
            let legacy = defaults.double(forKey: Keys.legacyLiquidGlassIntensity)
            self._liquidGlassTransparency = legacy > 0.005 ? min(1.0, max(0.0, legacy)) : Self.defaultGlassTransparency
        } else {
            self._liquidGlassTransparency = Self.defaultGlassTransparency
        }

        let blur = defaults.object(forKey: Keys.backdropBlur) as? Double ?? Self.defaultBackdropBlur
        _backdropBlur = blur.isFinite ? min(1, max(0, blur)) : Self.defaultBackdropBlur
        loadCachedDevices(now: now)
    }

    public var layout: MenuBarLayout {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _layout
        }
        set {
            let changed: Bool
            lock.lock()
            changed = (_layout != newValue)
            _layout = newValue
            if changed {
                defaults.set(newValue.rawValue, forKey: Keys.layout)
            }
            lock.unlock()
            if changed {
                onChange?()
            }
        }
    }

    public var lowBatteryAlertsEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _lowBatteryAlertsEnabled
        }
        set {
            let changed: Bool
            lock.lock()
            changed = (_lowBatteryAlertsEnabled != newValue)
            _lowBatteryAlertsEnabled = newValue
            if changed {
                defaults.set(newValue, forKey: Keys.alertsEnabled)
            }
            lock.unlock()
            if changed {
                onChange?()
            }
        }
    }

    public var syncToMacOSBatteryWidget: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _syncToMacOSBatteryWidget
        }
        set {
            let changed: Bool
            lock.lock()
            changed = (_syncToMacOSBatteryWidget != newValue)
            _syncToMacOSBatteryWidget = newValue
            if changed {
                defaults.set(newValue, forKey: Keys.widgetSyncEnabled)
            }
            lock.unlock()
            if changed {
                onChange?()
            }
        }
    }

    public var quickDropEnabled: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _quickDropEnabled
        }
        set {
            let changed: Bool
            lock.lock()
            changed = (_quickDropEnabled != newValue)
            _quickDropEnabled = newValue
            if changed {
                defaults.set(newValue, forKey: Keys.quickDropEnabled)
            }
            lock.unlock()
            if changed {
                onChange?()
            }
        }
    }

    /// Surface visual mode: `.classicFrosted` (pure NSVisualEffectView) or `.liquidGlass` (pure NSGlassEffectView).
    /// Emits `onAppearanceChange` (NOT `onChange`) so mode switches never trigger HID or widget churn.
    public var appearanceMode: AppearanceMode {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _appearanceMode
        }
        set {
            let changed: Bool
            let transparency: Double
            lock.lock()
            changed = (_appearanceMode != newValue)
            _appearanceMode = newValue
            transparency = _liquidGlassTransparency
            if changed {
                defaults.set(newValue.rawValue, forKey: Keys.appearanceMode)
            }
            lock.unlock()
            if changed {
                onAppearanceChange?(newValue, transparency)
            }
        }
    }

    /// Blend the desktop blur only; never signal device, layout or tint changes.
    public var backdropBlur: Double {
        get { lock.withLock { _backdropBlur } }
        set {
            guard newValue.isFinite else { return }
            let value = min(1, max(0, newValue))
            let changed = lock.withLock {
                guard _backdropBlur != value else { return false }
                _backdropBlur = value
                defaults.set(value, forKey: Keys.backdropBlur)
                return true
            }
            if changed { onBackdropBlurChange?(value) }
        }
    }

    /// Original tint preference. Higher values mean less tint, not less blur.
    public var liquidGlassTransparency: Double {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _liquidGlassTransparency
        }
        set {
            let clamped = min(1.0, max(0.0, newValue))
            let changed: Bool
            let mode: AppearanceMode
            lock.lock()
            changed = abs(_liquidGlassTransparency - clamped) > 0.0005
            _liquidGlassTransparency = clamped
            mode = _appearanceMode
            if changed {
                defaults.set(clamped, forKey: Keys.liquidGlassTransparency)
            }
            lock.unlock()
            if changed {
                onAppearanceChange?(mode, clamped)
            }
        }
    }

    public var enabledShareTargets: Set<ShareTargetID> {
        lock.lock()
        defer { lock.unlock() }
        return _enabledShareTargets
    }

    public func isShareTargetEnabled(_ target: ShareTargetID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return _enabledShareTargets.contains(target)
    }

    public func setShareTargetEnabled(_ enabled: Bool, for target: ShareTargetID) {
        let changed: Bool
        lock.lock()
        let currentlyEnabled = _enabledShareTargets.contains(target)
        changed = (currentlyEnabled != enabled)
        if changed {
            if enabled {
                _enabledShareTargets.insert(target)
            } else {
                _enabledShareTargets.remove(target)
            }
            let persisted = ShareTargetID.allCases
                .filter { _enabledShareTargets.contains($0) }
                .map(\.rawValue)
            defaults.set(persisted, forKey: Keys.enabledShareTargets)
            defaults.set(ShareTargetID.allCases.map(\.rawValue), forKey: Keys.configuredShareTargets)
        }
        lock.unlock()
        if changed {
            onChange?()
        }
    }

    public var devices: [DeviceSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return sortedSnapshotsLocked()
    }

    public var menuBarDevices: [DeviceSnapshot] {
        lock.lock()
        defer { lock.unlock() }
        return sortedSnapshotsLocked().filter(\.showInMenuBar)
    }

    public func snapshot(for deviceID: String) -> DeviceSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        return records[deviceID]?.snapshot
    }

    /// Applies targeted updates for specific device(s) (e.g. an unsolicited 0x0A sleep/wake push
    /// or a fast single-driver dongle status read) without altering unrelated devices' states.
    public func applyDeviceUpdates(
        _ results: [DriverPollResult],
        at date: Date = Date()
    ) {
        guard !results.isEmpty else { return }
        var pendingAlerts: [LowBatteryAlert] = []
        var pendingSwaps: [BatteryReplacedEvent] = []
        var didChange = false

        lock.lock()
        let wirelessItems = results.filter {
            if case .wiredCharging = $0.reading { return false }
            return true
        }
        let wiredItems = results.filter {
            if case .wiredCharging = $0.reading { return true }
            return false
        }

        for item in wirelessItems {
            let (changed, alert, swap) = applySingleItemLocked(item, at: date)
            if changed { didChange = true }
            if let alert { pendingAlerts.append(alert) }
            if let swap { pendingSwaps.append(swap) }
        }
        for item in wiredItems {
            if applyWiredChargingLocked(item, at: date) {
                didChange = true
            }
        }
        if didChange {
            saveCachedDevicesLocked()
        }
        lock.unlock()

        if didChange {
            onChange?()
        }
        for alert in pendingAlerts {
            onAlert?(alert)
        }
        for swap in pendingSwaps {
            onBatteryReplaced?(swap)
        }
    }

    public func applyPollResults(
        _ results: [DriverPollResult],
        attachedReceiverKeys: Set<String>,
        at date: Date = Date()
    ) {
        var pendingAlerts: [LowBatteryAlert] = []
        var pendingSwaps: [BatteryReplacedEvent] = []
        var didChange = false

        lock.lock()
        var reportedIDs = Set<String>()
        var activeWiredKeys = Set<String>()

        let wirelessItems = results.filter {
            if case .wiredCharging = $0.reading { return false }
            return true
        }
        let wiredItems = results.filter {
            if case .wiredCharging = $0.reading { return true }
            return false
        }

        for item in wirelessItems {
            reportedIDs.insert(item.descriptor.id)
            let (changed, alert, swap) = applySingleItemLocked(item, at: date)
            if changed { didChange = true }
            if let alert { pendingAlerts.append(alert) }
            if let swap { pendingSwaps.append(swap) }
        }

        for item in wiredItems {
            activeWiredKeys.insert(item.descriptor.receiverKey)
            if applyWiredChargingLocked(item, at: date) {
                didChange = true
            }
        }

        // Reconcile existing devices not directly returned in this poll pass.
        for (id, var record) in records {
            let before = record.snapshot
            if !reportedIDs.contains(id) {
                if attachedReceiverKeys.contains(record.descriptor.receiverKey) {
                    // Receiver is still plugged in, but device slot didn't report online -> asleep (preserve level).
                    if record.state != .asleep {
                        record.state = .asleep
                        logDiagnosticLocked(record: record, event: "state_changed", at: date, note: "\(before.state.rawValue)->asleep")
                    }
                    record.drainState.pauseTracking()
                } else {
                    // Receiver physically unplugged -> disconnected with no live reading.
                    if record.state != .disconnected {
                        record.state = .disconnected
                        record.level = nil
                        logDiagnosticLocked(record: record, event: "state_changed", at: date, note: "\(before.state.rawValue)->disconnected")
                    } else {
                        record.level = nil
                    }
                    record.drainState.pauseTracking()
                }
            }
            if let wiredKey = record.wiredReceiverKey,
               !activeWiredKeys.contains(wiredKey) && !attachedReceiverKeys.contains(wiredKey) {
                record.wiredReceiverKey = nil
                record.wiredLevel = nil
                logDiagnosticLocked(record: record, event: "wired_charge_end", at: date, note: "usb_detached")
            }
            if hasMeaningfulSnapshotChange(from: before, to: record.snapshot) {
                didChange = true
            }
            records[id] = record
        }

        if didChange {
            saveCachedDevicesLocked()
        }
        lock.unlock()

        if didChange {
            onChange?()
        }
        for alert in pendingAlerts {
            onAlert?(alert)
        }
        for swap in pendingSwaps {
            onBatteryReplaced?(swap)
        }
    }

    private func applySingleItemLocked(
        _ item: DriverPollResult,
        at date: Date
    ) -> (Bool, LowBatteryAlert?, BatteryReplacedEvent?) {
        let desc = item.descriptor
        let isNew = (records[desc.id] == nil)
        var record = records[desc.id] ?? DeviceRecord(
            descriptor: desc,
            state: .disconnected,
            level: nil,
            lastUpdated: nil,
            history: [],
            showInMenuBar: true
        )
        let before = record.snapshot
        let previousLevel = record.level
        record.descriptor = desc
        var emittedAlert: LowBatteryAlert?
        var emittedSwap: BatteryReplacedEvent?

        switch item.reading {
        case .online(let level):
            let previousState = record.state
            record.state = .online
            record.level = level
            record.lastUpdated = date

            if previousState != .online {
                logDiagnosticLocked(record: record, event: "state_changed", at: date, previousLevel: previousLevel, note: "\(previousState.rawValue)->online")
            }
            if previousLevel != level {
                logDiagnosticLocked(record: record, event: "level_changed", at: date, previousLevel: previousLevel)
            }

            if record.wiredReceiverKey != nil {
                record.drainState.pauseTracking()
            } else {
                // Confirmed USB wired charging session just ended -> if battery gained >= +1%,
                // immediately reset drain model so UI cleanly shows "统计耗电中" until first drop.
                if record.hadWiredChargingSession {
                    record.hadWiredChargingSession = false
                    let baseLevel = record.preWiredLevel ?? previousLevel
                    record.preWiredLevel = nil
                    if let baseLevel, level > baseLevel {
                        record.drainState.resetAll(anchorLevel: level, at: date)
                        logDiagnosticLocked(record: record, event: "wired_charge_reset", at: date, previousLevel: baseLevel, note: "gain=+\(level - baseLevel)")
                    } else {
                        logDiagnosticLocked(record: record, event: "wired_charge_end", at: date, previousLevel: baseLevel, note: "no_gain")
                    }
                }
                if desc.powerSource == .replaceableBattery {
                    if let prev = previousLevel, level - prev >= Self.batterySwapMinJump {
                        // Fresh dry-cell battery detected: reset history, drain state, and alert state cleanly.
                        record.history = [BatterySample(timestamp: date, level: level)]
                        record.drainState.resetAll(anchorLevel: level, at: date)
                        alertEvaluator.reset(deviceID: desc.id)
                        logDiagnosticLocked(record: record, event: "battery_swap_reset", at: date, previousLevel: prev, note: "jump=+\(level - prev)")
                        emittedSwap = BatteryReplacedEvent(
                            deviceID: desc.id,
                            deviceName: desc.name,
                            previousLevel: prev,
                            newLevel: level
                        )
                    } else {
                        appendHistoryIfNeeded(&record.history, level: level, at: date)
                        var transitions: [BatteryDrainTransition] = []
                        record.drainState.recordOnline(
                            level: level,
                            at: date,
                            powerSource: desc.powerSource,
                            staleTTL: drainStateTTL,
                            onEvent: diagnosticLogger != nil ? { transitions.append($0) } : nil
                        )
                        for t in transitions {
                            logDiagnosticLocked(record: record, event: t.event, at: date, previousLevel: previousLevel, rawRatePerHour: t.rawRatePerHour, note: t.note)
                        }
                    }
                } else {
                    appendHistoryIfNeeded(&record.history, level: level, at: date)
                    var transitions: [BatteryDrainTransition] = []
                    record.drainState.recordOnline(
                        level: level,
                        at: date,
                        powerSource: desc.powerSource,
                        staleTTL: drainStateTTL,
                        onEvent: diagnosticLogger != nil ? { transitions.append($0) } : nil
                    )
                    for t in transitions {
                        logDiagnosticLocked(record: record, event: t.event, at: date, previousLevel: previousLevel, rawRatePerHour: t.rawRatePerHour, note: t.note)
                    }
                }
            }

            emittedAlert = alertEvaluator.evaluate(
                device: desc,
                level: level,
                enabled: _lowBatteryAlertsEnabled
            )

        case .onlinePendingLevel:
            let previousState = record.state
            record.state = .online
            if previousState != .online {
                logDiagnosticLocked(record: record, event: "state_changed", at: date, previousLevel: previousLevel, note: "\(previousState.rawValue)->online_pending")
            }

        case .wiredCharging:
            record.drainState.pauseTracking()

        case .asleep:
            let previousState = record.state
            record.state = .asleep
            record.drainState.pauseTracking()
            if previousState != .asleep {
                logDiagnosticLocked(record: record, event: "state_changed", at: date, previousLevel: previousLevel, note: "\(previousState.rawValue)->asleep")
            }

        case .notReady, .ignored:
            break
        }

        let changed = isNew || hasMeaningfulSnapshotChange(from: before, to: record.snapshot)
        records[desc.id] = record
        return (changed, emittedAlert, emittedSwap)
    }

    /// Compares all semantically visible fields in O(1) (ignoring timestamp-only ticks on steady
    /// 30s dongle polls) so steady unchanged polls incur zero JSON/UserDefaults/main-thread churn.
    private func hasMeaningfulSnapshotChange(from before: DeviceSnapshot, to after: DeviceSnapshot) -> Bool {
        before.descriptor != after.descriptor ||
        before.state != after.state ||
        before.level != after.level ||
        before.showInMenuBar != after.showInMenuBar ||
        before.isCharging != after.isCharging ||
        before.isWired != after.isWired ||
        before.lastKnownLevel != after.lastKnownLevel ||
        before.drainEstimate != after.drainEstimate ||
        before.history.count != after.history.count ||
        before.history.last != after.history.last
    }

    /// Correlates a wired USB charging keyboard/mouse into its existing paired 2.4G wireless record
    /// (matched by Vendor ID + PeripheralKind) without creating duplicate cards or polluting the list
    /// with wired-only peripherals.
    private func applyWiredChargingLocked(_ item: DriverPollResult, at date: Date) -> Bool {
        guard case .wiredCharging(let wiredLevel) = item.reading else { return false }
        let desc = item.descriptor

        let candidates = records.values.filter {
            $0.descriptor.vendorID == desc.vendorID && $0.descriptor.kind == desc.kind
        }
        guard let target = candidates.sorted(by: { lhs, rhs in
            if lhs.wiredReceiverKey == desc.receiverKey { return true }
            if rhs.wiredReceiverKey == desc.receiverKey { return false }
            return (lhs.lastUpdated ?? .distantPast) > (rhs.lastUpdated ?? .distantPast)
        }).first else {
            return false
        }

        var record = target
        let before = record.snapshot
        let wasWired = (record.wiredReceiverKey != nil)
        if !record.hadWiredChargingSession {
            record.preWiredLevel = record.level
            record.hadWiredChargingSession = true
        }
        record.wiredReceiverKey = desc.receiverKey
        record.wiredLevel = wiredLevel
        record.lastUpdated = date
        record.drainState.pauseTracking()
        if let wiredLevel {
            record.level = wiredLevel
            appendHistoryIfNeeded(&record.history, level: wiredLevel, at: date)
        }
        if !wasWired {
            logDiagnosticLocked(record: record, event: "wired_charge_start", at: date, previousLevel: record.preWiredLevel, note: desc.receiverKey)
        }
        records[record.descriptor.id] = record
        return hasMeaningfulSnapshotChange(from: before, to: record.snapshot)
    }

    /// Pauses active drain tracking across all devices (e.g. when macOS enters sleep, screen locks,
    /// or app terminates) and flushes accumulated active-usage seconds cleanly to UserDefaults.
    public func pauseActiveTracking() {
        lock.lock()
        for (id, var record) in records {
            record.drainState.pauseTracking()
            records[id] = record
        }
        saveCachedDevicesLocked()
        lock.unlock()
    }

    @discardableResult
    public func markReceiverDisconnected(vendorID: Int, productID: Int) -> Bool {
        let key = String(format: "%04X:%04X", vendorID, productID)
        var didChange = false
        var clearedWiredAttachment = false

        lock.lock()
        let now = Date()
        for (id, var record) in records {
            let before = record.snapshot
            if record.descriptor.receiverKey == key {
                if record.state != .disconnected {
                    record.state = .disconnected
                    record.level = nil
                    logDiagnosticLocked(record: record, event: "state_changed", at: now, note: "\(before.state.rawValue)->disconnected")
                } else {
                    record.level = nil
                }
                record.drainState.pauseTracking()
            }
            if record.wiredReceiverKey == key {
                record.wiredReceiverKey = nil
                record.wiredLevel = nil
                clearedWiredAttachment = true
                logDiagnosticLocked(record: record, event: "wired_charge_end", at: now, note: "usb_unplugged")
            }
            if record.snapshot != before {
                records[id] = record
                didChange = true
            }
        }
        if didChange {
            saveCachedDevicesLocked()
        }
        lock.unlock()

        if didChange {
            onChange?()
        }
        return clearedWiredAttachment
    }

    public func setShowInMenuBar(_ visible: Bool, for deviceID: String) {
        var didChange = false
        lock.lock()
        if var record = records[deviceID], record.showInMenuBar != visible {
            record.showInMenuBar = visible
            records[deviceID] = record
            saveCachedDevicesLocked()
            didChange = true
        }
        lock.unlock()

        if didChange {
            onChange?()
        }
    }

    public func removeDevice(id: String) {
        var didChange = false
        lock.lock()
        if records.removeValue(forKey: id) != nil {
            alertEvaluator.reset(deviceID: id)
            saveCachedDevicesLocked()
            didChange = true
        }
        lock.unlock()

        if didChange {
            onChange?()
        }
    }

    private func appendHistoryIfNeeded(_ history: inout [BatterySample], level: Int, at date: Date) {
        pruneStaleHistory(&history, now: date)
        if let last = history.last {
            let elapsed = date.timeIntervalSince(last.timestamp)
            if last.level == level && elapsed < sampleMinInterval {
                return
            }
        }
        history.append(BatterySample(timestamp: date, level: level))
        if history.count > historyLimit {
            history.removeFirst(history.count - historyLimit)
        }
    }

    private func pruneStaleHistory(_ history: inout [BatterySample], now: Date) {
        guard !history.isEmpty else { return }
        let cutoff = now.addingTimeInterval(-historyRetentionInterval)
        var firstValidIndex = 0
        while firstValidIndex < history.count && history[firstValidIndex].timestamp < cutoff {
            firstValidIndex += 1
        }
        if firstValidIndex > 0 {
            history.removeFirst(firstValidIndex)
        }
        if history.count > historyLimit {
            history.removeFirst(history.count - historyLimit)
        }
    }

    private func sortedSnapshotsLocked() -> [DeviceSnapshot] {
        records.values
            .map(\.snapshot)
            .sorted { lhs, rhs in
                let lhsRank = kindOrder(lhs.descriptor.kind)
                let rhsRank = kindOrder(rhs.descriptor.kind)
                if lhsRank != rhsRank { return lhsRank < rhsRank }
                if lhs.descriptor.name != rhs.descriptor.name {
                    return lhs.descriptor.name < rhs.descriptor.name
                }
                return lhs.descriptor.id < rhs.descriptor.id
            }
    }

    private func kindOrder(_ kind: PeripheralKind) -> Int {
        switch kind {
        case .keyboard: return 0
        case .mouse: return 1
        case .headset: return 2
        case .gamepad: return 3
        }
    }

    private func loadCachedDevices(now: Date) {
        guard let data = defaults.data(forKey: Keys.cachedDevices),
              let persisted = try? JSONDecoder().decode([PersistedDevice].self, from: data) else {
            return
        }
        for item in persisted {
            let initialState: ConnectionState = (item.lastLevel != nil) ? .asleep : .disconnected
            var history = item.history ?? []
            pruneStaleHistory(&history, now: now)
            var drainState = item.drainState ?? BatteryDrainState()
            if drainState.hasImplausiblePersistedRate {
                drainState = BatteryDrainState()
            }
            drainState.pruneIfStale(now: now, ttl: drainStateTTL)
            if (drainState.emaDrainRatePerHour == nil || drainState.emaDailyDrainPerDay == nil || drainState.usageDayKey == nil) && history.count >= 2 {
                drainState.bootstrap(
                    from: history,
                    powerSource: item.descriptor.powerSource,
                    staleTTL: drainStateTTL
                )
            }
            drainState.pauseTracking()
            records[item.descriptor.id] = DeviceRecord(
                descriptor: item.descriptor,
                state: initialState,
                level: item.lastLevel,
                lastUpdated: item.lastUpdated,
                history: history,
                showInMenuBar: item.showInMenuBar,
                wiredReceiverKey: nil,
                wiredLevel: nil,
                drainState: drainState
            )
        }
    }

    private func logDiagnosticLocked(
        record: DeviceRecord,
        event: String,
        at date: Date,
        previousLevel: Int? = nil,
        rawRatePerHour: Double? = nil,
        note: String? = nil
    ) {
        guard let diagnosticLogger else { return }
        let stateLabel = (record.wiredReceiverKey != nil) ? "wired_charging" : record.state.rawValue
        diagnosticLogger.log(
            deviceID: record.descriptor.id,
            deviceName: record.descriptor.name,
            event: event,
            at: date,
            level: record.wiredLevel ?? record.level,
            previousLevel: previousLevel,
            state: stateLabel,
            anchorLevel: record.drainState.anchorLevel,
            accumulatedActiveSeconds: record.drainState.accumulatedActiveSeconds,
            pendingDropLevel: record.drainState.pendingDropLevel,
            pendingDropActiveSeconds: record.drainState.pendingDropLevel != nil ? record.drainState.pendingDropActiveSeconds : nil,
            pendingChargeLevel: record.drainState.pendingChargeLevel,
            pendingChargeActiveSeconds: record.drainState.pendingChargeLevel != nil ? record.drainState.pendingChargeActiveSeconds : nil,
            rawRatePerHour: rawRatePerHour,
            emaDrainRatePerHour: record.drainState.emaDrainRatePerHour,
            emaDailyDrainPerDay: record.drainState.emaDailyDrainPerDay,
            note: note
        )
    }

    private func saveCachedDevicesLocked() {
        let payload = records.values.map { record in
            PersistedDevice(
                descriptor: record.descriptor,
                lastLevel: record.level,
                lastUpdated: record.lastUpdated,
                showInMenuBar: record.showInMenuBar,
                history: record.history,
                drainState: record.drainState
            )
        }
        if let data = try? JSONEncoder().encode(payload) {
            defaults.set(data, forKey: Keys.cachedDevices)
        }
    }
}
