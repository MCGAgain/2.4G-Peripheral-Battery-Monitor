import Foundation

/// Immutable snapshot of a peripheral's estimated active drain speed and remaining runtime.
public struct BatteryDrainEstimate: Equatable, Sendable {
    /// Smoothed active discharge rate in percent per hour (strictly > 0).
    public let drainRatePerHour: Double
    /// Estimated remaining active runtime in seconds (frozen when `isPaused == true`).
    public let remainingSeconds: TimeInterval
    /// True while the peripheral is asleep (estimate is frozen and not recalculated).
    public let isPaused: Bool

    public init(drainRatePerHour: Double, remainingSeconds: TimeInterval, isPaused: Bool) {
        self.drainRatePerHour = drainRatePerHour
        self.remainingSeconds = max(0, remainingSeconds)
        self.isPaused = isPaused
    }

    public var formattedRemainingTime: String {
        let totalMinutes = Int(floor(remainingSeconds / 60.0))
        if totalMinutes < 1 {
            return "< 1分钟"
        }
        if totalMinutes < 60 {
            return "约 \(totalMinutes)分钟"
        }
        let totalHours = totalMinutes / 60
        let remMinutes = totalMinutes % 60
        if totalHours < 6 {
            return remMinutes > 0 ? "约 \(totalHours)小时\(remMinutes)分" : "约 \(totalHours)小时"
        }
        if totalHours < 24 {
            return "约 \(totalHours)小时"
        }
        let days = totalHours / 24
        let remHours = totalHours % 24
        if days < 7 {
            return remHours > 0 ? "约 \(days)天\(remHours)小时" : "约 \(days)天"
        }
        if days < 100 {
            return "约 \(days)天"
        }
        return "> 99天"
    }

    public var formattedDrainRate: String {
        if drainRatePerHour >= 0.2 {
            return String(format: "%.1f%%/时", drainRatePerHour)
        }
        return String(format: "%.1f%%/天", drainRatePerHour * 24.0)
    }

    /// Compact single-line caption sized cleanly for `BatteryMonitor`'s 2-column device cards.
    public var compactCardLabel: String {
        if isPaused {
            return formattedRemainingTime
        }
        return "\(formattedRemainingTime) · \(formattedDrainRate)"
    }

    /// Detailed hover tooltip explaining active-only measurement and pause state.
    public var tooltipText: String {
        if isPaused {
            return "预计可用 \(formattedRemainingTime)（设备休眠中，已暂停计算）"
        }
        return "预计可用 \(formattedRemainingTime) · 耗电约 \(formattedDrainRate)（仅统计活跃时段）"
    }
}

/// Strictly O(1) time and O(1) space dynamic active-drain estimator (~64 bytes per device).
///
/// Algorithm highlights:
/// - **Zero extra polling**: updates piggyback directly on existing battery polls and ONLY
///   recalculate remaining runtime when the battery percentage actually updates (drops or charges).
/// - **Minimal CPU cycles**: steady unchanged-level syncs execute 1 subtraction, 1 range check,
///   and 1 addition — zero divisions, zero allocations, zero UI/UserDefaults writes.
/// - **Immediate provisional estimate**: produces an initial estimate on the very first valid
///   drop (`>= 60s`), sharpens rapidly on the first full integer interval (`alpha = 0.70`), and
///   adapts dynamically to sudden load shifts like keyboard backlight on/off (`alpha = 0.55`).
/// - **Charge reset (`>= +3%` rise)**: ignores `+1%..+2%` minor voltage bounce; rises `>= +3%`
///   clear prior drain data to start fresh post-charge calculation.
/// - **Strict sleep isolation**: `pauseTracking()` stops active timing and freezes the remaining
///   estimate; inter-poll gaps > 15m are also rejected as session breaks.
public struct BatteryDrainState: Codable, Equatable, Sendable {
    public static let maxContinuousActiveGap: TimeInterval = 900.0       // 15 min
    public static let minDropIntervalSeconds: TimeInterval = 60.0        // reject <60s glitches
    public static let chargeResetMinRise: Int = 3                        // >= +3% rise -> charged, reset calculation
    public static let minDrainRatePerHour: Double = 0.02                 // ~208 days max
    public static let maxDrainRatePerHour: Double = 60.0                 // ~1.67 hours min
    public static let steadyAlpha: Double = 0.30
    public static let regimeShiftAlpha: Double = 0.55
    public static let exactEdgeCorrectionAlpha: Double = 0.70            // fast lock-on after provisional first drop
    public static let regimeShiftHighRatio: Double = 1.6
    public static let regimeShiftLowRatio: Double = 0.6
    public static let defaultStaleTTL: TimeInterval = 7 * 86_400.0       // 7 days

