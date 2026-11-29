import Foundation
import OpenStagePersistence
import os

public struct KnownDisplayRecord: Codable, Equatable, Sendable, Identifiable {
    public var id: String { displayKey }
    public var displayKey: String
    public var displayName: String
    public var firstSeenAt: Date
    public var lastSeenAt: Date
    public var disconnectedAt: Date?
    public var reminded7DayAt: Date?

    public init(
        displayKey: String,
        displayName: String,
        firstSeenAt: Date,
        lastSeenAt: Date,
        disconnectedAt: Date? = nil,
        reminded7DayAt: Date? = nil
    ) {
        self.displayKey = displayKey
        self.displayName = displayName
        self.firstSeenAt = firstSeenAt
        self.lastSeenAt = lastSeenAt
        self.disconnectedAt = disconnectedAt
        self.reminded7DayAt = reminded7DayAt
    }
}

public struct KnownDisplaysDocument: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var records: [KnownDisplayRecord]

    public init(
        schemaVersion: Int = KnownDisplaysDocument.currentSchemaVersion,
        records: [KnownDisplayRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.records = records
    }
}

/// Durable store tracking known/disconnected displays, disconnection timestamps, and 7-day reminders.
public final class KnownDisplayHistoryStore: @unchecked Sendable {
    public static let sevenDayReminderThreshold: TimeInterval = 7 * 86_400

    private let fileURL: URL
    private let durableFile: DurableFile
    private let lock = OSAllocatedUnfairLock<[String: KnownDisplayRecord]>(initialState: [:])

    public init(
        fileURL: URL,
        durableFile: DurableFile = DurableFile()
    ) {
        self.fileURL = fileURL
        self.durableFile = durableFile
    }

    public func load() throws {
        switch try durableFile.readOrQuarantineCorruptWithOutcome(KnownDisplaysDocument.self, from: fileURL) {
        case let .loaded(document):
            var map: [String: KnownDisplayRecord] = [:]
            for record in document.records where !record.displayKey.isEmpty {
                map[record.displayKey] = record
            }
            let loadedMap = map
            lock.withLock { $0 = loadedMap }
        case .missing, .quarantined:
            lock.withLock { $0 = [:] }
        }
    }

    public func allRecords() -> [KnownDisplayRecord] {
        lock.withLock { map in
            map.values.sorted {
                if $0.lastSeenAt != $1.lastSeenAt {
                    return $0.lastSeenAt > $1.lastSeenAt
                }
                return $0.displayKey < $1.displayKey
            }
        }
    }

    public func record(forDisplayKey key: String) -> KnownDisplayRecord? {
        lock.withLock { $0[key] }
    }

    public func disconnectedRecords(connectedDisplayKeys: Set<String>) -> [KnownDisplayRecord] {
        lock.withLock { map in
            map.values
                .filter { !connectedDisplayKeys.contains($0.displayKey) }
                .sorted {
                    let lhsDate = $0.disconnectedAt ?? $0.lastSeenAt
                    let rhsDate = $1.disconnectedAt ?? $1.lastSeenAt
                    if lhsDate != rhsDate {
                        return lhsDate > rhsDate
                    }
                    return $0.displayKey < $1.displayKey
                }
        }
    }

    @discardableResult
    public func reconcileConnectedDisplays(
        _ monitors: [MonitorSnapshot],
        now: Date = Date()
    ) throws -> [KnownDisplayRecord] {
        let connectedKeys = Set(monitors.map(\.stableKey))
        let result: (records: [KnownDisplayRecord], changed: Bool) = lock.withLock { map in
            var changed = false

            for monitor in monitors {
                if var existing = map[monitor.stableKey] {
                    if existing.displayName != monitor.displayName
                        || existing.disconnectedAt != nil
                        || existing.reminded7DayAt != nil
                        || abs(existing.lastSeenAt.timeIntervalSince(now)) >= 1.0
                    {
                        existing.displayName = monitor.displayName
                        existing.lastSeenAt = now
                        existing.disconnectedAt = nil
                        existing.reminded7DayAt = nil
                        map[monitor.stableKey] = existing
                        changed = true
                    }
                } else {
                    map[monitor.stableKey] = KnownDisplayRecord(
                        displayKey: monitor.stableKey,
                        displayName: monitor.displayName,
                        firstSeenAt: now,
                        lastSeenAt: now,
                        disconnectedAt: nil,
                        reminded7DayAt: nil
                    )
                    changed = true
                }
            }

            for (key, var record) in map where !connectedKeys.contains(key) {
                if record.disconnectedAt == nil {
                    record.disconnectedAt = now
                    map[key] = record
                    changed = true
                }
            }

            let sorted = map.values.sorted {
                if $0.lastSeenAt != $1.lastSeenAt {
                    return $0.lastSeenAt > $1.lastSeenAt
                }
                return $0.displayKey < $1.displayKey
            }
            return (sorted, changed)
        }

        if result.changed {
            try persist(records: result.records)
        }
        return result.records
    }

