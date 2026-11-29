import Foundation

/// Functional category grouping for all 38 supported trackpad multitouch gestures.
public enum TrackpadGestureCategory: String, Codable, Sendable, CaseIterable, Hashable {
    case twoFinger
    case threeFinger
    case fourFinger
    case fiveFinger
    case tipTap
    case rotation
    case edgeSwipe
}

/// Complete enumeration of all 38 trackpad gestures recognized by `RawTrackpadGestureMonitor`.
public enum TrackpadGesture: String, Codable, Sendable, CaseIterable, Hashable {
    // MARK: - Two-Finger (6)
    case twoFingerSwipeLeft
    case twoFingerSwipeRight
    case twoFingerSwipeUp
    case twoFingerSwipeDown
    case twoFingerTap
    case twoFingerClick

    // MARK: - Three-Finger (8)
    case threeFingerSwipeLeft
    case threeFingerSwipeRight
    case threeFingerSwipeUp
    case threeFingerSwipeDown
    case threeFingerTap
    case threeFingerClick
    case threeFingerPinchIn
    case threeFingerPinchOut

    // MARK: - Four-Finger (8)
    case fourFingerSwipeLeft
    case fourFingerSwipeRight
    case fourFingerSwipeUp
    case fourFingerSwipeDown
    case fourFingerTap
    case fourFingerClick
    case fourFingerPinchIn
    case fourFingerPinchOut

    // MARK: - Five-Finger (4)
    case fiveFingerTap
    case fiveFingerClick
    case fiveFingerPinchIn
    case fiveFingerPinchOut

    // MARK: - TipTap (6)
    case tipTapLeft
    case tipTapRight
    case tipTapMiddle
    case tipTapTwoFingerLeft
    case tipTapTwoFingerRight
    case tipTapThreeFingerMiddle

    // MARK: - Rotation (2)
    case rotateLeft
    case rotateRight

    // MARK: - Edge Swipes (4)
    case edgeSwipeLeft
    case edgeSwipeRight
    case edgeSwipeTop
    case edgeSwipeBottom

    public var category: TrackpadGestureCategory {
        switch self {
        case .twoFingerSwipeLeft, .twoFingerSwipeRight, .twoFingerSwipeUp,
             .twoFingerSwipeDown, .twoFingerTap, .twoFingerClick:
            return .twoFinger
        case .threeFingerSwipeLeft, .threeFingerSwipeRight, .threeFingerSwipeUp,
             .threeFingerSwipeDown, .threeFingerTap, .threeFingerClick,
             .threeFingerPinchIn, .threeFingerPinchOut:
            return .threeFinger
        case .fourFingerSwipeLeft, .fourFingerSwipeRight, .fourFingerSwipeUp,
             .fourFingerSwipeDown, .fourFingerTap, .fourFingerClick,
             .fourFingerPinchIn, .fourFingerPinchOut:
            return .fourFinger
        case .fiveFingerTap, .fiveFingerClick, .fiveFingerPinchIn, .fiveFingerPinchOut:
            return .fiveFinger
        case .tipTapLeft, .tipTapRight, .tipTapMiddle,
             .tipTapTwoFingerLeft, .tipTapTwoFingerRight, .tipTapThreeFingerMiddle:
            return .tipTap
        case .rotateLeft, .rotateRight:
            return .rotation
        case .edgeSwipeLeft, .edgeSwipeRight, .edgeSwipeTop, .edgeSwipeBottom:
            return .edgeSwipe
        }
    }

    /// Number of contacts simultaneously involved when the gesture triggers.
    public var requiredFingerCount: Int {
        switch self {
        case .edgeSwipeLeft, .edgeSwipeRight, .edgeSwipeTop, .edgeSwipeBottom:
            return 1
        case .twoFingerSwipeLeft, .twoFingerSwipeRight, .twoFingerSwipeUp,
             .twoFingerSwipeDown, .twoFingerTap, .twoFingerClick,
             .tipTapLeft, .tipTapRight, .rotateLeft, .rotateRight:
            return 2
        case .threeFingerSwipeLeft, .threeFingerSwipeRight, .threeFingerSwipeUp,
             .threeFingerSwipeDown, .threeFingerTap, .threeFingerClick,
             .threeFingerPinchIn, .threeFingerPinchOut,
             .tipTapMiddle, .tipTapTwoFingerLeft, .tipTapTwoFingerRight:
            return 3
        case .fourFingerSwipeLeft, .fourFingerSwipeRight, .fourFingerSwipeUp,
             .fourFingerSwipeDown, .fourFingerTap, .fourFingerClick,
             .fourFingerPinchIn, .fourFingerPinchOut,
             .tipTapThreeFingerMiddle:
            return 4
        case .fiveFingerTap, .fiveFingerClick, .fiveFingerPinchIn, .fiveFingerPinchOut:
            return 5
        }
    }

    public var displayTitle: String {
        switch self {
        case .twoFingerSwipeLeft: return "2-Finger Swipe Left"
        case .twoFingerSwipeRight: return "2-Finger Swipe Right"
        case .twoFingerSwipeUp: return "2-Finger Swipe Up"
        case .twoFingerSwipeDown: return "2-Finger Swipe Down"
        case .twoFingerTap: return "2-Finger Tap"
        case .twoFingerClick: return "2-Finger Click"
        case .threeFingerSwipeLeft: return "3-Finger Swipe Left"
        case .threeFingerSwipeRight: return "3-Finger Swipe Right"
        case .threeFingerSwipeUp: return "3-Finger Swipe Up"
        case .threeFingerSwipeDown: return "3-Finger Swipe Down"
        case .threeFingerTap: return "3-Finger Tap"
        case .threeFingerClick: return "3-Finger Click"
        case .threeFingerPinchIn: return "3-Finger Pinch In"
        case .threeFingerPinchOut: return "3-Finger Pinch Out"
        case .fourFingerSwipeLeft: return "4-Finger Swipe Left"
        case .fourFingerSwipeRight: return "4-Finger Swipe Right"
        case .fourFingerSwipeUp: return "4-Finger Swipe Up"
        case .fourFingerSwipeDown: return "4-Finger Swipe Down"
        case .fourFingerTap: return "4-Finger Tap"
        case .fourFingerClick: return "4-Finger Click"
        case .fourFingerPinchIn: return "4-Finger Pinch In"
        case .fourFingerPinchOut: return "4-Finger Pinch Out"
        case .fiveFingerTap: return "5-Finger Tap"
        case .fiveFingerClick: return "5-Finger Click"
        case .fiveFingerPinchIn: return "5-Finger Pinch In"
        case .fiveFingerPinchOut: return "5-Finger Pinch Out"
        case .tipTapLeft: return "TipTap Left (1 Base + Left)"
        case .tipTapRight: return "TipTap Right (1 Base + Right)"
        case .tipTapMiddle: return "TipTap Middle (2 Base + Middle)"
        case .tipTapTwoFingerLeft: return "TipTap 2-Finger Left (2 Base + Left)"
        case .tipTapTwoFingerRight: return "TipTap 2-Finger Right (2 Base + Right)"
        case .tipTapThreeFingerMiddle: return "TipTap 3-Finger Middle (3 Base + Middle)"
        case .rotateLeft: return "Rotate Left"
        case .rotateRight: return "Rotate Right"
        case .edgeSwipeLeft: return "Edge Swipe from Left"
        case .edgeSwipeRight: return "Edge Swipe from Right"
        case .edgeSwipeTop: return "Edge Swipe from Top"
        case .edgeSwipeBottom: return "Edge Swipe from Bottom"
        }
    }
}