    public var anchorLevel: Int?
    public var anchorIsExactEdge: Bool
    public var accumulatedActiveSeconds: Double
    public var emaDrainRatePerHour: Double?
    public var dropCount: Int
    public var cachedRemainingSeconds: Double?
    public var lastEstimateUpdatedAt: Date?

    // Transient runtime-only timestamp (never persisted across launches so app-closed gaps are excluded).
    private var lastActiveTimestamp: Date?

    private enum CodingKeys: String, CodingKey {
        case anchorLevel
        case anchorIsExactEdge
        case accumulatedActiveSeconds
        case emaDrainRatePerHour
        case dropCount
        case cachedRemainingSeconds
        case lastEstimateUpdatedAt
    }

    public init(
        anchorLevel: Int? = nil,
        anchorIsExactEdge: Bool = false,
        accumulatedActiveSeconds: Double = 0,
        emaDrainRatePerHour: Double? = nil,
        dropCount: Int = 0,
        cachedRemainingSeconds: Double? = nil,
        lastEstimateUpdatedAt: Date? = nil
    ) {
        self.anchorLevel = anchorLevel
        self.anchorIsExactEdge = anchorIsExactEdge
        self.accumulatedActiveSeconds = accumulatedActiveSeconds
        self.emaDrainRatePerHour = emaDrainRatePerHour
        self.dropCount = dropCount
        self.cachedRemainingSeconds = cachedRemainingSeconds
        self.lastEstimateUpdatedAt = lastEstimateUpdatedAt
        self.lastActiveTimestamp = nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.anchorLevel = try c.decodeIfPresent(Int.self, forKey: .anchorLevel)
        self.anchorIsExactEdge = try c.decodeIfPresent(Bool.self, forKey: .anchorIsExactEdge) ?? false
        self.accumulatedActiveSeconds = try c.decodeIfPresent(Double.self, forKey: .accumulatedActiveSeconds) ?? 0
        self.emaDrainRatePerHour = try c.decodeIfPresent(Double.self, forKey: .emaDrainRatePerHour)
        self.dropCount = try c.decodeIfPresent(Int.self, forKey: .dropCount) ?? 0
        self.cachedRemainingSeconds = try c.decodeIfPresent(Double.self, forKey: .cachedRemainingSeconds)
        self.lastEstimateUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .lastEstimateUpdatedAt)
        self.lastActiveTimestamp = nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(anchorLevel, forKey: .anchorLevel)
        try c.encode(anchorIsExactEdge, forKey: .anchorIsExactEdge)
        try c.encode(accumulatedActiveSeconds, forKey: .accumulatedActiveSeconds)
        try c.encodeIfPresent(emaDrainRatePerHour, forKey: .emaDrainRatePerHour)
        try c.encode(dropCount, forKey: .dropCount)
        try c.encodeIfPresent(cachedRemainingSeconds, forKey: .cachedRemainingSeconds)
        try c.encodeIfPresent(lastEstimateUpdatedAt, forKey: .lastEstimateUpdatedAt)
    }

    public static func == (lhs: BatteryDrainState, rhs: BatteryDrainState) -> Bool {
        lhs.anchorLevel == rhs.anchorLevel &&
        lhs.anchorIsExactEdge == rhs.anchorIsExactEdge &&
        lhs.accumulatedActiveSeconds == rhs.accumulatedActiveSeconds &&
        lhs.emaDrainRatePerHour == rhs.emaDrainRatePerHour &&
        lhs.dropCount == rhs.dropCount &&
        lhs.cachedRemainingSeconds == rhs.cachedRemainingSeconds &&
        lhs.lastEstimateUpdatedAt == rhs.lastEstimateUpdatedAt
    }

    /// O(1) online sync update. Returns `true` only when the visible estimate actually changed.
    @discardableResult
    public mutating func recordOnline(
        level: Int,
        at now: Date,
        powerSource: PowerSource,
        staleTTL: TimeInterval = BatteryDrainState.defaultStaleTTL
    ) -> Bool {
        guard (1...100).contains(level) else { return false }

        let oldRemaining = cachedRemainingSeconds
        let oldRate = emaDrainRatePerHour

        pruneIfStale(now: now, ttl: staleTTL)

        guard let anchor = anchorLevel else {
            anchorLevel = level
            anchorIsExactEdge = false
            accumulatedActiveSeconds = 0
            lastActiveTimestamp = now
            if emaDrainRatePerHour != nil {
                recomputeEstimate(for: level, at: now)
            }
            return cachedRemainingSeconds != oldRemaining || emaDrainRatePerHour != oldRate
        }

        if let lastActive = lastActiveTimestamp {
            let dt = now.timeIntervalSince(lastActive)
            if dt > 0 && dt <= Self.maxContinuousActiveGap {
                accumulatedActiveSeconds += dt
            }
        }
        lastActiveTimestamp = now

        if level < anchor {
            // Actual percentage drop -> O(1) adaptive EWMA update + refresh estimate alongside battery update.
            let delta = Double(anchor - level)
            if accumulatedActiveSeconds >= Self.minDropIntervalSeconds {
                let dtHours = accumulatedActiveSeconds / 3600.0
                let rawRate = delta / dtHours
                let clampedRate = min(Self.maxDrainRatePerHour, max(Self.minDrainRatePerHour, rawRate))
                if let prev = emaDrainRatePerHour {
                    let ratio = clampedRate / prev
                    let alpha: Double
                    if dropCount == 1 && anchorIsExactEdge {
                        // First full unbiased interval after a provisional first drop -> lock on fast.
                        alpha = Self.exactEdgeCorrectionAlpha
                    } else if ratio >= Self.regimeShiftHighRatio || ratio <= Self.regimeShiftLowRatio {
                        alpha = Self.regimeShiftAlpha
                    } else {
                        alpha = Self.steadyAlpha
                    }
                    emaDrainRatePerHour = prev + alpha * (clampedRate - prev)
                } else {
                    emaDrainRatePerHour = clampedRate
                }
                dropCount += 1
            }
            anchorLevel = level
            anchorIsExactEdge = true
            accumulatedActiveSeconds = 0
            recomputeEstimate(for: level, at: now)
        } else if level >= anchor + Self.chargeResetMinRise {
            // Significant rise (>= +3%) -> device was charged / battery replaced: clear prior drain model.
            resetAll(anchorLevel: level, at: now)
        }
        // Unchanged level (level == anchor) or minor +1..2% voltage bounce: zero extra computation.

        return cachedRemainingSeconds != oldRemaining || emaDrainRatePerHour != oldRate
    }

    /// Cold-start one-shot bootstrap from bounded persisted history (<= 48 points) when a device
    /// already has local drop records but no learned rate yet.
    public mutating func bootstrap(
        from history: [BatterySample],
        powerSource: PowerSource,
        staleTTL: TimeInterval = BatteryDrainState.defaultStaleTTL
    ) {
        guard emaDrainRatePerHour == nil, history.count >= 2 else { return }
        var replay = BatteryDrainState()
        for sample in history {
            replay.recordOnline(level: sample.level, at: sample.timestamp, powerSource: powerSource, staleTTL: staleTTL)
        }
        replay.pauseTracking()
        if replay.emaDrainRatePerHour != nil {
            self = replay
        }
    }

    /// Freezes active-time tracking when device sleeps, disconnects, charges, or Mac enters sleep.
    /// Intentionally does NOT alter `cachedRemainingSeconds`.
    public mutating func pauseTracking() {
        lastActiveTimestamp = nil
    }

    /// Expires stale learned drain state after prolonged inactivity (default 7 days).
    public mutating func pruneIfStale(now: Date, ttl: TimeInterval = BatteryDrainState.defaultStaleTTL) {
        guard let lastUpdated = lastEstimateUpdatedAt else { return }
        if now.timeIntervalSince(lastUpdated) > ttl {
            resetAll(anchorLevel: nil, at: nil)
        }
    }

    public mutating func resetAll(anchorLevel: Int?, at now: Date?) {
        self.anchorLevel = anchorLevel
        self.anchorIsExactEdge = false
        self.accumulatedActiveSeconds = 0
        self.emaDrainRatePerHour = nil
        self.dropCount = 0
        self.cachedRemainingSeconds = nil
        self.lastEstimateUpdatedAt = now
        self.lastActiveTimestamp = now
    }

    public func currentEstimate(isAsleep: Bool) -> BatteryDrainEstimate? {
        guard let rate = emaDrainRatePerHour,
              let remaining = cachedRemainingSeconds,
              rate.isFinite, rate > 0,
              remaining.isFinite, remaining >= 0 else {
            return nil
        }
        return BatteryDrainEstimate(
            drainRatePerHour: rate,
            remainingSeconds: remaining,
            isPaused: isAsleep
        )
    }

    private mutating func recomputeEstimate(for level: Int, at now: Date) {
        guard let rate = emaDrainRatePerHour, rate.isFinite, rate > 0, level > 0 else {
            cachedRemainingSeconds = nil
            return
        }
        cachedRemainingSeconds = (Double(level) / rate) * 3600.0
        lastEstimateUpdatedAt = now
    }
}
