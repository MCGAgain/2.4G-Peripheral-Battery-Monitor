import Foundation

/// Structured diagnostic event emitted on meaningful battery, connection, or drain-estimator transitions.
/// Persisted as one JSON object per line (`.jsonl`) for multi-day post-mortem troubleshooting.
public struct BatteryDiagnosticEvent: Codable, Equatable, Sendable {
    public let ts: String
    public let deviceID: String
    public let deviceName: String
    public let event: String
    public let level: Int?
    public let previousLevel: Int?
    public let state: String?
    public let anchorLevel: Int?
    public let accumulatedActiveSeconds: Double?
    public let pendingDropLevel: Int?
    public let pendingDropActiveSeconds: Double?
    public let pendingChargeLevel: Int?
    public let pendingChargeActiveSeconds: Double?
    public let rawRatePerHour: Double?
    public let emaDrainRatePerHour: Double?
    public let emaDailyDrainPerDay: Double?
    public let note: String?

    public init(
        ts: String,
        deviceID: String,
        deviceName: String,
        event: String,
        level: Int? = nil,
        previousLevel: Int? = nil,
        state: String? = nil,
        anchorLevel: Int? = nil,
        accumulatedActiveSeconds: Double? = nil,
        pendingDropLevel: Int? = nil,
        pendingDropActiveSeconds: Double? = nil,
        pendingChargeLevel: Int? = nil,
        pendingChargeActiveSeconds: Double? = nil,
        rawRatePerHour: Double? = nil,
        emaDrainRatePerHour: Double? = nil,
        emaDailyDrainPerDay: Double? = nil,
        note: String? = nil
    ) {
        self.ts = ts
        self.deviceID = deviceID
        self.deviceName = deviceName
        self.event = event
        self.level = level
        self.previousLevel = previousLevel
        self.state = state
        self.anchorLevel = anchorLevel
        self.accumulatedActiveSeconds = accumulatedActiveSeconds
        self.pendingDropLevel = pendingDropLevel
        self.pendingDropActiveSeconds = pendingDropActiveSeconds
        self.pendingChargeLevel = pendingChargeLevel
        self.pendingChargeActiveSeconds = pendingChargeActiveSeconds
        self.rawRatePerHour = rawRatePerHour
        self.emaDrainRatePerHour = emaDrainRatePerHour
        self.emaDailyDrainPerDay = emaDailyDrainPerDay
        self.note = note
    }
}

/// Lightweight, event-driven daily rolling JSONL logger for troubleshooting battery telemetry
/// and drain-estimator transitions. Retains the last `retentionDays` local calendar days (default 3)
/// and automatically prunes older files on startup and day rollover.
public final class BatteryDiagnosticLogger: @unchecked Sendable {
    public static let defaultRetentionDays: Int = 3
    public static let filePrefix: String = "battery-"
    public static let fileExtension: String = ".jsonl"

