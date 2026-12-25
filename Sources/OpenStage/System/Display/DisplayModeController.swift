import CoreGraphics
import Foundation
import OpenStagePersistence
import os

// MARK: - Display Mode Apply Token & Protocol Contract

/// Captures the prior display mode and deadline so unconfirmed resolution switches revert safely.
public struct DisplayModeApplyToken: Sendable, Equatable, Identifiable {
    public static let defaultRevertTimeoutSeconds: TimeInterval = 15.0

    public let id: UUID
    public let displayID: UInt32
    public let displayKey: String
    public let previousMode: DisplayResolutionPresetRecord
    public let appliedMode: DisplayResolutionPresetRecord
    public let appliedAt: Date
    public let revertDeadline: Date

    public init(
        id: UUID = UUID(),
        displayID: UInt32,
        displayKey: String,
        previousMode: DisplayResolutionPresetRecord,
        appliedMode: DisplayResolutionPresetRecord,
        appliedAt: Date = Date(),
        revertDeadline: Date? = nil
    ) {
        self.id = id
        self.displayID = displayID
        self.displayKey = displayKey
        self.previousMode = previousMode
        self.appliedMode = appliedMode
        self.appliedAt = appliedAt
        self.revertDeadline = revertDeadline ?? appliedAt.addingTimeInterval(Self.defaultRevertTimeoutSeconds)
    }
}

public protocol DisplayModeControlling: Sendable {
    func availableModes(forDisplayID displayID: UInt32) -> [DisplayResolutionPresetRecord]
    func currentMode(forDisplayID displayID: UInt32) -> DisplayResolutionPresetRecord?
    func applyMode(_ mode: DisplayResolutionPresetRecord, displayID: UInt32) -> DisplayModeApplyToken?
    func revertMode(_ token: DisplayModeApplyToken) -> Bool
    func applyArrangement(_ arrangements: [SavedDisplayArrangementRecord], displayIDByKey: [String: UInt32]) -> Bool
}

// MARK: - NoOp & Mock Controllers

public struct NoOpDisplayModeController: DisplayModeControlling {
    public init() {}

    public func availableModes(forDisplayID displayID: UInt32) -> [DisplayResolutionPresetRecord] { [] }
    public func currentMode(forDisplayID displayID: UInt32) -> DisplayResolutionPresetRecord? { nil }
    public func applyMode(_ mode: DisplayResolutionPresetRecord, displayID: UInt32) -> DisplayModeApplyToken? { nil }
    public func revertMode(_ token: DisplayModeApplyToken) -> Bool { false }
    public func applyArrangement(_ arrangements: [SavedDisplayArrangementRecord], displayIDByKey: [String: UInt32]) -> Bool { false }
}

/// Deterministic in-memory `DisplayModeControlling` double for unit and integration testing.
public final class MockDisplayModeController: DisplayModeControlling, @unchecked Sendable {
    private struct State: Sendable {
        var modesByDisplayID: [UInt32: [DisplayResolutionPresetRecord]]
        var currentModeByDisplayID: [UInt32: DisplayResolutionPresetRecord]
        var originsByDisplayID: [UInt32: (x: Int, y: Int)] = [:]
        var appliedArrangementBatches: [[SavedDisplayArrangementRecord]] = []
        var applyModeHistory: [(UInt32, DisplayResolutionPresetRecord)] = []
        var revertCallCount: Int = 0
        var shouldFailApply: Bool = false
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(
        modesByDisplayID: [UInt32: [DisplayResolutionPresetRecord]] = [:],
        currentModeByDisplayID: [UInt32: DisplayResolutionPresetRecord] = [:]
    ) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                modesByDisplayID: modesByDisplayID,
                currentModeByDisplayID: currentModeByDisplayID
            )
        )
    }

    public var revertCallCount: Int {
        lock.withLock { $0.revertCallCount }
    }

    public var appliedArrangementBatches: [[SavedDisplayArrangementRecord]] {
        lock.withLock { $0.appliedArrangementBatches }
    }

    public func setShouldFailApply(_ fail: Bool) {
        lock.withLock { $0.shouldFailApply = fail }
    }

    public func availableModes(forDisplayID displayID: UInt32) -> [DisplayResolutionPresetRecord] {
        lock.withLock { $0.modesByDisplayID[displayID] ?? [] }
    }

    public func currentMode(forDisplayID displayID: UInt32) -> DisplayResolutionPresetRecord? {
        lock.withLock { $0.currentModeByDisplayID[displayID] }
    }

    public func applyMode(_ mode: DisplayResolutionPresetRecord, displayID: UInt32) -> DisplayModeApplyToken? {
        lock.withLock { state in
            guard !state.shouldFailApply else { return nil }
            let previous = state.currentModeByDisplayID[displayID] ?? mode
            state.currentModeByDisplayID[displayID] = mode
            state.applyModeHistory.append((displayID, mode))
            return DisplayModeApplyToken(
                displayID: displayID,
                displayKey: mode.displayKey,
                previousMode: previous,
                appliedMode: mode
            )
        }
    }

    public func revertMode(_ token: DisplayModeApplyToken) -> Bool {
        lock.withLock { state in
            state.revertCallCount += 1
            state.currentModeByDisplayID[token.displayID] = token.previousMode
            return true
        }
    }

    public func applyArrangement(_ arrangements: [SavedDisplayArrangementRecord], displayIDByKey: [String: UInt32]) -> Bool {
        lock.withLock { state in
            let matched = arrangements.filter { displayIDByKey[$0.displayKey] != nil }
            guard !matched.isEmpty else { return false }
            state.appliedArrangementBatches.append(matched)
            for item in matched {
                guard let displayID = displayIDByKey[item.displayKey] else { continue }
                state.originsByDisplayID[displayID] = (item.originX, item.originY)
                if let preferred = item.preferredResolution {
                    state.currentModeByDisplayID[displayID] = preferred
                }
            }
            return true
        }
    }
}

