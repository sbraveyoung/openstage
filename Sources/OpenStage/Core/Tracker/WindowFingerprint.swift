import OpenStageSystem
import CoreGraphics
import Foundation

/// Stable identity attributes for matching a window across title edits, restarts, and workspace restores.
public struct WindowFingerprint: Codable, Hashable, Sendable {
    public let bundleIdentifier: String?
    public let processName: String?
    public let role: String?
    public let subrole: String?
    public let axIdentifier: String?
    public let normalizedTitle: String?
    public let approximateSize: CGSize?

    public init(
        bundleIdentifier: String?,
        processName: String?,
        role: String?,
        subrole: String?,
        axIdentifier: String?,
        normalizedTitle: String?,
        approximateSize: CGSize?
    ) {
        self.bundleIdentifier = Self.cleanOptional(bundleIdentifier)
        self.processName = Self.cleanOptional(processName)
        self.role = Self.cleanOptional(role)
        self.subrole = Self.cleanOptional(subrole)
        self.axIdentifier = Self.cleanOptional(axIdentifier)
        self.normalizedTitle = Self.cleanOptional(normalizedTitle)
        self.approximateSize = approximateSize.map {
            CGSize(width: ($0.width / 8.0).rounded() * 8.0, height: ($0.height / 8.0).rounded() * 8.0)
        }
    }

    public init(snapshot: AXWindowSnapshot, bundleIdentifier: String?, processName: String?) {
        self.init(
            bundleIdentifier: bundleIdentifier,
            processName: processName,
            role: snapshot.role,
            subrole: snapshot.subrole,
            axIdentifier: snapshot.identifier,
            normalizedTitle: Self.normalizeTitle(snapshot.title),
            approximateSize: snapshot.frame.size
        )
    }

    public static func normalizeTitle(_ title: String?) -> String? {
        guard let title else { return nil }
        let collapsed = title
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    public static func baseTitle(_ title: String?) -> String? {
        guard var normalized = normalizeTitle(title) else { return nil }
        for suffix in [" — Edited", " - Edited", " — Edited *", " *"] {
            if normalized.hasSuffix(suffix) {
                normalized = String(normalized.dropLast(suffix.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return normalized.isEmpty ? nil : normalized
    }

    /// Computes similarity in `[0.0, 1.0]` against another `WindowFingerprint`.
    public func matchScore(against candidate: WindowFingerprint) -> Double {
        if let lhsBundle = bundleIdentifier, let rhsBundle = candidate.bundleIdentifier {
            guard lhsBundle == rhsBundle else { return 0.0 }
        } else if let lhsProc = processName, let rhsProc = candidate.processName {
            guard lhsProc == rhsProc else { return 0.0 }
        } else if bundleIdentifier != nil || candidate.bundleIdentifier != nil || processName != nil || candidate.processName != nil {
            return 0.0
        }

        if let lhsRole = role, let rhsRole = candidate.role, lhsRole != rhsRole {
            return 0.0
        }
        if let lhsSubrole = subrole, let rhsSubrole = candidate.subrole, lhsSubrole != rhsSubrole {
            return 0.0
        }

        if let lhsID = axIdentifier, let rhsID = candidate.axIdentifier {
            if lhsID == rhsID {
                return 1.0
            }
        }

        if let lhsTitle = normalizedTitle, let rhsTitle = candidate.normalizedTitle {
            if lhsTitle == rhsTitle {
                return isApproximateSizeMatch(candidate.approximateSize) ? 0.90 : 0.85
            }
            if let lhsBase = Self.baseTitle(lhsTitle),
               let rhsBase = Self.baseTitle(rhsTitle),
               lhsBase == rhsBase {
                return isApproximateSizeMatch(candidate.approximateSize) ? 0.80 : 0.75
            }
        }

        if isApproximateSizeMatch(candidate.approximateSize) {
            return 0.60
        }

        return 0.40
    }

    private func isApproximateSizeMatch(_ other: CGSize?) -> Bool {
        guard let lhs = approximateSize, let rhs = other else { return false }
        return abs(lhs.width - rhs.width) <= 32 && abs(lhs.height - rhs.height) <= 32
    }

    private static func cleanOptional(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
