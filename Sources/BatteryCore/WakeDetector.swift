import CoreGraphics
import Foundation

public protocol InputActivitySource: Sendable {
    func secondsSinceLastActivity(for kind: PeripheralKind) -> TimeInterval
}

/// Zero-permission macOS input idle query via `CGEventSource.secondsSinceLastEventType`.
/// Does NOT capture events and never triggers Input Monitoring permission prompts.
public struct CGEventInputActivitySource: InputActivitySource {
    public init() {}

    public func secondsSinceLastActivity(for kind: PeripheralKind) -> TimeInterval {
        switch kind {
        case .keyboard:
            let keyDown = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
            let flags = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .flagsChanged)
            return min(keyDown, flags)
        case .mouse:
            let moved = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .mouseMoved)
            let leftDown = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .leftMouseDown)
            let rightDown = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .rightMouseDown)
            let scroll = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .scrollWheel)
            return min(min(moved, leftDown), min(rightDown, scroll))
        case .headset, .gamepad:
            return min(secondsSinceLastActivity(for: .keyboard), secondsSinceLastActivity(for: .mouse))
        }
    }
}

/// Decides when a sleeping peripheral should be probed based on recent system input activity.
/// Uses per-device exponential backoff (15s -> 60s -> 300s) so typing on the MacBook's built-in
/// keyboard while an external 2.4G keyboard is switched off never spams USB HID.
public final class SleepingDeviceWakeDetector {
    private struct BackoffState {
        var step: Int = 0
        var nextAllowedAt: Date = .distantPast
    }

    public static let activityThresholdSeconds: TimeInterval = 3.5
    public static let backoffScheduleSeconds: [TimeInterval] = [15, 60, 300]

    private let lock = NSLock()
    private var backoffs: [String: BackoffState] = [:]

    public init() {}

    public func hasSleepingDevices(_ devices: [DeviceSnapshot]) -> Bool {
        devices.contains { $0.state == .asleep }
    }

    public func deviceIDsNeedingWakeProbe(
        devices: [DeviceSnapshot],
        activitySource: InputActivitySource,
        now: Date = Date()
    ) -> [String] {
        lock.lock()
        defer { lock.unlock() }

        var toProbe: [String] = []
        let activeIDs = Set(devices.map(\.descriptor.id))
        backoffs = backoffs.filter { activeIDs.contains($0.key) }

        for device in devices {
            let id = device.descriptor.id
            guard device.state == .asleep else {
                backoffs.removeValue(forKey: id)
                continue
            }

            let idle = activitySource.secondsSinceLastActivity(for: device.descriptor.kind)
            guard idle >= 0 && idle < Self.activityThresholdSeconds else {
                continue
            }

            var state = backoffs[id] ?? BackoffState()
            guard now >= state.nextAllowedAt else {
                continue
            }

            toProbe.append(id)
            let delayIndex = min(state.step, Self.backoffScheduleSeconds.count - 1)
            let delay = Self.backoffScheduleSeconds[delayIndex]
            state.step += 1
            state.nextAllowedAt = now.addingTimeInterval(delay)
            backoffs[id] = state
        }

        return toProbe
    }

    public func reset() {
        lock.lock()
        backoffs.removeAll()
        lock.unlock()
    }
}