// MARK: - Live CoreGraphics Display Mode & Arrangement Controller

public final class LiveDisplayModeController: DisplayModeControlling, @unchecked Sendable {
    private let displayKeyProvider: (@Sendable (UInt32) -> String)?

    public init(displayKeyProvider: (@Sendable (UInt32) -> String)? = nil) {
        self.displayKeyProvider = displayKeyProvider
    }

    public func availableModes(forDisplayID displayID: UInt32) -> [DisplayResolutionPresetRecord] {
        let displayKey = displayKeyProvider?(displayID) ?? "display-\(displayID)"
        let cgModes = Self.copyAllDesktopCGDisplayModes(for: displayID)
        let records = cgModes.map { Self.makeRecord(from: $0, displayKey: displayKey) }
        return Self.filterUsableModes(records)
    }

    public func currentMode(forDisplayID displayID: UInt32) -> DisplayResolutionPresetRecord? {
        guard let cgMode = CGDisplayCopyDisplayMode(displayID) else { return nil }
        let displayKey = displayKeyProvider?(displayID) ?? "display-\(displayID)"
        return Self.makeRecord(from: cgMode, displayKey: displayKey)
    }

    public func applyMode(_ mode: DisplayResolutionPresetRecord, displayID: UInt32) -> DisplayModeApplyToken? {
        guard let previous = currentMode(forDisplayID: displayID) else {
            return nil
        }
        guard let matchedCGMode = Self.findMatchingCGDisplayMode(for: mode, displayID: displayID) else {
            return nil
        }
        guard Self.configureDisplayMode(displayID: displayID, mode: matchedCGMode, option: .forSession) else {
            return nil
        }
        return DisplayModeApplyToken(
            displayID: displayID,
            displayKey: mode.displayKey,
            previousMode: previous,
            appliedMode: mode
        )
    }

    public func revertMode(_ token: DisplayModeApplyToken) -> Bool {
        guard let previousCGMode = Self.findMatchingCGDisplayMode(for: token.previousMode, displayID: token.displayID) else {
            return false
        }
        return Self.configureDisplayMode(displayID: token.displayID, mode: previousCGMode, option: .forSession)
    }

    public func applyArrangement(_ arrangements: [SavedDisplayArrangementRecord], displayIDByKey: [String: UInt32]) -> Bool {
        let matched: [(SavedDisplayArrangementRecord, CGDirectDisplayID)] = arrangements.compactMap { record in
            guard let id = displayIDByKey[record.displayKey] else { return nil }
            return (record, id)
        }
        guard !matched.isEmpty else { return false }

        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            return false
        }

        for (record, displayID) in matched {
            let originErr = CGConfigureDisplayOrigin(
                config,
                displayID,
                Int32(clamping: record.originX),
                Int32(clamping: record.originY)
            )
            if originErr != .success {
                CGCancelDisplayConfiguration(config)
                return false
            }
            if let preferred = record.preferredResolution,
               let current = currentMode(forDisplayID: displayID),
               current.logicalWidth != preferred.logicalWidth
                || current.logicalHeight != preferred.logicalHeight
                || current.isHiDPI != preferred.isHiDPI,
               let matchedMode = Self.findMatchingCGDisplayMode(for: preferred, displayID: displayID) {
                let modeErr = CGConfigureDisplayWithDisplayMode(config, displayID, matchedMode, nil)
                if modeErr != .success {
                    CGCancelDisplayConfiguration(config)
                    return false
                }
            }
        }

