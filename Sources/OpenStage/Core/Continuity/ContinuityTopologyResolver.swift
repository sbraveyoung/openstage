import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation

/// Confidence level when matching a saved or pre-sleep display reference to currently connected monitors.
public enum DisplayMatchConfidence: String, Codable, Sendable, Equatable {
    case exactStableKey
    case displayUUID
    case vendorModelAndDimensions
    case fallbackPrimary
    case unmatched
}

/// Resolution result mapping a historical display key/fingerprint onto a connected `MonitorSnapshot`.
public struct ResolvedDisplayTarget: Sendable, Equatable {
    public let sourceDisplayKey: String
    public let sourceTopology: DisplayTopologyRecord?
    public let matchedMonitor: MonitorSnapshot?
    public let confidence: DisplayMatchConfidence

    public var isMissingOriginalDisplay: Bool {
        confidence == .fallbackPrimary || confidence == .unmatched
    }

    public init(
        sourceDisplayKey: String,
        sourceTopology: DisplayTopologyRecord?,
        matchedMonitor: MonitorSnapshot?,
        confidence: DisplayMatchConfidence
    ) {
        self.sourceDisplayKey = sourceDisplayKey
        self.sourceTopology = sourceTopology
        self.matchedMonitor = matchedMonitor
        self.confidence = confidence
    }
}

/// Resolved window relocation target produced by `ContinuityTopologyResolver`.
public struct WindowContinuityPlacement: Sendable, Equatable {
    public let windowID: WindowID
    public let originalFrame: CGRect
    public let targetFrame: CGRect
    public let targetMonitor: MonitorSnapshot
    public let confidence: DisplayMatchConfidence
    public let wasClampedToSafeArea: Bool

    public init(
        windowID: WindowID,
        originalFrame: CGRect,
        targetFrame: CGRect,
        targetMonitor: MonitorSnapshot,
        confidence: DisplayMatchConfidence,
        wasClampedToSafeArea: Bool
    ) {
        self.windowID = windowID
        self.originalFrame = originalFrame
        self.targetFrame = targetFrame
        self.targetMonitor = targetMonitor
        self.confidence = confidence
        self.wasClampedToSafeArea = wasClampedToSafeArea
    }
}

/// Pure, `Sendable` topology matcher, safe-area proportional frame projector, and window-fingerprint matcher
/// shared by both Continuity (`WorkspaceContinuityCoordinator`) and Workspaces (`WorkspaceRestoreEngine`).
public struct ContinuityTopologyResolver: Sendable {
    public init() {}

