import Foundation

public final class BatteryStore {
    private struct PersistedDevice: Codable {
        let descriptor: DeviceDescriptor
        let lastLevel: Int?
        let lastUpdated: Date?
        let showInMenuBar: Bool
    }

    private struct DeviceRecord {
        var descriptor: DeviceDescriptor
        var state: ConnectionState
        var level: Int?
        var lastUpdated: Date?
        var history: [BatterySample]
        var showInMenuBar: Bool
        var isCharging: Bool = false
        var chargingBaselineLevel: Int? = nil
        var lastChargeRiseAt: Date? = nil

        var snapshot: DeviceSnapshot {
            DeviceSnapshot(
                descriptor: descriptor,
                state: state,
                level: level,
                lastUpdated: lastUpdated,
                history: history,
                showInMenuBar: showInMenuBar,
                isCharging: isCharging
            )
        }
    }

    public static let chargingMinRise: Int = 2
    public static let chargingStallTimeout: TimeInterval = 15 * 60
    public static let batterySwapMinJump: Int = 15

    private enum Keys {
        static let layout = "batterymonitor.menuBarLayout"
        static let alertsEnabled = "batterymonitor.lowBatteryAlertsEnabled"
        static let cachedDevices = "batterymonitor.cachedDevices"
    }

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let historyLimit: Int
    private let sampleMinInterval: TimeInterval
    private let alertEvaluator = LowBatteryEvaluator()

    private var records: [String: DeviceRecord] = [:]
    private var _layout: MenuBarLayout
    private var _lowBatteryAlertsEnabled: Bool

    public var onChange: (() -> Void)?
    public var onAlert: ((LowBatteryAlert) -> Void)?
    public var onBatteryReplaced: ((BatteryReplacedEvent) -> Void)?

    public init(
        defaults: UserDefaults = .standard,
        historyLimit: Int = 48,
        sampleMinInterval: TimeInterval = 300
    ) {
        self.defaults = defaults
        self.historyLimit = max(1, historyLimit)
        self.sampleMinInterval = sampleMinInterval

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

        loadCachedDevices()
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
        for item in results {
            let (changed, alert, swap) = applySingleItemLocked(item, at: date)
            if changed { didChange = true }
            if let alert { pendingAlerts.append(alert) }
            if let swap { pendingSwaps.append(swap) }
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

        for item in results {
            reportedIDs.insert(item.descriptor.id)
            let (changed, alert, swap) = applySingleItemLocked(item, at: date)
            if changed { didChange = true }
            if let alert { pendingAlerts.append(alert) }
            if let swap { pendingSwaps.append(swap) }
        }

        // Reconcile existing devices not directly returned in this poll pass.
        for (id, var record) in records where !reportedIDs.contains(id) {
            let before = record.snapshot
            if attachedReceiverKeys.contains(record.descriptor.receiverKey) {
                // Receiver is still plugged in, but device slot didn't report online -> asleep (preserve level).
                if record.state != .asleep {
                    record.state = .asleep
                }
                record.isCharging = false
                record.lastChargeRiseAt = nil
            } else {
                // Receiver physically unplugged -> disconnected with no live reading.
                record.state = .disconnected
                record.level = nil
                record.isCharging = false
                record.chargingBaselineLevel = nil
                record.lastChargeRiseAt = nil
            }
            if record.snapshot != before {
                didChange = true
                records[id] = record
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
            record.state = .online
            record.level = level
            record.lastUpdated = date

            if desc.powerSource == .replaceableBattery {
                record.isCharging = false
                record.lastChargeRiseAt = nil
                if let prev = previousLevel, level - prev >= Self.batterySwapMinJump {
                    // Fresh dry-cell battery detected: reset history and alert state cleanly.
                    record.history = [BatterySample(timestamp: date, level: level)]
                    alertEvaluator.reset(deviceID: desc.id)
                    emittedSwap = BatteryReplacedEvent(
                        deviceID: desc.id,
                        deviceName: desc.name,
                        previousLevel: prev,
                        newLevel: level
                    )
                } else {
                    appendHistoryIfNeeded(&record.history, level: level, at: date)
                }
            } else {
                // Rechargeable device: infer charging when level rises >= +2% above baseline;
                // exit charging on >= 1% drop or 15 minutes without any increase.
                if record.isCharging {
                    if let prev = previousLevel, level < prev {
                        record.isCharging = false
                        record.chargingBaselineLevel = level
                        record.lastChargeRiseAt = nil
                    } else if let prev = previousLevel, level > prev {
                        record.lastChargeRiseAt = date
                        record.chargingBaselineLevel = level
                    } else if let riseAt = record.lastChargeRiseAt,
                              date.timeIntervalSince(riseAt) >= Self.chargingStallTimeout {
                        record.isCharging = false
                        record.chargingBaselineLevel = level
                        record.lastChargeRiseAt = nil
                    }
                } else {
                    if let baseline = record.chargingBaselineLevel {
                        if level - baseline >= Self.chargingMinRise {
                            record.isCharging = true
                            record.lastChargeRiseAt = date
                            record.chargingBaselineLevel = level
                        } else if level < baseline {
                            record.chargingBaselineLevel = level
                        }
                    } else {
                        record.chargingBaselineLevel = level
                    }
                }
                appendHistoryIfNeeded(&record.history, level: level, at: date)
            }

            emittedAlert = alertEvaluator.evaluate(
                device: desc,
                level: level,
                enabled: _lowBatteryAlertsEnabled
            )

        case .onlinePendingLevel:
            record.state = .online

        case .asleep:
            record.state = .asleep
            record.isCharging = false
            record.lastChargeRiseAt = nil

        case .notReady, .ignored:
            break
        }

        let changed = isNew || (record.snapshot != before)
        records[desc.id] = record
        return (changed, emittedAlert, emittedSwap)
    }

    public func markReceiverDisconnected(vendorID: Int, productID: Int) {
        let key = String(format: "%04X:%04X", vendorID, productID)
        var didChange = false

        lock.lock()
        for (id, var record) in records where record.descriptor.receiverKey == key {
            if record.state != .disconnected || record.level != nil || record.isCharging {
                record.state = .disconnected
                record.level = nil
                record.isCharging = false
                record.chargingBaselineLevel = nil
                record.lastChargeRiseAt = nil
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

    private func loadCachedDevices() {
        guard let data = defaults.data(forKey: Keys.cachedDevices),
              let persisted = try? JSONDecoder().decode([PersistedDevice].self, from: data) else {
            return
        }
        for item in persisted {
            let initialState: ConnectionState = (item.lastLevel != nil) ? .asleep : .disconnected
            records[item.descriptor.id] = DeviceRecord(
                descriptor: item.descriptor,
                state: initialState,
                level: item.lastLevel,
                lastUpdated: item.lastUpdated,
                history: [],
                showInMenuBar: item.showInMenuBar,
                isCharging: false,
                chargingBaselineLevel: nil,
                lastChargeRiseAt: nil
            )
        }
    }

    private func saveCachedDevicesLocked() {
        let payload = records.values.map { record in
            PersistedDevice(
                descriptor: record.descriptor,
                lastLevel: record.level,
                lastUpdated: record.lastUpdated,
                showInMenuBar: record.showInMenuBar
            )
        }
        if let data = try? JSONEncoder().encode(payload) {
            defaults.set(data, forKey: Keys.cachedDevices)
        }
    }
}