        return CGCompleteDisplayConfiguration(config, .permanently) == .success
    }

    /// Pure deterministic filter & deduplicator for usable desktop logical/HiDPI display modes.
    public static func filterUsableModes(_ candidates: [DisplayResolutionPresetRecord]) -> [DisplayResolutionPresetRecord] {
        struct ModeBucketKey: Hashable {
            let logicalWidth: Int
            let logicalHeight: Int
            let isHiDPI: Bool
        }

        let desktopSized = candidates.filter { $0.logicalWidth >= 800 && $0.logicalHeight >= 600 }
        let source = desktopSized.isEmpty ? candidates : desktopSized

        var bestByBucket: [ModeBucketKey: DisplayResolutionPresetRecord] = [:]
        for candidate in source {
            let key = ModeBucketKey(
                logicalWidth: candidate.logicalWidth,
                logicalHeight: candidate.logicalHeight,
                isHiDPI: candidate.isHiDPI
            )
            if let existing = bestByBucket[key] {
                if candidate.refreshRateHz > existing.refreshRateHz + 0.1
                    || (abs(candidate.refreshRateHz - existing.refreshRateHz) <= 0.1
                        && candidate.pixelWidth > existing.pixelWidth) {
                    bestByBucket[key] = candidate
                }
            } else {
                bestByBucket[key] = candidate
            }
        }

        return bestByBucket.values.sorted { lhs, rhs in
            if lhs.isHiDPI != rhs.isHiDPI {
                return lhs.isHiDPI && !rhs.isHiDPI
            }
            let lhsArea = lhs.logicalWidth * lhs.logicalHeight
            let rhsArea = rhs.logicalWidth * rhs.logicalHeight
            if lhsArea != rhsArea {
                return lhsArea > rhsArea
            }
            if lhs.logicalWidth != rhs.logicalWidth {
                return lhs.logicalWidth > rhs.logicalWidth
            }
            return lhs.refreshRateHz > rhs.refreshRateHz
        }
    }

    // MARK: - Private CoreGraphics Helpers

    private static func copyAllDesktopCGDisplayModes(for displayID: CGDirectDisplayID) -> [CGDisplayMode] {
        let options: [CFString: Any] = [
            kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue as Any
        ]
        guard let cfArray = CGDisplayCopyAllDisplayModes(displayID, options as CFDictionary),
              let modes = cfArray as? [CGDisplayMode] else {
            return []
        }
        return modes.filter { $0.isUsableForDesktopGUI() }
    }

    private static func makeRecord(from mode: CGDisplayMode, displayKey: String) -> DisplayResolutionPresetRecord {
        let logicalW = mode.width
        let logicalH = mode.height
        let pixelW = mode.pixelWidth
        let pixelH = mode.pixelHeight
        let hz = mode.refreshRate
        let isHiDPI = pixelW > logicalW || pixelH > logicalH
        let label = DisplayResolutionPresetRecord.makeLabel(
            logicalWidth: logicalW,
            logicalHeight: logicalH,
            refreshRateHz: hz,
            isHiDPI: isHiDPI
        )
        return DisplayResolutionPresetRecord(
            displayKey: displayKey,
            label: label,
            logicalWidth: logicalW,
            logicalHeight: logicalH,
            pixelWidth: pixelW,
            pixelHeight: pixelH,
            refreshRateHz: hz,
            isHiDPI: isHiDPI
        )
    }

    private static func findMatchingCGDisplayMode(
        for target: DisplayResolutionPresetRecord,
        displayID: CGDirectDisplayID
    ) -> CGDisplayMode? {
        let modes = copyAllDesktopCGDisplayModes(for: displayID)
        let exactPixelAndLogical = modes.filter {
            $0.width == target.logicalWidth
                && $0.height == target.logicalHeight
                && $0.pixelWidth == target.pixelWidth
                && $0.pixelHeight == target.pixelHeight
        }
        if let exactHz = exactPixelAndLogical.min(by: {
            abs($0.refreshRate - target.refreshRateHz) < abs($1.refreshRate - target.refreshRateHz)
        }) {
            return exactHz
        }
        return modes.first {
            $0.width == target.logicalWidth
                && $0.height == target.logicalHeight
                && (($0.pixelWidth > $0.width || $0.pixelHeight > $0.height) == target.isHiDPI)
        }
    }

    private static func configureDisplayMode(
        displayID: CGDirectDisplayID,
        mode: CGDisplayMode,
        option: CGConfigureOption
    ) -> Bool {
        var configRef: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&configRef) == .success, let config = configRef else {
            return false
        }
        guard CGConfigureDisplayWithDisplayMode(config, displayID, mode, nil) == .success else {
            CGCancelDisplayConfiguration(config)
            return false
        }
        return CGCompleteDisplayConfiguration(config, option) == .success
    }
}

// MARK: - 15-Second Auto-Revert Safety Countdown Manager

/// Manages the 15-second confirmation window after applying a display resolution preset,
/// automatically reverting to the previous known-good mode if unconfirmed.
@MainActor
public final class DisplayModeRevertManager {
    public let modeController: any DisplayModeControlling
    public let defaultRevertDuration: Duration

