import OpenStagePersistence
import CoreGraphics
import Foundation
import os

/// Non-negative edge insets applied around the usable area of a display.
public struct DisplayEdgeInsets: Codable, Sendable, Equatable {
    public let top: CGFloat
    public let left: CGFloat
    public let bottom: CGFloat
    public let right: CGFloat

    public init(top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0) {
        self.top = max(0, top)
        self.left = max(0, left)
        self.bottom = max(0, bottom)
        self.right = max(0, right)
    }

    public static let zero = DisplayEdgeInsets(top: 0, left: 0, bottom: 0, right: 0)

    public static func uniform(_ value: CGFloat) -> DisplayEdgeInsets {
        DisplayEdgeInsets(top: value, left: value, bottom: value, right: value)
    }
}

/// Outer edge margins and inner tile gaps configured per display or globally.
public struct DisplaySpacingRule: Codable, Sendable, Equatable {
    public let outerInsets: DisplayEdgeInsets
    public let innerGap: CGFloat

    public init(outerInsets: DisplayEdgeInsets = .zero, innerGap: CGFloat = 0) {
        self.outerInsets = outerInsets
        self.innerGap = max(0, innerGap)
    }

    public static let zero = DisplaySpacingRule(outerInsets: .zero, innerGap: 0)
}

/// Persisted schema-versioned document storing default and per-display spacing rules.
public struct DisplaySpacingDocument: SchemaVersioned, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var defaultRule: DisplaySpacingRule
    public var perDisplayRules: [String: DisplaySpacingRule]
    public var updatedAt: Date

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        defaultRule: DisplaySpacingRule = .zero,
        perDisplayRules: [String: DisplaySpacingRule] = [:],
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.defaultRule = defaultRule
        self.perDisplayRules = perDisplayRules
        self.updatedAt = updatedAt
    }
}

/// Thread-safe persistent store for display outer/inner spacing rules backed by `DurableFile`.
public final class DisplaySpacingConfiguration: @unchecked Sendable {
    private struct State: Sendable {
        var defaultRule: DisplaySpacingRule
        var perDisplayRules: [String: DisplaySpacingRule] = [:]
    }

    public let fileURL: URL
    private let durableFile: DurableFile
    private let initialDefaultRule: DisplaySpacingRule
    private let now: @Sendable () -> Date
    private let lock: OSAllocatedUnfairLock<State>

    public init(
        fileURL: URL,
        durableFile: DurableFile = DurableFile(),
        defaultRule: DisplaySpacingRule = .zero,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileURL = fileURL
        self.durableFile = durableFile
        self.initialDefaultRule = defaultRule
        self.now = now
        self.lock = OSAllocatedUnfairLock(initialState: State(defaultRule: defaultRule))
    }

    public convenience init(
        paths: AppSupportPaths,
        durableFile: DurableFile = DurableFile(),
        defaultRule: DisplaySpacingRule = .zero,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            fileURL: paths.displaySpacingURL,
            durableFile: durableFile,
            defaultRule: defaultRule,
            now: now
        )
    }

    public func load() throws {
        let outcome = try durableFile.readVersionedOrQuarantineWithOutcome(
            DisplaySpacingDocument.self,
            from: fileURL
        )
        switch outcome {
        case let .loaded(document):
            let sanitizedDefault = Self.sanitize(document.defaultRule)
            let sanitizedMap = document.perDisplayRules.mapValues(Self.sanitize(_:))
            lock.withLock { state in
                state.defaultRule = sanitizedDefault
                state.perDisplayRules = sanitizedMap
            }
        case .missing:
            lock.withLock { state in
                state.defaultRule = initialDefaultRule
                state.perDisplayRules = [:]
            }
        case let .quarantined(quarantineURL, reason):
            OpenStageLog.display.warning(
                "Quarantined corrupt display spacing file to \(quarantineURL.path): \(reason)"
            )
            lock.withLock { state in
                state.defaultRule = initialDefaultRule
                state.perDisplayRules = [:]
            }
        }
    }

    public func defaultRule() -> DisplaySpacingRule {
        lock.withLock { $0.defaultRule }
    }

    public func ruleOverride(for fingerprint: DisplayFingerprint) -> DisplaySpacingRule? {
        ruleOverride(forStableKey: fingerprint.stableKey)
    }

    public func ruleOverride(forStableKey stableKey: String) -> DisplaySpacingRule? {
        lock.withLock { $0.perDisplayRules[stableKey] }
    }

    public func effectiveRule(for fingerprint: DisplayFingerprint) -> DisplaySpacingRule {
        effectiveRule(forStableKey: fingerprint.stableKey)
    }

    public func effectiveRule(forStableKey stableKey: String) -> DisplaySpacingRule {
        lock.withLock { $0.perDisplayRules[stableKey] ?? $0.defaultRule }
    }

    public func allRuleOverrides() -> [String: DisplaySpacingRule] {
        lock.withLock { $0.perDisplayRules }
    }

    public func setDefaultRule(_ rule: DisplaySpacingRule) throws {
        let sanitized = Self.sanitize(rule)
        let snapshot = lock.withLock { state -> State in
            state.defaultRule = sanitized
            return state
        }
        try persist(snapshot)
    }

    public func setRule(_ rule: DisplaySpacingRule?, for fingerprint: DisplayFingerprint) throws {
        try setRule(rule, forStableKey: fingerprint.stableKey)
    }

    public func setRule(_ rule: DisplaySpacingRule?, forStableKey stableKey: String) throws {
        let normalizedKey = stableKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedKey.isEmpty else { return }

        let snapshot = lock.withLock { state -> State in
            if let rule {
                state.perDisplayRules[normalizedKey] = Self.sanitize(rule)
            } else {
                state.perDisplayRules.removeValue(forKey: normalizedKey)
            }
            return state
        }
        try persist(snapshot)
    }

    private func persist(_ state: State) throws {
        let document = DisplaySpacingDocument(
            defaultRule: state.defaultRule,
            perDisplayRules: state.perDisplayRules,
            updatedAt: now()
        )
        try durableFile.writeAtomically(document, to: fileURL)
    }

    private static func sanitize(_ rule: DisplaySpacingRule) -> DisplaySpacingRule {
        DisplaySpacingRule(
            outerInsets: DisplayEdgeInsets(
                top: rule.outerInsets.top,
                left: rule.outerInsets.left,
                bottom: rule.outerInsets.bottom,
                right: rule.outerInsets.right
            ),
            innerGap: rule.innerGap
        )
    }
}