    /// Resolves a saved/historical display reference against currently connected monitors in priority order:
    /// `exactStableKey` -> `displayUUID` -> `vendorModelAndDimensions` -> `fallbackPrimary` -> `unmatched`.
    public func resolveDisplay(
        forKey displayKey: String?,
        fingerprint: DisplayFingerprint?,
        expectedBounds: CGRect?,
        sourceTopology: DisplayTopologyRecord? = nil,
        in monitors: [MonitorSnapshot],
        allowFallbackToPrimary: Bool
    ) -> ResolvedDisplayTarget {
        let nonMirrored = monitors.filter { !$0.isMirrored }
        let activeMonitors = nonMirrored.isEmpty ? monitors : nonMirrored
        let normalizedKey = Self.cleanOptional(displayKey) ?? Self.cleanOptional(fingerprint?.stableKey) ?? ""

        guard !activeMonitors.isEmpty else {
            return ResolvedDisplayTarget(
                sourceDisplayKey: normalizedKey,
                sourceTopology: sourceTopology,
                matchedMonitor: nil,
                confidence: .unmatched
            )
        }

        // Pass 1: exact stableKey match (vendor:model:serial or UUID fallback).
        if !normalizedKey.isEmpty,
           let matched = activeMonitors.first(where: { $0.stableKey == normalizedKey }) {
            return ResolvedDisplayTarget(
                sourceDisplayKey: normalizedKey,
                sourceTopology: sourceTopology,
                matchedMonitor: matched,
                confidence: .exactStableKey
            )
        }
        if let fpKey = Self.cleanOptional(fingerprint?.stableKey),
           let matched = activeMonitors.first(where: { $0.stableKey == fpKey }) {
            return ResolvedDisplayTarget(
                sourceDisplayKey: normalizedKey.isEmpty ? fpKey : normalizedKey,
                sourceTopology: sourceTopology,
                matchedMonitor: matched,
                confidence: .exactStableKey
            )
        }

        // Pass 2: displayUUID match (handles cases where hardware serial availability changed).
        let targetUUID = Self.cleanOptional(fingerprint?.displayUUID)
            ?? (normalizedKey.isEmpty ? nil : normalizedKey)
        if let targetUUID,
           let matched = activeMonitors.first(where: { $0.fingerprint.displayUUID == targetUUID }) {
            return ResolvedDisplayTarget(
                sourceDisplayKey: normalizedKey,
                sourceTopology: sourceTopology,
                matchedMonitor: matched,
                confidence: .displayUUID
            )
        }

        // Pass 3: vendorID + modelID + dimensions (handles USB-C dock/wake UUID rotation without IOKit serial).
        if let vendorID = fingerprint?.vendorID,
           let modelID = fingerprint?.modelID {
            let candidates = activeMonitors.filter { candidate in
                guard candidate.fingerprint.vendorID == vendorID,
                      candidate.fingerprint.modelID == modelID else {
                    return false
                }
                if let expectedSerial = fingerprint?.hardwareSerial,
                   let candidateSerial = candidate.fingerprint.hardwareSerial,
                   expectedSerial != candidateSerial {
                    return false
                }
                return true
            }
            if !candidates.isEmpty {
                let effectiveExpectedBounds = expectedBounds ?? sourceTopology?.bounds.cgRect
                if let expectedSize = effectiveExpectedBounds?.size, expectedSize.width > 0, expectedSize.height > 0 {
                    if let exactDimMatch = candidates.first(where: {
                        abs($0.frame.width - expectedSize.width) <= 2.0
                            && abs($0.frame.height - expectedSize.height) <= 2.0
                    }) {
                        return ResolvedDisplayTarget(
                            sourceDisplayKey: normalizedKey,
                            sourceTopology: sourceTopology,
                            matchedMonitor: exactDimMatch,
                            confidence: .vendorModelAndDimensions
                        )
                    }
                } else if candidates.count == 1, let soleMatch = candidates.first {
                    return ResolvedDisplayTarget(
                        sourceDisplayKey: normalizedKey,
                        sourceTopology: sourceTopology,
                        matchedMonitor: soleMatch,
                        confidence: .vendorModelAndDimensions
                    )
                }
            }
        }

        // Pass 4: primary fallback when allowed.
        if allowFallbackToPrimary,
           let primary = activeMonitors.first(where: \.isMain) ?? activeMonitors.first {
            return ResolvedDisplayTarget(
                sourceDisplayKey: normalizedKey,
                sourceTopology: sourceTopology,
                matchedMonitor: primary,
                confidence: .fallbackPrimary
            )
        }

        // Pass 5: unmatched.
        return ResolvedDisplayTarget(
            sourceDisplayKey: normalizedKey,
            sourceTopology: sourceTopology,
            matchedMonitor: nil,
            confidence: .unmatched
        )
    }

    /// Resolves a display reference using a topology lookup array (convenience for `WorkspaceCheckpointRecord` / `SavedSetupRecord`).
    public func resolveDisplay(
        forKey displayKey: String?,
        knownTopologies: [DisplayTopologyRecord],
        in monitors: [MonitorSnapshot],
        allowFallbackToPrimary: Bool
    ) -> ResolvedDisplayTarget {
        let matchedTopology = Self.findTopologyRecord(forKey: displayKey, in: knownTopologies)
        return resolveDisplay(
            forKey: displayKey,
            fingerprint: matchedTopology?.fingerprint,
            expectedBounds: matchedTopology?.bounds.cgRect,
            sourceTopology: matchedTopology,
            in: monitors,
            allowFallbackToPrimary: allowFallbackToPrimary
        )
    }

