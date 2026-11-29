import Foundation
import os

/// Tracks unresponsive applications whose AX IPC timed out (`cannotComplete`) and enforces
/// exponential backoff cooldowns so hung PIDs do not starve or stall perception.
public final class AXUnresponsiveProcessCooldown: @unchecked Sendable {
    private struct Entry: Sendable {
        var consecutiveFailures: Int = 0
        var cooldownUntil: Date?
    }

    public let failureThreshold: Int
    public let baseCooldown: TimeInterval
    public let maxCooldown: TimeInterval

    private let now: @Sendable () -> Date
    private let lock = OSAllocatedUnfairLock(initialState: [pid_t: Entry]())

    public init(
        failureThreshold: Int = 2,
        baseCooldown: TimeInterval = 0.5,
        maxCooldown: TimeInterval = 30.0,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.failureThreshold = max(1, failureThreshold)
        self.baseCooldown = max(0.01, baseCooldown)
        self.maxCooldown = max(self.baseCooldown, maxCooldown)
        self.now = now
    }

    public func isInCooldown(pid: pid_t) -> Bool {
        cooldownRemaining(for: pid) != nil
    }

    public func cooldownRemaining(for pid: pid_t) -> TimeInterval? {
        let currentDate = now()
        return lock.withLock { entries in
            guard let entry = entries[pid], let until = entry.cooldownUntil else {
                return nil
            }
            let remaining = until.timeIntervalSince(currentDate)
            if remaining <= 0 {
                entries[pid]?.cooldownUntil = nil
                return nil
            }
            return remaining
        }
    }

    /// Records a `cannotComplete` failure for `pid`. Returns the cooldown expiration date once
    /// `failureThreshold` is reached, or `nil` while still below the threshold.
    @discardableResult
    public func recordFailure(for pid: pid_t) -> Date? {
        let currentDate = now()
        return lock.withLock { entries in
            var entry = entries[pid] ?? Entry()
            entry.consecutiveFailures += 1
            if entry.consecutiveFailures >= failureThreshold {
                let exponent = Double(entry.consecutiveFailures - failureThreshold)
                let duration = min(maxCooldown, baseCooldown * pow(2.0, exponent))
                let until = currentDate.addingTimeInterval(duration)
                entry.cooldownUntil = until
                entries[pid] = entry
                OpenStageLog.accessibility.warning(
                    "PID \(pid) entered AX cooldown for \(duration, privacy: .public)s after \(entry.consecutiveFailures) failures"
                )
                return until
            } else {
                entries[pid] = entry
                return nil
            }
        }
    }

    public func recordSuccess(for pid: pid_t) {
        lock.withLock { entries in
            _ = entries.removeValue(forKey: pid)
        }
    }

    public func reset(pid: pid_t) {
        lock.withLock { entries in
            _ = entries.removeValue(forKey: pid)
        }
    }

    public func resetAll() {
        lock.withLock { entries in
            entries.removeAll()
        }
    }

    public func consecutiveFailures(for pid: pid_t) -> Int {
        lock.withLock { $0[pid]?.consecutiveFailures ?? 0 }
    }
}
