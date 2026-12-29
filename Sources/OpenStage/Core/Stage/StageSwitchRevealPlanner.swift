import CoreGraphics
import Foundation

public enum StageFrameWriteMode: Sendable, Equatable {
    case skip
    case positionOnly
    case fullFrame
}

public enum StageSwitchRevealPlanner {
    public static func frameWriteMode(
        liveFrame: CGRect?,
        targetFrame: CGRect,
        positionTolerance: CGFloat = 2.0,
        sizeTolerance: CGFloat = 1.0
    ) -> StageFrameWriteMode {
        guard let liveFrame,
              !liveFrame.isNull,
              liveFrame.width > 0,
              liveFrame.height > 0 else {
            return .fullFrame
        }
        let sizeMatches = abs(liveFrame.width - targetFrame.width) <= sizeTolerance
            && abs(liveFrame.height - targetFrame.height) <= sizeTolerance
        let originMatches = abs(liveFrame.origin.x - targetFrame.origin.x) <= positionTolerance
            && abs(liveFrame.origin.y - targetFrame.origin.y) <= positionTolerance
        if sizeMatches && originMatches {
            return .skip
        }
        if sizeMatches {
            return .positionOnly
        }
        return .fullFrame
    }

    public static func shouldRunAXReadinessEnumeration(
        isCompositorFrozen: Bool,
        usesLiveWindowServerReadiness: Bool
    ) -> Bool {
        !(isCompositorFrozen && usesLiveWindowServerReadiness)
    }

    public static func maxReadinessPollAttempts(
        isCompositorFrozen: Bool,
        usesLiveWindowServerReadiness: Bool
    ) -> Int {
        if isCompositorFrozen {
            return usesLiveWindowServerReadiness ? 2 : 4
        }
        return 6
    }

    public static func shouldDeferReopenToBackground(
        usesLiveAXClient: Bool,
        hasOnScreenOverride: Bool,
        hasReopenOverride: Bool,
        overrideFlag: Bool?
    ) -> Bool {
        if let overrideFlag {
            return overrideFlag
        }
        return usesLiveAXClient && !hasOnScreenOverride && !hasReopenOverride
    }
}