    /// Computes a pixel-snapped, safe-area-clamped target frame on `targetMonitor`.
    /// Preserves exact geometry when display bounds/safe-area match within 2pt on the same monitor,
    /// and scales proportionally across resolution, Dock/MenuBar, or fallback-primary changes.
    public func resolveWindowFrame(
        originalFrame: CGRect,
        sourceSafeArea: CGRect?,
        targetMonitor: MonitorSnapshot,
        confidence: DisplayMatchConfidence
    ) -> (frame: CGRect, wasClamped: Bool) {
        let targetSafe = Self.effectiveTargetSafeArea(for: targetMonitor)
        guard !targetSafe.isNull && !targetSafe.isEmpty else {
            return (originalFrame, false)
        }

        let safeOriginal = CGRect(
            x: originalFrame.origin.x.isFinite ? originalFrame.origin.x : targetSafe.minX,
            y: originalFrame.origin.y.isFinite ? originalFrame.origin.y : targetSafe.minY,
            width: originalFrame.width.isFinite ? max(120, originalFrame.width) : min(800, targetSafe.width),
            height: originalFrame.height.isFinite ? max(80, originalFrame.height) : min(600, targetSafe.height)
        )

        // Case A: Same physical monitor with virtually identical safe area — preserve exact position & size, only clamp if edge shifted.
        if confidence != .fallbackPrimary,
           let src = sourceSafeArea,
           src.width > 0,
           src.height > 0,
           abs(src.width - targetSafe.width) <= 2.0,
           abs(src.height - targetSafe.height) <= 2.0,
           abs(src.minX - targetSafe.minX) <= 2.0,
           abs(src.minY - targetSafe.minY) <= 2.0 {
            let clamped = LayoutGeometry.clampRect(safeOriginal, within: targetSafe)
            let snapped = LayoutGeometry.pixelSnap(clamped, backingScaleFactor: targetMonitor.backingScaleFactor)
            let finalRect = LayoutGeometry.clampRect(snapped, within: targetSafe)
            let wasClamped = !Self.rectsNearlyEqual(finalRect, safeOriginal, tolerance: 0.5)
            return (finalRect, wasClamped)
        }

        // Case B: Known source safe area with changed resolution/origin or relocated to primary — proportional projection.
        if let src = sourceSafeArea, src.width > 0, src.height > 0 {
            let rx = (safeOriginal.minX - src.minX) / src.width
            let ry = (safeOriginal.minY - src.minY) / src.height
            let rw = safeOriginal.width / src.width
            let rh = safeOriginal.height / src.height

            let projected = CGRect(
                x: targetSafe.minX + rx * targetSafe.width,
                y: targetSafe.minY + ry * targetSafe.height,
                width: rw * targetSafe.width,
                height: rh * targetSafe.height
            )
            let snapped = LayoutGeometry.pixelSnap(projected, backingScaleFactor: targetMonitor.backingScaleFactor)
            let clamped = LayoutGeometry.clampRect(snapped, within: targetSafe)
            let wasClamped = !Self.rectsNearlyEqual(clamped, projected, tolerance: 1.0)
            return (clamped, wasClamped)
        }

        // Case C: Unknown source safe area — clamp directly if intersecting target monitor, else translate into target safe area.
        let clamped = LayoutGeometry.clampRect(safeOriginal, within: targetSafe)
        let snapped = LayoutGeometry.pixelSnap(clamped, backingScaleFactor: targetMonitor.backingScaleFactor)
        let finalRect = LayoutGeometry.clampRect(snapped, within: targetSafe)
        let wasClamped = !Self.rectsNearlyEqual(finalRect, safeOriginal, tolerance: 0.5)
        return (finalRect, wasClamped)
    }

    /// Matches a historical `WindowIdentityRecord` to an unclaimed live `TrackedWindow`.
    /// Prefers exact `WindowID`, falling back to `WindowFingerprint.matchScore(against:) >= 0.75`.
    public func matchLiveWindow(
        for record: WindowIdentityRecord,
        among liveWindows: [TrackedWindow],
        alreadyMatched: Set<WindowID>
    ) -> TrackedWindow? {
        let normalizedRecordBundle = record.bundleIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        if let exact = liveWindows.first(where: { candidate in
            guard !alreadyMatched.contains(candidate.windowID),
                  candidate.windowID == record.windowID else {
                return false
            }
            if !normalizedRecordBundle.isEmpty,
               let candidateBundle = candidate.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
               !candidateBundle.isEmpty {
                return candidateBundle.caseInsensitiveCompare(normalizedRecordBundle) == .orderedSame
            }
            return true
        }) {
            return exact
        }

        let targetFingerprint = WindowFingerprint(
            bundleIdentifier: normalizedRecordBundle.isEmpty ? nil : normalizedRecordBundle,
            processName: record.appName,
            role: record.role ?? "AXWindow",
            subrole: record.subrole ?? "AXStandardWindow",
            axIdentifier: nil,
            normalizedTitle: WindowFingerprint.normalizeTitle(record.title),
            approximateSize: record.lastKnownFrame?.cgRect.size
        )

        var bestMatch: TrackedWindow?
        var bestScore: Double = 0

        for candidate in liveWindows where !alreadyMatched.contains(candidate.windowID) {
            if !normalizedRecordBundle.isEmpty {
                guard let candidateBundle = candidate.bundleIdentifier,
                      candidateBundle.trimmingCharacters(in: .whitespacesAndNewlines)
                        .caseInsensitiveCompare(normalizedRecordBundle) == .orderedSame else {
                    continue
                }
            }
            let normalizedCandidateBundle = (candidate.fingerprint.bundleIdentifier ?? candidate.bundleIdentifier)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            let candidateFP = WindowFingerprint(
                bundleIdentifier: (normalizedCandidateBundle?.isEmpty == false) ? normalizedCandidateBundle : nil,
                processName: candidate.fingerprint.processName ?? candidate.appName,
                role: candidate.fingerprint.role ?? "AXWindow",
                subrole: candidate.fingerprint.subrole ?? "AXStandardWindow",
                axIdentifier: candidate.fingerprint.axIdentifier,
                normalizedTitle: candidate.fingerprint.normalizedTitle ?? WindowFingerprint.normalizeTitle(candidate.title),
                approximateSize: candidate.fingerprint.approximateSize ?? candidate.frame.size
            )
            let score = targetFingerprint.matchScore(against: candidateFP)
            if score >= 0.75 && score > bestScore {
                bestScore = score
                bestMatch = candidate
            }
        }

        return bestMatch
    }

