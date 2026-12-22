import Foundation

/// Compact formatter for per-device active usage durations (e.g. "2小时38分", "45分钟").
public enum DeviceUsageFormatter {
    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let clamped = max(0, seconds)
        let totalMinutes = Int(floor(clamped / 60.0))
        if totalMinutes < 1 {
            return "< 1分钟"
        }
        if totalMinutes < 60 {
            return "\(totalMinutes)分钟"
        }
        let hours = totalMinutes / 60
        let remMinutes = totalMinutes % 60
        return remMinutes > 0 ? "\(hours)小时\(remMinutes)分" : "\(hours)小时"
    }
}

/// Immutable snapshot of a peripheral's dual-horizon remaining runtime estimate:
/// 1. **Continuous active usage** (`连续使用时长`) — active online usage excluding sleep/standby.
/// 2. **Real-world standby/calendar** (`实际待机时长`) — daily usage rhythm including standby & sleep.
public struct BatteryDrainEstimate: Equatable, Sendable {
    /// Smoothed active discharge rate in percent per hour (`nil` while still collecting active drops).
    public let drainRatePerHour: Double?
    /// Estimated remaining continuous active usage runtime in seconds (frozen when `isPaused == true`).
    public let remainingSeconds: TimeInterval?
    /// True while the peripheral is asleep (continuous estimate is frozen and not recalculated).
    public let isPaused: Bool

    /// Smoothed real-world calendar discharge rate in percent per day (`nil` until >= 20h span).
    public let dailyDrainRatePerDay: Double?
    /// Estimated remaining real-world standby/calendar days factoring in daily usage rhythm.
    public let realWorldRemainingDays: Double?

    public init(
        drainRatePerHour: Double?,
        remainingSeconds: TimeInterval?,
        isPaused: Bool,
        dailyDrainRatePerDay: Double? = nil,
        realWorldRemainingDays: Double? = nil
    ) {
        self.drainRatePerHour = drainRatePerHour
        self.remainingSeconds = remainingSeconds.map { max(0, $0) }
        self.isPaused = isPaused
        self.dailyDrainRatePerDay = dailyDrainRatePerDay
        self.realWorldRemainingDays = realWorldRemainingDays.map { max(0, $0) }
    }

    public var hasContinuousEstimate: Bool {
        drainRatePerHour != nil && remainingSeconds != nil
    }

    public var hasRealWorldEstimate: Bool {
        dailyDrainRatePerDay != nil && realWorldRemainingDays != nil
    }

    public var formattedRemainingTime: String {
        guard let remainingSeconds else { return "--" }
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
        guard let drainRatePerHour else { return "--" }
        if drainRatePerHour >= 0.2 {
            return String(format: "%.1f%%/时", drainRatePerHour)
        }
        return String(format: "%.1f%%/天", drainRatePerHour * 24.0)
    }

    public var formattedRealWorldDays: String {
        guard let days = realWorldRemainingDays else { return "--" }
        if days < 1.0 {
            return "< 1天"
        }
        let rounded = Int(round(days))
        if rounded >= 100 {
            return "> 99天"
        }
        return "约 \(max(1, rounded))天"
    }

    public var formattedDailyDrainRate: String {
        guard let rate = dailyDrainRatePerDay else { return "--" }
        return String(format: "%.1f%%/天", rate)
    }

    /// Compact card caption for continuous active usage (`连续使用 约 10小时`).
    public var compactContinuousLabel: String? {
        guard hasContinuousEstimate else { return nil }
        return "连续使用 \(formattedRemainingTime)"
    }

    /// Compact card caption for real-world calendar standby duration (`实际待机 约 16天`).
    public var compactRealWorldLabel: String? {
        guard hasRealWorldEstimate else { return nil }
        return "实际待机 \(formattedRealWorldDays)"
    }

    /// Single-line summary combining available horizons cleanly.
    public var compactCardLabel: String {
        if let cont = compactContinuousLabel, let real = compactRealWorldLabel {
            return "\(cont) · \(real)"
        }
        if let cont = compactContinuousLabel {
            return cont
        }
        if let real = compactRealWorldLabel {
            return real
        }
        return "统计耗电中"
    }