    public static var defaultDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Logs", isDirectory: true)
            .appendingPathComponent("BatteryMonitor", isDirectory: true)
    }

    public static let shared = BatteryDiagnosticLogger()

    public let directory: URL
    public let retentionDays: Int
    private let calendar: Calendar
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private var lastPrunedDayKey: String?

    public init(
        directory: URL = BatteryDiagnosticLogger.defaultDirectory,
        retentionDays: Int = BatteryDiagnosticLogger.defaultRetentionDays,
        calendar: Calendar = .current
    ) {
        self.directory = directory
        self.retentionDays = max(1, retentionDays)
        self.calendar = calendar
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        self.encoder = enc
    }

    /// Appends a structured diagnostic event to the local-day `.jsonl` file and prunes expired logs on day change.
    public func log(
        deviceID: String,
        deviceName: String,
        event: String,
        at date: Date = Date(),
        level: Int? = nil,
        previousLevel: Int? = nil,
        state: String? = nil,
        anchorLevel: Int? = nil,
        accumulatedActiveSeconds: Double? = nil,
        pendingDropLevel: Int? = nil,
        pendingDropActiveSeconds: Double? = nil,
        pendingChargeLevel: Int? = nil,
        pendingChargeActiveSeconds: Double? = nil,
        rawRatePerHour: Double? = nil,
        emaDrainRatePerHour: Double? = nil,
        emaDailyDrainPerDay: Double? = nil,
        note: String? = nil
    ) {
        let dayString = Self.dayString(for: date, calendar: calendar)
        let entry = BatteryDiagnosticEvent(
            ts: Self.isoTimestamp(for: date, timeZone: calendar.timeZone),
            deviceID: deviceID,
            deviceName: deviceName,
            event: event,
            level: level,
            previousLevel: previousLevel,
            state: state,
            anchorLevel: anchorLevel,
            accumulatedActiveSeconds: accumulatedActiveSeconds.map { ($0 * 10.0).rounded() / 10.0 },
            pendingDropLevel: pendingDropLevel,
            pendingDropActiveSeconds: pendingDropActiveSeconds.map { ($0 * 10.0).rounded() / 10.0 },
            pendingChargeLevel: pendingChargeLevel,
            pendingChargeActiveSeconds: pendingChargeActiveSeconds.map { ($0 * 10.0).rounded() / 10.0 },
            rawRatePerHour: rawRatePerHour.map { ($0 * 1000.0).rounded() / 1000.0 },
            emaDrainRatePerHour: emaDrainRatePerHour.map { ($0 * 1000.0).rounded() / 1000.0 },
            emaDailyDrainPerDay: emaDailyDrainPerDay.map { ($0 * 1000.0).rounded() / 1000.0 },
            note: note
        )

        lock.lock()
        defer { lock.unlock() }

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            if lastPrunedDayKey != dayString {
                pruneOldLogsLocked(relativeTo: date)
                lastPrunedDayKey = dayString
            }

            var lineData = try encoder.encode(entry)
            lineData.append(0x0A) // '\n'

            let fileURL = logFileURL(forDayString: dayString)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                let handle = try FileHandle(forWritingTo: fileURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: lineData)
            } else {
                try lineData.write(to: fileURL, options: .atomic)
            }
        } catch {
            // Diagnostic logging must never disrupt battery polling or crash the app.
        }
    }

    /// Removes `battery-YYYY-MM-DD.jsonl` files older than `retentionDays` relative to `now`.
    public func pruneOldLogs(relativeTo now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        pruneOldLogsLocked(relativeTo: now)
        lastPrunedDayKey = Self.dayString(for: now, calendar: calendar)
    }

    public func logFileURL(for date: Date) -> URL {
        logFileURL(forDayString: Self.dayString(for: date, calendar: calendar))
    }

    private func logFileURL(forDayString dayString: String) -> URL {
        directory.appendingPathComponent("\(Self.filePrefix)\(dayString)\(Self.fileExtension)")
    }

    private func pruneOldLogsLocked(relativeTo now: Date) {
        let todayStart = calendar.startOfDay(for: now)
        guard let cutoffDate = calendar.date(byAdding: .day, value: -(retentionDays - 1), to: todayStart) else {
            return
        }
        let cutoffDayString = Self.dayString(for: cutoffDate, calendar: calendar)

        guard let contents = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        for url in contents {
            let name = url.lastPathComponent
            guard name.hasPrefix(Self.filePrefix), name.hasSuffix(Self.fileExtension) else { continue }
            let startIdx = name.index(name.startIndex, offsetBy: Self.filePrefix.count)
            let endIdx = name.index(name.endIndex, offsetBy: -Self.fileExtension.count)
            guard startIdx < endIdx else { continue }
            let dayPart = String(name[startIdx..<endIdx])
            guard dayPart.count == 10 else { continue }
            if dayPart < cutoffDayString {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    internal static func dayString(for date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            comps.year ?? 1970,
            comps.month ?? 1,
            comps.day ?? 1
        )
    }

    private static func isoTimestamp(for date: Date, timeZone: TimeZone) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = timeZone
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date)
    }
}