    /// Matches a saved workspace window descriptor against unclaimed live windows 1-to-1 using `WindowFingerprint`,
    /// breaking ties using frame center proximity. Used by `WorkspaceRestoreEngine`.
    public func matchSavedWindow(
        bundleIdentifier: String,
        appName: String?,
        titlePattern: String?,
        expectedFrame: CGRect?,
        among liveWindows: [TrackedWindow],
        alreadyMatched: Set<WindowID>,
        minimumScore: Double = 0.40
    ) -> TrackedWindow? {
        let normalizedBundle = bundleIdentifier
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        guard !normalizedBundle.isEmpty else { return nil }

        let targetFingerprint = WindowFingerprint(
            bundleIdentifier: normalizedBundle,
            processName: appName,
            role: "AXWindow",
            subrole: "AXStandardWindow",
            axIdentifier: nil,
            normalizedTitle: WindowFingerprint.normalizeTitle(titlePattern),
            approximateSize: expectedFrame?.size
        )

        var bestCandidate: TrackedWindow?
        var bestScore: Double = 0
        var bestDistance: CGFloat = .greatestFiniteMagnitude

        for candidate in liveWindows where !alreadyMatched.contains(candidate.windowID) {
            guard let candidateBundle = candidate.bundleIdentifier,
                  candidateBundle.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(normalizedBundle) == .orderedSame else {
                continue
            }
            let candidateFP = WindowFingerprint(
                bundleIdentifier: candidateBundle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
                processName: candidate.fingerprint.processName ?? candidate.appName,
                role: candidate.fingerprint.role ?? "AXWindow",
                subrole: candidate.fingerprint.subrole ?? "AXStandardWindow",
                axIdentifier: candidate.fingerprint.axIdentifier,
                normalizedTitle: candidate.fingerprint.normalizedTitle ?? WindowFingerprint.normalizeTitle(candidate.title),
                approximateSize: candidate.fingerprint.approximateSize ?? candidate.frame.size
            )
            let score = targetFingerprint.matchScore(against: candidateFP)
            guard score >= minimumScore else { continue }

            let distance: CGFloat
            if let expectedFrame {
                let dx = candidate.frame.midX - expectedFrame.midX
                let dy = candidate.frame.midY - expectedFrame.midY
                distance = hypot(dx, dy)
            } else {
                distance = 0
            }

            if score > bestScore + 0.001 || (abs(score - bestScore) <= 0.001 && distance < bestDistance) {
                bestScore = score
                bestDistance = distance
                bestCandidate = candidate
            }
        }

        return bestCandidate
    }

    public static func findTopologyRecord(
        forKey displayKey: String?,
        in topologies: [DisplayTopologyRecord]
    ) -> DisplayTopologyRecord? {
        guard let key = cleanOptional(displayKey) else { return nil }
        return topologies.first(where: { $0.fingerprint.stableKey == key })
            ?? topologies.first(where: { $0.fingerprint.displayUUID == key })
    }

    public static func makeTopologyRecords(from monitors: [MonitorSnapshot]) -> [DisplayTopologyRecord] {
        monitors.map { monitor in
            DisplayTopologyRecord(
                fingerprint: monitor.fingerprint,
                bounds: PersistedRect(monitor.frame),
                safeArea: PersistedRect(effectiveTargetSafeArea(for: monitor)),
                isPrimary: monitor.isMain,
                nickname: monitor.nickname
            )
        }
    }

    public static func effectiveTargetSafeArea(for monitor: MonitorSnapshot) -> CGRect {
        if !monitor.safeAreaFrame.isNull && !monitor.safeAreaFrame.isEmpty {
            return monitor.safeAreaFrame
        }
        if !monitor.visibleFrame.isNull && !monitor.visibleFrame.isEmpty {
            return monitor.visibleFrame
        }
        return monitor.frame
    }

    private static func cleanOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func rectsNearlyEqual(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= tolerance
            && abs(lhs.origin.y - rhs.origin.y) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }
}
