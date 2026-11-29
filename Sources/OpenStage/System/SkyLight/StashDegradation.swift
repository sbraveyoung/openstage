import OpenStagePersistence
import Foundation

public enum StashDegradationReason: String, Codable, Sendable, Equatable {
    case skyLightUnavailable
    case connectionUnavailable
    case privateSpaceCreateFailed
    case spaceMoveFailed
    case alphaSetFailed
    case parkOffscreenUnavailable
}

public struct StashPlan: Sendable, Equatable {
    public let method: StashMethod
    public let reason: StashDegradationReason?
    public let fallbackChain: [StashMethod]

    public init(
        method: StashMethod,
        reason: StashDegradationReason? = nil,
        fallbackChain: [StashMethod] = [.privateSpace, .alphaOffscreenHide, .miniaturizeHide]
    ) {
        self.method = method
        self.reason = reason
        self.fallbackChain = fallbackChain
    }
}

/// Evaluates the `.privateSpace` → `.alphaOffscreenHide` → `.miniaturizeHide` degradation hierarchy
/// from probed `SkyLightCapabilities` and runtime execution failures.
public enum StashDegradationPolicy {
    public static let hierarchy: [StashMethod] = [
        .privateSpace,
        .alphaOffscreenHide,
        .miniaturizeHide
    ]

    public static func plan(
        for capabilities: SkyLightCapabilities,
        preferred: StashMethod = .privateSpace
    ) -> StashPlan {
        guard capabilities.frameworkLoaded else {
            return StashPlan(
                method: .miniaturizeHide,
                reason: .skyLightUnavailable,
                fallbackChain: [.miniaturizeHide]
            )
        }
        guard capabilities.connection else {
            return StashPlan(
                method: .miniaturizeHide,
                reason: .connectionUnavailable,
                fallbackChain: [.miniaturizeHide]
            )
        }

        let orderedCandidates = fallbackOrder(startingFrom: preferred)
        for candidate in orderedCandidates {
            if isSupported(candidate, by: capabilities) {
                let reason: StashDegradationReason? = (candidate == preferred) ? nil : degradationReason(for: capabilities)
                let remaining = orderedCandidates.drop(while: { $0 != candidate }).filter {
                    isSupported($0, by: capabilities)
                }
                return StashPlan(
                    method: candidate,
                    reason: reason,
                    fallbackChain: remaining.isEmpty ? [.miniaturizeHide] : Array(remaining)
                )
            }
        }

        return StashPlan(
            method: .miniaturizeHide,
            reason: degradationReason(for: capabilities),
            fallbackChain: [.miniaturizeHide]
        )
    }

    public static func nextFallback(
        after failedMethod: StashMethod,
        capabilities: SkyLightCapabilities,
        reason: StashDegradationReason
    ) -> StashPlan? {
        guard let currentIndex = hierarchy.firstIndex(of: failedMethod) else {
            return nil
        }
        let remaining = hierarchy.suffix(from: hierarchy.index(after: currentIndex))
        for candidate in remaining where isSupported(candidate, by: capabilities) {
            let chain = remaining.drop(while: { $0 != candidate }).filter { isSupported($0, by: capabilities) }
            return StashPlan(
                method: candidate,
                reason: reason,
                fallbackChain: chain.isEmpty ? [.miniaturizeHide] : Array(chain)
            )
        }
        return nil
    }

    public static func fallbackOrder(startingFrom method: StashMethod) -> [StashMethod] {
        guard let idx = hierarchy.firstIndex(of: method) else {
            return hierarchy
        }
        return Array(hierarchy.suffix(from: idx))
    }

    private static func isSupported(_ method: StashMethod, by capabilities: SkyLightCapabilities) -> Bool {
        switch method {
        case .privateSpace:
            return capabilities.hasPrivateSpaceStash
        case .alphaOffscreenHide:
            return capabilities.hasAlphaHide
        case .miniaturizeHide:
            return true
        }
    }

    private static func degradationReason(for capabilities: SkyLightCapabilities) -> StashDegradationReason {
        if !capabilities.frameworkLoaded {
            return .skyLightUnavailable
        }
        if !capabilities.connection {
            return .connectionUnavailable
        }
        if !capabilities.privateSpaceLifecycle || !capabilities.windowSpaces {
            return .privateSpaceCreateFailed
        }
        return .alphaSetFailed
    }
}