    @discardableResult
    public func recordKnownDisconnectedDisplay(
        displayKey: String,
        displayName: String,
        disconnectedAt: Date,
        now: Date = Date()
    ) throws -> KnownDisplayRecord {
        let trimmedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = trimmedName.isEmpty ? displayKey : trimmedName
        let update: (record: KnownDisplayRecord, all: [KnownDisplayRecord], changed: Bool) = lock.withLock { map in
            if var existing = map[displayKey] {
                var changed = false
                if existing.displayName != resolvedName {
                    existing.displayName = resolvedName
                    changed = true
                }
                if existing.disconnectedAt == nil {
                    existing.disconnectedAt = disconnectedAt
                    changed = true
                }
                map[displayKey] = existing
                return (existing, Array(map.values), changed)
            } else {
                let created = KnownDisplayRecord(
                    displayKey: displayKey,
                    displayName: resolvedName,
                    firstSeenAt: min(disconnectedAt, now),
                    lastSeenAt: min(disconnectedAt, now),
                    disconnectedAt: disconnectedAt,
                    reminded7DayAt: nil
                )
                map[displayKey] = created
                return (created, Array(map.values), true)
            }
        }
        if update.changed {
            try persist(records: update.all.sorted { $0.displayKey < $1.displayKey })
        }
        return update.record
    }

    public func staleDisconnectedDisplays(
        connectedDisplayKeys: Set<String>,
        threshold: TimeInterval = KnownDisplayHistoryStore.sevenDayReminderThreshold,
        now: Date = Date()
    ) -> [KnownDisplayRecord] {
        lock.withLock { map in
            map.values.filter { record in
                guard !connectedDisplayKeys.contains(record.displayKey),
                      let disconnectedAt = record.disconnectedAt
                else {
                    return false
                }
                guard now.timeIntervalSince(disconnectedAt) >= threshold else {
                    return false
                }
                if let remindedAt = record.reminded7DayAt,
                   now.timeIntervalSince(remindedAt) < threshold
                {
                    return false
                }
                return true
            }
            .sorted {
                let lhsDate = $0.disconnectedAt ?? $0.lastSeenAt
                let rhsDate = $1.disconnectedAt ?? $1.lastSeenAt
                if lhsDate != rhsDate {
                    return lhsDate < rhsDate
                }
                return $0.displayKey < $1.displayKey
            }
        }
    }

    public func markReminded(displayKeys: [String], at date: Date = Date()) throws {
        guard !displayKeys.isEmpty else { return }
        let keySet = Set(displayKeys)
        let update: (records: [KnownDisplayRecord], changed: Bool) = lock.withLock { map in
            var changed = false
            for key in keySet {
                if var record = map[key] {
                    record.reminded7DayAt = date
                    map[key] = record
                    changed = true
                }
            }
            return (Array(map.values), changed)
        }
        if update.changed {
            try persist(records: update.records.sorted { $0.displayKey < $1.displayKey })
        }
    }

    public func forgetDisplay(displayKey: String) throws {
        try forgetDisplays([displayKey])
    }

    public func forgetDisplays(_ displayKeys: [String]) throws {
        guard !displayKeys.isEmpty else { return }
        let update: (records: [KnownDisplayRecord], changed: Bool) = lock.withLock { map in
            var changed = false
            for key in displayKeys where map.removeValue(forKey: key) != nil {
                changed = true
            }
            return (Array(map.values), changed)
        }
        if update.changed {
            try persist(records: update.records.sorted { $0.displayKey < $1.displayKey })
        }
    }

    public func clearAll() throws {
        let hadRecords = lock.withLock { map -> Bool in
            let nonEmpty = !map.isEmpty
            map.removeAll()
            return nonEmpty
        }
        if hadRecords {
            try persist(records: [])
        }
    }

    public func replaceAll(_ records: [KnownDisplayRecord]) throws {
        let sorted = lock.withLock { map -> [KnownDisplayRecord] in
            map.removeAll()
            for record in records where !record.displayKey.isEmpty {
                map[record.displayKey] = record
            }
            return map.values.sorted { $0.displayKey < $1.displayKey }
        }
        try persist(records: sorted)
    }

    private func persist(records: [KnownDisplayRecord]) throws {
        let document = KnownDisplaysDocument(records: records)
        try durableFile.writeAtomically(document, to: fileURL)
    }
}