    /// Concise hover tooltip showing continuous usage and real-world standby rates without filler wording.
    public var tooltipText: String {
        var lines: [String] = []
        if hasContinuousEstimate {
            if isPaused {
                lines.append("连续使用：\(formattedRemainingTime) · 休眠")
            } else {
                lines.append("连续使用：\(formattedRemainingTime) · \(formattedDrainRate)")
            }
        }
        if hasRealWorldEstimate {
            lines.append("实际待机：\(formattedRealWorldDays) · \(formattedDailyDrainRate)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Lightweight diagnostic transition emitted by `BatteryDrainState.recordOnline(...)`
/// when a notable estimator decision occurs (drop accepted/pending/rebounded/rejected,
/// charge pending/cancelled/reset, daily rollover, stale prune).
public struct BatteryDrainTransition: Equatable, Sendable {
    public let event: String
    public let rawRatePerHour: Double?
    public let note: String?

    public init(event: String, rawRatePerHour: Double? = nil, note: String? = nil) {
        self.event = event
        self.rawRatePerHour = rawRatePerHour
        self.note = note
    }
}

/// Strictly O(1) time and O(1) space dual-horizon battery drain & daily active-usage estimator (~176 bytes/device).
///
/// Algorithm highlights:
/// - **Zero extra polling**: piggybacks solely on existing battery polls; visible runtime estimates
///   refresh only on actual battery drops, confirmed charges, or >= 20h daily rollovers.
/// - **Bidirectional voltage-bounce & dip debounce**:
///   - Suspicious drops (`>= 2%` single step, `< 2m/%`, or `> 25%/h`) hold `anchorLevel` unchanged
///     in a pending state until sustained for **5 minutes of active usage** (`300s`). Transient
///     voltage dips (e.g. `56% -> 53% -> 56%`) are discarded on rebound with zero anchor shift or
///     false charge resets. Normal `-1%` drops (`>= 2m`) commit immediately.
///   - Confirmed USB wired charging (via `BatteryStore` / `RongyuanWiredDriver`) or large wireless
///     jumps `>= +15%` reset immediately and show "统计耗电中" until the first post-charge drop.
///   - Moderate wireless rises (`+10%..+14%`) require **10 minutes of sustained active usage**
///     before resetting; `+1%..+9%` wireless voltage rebounds never wipe learned models.
/// - **O(1) EWMV + Consecutive Huber Outlier Guard**:
///   - Tracks exponentially weighted variance (`emaVariance`) alongside `emaDrainRatePerHour`.
///   - One-off extreme anomalies (`|z| > 2.5` after `dropCount >= 3`) are Huber-winsorized with tiny
///     weight (`alpha = 0.10`), suppressing single-sample ADC glitches by ~90%.
///   - Two consecutive extreme samples in the same direction confirm a genuine load shift (e.g.
///     turning keyboard RGB backlight on/off) and adapt rapidly (`alpha = 0.55`).
/// - **Zero-overhead usage duration**: reuses the exact active `dt` already computed per poll to track
///   `todayActiveSeconds` and `yesterdayActiveSeconds` in O(1) with 1 addition and zero extra timers.
public struct BatteryDrainState: Codable, Equatable, Sendable {
    // Active continuous estimator constants
    public static let maxContinuousActiveGap: TimeInterval = 900.0            // 15 min
    public static let minDropIntervalPerPercentSeconds: TimeInterval = 120.0  // reject <2m/% ADC snap-back glitches
    public static let pendingDropMultiPercentThreshold: Int = 2               // >= -2% jump requires active confirmation
    public static let pendingDropConfirmActiveSeconds: TimeInterval = 300.0   // 5 min active confirmation for suspicious drops
    public static let pendingChargeMinRise: Int = 10                          // +10%..+14% -> delayed active confirmation
    public static let immediateChargeMinRise: Int = 15                        // >= +15% -> immediate charge/swap reset
    public static let pendingChargeConfirmActiveSeconds: TimeInterval = 600.0 // 10 min active load confirmation
    public static let minDrainRatePerHour: Double = 0.02                      // ~208 days continuous max
    public static let maxDrainRatePerHour: Double = 20.0                      // 5 hours continuous min (even full RGB)
    public static let maxPlausibleSingleDropRatePerHour: Double = 25.0        // spikes >25%/h rejected as ADC bounce
    public static let steadyAlpha: Double = 0.30
    public static let regimeShiftAlpha: Double = 0.55
    public static let exactEdgeCorrectionAlpha: Double = 0.70
    public static let varianceBeta: Double = 0.25
    public static let outlierZScoreThreshold: Double = 2.5
    public static let outlierHuberSigmaCap: Double = 1.5
    public static let outlierDampedAlpha: Double = 0.10
    public static let minRelativeSigmaFloor: Double = 0.25
    public static let regimeShiftHighRatio: Double = 1.6
    public static let regimeShiftLowRatio: Double = 0.6

    // Daily real-world standby estimator constants
    public static let minDailyRolloverSeconds: TimeInterval = 20 * 3600.0     // >= 20h span (~full day incl. standby)
    public static let maxDailyRolloverSeconds: TimeInterval = 14 * 86_400.0   // rebase if offline > 14 days
    public static let minDailyDrainPerDay: Double = 0.05                      // ~2000 days max
    public static let maxDailyDrainPerDay: Double = 80.0                      // ~1.25 days min
    public static let dailySteadyAlpha: Double = 0.35
    public static let dailyRegimeShiftAlpha: Double = 0.55

    public static let defaultStaleTTL: TimeInterval = 7 * 86_400.0            // 7 days

    // Active continuous state (O(1))
    public var anchorLevel: Int?
    public var anchorIsExactEdge: Bool
    public var accumulatedActiveSeconds: Double
    public var emaDrainRatePerHour: Double?
    public var emaVariance: Double
    public var consecutiveOutlierCount: Int
    public var lastOutlierSign: Int
    public var dropCount: Int
    public var cachedRemainingSeconds: Double?
    public var lastEstimateUpdatedAt: Date?

    // Delayed suspicious-drop confirmation state (O(1))
    public var pendingDropLevel: Int?
    public var pendingDropActiveSeconds: Double

    // Plan B delayed wireless charge confirmation state (O(1))
    public var pendingChargeLevel: Int?
    public var pendingChargeActiveSeconds: Double

    // Daily real-world standby state (O(1))
    public var dailyAnchorLevel: Int?
    public var dailyAnchorDate: Date?
    public var emaDailyDrainPerDay: Double?
    public var dailySampleCount: Int
    public var cachedRealWorldDays: Double?
    public var lastDailyUpdatedAt: Date?

    // Zero-overhead per-device active usage duration (O(1))
    public var usageDayKey: Int?
    public var todayActiveSeconds: Double
    public var yesterdayActiveSeconds: Double

    // Transient runtime-only caches (never persisted across launches so app-closed gaps are excluded).
    private var lastActiveTimestamp: Date?
    private var cachedDayStartRef: TimeInterval?
    private var cachedDayEndRef: TimeInterval?

    private enum CodingKeys: String, CodingKey {
        case anchorLevel
        case anchorIsExactEdge
        case accumulatedActiveSeconds
        case emaDrainRatePerHour
        case emaVariance
        case consecutiveOutlierCount
        case lastOutlierSign
        case dropCount
        case cachedRemainingSeconds
        case lastEstimateUpdatedAt
        case pendingDropLevel
        case pendingDropActiveSeconds
        case pendingChargeLevel
        case pendingChargeActiveSeconds
        case dailyAnchorLevel
        case dailyAnchorDate
        case emaDailyDrainPerDay
        case dailySampleCount
        case cachedRealWorldDays
        case lastDailyUpdatedAt
        case usageDayKey
        case todayActiveSeconds
        case yesterdayActiveSeconds
    }

    public init(
        anchorLevel: Int? = nil,
        anchorIsExactEdge: Bool = false,
        accumulatedActiveSeconds: Double = 0,
        emaDrainRatePerHour: Double? = nil,
        emaVariance: Double = 0,
        consecutiveOutlierCount: Int = 0,
        lastOutlierSign: Int = 0,
        dropCount: Int = 0,
        cachedRemainingSeconds: Double? = nil,
        lastEstimateUpdatedAt: Date? = nil,
        pendingDropLevel: Int? = nil,
        pendingDropActiveSeconds: Double = 0,
        pendingChargeLevel: Int? = nil,
        pendingChargeActiveSeconds: Double = 0,
        dailyAnchorLevel: Int? = nil,
        dailyAnchorDate: Date? = nil,
        emaDailyDrainPerDay: Double? = nil,
        dailySampleCount: Int = 0,
        cachedRealWorldDays: Double? = nil,
        lastDailyUpdatedAt: Date? = nil,
        usageDayKey: Int? = nil,
        todayActiveSeconds: Double = 0,
        yesterdayActiveSeconds: Double = 0
    ) {
        self.anchorLevel = anchorLevel
        self.anchorIsExactEdge = anchorIsExactEdge
        self.accumulatedActiveSeconds = accumulatedActiveSeconds
        self.emaDrainRatePerHour = emaDrainRatePerHour
        self.emaVariance = emaVariance
        self.consecutiveOutlierCount = consecutiveOutlierCount
        self.lastOutlierSign = lastOutlierSign
        self.dropCount = dropCount
        self.cachedRemainingSeconds = cachedRemainingSeconds
        self.lastEstimateUpdatedAt = lastEstimateUpdatedAt
        self.pendingDropLevel = pendingDropLevel
        self.pendingDropActiveSeconds = pendingDropActiveSeconds
        self.pendingChargeLevel = pendingChargeLevel
        self.pendingChargeActiveSeconds = pendingChargeActiveSeconds
        self.dailyAnchorLevel = dailyAnchorLevel
        self.dailyAnchorDate = dailyAnchorDate
        self.emaDailyDrainPerDay = emaDailyDrainPerDay
        self.dailySampleCount = dailySampleCount
        self.cachedRealWorldDays = cachedRealWorldDays
        self.lastDailyUpdatedAt = lastDailyUpdatedAt
        self.usageDayKey = usageDayKey
        self.todayActiveSeconds = todayActiveSeconds
        self.yesterdayActiveSeconds = yesterdayActiveSeconds
        self.lastActiveTimestamp = nil
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.anchorLevel = try c.decodeIfPresent(Int.self, forKey: .anchorLevel)
        self.anchorIsExactEdge = try c.decodeIfPresent(Bool.self, forKey: .anchorIsExactEdge) ?? false
        self.accumulatedActiveSeconds = try c.decodeIfPresent(Double.self, forKey: .accumulatedActiveSeconds) ?? 0
        self.emaDrainRatePerHour = try c.decodeIfPresent(Double.self, forKey: .emaDrainRatePerHour)
        self.emaVariance = try c.decodeIfPresent(Double.self, forKey: .emaVariance) ?? 0
        self.consecutiveOutlierCount = try c.decodeIfPresent(Int.self, forKey: .consecutiveOutlierCount) ?? 0
        self.lastOutlierSign = try c.decodeIfPresent(Int.self, forKey: .lastOutlierSign) ?? 0
        self.dropCount = try c.decodeIfPresent(Int.self, forKey: .dropCount) ?? 0
        self.cachedRemainingSeconds = try c.decodeIfPresent(Double.self, forKey: .cachedRemainingSeconds)
        self.lastEstimateUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .lastEstimateUpdatedAt)
        self.pendingDropLevel = try c.decodeIfPresent(Int.self, forKey: .pendingDropLevel)
        self.pendingDropActiveSeconds = try c.decodeIfPresent(Double.self, forKey: .pendingDropActiveSeconds) ?? 0
        self.pendingChargeLevel = try c.decodeIfPresent(Int.self, forKey: .pendingChargeLevel)
        self.pendingChargeActiveSeconds = try c.decodeIfPresent(Double.self, forKey: .pendingChargeActiveSeconds) ?? 0
        self.dailyAnchorLevel = try c.decodeIfPresent(Int.self, forKey: .dailyAnchorLevel)
        self.dailyAnchorDate = try c.decodeIfPresent(Date.self, forKey: .dailyAnchorDate)
        self.emaDailyDrainPerDay = try c.decodeIfPresent(Double.self, forKey: .emaDailyDrainPerDay)
        self.dailySampleCount = try c.decodeIfPresent(Int.self, forKey: .dailySampleCount) ?? 0
        self.cachedRealWorldDays = try c.decodeIfPresent(Double.self, forKey: .cachedRealWorldDays)
        self.lastDailyUpdatedAt = try c.decodeIfPresent(Date.self, forKey: .lastDailyUpdatedAt)
        self.usageDayKey = try c.decodeIfPresent(Int.self, forKey: .usageDayKey)
        self.todayActiveSeconds = try c.decodeIfPresent(Double.self, forKey: .todayActiveSeconds) ?? 0
        self.yesterdayActiveSeconds = try c.decodeIfPresent(Double.self, forKey: .yesterdayActiveSeconds) ?? 0
        self.lastActiveTimestamp = nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(anchorLevel, forKey: .anchorLevel)
        try c.encode(anchorIsExactEdge, forKey: .anchorIsExactEdge)
        try c.encode(accumulatedActiveSeconds, forKey: .accumulatedActiveSeconds)
        try c.encodeIfPresent(emaDrainRatePerHour, forKey: .emaDrainRatePerHour)
        try c.encode(emaVariance, forKey: .emaVariance)
        try c.encode(consecutiveOutlierCount, forKey: .consecutiveOutlierCount)
        try c.encode(lastOutlierSign, forKey: .lastOutlierSign)
        try c.encode(dropCount, forKey: .dropCount)
        try c.encodeIfPresent(cachedRemainingSeconds, forKey: .cachedRemainingSeconds)
        try c.encodeIfPresent(lastEstimateUpdatedAt, forKey: .lastEstimateUpdatedAt)
        try c.encodeIfPresent(pendingDropLevel, forKey: .pendingDropLevel)
        try c.encode(pendingDropActiveSeconds, forKey: .pendingDropActiveSeconds)
        try c.encodeIfPresent(pendingChargeLevel, forKey: .pendingChargeLevel)
        try c.encode(pendingChargeActiveSeconds, forKey: .pendingChargeActiveSeconds)
        try c.encodeIfPresent(dailyAnchorLevel, forKey: .dailyAnchorLevel)
        try c.encodeIfPresent(dailyAnchorDate, forKey: .dailyAnchorDate)
        try c.encodeIfPresent(emaDailyDrainPerDay, forKey: .emaDailyDrainPerDay)
        try c.encode(dailySampleCount, forKey: .dailySampleCount)
        try c.encodeIfPresent(cachedRealWorldDays, forKey: .cachedRealWorldDays)
        try c.encodeIfPresent(lastDailyUpdatedAt, forKey: .lastDailyUpdatedAt)
        try c.encodeIfPresent(usageDayKey, forKey: .usageDayKey)
        try c.encode(todayActiveSeconds, forKey: .todayActiveSeconds)
        try c.encode(yesterdayActiveSeconds, forKey: .yesterdayActiveSeconds)
    }

    public static func == (lhs: BatteryDrainState, rhs: BatteryDrainState) -> Bool {
        lhs.anchorLevel == rhs.anchorLevel &&
        lhs.anchorIsExactEdge == rhs.anchorIsExactEdge &&
        lhs.accumulatedActiveSeconds == rhs.accumulatedActiveSeconds &&
        lhs.emaDrainRatePerHour == rhs.emaDrainRatePerHour &&
        lhs.emaVariance == rhs.emaVariance &&
        lhs.consecutiveOutlierCount == rhs.consecutiveOutlierCount &&
        lhs.lastOutlierSign == rhs.lastOutlierSign &&
        lhs.dropCount == rhs.dropCount &&
        lhs.cachedRemainingSeconds == rhs.cachedRemainingSeconds &&
        lhs.lastEstimateUpdatedAt == rhs.lastEstimateUpdatedAt &&
        lhs.pendingDropLevel == rhs.pendingDropLevel &&
        lhs.pendingDropActiveSeconds == rhs.pendingDropActiveSeconds &&
        lhs.pendingChargeLevel == rhs.pendingChargeLevel &&
        lhs.pendingChargeActiveSeconds == rhs.pendingChargeActiveSeconds &&
        lhs.dailyAnchorLevel == rhs.dailyAnchorLevel &&
        lhs.dailyAnchorDate == rhs.dailyAnchorDate &&
        lhs.emaDailyDrainPerDay == rhs.emaDailyDrainPerDay &&
        lhs.dailySampleCount == rhs.dailySampleCount &&
        lhs.cachedRealWorldDays == rhs.cachedRealWorldDays &&
        lhs.lastDailyUpdatedAt == rhs.lastDailyUpdatedAt &&
        lhs.usageDayKey == rhs.usageDayKey &&
        lhs.todayActiveSeconds == rhs.todayActiveSeconds &&
        lhs.yesterdayActiveSeconds == rhs.yesterdayActiveSeconds
    }

    /// True if a legacy persisted rate exceeds physical plausibility (e.g. a 60%/h bounce artifact).
    public var hasImplausiblePersistedRate: Bool {
        if let rate = emaDrainRatePerHour, (!rate.isFinite || rate <= 0 || rate > Self.maxDrainRatePerHour) {
            return true
        }
        if let daily = emaDailyDrainPerDay, (!daily.isFinite || daily <= 0 || daily > Self.maxDailyDrainPerDay) {
            return true
        }
        return false
    }

    /// Returns today's active usage duration for `now` (automatically returning `0` if a new day began
    /// while the device hasn't woken yet today).
    public func activeUsageSecondsToday(at now: Date = Date(), calendar: Calendar = .current) -> Double {
        let todayKey = Self.localDayKey(for: now, calendar: calendar)
        if usageDayKey == todayKey {
            return max(0, todayActiveSeconds)
        }
        return 0
    }

    /// Returns yesterday's active usage duration relative to `now`.
    public func activeUsageSecondsYesterday(at now: Date = Date(), calendar: Calendar = .current) -> Double {
        let todayKey = Self.localDayKey(for: now, calendar: calendar)
        if usageDayKey == todayKey {
            return max(0, yesterdayActiveSeconds)
        }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           usageDayKey == Self.localDayKey(for: yesterday, calendar: calendar) {
            return max(0, todayActiveSeconds)
        }
        return 0
    }

    /// O(1) online sync update. Returns `true` only when a visible runtime estimate actually changed.
    @discardableResult
    public mutating func recordOnline(
        level: Int,
        at now: Date,
        powerSource: PowerSource,
        staleTTL: TimeInterval = BatteryDrainState.defaultStaleTTL,
        calendar: Calendar = .current,
        onEvent: ((BatteryDrainTransition) -> Void)? = nil
    ) -> Bool {
        guard (1...100).contains(level) else { return false }

        let oldRemaining = cachedRemainingSeconds
        let oldRate = emaDrainRatePerHour
        let oldDailyDays = cachedRealWorldDays
        let oldDailyRate = emaDailyDrainPerDay

        let hadEstimateBeforePrune = (emaDrainRatePerHour != nil || emaDailyDrainPerDay != nil)
        pruneIfStale(now: now, ttl: staleTTL)
        if hadEstimateBeforePrune && emaDrainRatePerHour == nil && emaDailyDrainPerDay == nil {
            onEvent?(BatteryDrainTransition(event: "stale_pruned"))
        }

        // Compute valid active time delta once (reused by both drain estimator & daily usage tracker).
        let validDt: Double
        if let lastActive = lastActiveTimestamp {
            let dt = now.timeIntervalSince(lastActive)
            validDt = (dt > 0 && dt <= Self.maxContinuousActiveGap) ? dt : 0
        } else {
            validDt = 0
        }
        lastActiveTimestamp = now

        // O(1) daily active usage accumulation (1 addition, 0 extra timers).
        accumulateUsageDuration(validDt: validDt, at: now, calendar: calendar)

        if dailyAnchorLevel == nil || dailyAnchorDate == nil {
            dailyAnchorLevel = level
            dailyAnchorDate = now
        }

        guard let anchor = anchorLevel else {
            anchorLevel = level
            anchorIsExactEdge = false
            accumulatedActiveSeconds = 0
            pendingDropLevel = nil
            pendingDropActiveSeconds = 0
            pendingChargeLevel = nil
            pendingChargeActiveSeconds = 0
            if emaDrainRatePerHour != nil {
                recomputeContinuousEstimate(for: level, at: now)
            }
            updateDailyEstimator(level: level, at: now, levelJustDropped: false, onEvent: onEvent)
            return didVisibleEstimateChange(
                oldRemaining: oldRemaining,
                oldRate: oldRate,
                oldDailyDays: oldDailyDays,
                oldDailyRate: oldDailyRate
            )
        }

        // Handle large/moderate wireless rises before normal active accumulation.
        if level >= anchor + Self.immediateChargeMinRise {
            // Large jump (>= +15%): definitely charged or swapped battery -> reset immediately.
            resetDrainModelsPreservingUsage(anchorLevel: level, at: now)
            onEvent?(BatteryDrainTransition(event: "charge_immediate_reset", note: "rise=+\(level - anchor)"))
            return didVisibleEstimateChange(
                oldRemaining: oldRemaining,
                oldRate: oldRate,
                oldDailyDays: oldDailyDays,
                oldDailyRate: oldDailyRate
            )
        }

        if level >= anchor + Self.pendingChargeMinRise {
            // Moderate wireless rise (+10%..+14%): hold in pending state until sustained >= 10m active use
            // so resting lithium voltage rebounds never wipe learned models.
            if pendingDropLevel != nil {
                pendingDropLevel = nil
                pendingDropActiveSeconds = 0
                onEvent?(BatteryDrainTransition(event: "drop_rebounded", note: "rebound_to=\(level)"))
            }
            if let peak = pendingChargeLevel {
                pendingChargeLevel = max(peak, level)
                pendingChargeActiveSeconds += validDt
            } else {
                pendingChargeLevel = level
                pendingChargeActiveSeconds = 0
                onEvent?(BatteryDrainTransition(event: "charge_pending", note: "rise=+\(level - anchor)"))
            }

            if pendingChargeActiveSeconds >= Self.pendingChargeConfirmActiveSeconds {
                // Confirmed genuine charge! Clear old drain models; UI shows "统计耗电中" until first drop.
                resetDrainModelsPreservingUsage(anchorLevel: level, at: now)
                onEvent?(BatteryDrainTransition(event: "charge_confirmed_reset", note: "rise=+\(level - anchor)"))
            }
            return didVisibleEstimateChange(
                oldRemaining: oldRemaining,
                oldRate: oldRate,
                oldDailyDays: oldDailyDays,
                oldDailyRate: oldDailyRate
            )
        }

        // Level is < anchor + pendingChargeMinRise: any earlier pending rise collapsed -> voltage rebound!
        if pendingChargeLevel != nil {
            pendingChargeLevel = nil
            pendingChargeActiveSeconds = 0
            onEvent?(BatteryDrainTransition(event: "charge_cancelled", note: "collapsed_to=\(level)"))
        }

        accumulatedActiveSeconds += validDt
        var levelJustDropped = false

        if level < anchor {
            let intDelta = anchor - level
            let delta = Double(intDelta)
            let requiredSeconds = delta * Self.minDropIntervalPerPercentSeconds
            let dtHours = accumulatedActiveSeconds / 3600.0
            let rawRate = dtHours > 0 ? (delta / dtHours) : Double.infinity
            let isSuspiciousDrop =
                (intDelta >= Self.pendingDropMultiPercentThreshold) ||
                (accumulatedActiveSeconds < requiredSeconds) ||
                (rawRate > Self.maxPlausibleSingleDropRatePerHour)

            if !isSuspiciousDrop {
                // Normal -1% drop with plausible interval -> commit immediately.
                pendingDropLevel = nil
                pendingDropActiveSeconds = 0
                levelJustDropped = true
                let clampedRate = min(Self.maxDrainRatePerHour, max(Self.minDrainRatePerHour, rawRate))
                incorporateActiveDropRate(clampedRate)
                dropCount += 1
                anchorIsExactEdge = true
                anchorLevel = level
                accumulatedActiveSeconds = 0
                recomputeContinuousEstimate(for: level, at: now)
                onEvent?(BatteryDrainTransition(event: "drop_accepted", rawRatePerHour: rawRate, note: "delta=-1"))
            } else {
                // Suspicious drop (>= -2%, too fast, or implausible rate): hold anchorLevel unchanged
                // until sustained for 5 min of active usage so transient voltage sags (e.g. 56% -> 53% -> 56%)
                // never drag down anchorLevel or trigger a subsequent false charge reset on rebound.
                if let existingPending = pendingDropLevel {
                    pendingDropLevel = min(existingPending, level)
                    pendingDropActiveSeconds += validDt
                } else {
                    pendingDropLevel = level
                    pendingDropActiveSeconds = 0
                    onEvent?(BatteryDrainTransition(
                        event: "drop_pending",
                        rawRatePerHour: rawRate.isFinite ? rawRate : nil,
                        note: "delta=-\(intDelta)"
                    ))
                }

                if pendingDropActiveSeconds >= Self.pendingDropConfirmActiveSeconds {
                    levelJustDropped = true
                    if accumulatedActiveSeconds >= requiredSeconds && rawRate <= Self.maxPlausibleSingleDropRatePerHour {
                        let clampedRate = min(Self.maxDrainRatePerHour, max(Self.minDrainRatePerHour, rawRate))
                        incorporateActiveDropRate(clampedRate)
                        dropCount += 1
                        anchorIsExactEdge = true
                        onEvent?(BatteryDrainTransition(
                            event: "drop_confirmed",
                            rawRatePerHour: rawRate,
                            note: "delta=-\(intDelta)"
                        ))
                    } else {
                        anchorIsExactEdge = false
                        onEvent?(BatteryDrainTransition(
                            event: "drop_rejected",
                            rawRatePerHour: rawRate.isFinite ? rawRate : nil,
                            note: "delta=-\(intDelta)"
                        ))
                    }
                    anchorLevel = level
                    accumulatedActiveSeconds = 0
                    pendingDropLevel = nil
                    pendingDropActiveSeconds = 0
                    recomputeContinuousEstimate(for: level, at: now)
                }
            }
        } else if pendingDropLevel != nil {
            // Rebounded back to >= anchor before pending drop confirmed -> transient voltage dip discarded!
            let dippedTo = pendingDropLevel ?? level
            pendingDropLevel = nil
            pendingDropActiveSeconds = 0
            onEvent?(BatteryDrainTransition(event: "drop_rebounded", note: "dip=\(dippedTo)_to=\(level)"))
        }
        // Unchanged level (level == anchor) or +1..+9% bounce: zero extra work.

        updateDailyEstimator(level: level, at: now, levelJustDropped: levelJustDropped, onEvent: onEvent)

        return didVisibleEstimateChange(
            oldRemaining: oldRemaining,
            oldRate: oldRate,
            oldDailyDays: oldDailyDays,
            oldDailyRate: oldDailyRate
        )
    }

    /// Cold-start one-shot bootstrap from bounded persisted history (<= 48 points) when a device
    /// already has local drop records but lacks continuous, daily, or today's usage stats.
    public mutating func bootstrap(
        from history: [BatterySample],
        powerSource: PowerSource,
        staleTTL: TimeInterval = BatteryDrainState.defaultStaleTTL,
        calendar: Calendar = .current
    ) {
        guard history.count >= 2 else { return }
        let needsContinuous = (emaDrainRatePerHour == nil)
        let needsDaily = (emaDailyDrainPerDay == nil)
        let needsUsage = (usageDayKey == nil)
        guard needsContinuous || needsDaily || needsUsage else { return }

        var replay = BatteryDrainState()
        for sample in history {
            replay.recordOnline(
                level: sample.level,
                at: sample.timestamp,
                powerSource: powerSource,
                staleTTL: staleTTL,
                calendar: calendar
            )
        }
        replay.pauseTracking()

        if needsContinuous && needsDaily {
            if replay.emaDrainRatePerHour != nil || replay.emaDailyDrainPerDay != nil {
                let preservedDayKey = self.usageDayKey
                let preservedToday = self.todayActiveSeconds
                let preservedYesterday = self.yesterdayActiveSeconds
                self = replay
                if preservedDayKey != nil {
                    self.usageDayKey = preservedDayKey
                    self.todayActiveSeconds = preservedToday
                    self.yesterdayActiveSeconds = preservedYesterday
                }
                return
            }
        }
        if needsDaily, replay.emaDailyDrainPerDay != nil {
            self.dailyAnchorLevel = replay.dailyAnchorLevel
            self.dailyAnchorDate = replay.dailyAnchorDate
            self.emaDailyDrainPerDay = replay.emaDailyDrainPerDay
            self.dailySampleCount = replay.dailySampleCount
            self.cachedRealWorldDays = replay.cachedRealWorldDays
            self.lastDailyUpdatedAt = replay.lastDailyUpdatedAt
        }
        if needsContinuous, replay.emaDrainRatePerHour != nil {
            self.anchorLevel = replay.anchorLevel
            self.anchorIsExactEdge = replay.anchorIsExactEdge
            self.accumulatedActiveSeconds = replay.accumulatedActiveSeconds
            self.emaDrainRatePerHour = replay.emaDrainRatePerHour
            self.emaVariance = replay.emaVariance
            self.consecutiveOutlierCount = replay.consecutiveOutlierCount
            self.lastOutlierSign = replay.lastOutlierSign
            self.dropCount = replay.dropCount
            self.cachedRemainingSeconds = replay.cachedRemainingSeconds
            self.lastEstimateUpdatedAt = replay.lastEstimateUpdatedAt
        }
        if needsUsage, replay.usageDayKey != nil {
            self.usageDayKey = replay.usageDayKey
            self.todayActiveSeconds = replay.todayActiveSeconds
            self.yesterdayActiveSeconds = replay.yesterdayActiveSeconds
        }
    }

    /// Freezes active-time tracking when device sleeps, disconnects, charges, or Mac enters sleep.
    /// Intentionally does NOT alter cached runtime estimates or today's usage total.
    public mutating func pauseTracking() {
        lastActiveTimestamp = nil
    }

    /// Expires stale learned drain state after prolonged inactivity (default 7 days).
    public mutating func pruneIfStale(now: Date, ttl: TimeInterval = BatteryDrainState.defaultStaleTTL) {
        let latestUpdate: Date?
        switch (lastEstimateUpdatedAt, lastDailyUpdatedAt) {
        case let (a?, b?):
            latestUpdate = max(a, b)
        case let (a?, nil):
            latestUpdate = a
        case let (nil, b?):
            latestUpdate = b
        case (nil, nil):
            latestUpdate = nil
        }
        guard let latest = latestUpdate else { return }
        if now.timeIntervalSince(latest) > ttl {
            resetDrainModelsPreservingUsage(anchorLevel: nil, at: nil)
        }
    }

    /// Resets drain models (e.g. after confirmed charging or battery replacement) while preserving
    /// today's / yesterday's active usage duration counters.
    public mutating func resetAll(anchorLevel: Int?, at now: Date?) {
        resetDrainModelsPreservingUsage(anchorLevel: anchorLevel, at: now)
    }

    public func currentEstimate(isAsleep: Bool) -> BatteryDrainEstimate? {
        let validRate: Double?
        let validRemaining: TimeInterval?
        if let rate = emaDrainRatePerHour,
           let remaining = cachedRemainingSeconds,
           rate.isFinite, rate > 0, rate <= Self.maxDrainRatePerHour,
           remaining.isFinite, remaining >= 0 {
            validRate = rate
            validRemaining = remaining
        } else {
            validRate = nil
            validRemaining = nil
        }

        let validDailyRate: Double?
        let validRealDays: Double?
        if let dailyRate = emaDailyDrainPerDay,
           let realDays = cachedRealWorldDays,
           dailyRate.isFinite, dailyRate > 0, dailyRate <= Self.maxDailyDrainPerDay,
           realDays.isFinite, realDays >= 0 {
            validDailyRate = dailyRate
            validRealDays = realDays
        } else {
            validDailyRate = nil
            validRealDays = nil
        }

        guard validRate != nil || validDailyRate != nil else {
            return nil
        }

        return BatteryDrainEstimate(
            drainRatePerHour: validRate,
            remainingSeconds: validRemaining,
            isPaused: isAsleep,
            dailyDrainRatePerDay: validDailyRate,
            realWorldRemainingDays: validRealDays
        )
    }

    // MARK: - Private O(1) Algorithms

    /// O(1) EWMV + Consecutive-Confirmation Huber Outlier Guard.
    private mutating func incorporateActiveDropRate(_ clampedRate: Double) {
        guard let prev = emaDrainRatePerHour else {
            emaDrainRatePerHour = clampedRate
            emaVariance = 0
            consecutiveOutlierCount = 0
            lastOutlierSign = 0
            return
        }

        let diff = clampedRate - prev
        if dropCount == 1 && anchorIsExactEdge {
            // First full exact-edge drop after provisional estimate -> fast lock-on.
            emaDrainRatePerHour = prev + Self.exactEdgeCorrectionAlpha * diff
            emaVariance = diff * diff * Self.varianceBeta
            consecutiveOutlierCount = 0
            lastOutlierSign = 0
            return
        }

        let sigma = max(sqrt(max(0, emaVariance)), prev * Self.minRelativeSigmaFloor)
        let zScore = abs(diff) / sigma
        let sign = diff >= 0 ? 1 : -1

        if dropCount >= 3 && zScore > Self.outlierZScoreThreshold {
            if consecutiveOutlierCount >= 1 && lastOutlierSign == sign {
                // Second consecutive extreme reading in the SAME direction -> confirmed load shift
                // (e.g. keyboard RGB backlight genuinely stayed ON or OFF). Adapt rapidly!
                emaDrainRatePerHour = prev + Self.regimeShiftAlpha * diff
                emaVariance = (1.0 - Self.varianceBeta) * (emaVariance + Self.varianceBeta * diff * diff)
                consecutiveOutlierCount = 0
                lastOutlierSign = 0
            } else {
                // Single isolated extreme outlier -> Huber-winsorize to suppress ~90% of glitch impact
                // without inflating variance or ruining steady estimates.
                let cappedStep = Double(sign) * Self.outlierHuberSigmaCap * sigma
                let nudged = prev + Self.outlierDampedAlpha * cappedStep
                emaDrainRatePerHour = min(Self.maxDrainRatePerHour, max(Self.minDrainRatePerHour, nudged))
                consecutiveOutlierCount = 1
                lastOutlierSign = sign
            }
            return
        }

        // Normal sample -> standard adaptive EWMA + West/Welford exponentially weighted variance.
        consecutiveOutlierCount = 0
        lastOutlierSign = 0
        let ratio = clampedRate / prev
        let alpha = (ratio >= Self.regimeShiftHighRatio || ratio <= Self.regimeShiftLowRatio)
            ? Self.regimeShiftAlpha
            : Self.steadyAlpha
        emaDrainRatePerHour = prev + alpha * diff
        emaVariance = (1.0 - Self.varianceBeta) * (emaVariance + Self.varianceBeta * diff * diff)
    }

    private mutating func resetDrainModelsPreservingUsage(anchorLevel: Int?, at now: Date?) {
        self.anchorLevel = anchorLevel
        self.anchorIsExactEdge = false
        self.accumulatedActiveSeconds = 0
        self.emaDrainRatePerHour = nil
        self.emaVariance = 0
        self.consecutiveOutlierCount = 0
        self.lastOutlierSign = 0
        self.dropCount = 0
        self.cachedRemainingSeconds = nil
        self.lastEstimateUpdatedAt = now
        self.pendingDropLevel = nil
        self.pendingDropActiveSeconds = 0
        self.pendingChargeLevel = nil
        self.pendingChargeActiveSeconds = 0
        self.dailyAnchorLevel = anchorLevel
        self.dailyAnchorDate = now
        self.emaDailyDrainPerDay = nil
        self.dailySampleCount = 0
        self.cachedRealWorldDays = nil
        self.lastDailyUpdatedAt = nil
        self.lastActiveTimestamp = now
    }

    private mutating func accumulateUsageDuration(validDt: Double, at now: Date, calendar: Calendar) {
        let nowRef = now.timeIntervalSinceReferenceDate
        let todayKey: Int
        if let existingKey = usageDayKey,
           let startRef = cachedDayStartRef,
           let endRef = cachedDayEndRef,
           nowRef >= startRef && nowRef < endRef {
            // Fast path: 2 float comparisons, zero Calendar allocations on same-day steady polls.
            todayKey = existingKey
        } else {
            todayKey = Self.localDayKey(for: now, calendar: calendar)
            let dayStart = calendar.startOfDay(for: now)
            cachedDayStartRef = dayStart.timeIntervalSinceReferenceDate
            cachedDayEndRef = calendar.date(byAdding: .day, value: 1, to: dayStart)?.timeIntervalSinceReferenceDate
        }

        if let existingKey = usageDayKey {
            if existingKey != todayKey {
                if let yesterdayDate = calendar.date(byAdding: .day, value: -1, to: now),
                   existingKey == Self.localDayKey(for: yesterdayDate, calendar: calendar) {
                    yesterdayActiveSeconds = todayActiveSeconds
                } else {
                    yesterdayActiveSeconds = 0
                }
                usageDayKey = todayKey
                todayActiveSeconds = 0
            }
        } else {
            usageDayKey = todayKey
            todayActiveSeconds = 0
            yesterdayActiveSeconds = 0
        }
        if validDt > 0 {
            todayActiveSeconds += validDt
        }
    }

    internal static func localDayKey(for date: Date, calendar: Calendar = .current) -> Int {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return (comps.year ?? 0) * 10_000 + (comps.month ?? 0) * 100 + (comps.day ?? 0)
    }

    private mutating func updateDailyEstimator(
        level: Int,
        at now: Date,
        levelJustDropped: Bool,
        onEvent: ((BatteryDrainTransition) -> Void)? = nil
    ) {
        guard let dAnchor = dailyAnchorLevel, let dDate = dailyAnchorDate else {
            dailyAnchorLevel = level
            dailyAnchorDate = now
            return
        }

        let elapsed = now.timeIntervalSince(dDate)
        if elapsed < 0 {
            return
        }
        if elapsed > Self.maxDailyRolloverSeconds {
            dailyAnchorLevel = level
            dailyAnchorDate = now
            return
        }

        if level < dAnchor && elapsed >= Self.minDailyRolloverSeconds {
            let drop = Double(dAnchor - level)
            let elapsedDays = elapsed / 86_400.0
            let rawDailyRate = drop / elapsedDays
            if rawDailyRate >= Self.minDailyDrainPerDay && rawDailyRate <= Self.maxDailyDrainPerDay {
                if let prev = emaDailyDrainPerDay {
                    let ratio = rawDailyRate / prev
                    let alpha = (ratio >= Self.regimeShiftHighRatio || ratio <= Self.regimeShiftLowRatio)
                        ? Self.dailyRegimeShiftAlpha
                        : Self.dailySteadyAlpha
                    emaDailyDrainPerDay = prev + alpha * (rawDailyRate - prev)
                } else {
                    emaDailyDrainPerDay = rawDailyRate
                }
                dailySampleCount += 1
            }
            dailyAnchorLevel = level
            dailyAnchorDate = now
            recomputeDailyEstimate(for: level, at: now)
            onEvent?(BatteryDrainTransition(
                event: "daily_rollover",
                note: String(format: "drop=%.0f_elapsedH=%.1f_rawDaily=%.2f", drop, elapsed / 3600.0, rawDailyRate)
            ))
        } else if levelJustDropped, emaDailyDrainPerDay != nil {
            recomputeDailyEstimate(for: level, at: now)
        }
    }

    private mutating func recomputeContinuousEstimate(for level: Int, at now: Date) {
        guard let rate = emaDrainRatePerHour, rate.isFinite, rate > 0, level > 0 else {
            cachedRemainingSeconds = nil
            return
        }
        cachedRemainingSeconds = (Double(level) / rate) * 3600.0
        lastEstimateUpdatedAt = now
    }

    private mutating func recomputeDailyEstimate(for level: Int, at now: Date) {
        guard let rate = emaDailyDrainPerDay, rate.isFinite, rate > 0, level > 0 else {
            cachedRealWorldDays = nil
            return
        }
        cachedRealWorldDays = Double(level) / rate
        lastDailyUpdatedAt = now
    }

    private func didVisibleEstimateChange(
        oldRemaining: Double?,
        oldRate: Double?,
        oldDailyDays: Double?,
        oldDailyRate: Double?
    ) -> Bool {
        cachedRemainingSeconds != oldRemaining ||
        emaDrainRatePerHour != oldRate ||
        cachedRealWorldDays != oldDailyDays ||
        emaDailyDrainPerDay != oldDailyRate
    }
}