    public private(set) var pendingToken: DisplayModeApplyToken?
    public private(set) var remainingSeconds: Int = 0

    public var onStateChanged: ((_ token: DisplayModeApplyToken?, _ remainingSeconds: Int) -> Void)?
    public var onDidAutoRevert: ((_ token: DisplayModeApplyToken, _ succeeded: Bool) -> Void)?

    private var countdownTask: Task<Void, Never>?

    public init(
        modeController: any DisplayModeControlling,
        defaultRevertDuration: Duration = .seconds(15)
    ) {
        self.modeController = modeController
        self.defaultRevertDuration = defaultRevertDuration
    }

    deinit {
        countdownTask?.cancel()
    }

    @discardableResult
    public func applyMode(
        _ mode: DisplayResolutionPresetRecord,
        displayID: UInt32,
        revertDuration: Duration? = nil
    ) -> DisplayModeApplyToken? {
        // Attempt the new mode FIRST so a failed switch never kills an active 15s revert guard.
        let existing = pendingToken
        guard let rawToken = modeController.applyMode(mode, displayID: displayID) else {
            return nil
        }

        countdownTask?.cancel()
        countdownTask = nil

        // If switching again on the same display while an unconfirmed token is active,
        // preserve the last confirmed previousMode so reverting never strands on an unconfirmed step.
        // If switching a different display, cleanly revert the prior display's unconfirmed token.
        let preservedPreviousMode: DisplayResolutionPresetRecord?
        if let existing {
            if existing.displayID == displayID {
                preservedPreviousMode = existing.previousMode
            } else {
                _ = modeController.revertMode(existing)
                preservedPreviousMode = nil
            }
        } else {
            preservedPreviousMode = nil
        }

        let effectiveToken = DisplayModeApplyToken(
            id: rawToken.id,
            displayID: rawToken.displayID,
            displayKey: rawToken.displayKey,
            previousMode: preservedPreviousMode ?? rawToken.previousMode,
            appliedMode: rawToken.appliedMode,
            appliedAt: rawToken.appliedAt,
            revertDeadline: rawToken.revertDeadline
        )

        let duration = revertDuration ?? defaultRevertDuration
        let totalSeconds = max(1, Int(ceil(Self.seconds(from: duration))))
        pendingToken = effectiveToken
        remainingSeconds = totalSeconds
        onStateChanged?(effectiveToken, totalSeconds)

        startCountdown(for: effectiveToken, duration: duration)
        return effectiveToken
    }

    @discardableResult
    public func confirmPendingMode() -> DisplayModeApplyToken? {
        guard let token = pendingToken else { return nil }
        countdownTask?.cancel()
        countdownTask = nil
        pendingToken = nil
        remainingSeconds = 0
        onStateChanged?(nil, 0)
        return token
    }

    @discardableResult
    public func revertPendingModeNow() -> Bool {
        guard let token = pendingToken else { return false }
        countdownTask?.cancel()
        countdownTask = nil
        pendingToken = nil
        remainingSeconds = 0
        let reverted = modeController.revertMode(token)
        onStateChanged?(nil, 0)
        return reverted
    }

    public func cancelAndRevertIfNeeded() {
        _ = revertPendingModeNow()
    }

    private func startCountdown(for token: DisplayModeApplyToken, duration: Duration) {
        let totalDurationSeconds = Self.seconds(from: duration)
        countdownTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if totalDurationSeconds < 1.0 {
                do {
                    try await Task.sleep(for: duration)
                } catch {
                    return
                }
                guard !Task.isCancelled, self.pendingToken?.id == token.id else { return }
                self.finishWithAutoRevert(token)
                return
            }

            var remaining = max(1, Int(ceil(totalDurationSeconds)))
            while remaining > 0 {
                do {
                    try await Task.sleep(for: .seconds(1))
                } catch {
                    return
                }
                guard !Task.isCancelled, self.pendingToken?.id == token.id else { return }
                remaining -= 1
                self.remainingSeconds = remaining
                if remaining > 0 {
                    self.onStateChanged?(token, remaining)
                }
            }

            guard !Task.isCancelled, self.pendingToken?.id == token.id else { return }
            self.finishWithAutoRevert(token)
        }
    }

    private func finishWithAutoRevert(_ token: DisplayModeApplyToken) {
        countdownTask = nil
        pendingToken = nil
        remainingSeconds = 0
        let reverted = modeController.revertMode(token)
        onDidAutoRevert?(token, reverted)
        onStateChanged?(nil, 0)
    }

    private static func seconds(from duration: Duration) -> Double {
        let comps = duration.components
        return Double(comps.seconds) + Double(comps.attoseconds) / 1_000_000_000_000_000_000.0
    }
}
