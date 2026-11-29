import CoreGraphics
import Foundation
import os

/// Tunable thresholds for all 38 trackpad gestures and TipTap anti-misfire state machine.
public struct TrackpadRecognitionThresholds: Codable, Equatable, Sendable {
    // Palm rejection
    public var palmMaxSize: Float
    public var palmMaxMajorAxis: Float
    public var cornerPalmZone: CGFloat
    public var cornerPalmMinSize: Float

    // Edge swipe
    public var edgeMargin: CGFloat
    public var edgeMinTravel: CGFloat
    public var edgeMaxDuration: TimeInterval

    // Multi-finger tap
    public var multiFingerLandWindow: TimeInterval
    public var tapMaxDuration: TimeInterval
    public var tapMaxTravel: CGFloat

    // Multi-finger swipe
    public var swipeMinDistance: CGFloat
    public var swipeDominanceRatio: CGFloat
    public var swipeMinActiveDuration: TimeInterval

    // Pinch & Rotation
    public var pinchThreshold: CGFloat
    public var rotationThreshold: CGFloat
    public var rotationMaxCentroidDrift: CGFloat

    // TipTap anti-misfire guards
    public var tipTapMinBaseDwell: TimeInterval
    public var tipTapMaxBaseDrift: CGFloat
    public var tipTapMinDuration: TimeInterval
    public var tipTapMaxDuration: TimeInterval
    public var tipTapMaxTapTravel: CGFloat
    public var tipTapMinHorizontalSeparation: CGFloat

    // Post-emit lockout
    public var gestureCooldown: TimeInterval

    public init(
        palmMaxSize: Float = 2.8,
        palmMaxMajorAxis: Float = 28.0,
        cornerPalmZone: CGFloat = 0.12,
        cornerPalmMinSize: Float = 1.4,
        edgeMargin: CGFloat = 0.06,
        edgeMinTravel: CGFloat = 0.18,
        edgeMaxDuration: TimeInterval = 0.45,
        multiFingerLandWindow: TimeInterval = 0.14,
        tapMaxDuration: TimeInterval = 0.34,
        tapMaxTravel: CGFloat = 0.065,
        swipeMinDistance: CGFloat = 0.14,
        swipeDominanceRatio: CGFloat = 1.6,
        swipeMinActiveDuration: TimeInterval = 0.03,
        pinchThreshold: CGFloat = 0.08,
        rotationThreshold: CGFloat = 0.35,
        rotationMaxCentroidDrift: CGFloat = 0.12,
        tipTapMinBaseDwell: TimeInterval = 0.09,
        tipTapMaxBaseDrift: CGFloat = 0.035,
        tipTapMinDuration: TimeInterval = 0.02,
        tipTapMaxDuration: TimeInterval = 0.28,
        tipTapMaxTapTravel: CGFloat = 0.04,
        tipTapMinHorizontalSeparation: CGFloat = 0.06,
        gestureCooldown: TimeInterval = 0.25
    ) {
        self.palmMaxSize = palmMaxSize
        self.palmMaxMajorAxis = palmMaxMajorAxis
        self.cornerPalmZone = cornerPalmZone
        self.cornerPalmMinSize = cornerPalmMinSize
        self.edgeMargin = edgeMargin
        self.edgeMinTravel = edgeMinTravel
        self.edgeMaxDuration = edgeMaxDuration
        self.multiFingerLandWindow = multiFingerLandWindow
        self.tapMaxDuration = tapMaxDuration
        self.tapMaxTravel = tapMaxTravel
        self.swipeMinDistance = swipeMinDistance
        self.swipeDominanceRatio = swipeDominanceRatio
        self.swipeMinActiveDuration = swipeMinActiveDuration
        self.pinchThreshold = pinchThreshold
        self.rotationThreshold = rotationThreshold
        self.rotationMaxCentroidDrift = rotationMaxCentroidDrift
        self.tipTapMinBaseDwell = tipTapMinBaseDwell
        self.tipTapMaxBaseDrift = tipTapMaxBaseDrift
        self.tipTapMinDuration = tipTapMinDuration
        self.tipTapMaxDuration = tipTapMaxDuration
        self.tipTapMaxTapTravel = tipTapMaxTapTravel
        self.tipTapMinHorizontalSeparation = tipTapMinHorizontalSeparation
        self.gestureCooldown = gestureCooldown
    }
}

/// Deterministic recognizer for all 38 `TrackpadGesture` cases including TipTap anti-misfire guards
/// and palm rejection. Consumes `MultitouchFrame` streams from `MultitouchFrameProviding` or direct test injection.
public final class RawTrackpadGestureMonitor: @unchecked Sendable {
    private struct TrackedFinger {
        let id: Int32
        let firstSeenTimestamp: TimeInterval
        var lastSeenTimestamp: TimeInterval
        let startPosition: CGPoint
        var currentPosition: CGPoint
        var maxTravel: CGFloat
    }

    private struct CohortBaseline {
        let fingerCount: Int
        let startTimestamp: TimeInterval
        let startCentroid: CGPoint
        let startRadius: CGFloat
        let startTwoFingerAngle: CGFloat?
        var previousTwoFingerAngle: CGFloat?
        var accumulatedRotation: CGFloat
        var peakFingerCount: Int
        var allLandedWithinWindow: Bool
    }

    private struct TipTapSession {
        var baseFingerIDs: [Int32]
        var baseAnchors: [Int32: CGPoint]
        var tapperID: Int32
        var tapperStartPosition: CGPoint
        var tapperCurrentPosition: CGPoint
        var tapperMaxTravel: CGFloat
        var tapperStartTimestamp: TimeInterval
        var disarmed: Bool
    }

    private struct State {
        var thresholds: TrackpadRecognitionThresholds
        var bindings: [TrackpadGesture: ShortcutAction] = [:]
        var isRunning: Bool = false
        var activeFingers: [Int32: TrackedFinger] = [:]
        // Tracks every finger seen in the current touch episode until full lift-off
        // so staggered 120Hz finger lifts (4 -> 3 -> 1 -> 0) still resolve as a 4-finger tap.
        var episodeFingers: [Int32: TrackedFinger] = [:]
        var cohort: CohortBaseline?
        var tipTap: TipTapSession?
        var cooldownUntilTimestamp: TimeInterval = -.infinity
        var awaitingAllLiftAfterEmit: Bool = false
        var previousForceClick: Bool = false
        var clickEmittedInCohort: Bool = false
        var lastFrameTimestamp: TimeInterval? = nil
        var gestureObserver: (@Sendable (TrackpadGesture) -> Void)?
    }

    private let frameProvider: any MultitouchFrameProviding
    private let actionDispatcher: any ActionDispatching
    private let lock: OSAllocatedUnfairLock<State>

    public init(
        frameProvider: any MultitouchFrameProviding,
        actionDispatcher: any ActionDispatching,
        thresholds: TrackpadRecognitionThresholds = TrackpadRecognitionThresholds(),
        bindings: [TrackpadGestureBinding] = ShortcutPreset.defaultGestureBindings()
    ) {
        self.frameProvider = frameProvider
        self.actionDispatcher = actionDispatcher
        var initialState = State(thresholds: thresholds)
        for binding in bindings where binding.isEnabled {
            initialState.bindings[binding.gesture] = binding.action
        }
        self.lock = OSAllocatedUnfairLock(initialState: initialState)
    }

    deinit {
        stop()
    }

    public var isRunning: Bool {
        lock.withLock { $0.isRunning }
    }

    public func setGestureObserver(_ observer: (@Sendable (TrackpadGesture) -> Void)?) {
        lock.withLock { $0.gestureObserver = observer }
    }

    public func applyBindings(_ bindings: [TrackpadGestureBinding]) {
        lock.withLock { state in
            state.bindings.removeAll()
            for binding in bindings where binding.isEnabled {
                state.bindings[binding.gesture] = binding.action
            }
        }
    }

    public func start() throws {
        let alreadyRunning = lock.withLock { $0.isRunning }
        guard !alreadyRunning else { return }

        _ = try frameProvider.startMonitoring { [weak self] frame in
            _ = self?.processFrame(frame)
        }
        lock.withLock { $0.isRunning = true }
    }

    public func stop() {
        let wasRunning = lock.withLock { state -> Bool in
            let prev = state.isRunning
            state.isRunning = false
            state.activeFingers.removeAll()
            state.episodeFingers.removeAll()
            state.cohort = nil
            state.tipTap = nil
            return prev
        }
        if wasRunning {
            frameProvider.stopMonitoring()
        }
    }

    /// Injects a physical/force click event using the currently active finger cohort.
    @discardableResult
    public func notifyPhysicalClick(timestamp: TimeInterval) -> TrackpadGesture? {
        let outcome = lock.withLock { state -> (gesture: TrackpadGesture?, action: ShortcutAction?, observer: (@Sendable (TrackpadGesture) -> Void)?) in
            // Never synthesize an empty-contact frame while awaiting lift-off or with no active fingers;
            // doing so would prematurely clear `awaitingAllLiftAfterEmit` while fingers remain down.
            guard !state.awaitingAllLiftAfterEmit, !state.activeFingers.isEmpty else {
                state.previousForceClick = true
                return (nil, nil, nil)
            }

            let frameContacts = state.activeFingers.values.map {
                MultitouchContact(id: $0.id, phase: .touching, normalizedPosition: $0.currentPosition)
            }
            return Self.processFrameLocked(
                MultitouchFrame(timestamp: timestamp, contacts: frameContacts, isForceClick: true),
                state: &state
            )
        }

        if let gesture = outcome.gesture {
            outcome.observer?(gesture)
            if let action = outcome.action {
                actionDispatcher.dispatch(action)
            }
        }
        return outcome.gesture
    }

    /// Clears any in-flight touch episode or stuck post-emit lock (e.g. after system sleep/wake or screen unlock).
    public func resetTransientState() {
        lock.withLock { state in
            Self.resetTrackingState(&state)
            state.awaitingAllLiftAfterEmit = false
            state.cooldownUntilTimestamp = -.infinity
            state.previousForceClick = false
            state.lastFrameTimestamp = nil
        }
    }

    /// Processes one multitouch frame deterministically, returning any recognized `TrackpadGesture`.
    @discardableResult
    public func processFrame(_ frame: MultitouchFrame) -> TrackpadGesture? {
        let outcome = lock.withLock { state in
            Self.processFrameLocked(frame, state: &state)
        }

        if let gesture = outcome.gesture {
            outcome.observer?(gesture)
            if let action = outcome.action {
                actionDispatcher.dispatch(action)
            }
        }
        return outcome.gesture
    }

    private static func processFrameLocked(
        _ frame: MultitouchFrame,
        state: inout State
    ) -> (gesture: TrackpadGesture?, action: ShortcutAction?, observer: (@Sendable (TrackpadGesture) -> Void)?) {
            let t = frame.timestamp
            let thresholds = state.thresholds

            // Recover automatically if system sleep/wake or dropped lift-off frames stalled `awaitingAllLiftAfterEmit`
            // or caused monotonic timestamp discontinuities.
            if let prevT = state.lastFrameTimestamp {
                if (t + 0.1) < prevT {
                    Self.resetTrackingState(&state)
                    state.awaitingAllLiftAfterEmit = false
                    state.cooldownUntilTimestamp = -.infinity
                    state.previousForceClick = false
                } else if state.awaitingAllLiftAfterEmit && (t - prevT) > 1.25 {
                    Self.resetTrackingState(&state)
                    state.awaitingAllLiftAfterEmit = false
                }
            }
            state.lastFrameTimestamp = t

            // 1. Palm rejection filter
            let nonPalmContacts = frame.contacts.filter { contact in
                !Self.isPalmContact(contact, thresholds: thresholds)
            }
            let surfaceContacts = nonPalmContacts.filter { $0.phase.isTouchingSurface }
            let releaseContacts = nonPalmContacts.filter { $0.phase.isRelease }
            let surfaceIDs = Set(surfaceContacts.map(\.id))

            // 2. If awaiting full lift-off after a gesture emission, stay locked until all fingers lift
            if state.awaitingAllLiftAfterEmit {
                if surfaceContacts.isEmpty {
                    Self.resetTrackingState(&state)
                    state.awaitingAllLiftAfterEmit = false
                }
                state.previousForceClick = frame.isForceClick
                return (nil, nil, nil)
            }

            // 3. Enforce cooldown when starting fresh
            if state.activeFingers.isEmpty && t < state.cooldownUntilTimestamp {
                state.previousForceClick = frame.isForceClick
                return (nil, nil, nil)
            }

            // 4. Evaluate active TipTap session BEFORE pruning lifted fingers
            if var tipTap = state.tipTap {
                if let recognizedTipTap = Self.evaluateActiveTipTap(
                    session: &tipTap,
                    surfaceContacts: surfaceContacts,
                    releaseContacts: releaseContacts,
                    timestamp: t,
                    thresholds: thresholds
                ) {
                    Self.completeEmission(&state, gesture: recognizedTipTap, timestamp: t, awaitLift: true)
                    state.previousForceClick = frame.isForceClick
                    return (recognizedTipTap, state.bindings[recognizedTipTap], state.gestureObserver)
                }

                // Clear TipTap session if tapper lifted (even if rejected) or all base fingers lifted
                let tapperExplicitlyReleased = releaseContacts.contains { $0.id == tipTap.tapperID }
                let tapperMissing = !surfaceIDs.contains(tipTap.tapperID)
                let baseStillTouching = tipTap.baseFingerIDs.allSatisfy { surfaceIDs.contains($0) }

                if tapperExplicitlyReleased || tapperMissing || !baseStillTouching {
                    state.tipTap = nil
                    let earliestBaseStart = tipTap.baseFingerIDs
                        .compactMap { state.episodeFingers[$0]?.firstSeenTimestamp ?? state.activeFingers[$0]?.firstSeenTimestamp }
                        .min() ?? tipTap.tapperStartTimestamp
                    let landedTooLateForChord = (tipTap.tapperStartTimestamp - earliestBaseStart) > thresholds.multiFingerLandWindow
                    let hasTipTapBinding = state.bindings.keys.contains { $0.category == .tipTap }

                    if !baseStillTouching && surfaceContacts.isEmpty {
                        // All fingers lifted on the same frame: if they landed tightly together as a
                        // natural multi-finger chord (e.g. 4-finger tap), fall through to Step 6
                        // `evaluateLiftTap` instead of discarding the episode.
                        if landedTooLateForChord {
                            Self.resetTrackingState(&state)
                            state.previousForceClick = frame.isForceClick
                            return (nil, nil, nil)
                        }
                    } else if tipTap.disarmed || ((tapperExplicitlyReleased || tapperMissing) && (landedTooLateForChord || hasTipTapBinding)) {
                        // Prevent a rejected TipTap tapper lift from firing a multi-finger tap.
                        state.cohort?.allLandedWithinWindow = false
                    }
                } else {
                    state.tipTap = tipTap
                }
            }

            // 5. Check for TipTap start: only arm when at least one TipTap gesture is bound,
            //    with 1-3 stationary base fingers settled >= minBaseDwell and 1 new tapper finger.
            let newlyLanded = surfaceContacts.filter { state.activeFingers[$0.id] == nil }
            let hasAnyTipTapBinding = state.bindings.isEmpty || state.bindings.keys.contains { $0.category == .tipTap }
            if hasAnyTipTapBinding,
               state.tipTap == nil,
               !state.activeFingers.isEmpty,
               (1...3).contains(state.activeFingers.count),
               newlyLanded.count == 1,
               surfaceContacts.count == state.activeFingers.count + 1 {
                let baseFingers = Array(state.activeFingers.values)
                let allBaseStationaryAndDwelled = baseFingers.allSatisfy { base in
                    let dwell = t - base.firstSeenTimestamp
                    return dwell >= thresholds.tipTapMinBaseDwell && base.maxTravel <= thresholds.tipTapMaxBaseDrift
                }

                if allBaseStationaryAndDwelled, let tapper = newlyLanded.first {
                    var anchors: [Int32: CGPoint] = [:]
                    for base in baseFingers {
                        anchors[base.id] = base.currentPosition
                    }
                    state.tipTap = TipTapSession(
                        baseFingerIDs: baseFingers.map(\.id),
                        baseAnchors: anchors,
                        tapperID: tapper.id,
                        tapperStartPosition: tapper.normalizedPosition,
                        tapperCurrentPosition: tapper.normalizedPosition,
                        tapperMaxTravel: 0,
                        tapperStartTimestamp: t,
                        disarmed: false
                    )
                }
            }

            // 6. Check Tap emission when all fingers lift off
            if surfaceContacts.isEmpty && (!state.activeFingers.isEmpty || !state.episodeFingers.isEmpty) {
                let tapGesture = Self.evaluateLiftTap(state: state, timestamp: t, thresholds: thresholds)
                Self.resetTrackingState(&state)
                state.previousForceClick = frame.isForceClick
                if let tapGesture {
                    state.cooldownUntilTimestamp = t + thresholds.gestureCooldown
                    return (tapGesture, state.bindings[tapGesture], state.gestureObserver)
                }
                return (nil, nil, nil)
            }

            // 7. Update activeFingers map (and accumulate episodeFingers until full lift-off)
            let previousIDs = Set(state.activeFingers.keys)
            for id in previousIDs where !surfaceIDs.contains(id) {
                state.activeFingers.removeValue(forKey: id)
            }
            for contact in surfaceContacts {
                if var existing = state.activeFingers[contact.id] {
                    let stepTravel = hypot(
                        contact.normalizedPosition.x - existing.currentPosition.x,
                        contact.normalizedPosition.y - existing.currentPosition.y
                    )
                    let totalFromStart = hypot(
                        contact.normalizedPosition.x - existing.startPosition.x,
                        contact.normalizedPosition.y - existing.startPosition.y
                    )
                    existing.lastSeenTimestamp = t
                    existing.currentPosition = contact.normalizedPosition
                    existing.maxTravel = max(existing.maxTravel, max(stepTravel, totalFromStart))
                    state.activeFingers[contact.id] = existing
                    state.episodeFingers[contact.id] = existing
                } else {
                    let tracked = TrackedFinger(
                        id: contact.id,
                        firstSeenTimestamp: t,
                        lastSeenTimestamp: t,
                        startPosition: contact.normalizedPosition,
                        currentPosition: contact.normalizedPosition,
                        maxTravel: 0
                    )
                    state.activeFingers[contact.id] = tracked
                    if let prior = state.episodeFingers[contact.id] {
                        var merged = prior
                        merged.lastSeenTimestamp = t
                        merged.currentPosition = contact.normalizedPosition
                        state.episodeFingers[contact.id] = merged
                    } else {
                        state.episodeFingers[contact.id] = tracked
                    }
                }
            }

            let activeValues = Array(state.activeFingers.values)
            guard !activeValues.isEmpty else {
                state.previousForceClick = frame.isForceClick
                return (nil, nil, nil)
            }

            // 8. Check Force / Physical Click transition
            let isClickEdge = frame.isForceClick && !state.previousForceClick
            state.previousForceClick = frame.isForceClick
            if isClickEdge && !state.clickEmittedInCohort {
                if let clickGesture = Self.clickGesture(for: activeValues.count) {
                    state.clickEmittedInCohort = true
                    Self.completeEmission(&state, gesture: clickGesture, timestamp: t, awaitLift: true)
                    return (clickGesture, state.bindings[clickGesture], state.gestureObserver)
                }
            }

            // 9. Update or initialize CohortBaseline when active count changes
            if state.cohort == nil || state.cohort?.fingerCount != activeValues.count {
                let earliestStart = activeValues.map(\.firstSeenTimestamp).min() ?? t
                let latestStart = activeValues.map(\.firstSeenTimestamp).max() ?? t
                let previousPeak = state.cohort?.peakFingerCount ?? 0
                let previousWithinWindow = state.cohort?.allLandedWithinWindow ?? true
                let withinWindow = previousWithinWindow && ((latestStart - earliestStart) <= thresholds.multiFingerLandWindow)

                let centroid = Self.centroid(of: activeValues.map(\.currentPosition))
                let radius = Self.meanRadius(of: activeValues.map(\.currentPosition), around: centroid)
                let twoFingerAngle: CGFloat? = activeValues.count == 2
                    ? Self.pairAngle(activeValues.sorted { $0.id < $1.id }.map(\.currentPosition))
                    : nil

                state.cohort = CohortBaseline(
                    fingerCount: activeValues.count,
                    startTimestamp: t,
                    startCentroid: centroid,
                    startRadius: radius,
                    startTwoFingerAngle: twoFingerAngle,
                    previousTwoFingerAngle: twoFingerAngle,
                    accumulatedRotation: 0,
                    peakFingerCount: max(previousPeak, activeValues.count),
                    allLandedWithinWindow: withinWindow
                )
                return (nil, nil, nil)
            }

            guard var cohort = state.cohort else {
                return (nil, nil, nil)
            }

            // Suppress swipe/pinch/rotate recognition while an active TipTap is armed
            if let tipTap = state.tipTap, !tipTap.disarmed {
                return (nil, nil, nil)
            }

            // 10. Single-finger Edge Swipes
            if activeValues.count == 1, cohort.peakFingerCount == 1, let finger = activeValues.first {
                if let edgeGesture = Self.evaluateEdgeSwipe(
                    finger: finger,
                    duration: t - finger.firstSeenTimestamp,
                    thresholds: thresholds
                ) {
                    Self.completeEmission(&state, gesture: edgeGesture, timestamp: t, awaitLift: true)
                    return (edgeGesture, state.bindings[edgeGesture], state.gestureObserver)
                }
                return (nil, nil, nil)
            }

            let positions = activeValues.map(\.currentPosition)
            let currentCentroid = Self.centroid(of: positions)
            let dx = currentCentroid.x - cohort.startCentroid.x
            let dy = currentCentroid.y - cohort.startCentroid.y
            let centroidTravel = hypot(dx, dy)

            // 11. Two-Finger Rotation (before 2-finger swipe when centroid is relatively anchored)
            if activeValues.count == 2,
               let prevAngle = cohort.previousTwoFingerAngle,
               centroidTravel <= thresholds.rotationMaxCentroidDrift {
                let sortedPositions = activeValues.sorted { $0.id < $1.id }.map(\.currentPosition)
                let currentAngle = Self.pairAngle(sortedPositions)
                let delta = Self.normalizeAngleDelta(currentAngle - prevAngle)
                cohort.accumulatedRotation += delta
                cohort.previousTwoFingerAngle = currentAngle
                state.cohort = cohort

                if abs(cohort.accumulatedRotation) >= thresholds.rotationThreshold {
                    let gesture: TrackpadGesture = cohort.accumulatedRotation > 0 ? .rotateLeft : .rotateRight
                    Self.completeEmission(&state, gesture: gesture, timestamp: t, awaitLift: true)
                    return (gesture, state.bindings[gesture], state.gestureObserver)
                }
            }

            // 12. 3/4/5-Finger Pinch In / Pinch Out
            if (3...5).contains(activeValues.count) {
                let currentRadius = Self.meanRadius(of: positions, around: currentCentroid)
                let radiusDelta = currentRadius - cohort.startRadius
                if abs(radiusDelta) >= thresholds.pinchThreshold {
                    if let pinchGesture = Self.pinchGesture(fingerCount: activeValues.count, isPinchOut: radiusDelta > 0) {
                        Self.completeEmission(&state, gesture: pinchGesture, timestamp: t, awaitLift: true)
                        return (pinchGesture, state.bindings[pinchGesture], state.gestureObserver)
                    }
                }
            }

            // 13. 2/3/4-Finger Swipes
            if (2...4).contains(activeValues.count) {
                let activeDuration = t - cohort.startTimestamp
                if activeDuration >= thresholds.swipeMinActiveDuration,
                   centroidTravel >= thresholds.swipeMinDistance {
                    let absX = abs(dx)
                    let absY = abs(dy)
                    let dominantRatio = min(absX, absY) > 0.0001
                        ? max(absX, absY) / min(absX, absY)
                        : CGFloat.greatestFiniteMagnitude

                    if dominantRatio >= thresholds.swipeDominanceRatio {
                        let isHorizontal = absX >= absY
                        let swipeGesture = Self.swipeGesture(
                            fingerCount: activeValues.count,
                            isHorizontal: isHorizontal,
                            positiveDirection: isHorizontal ? (dx > 0) : (dy > 0)
                        )
                        if let swipeGesture {
                            Self.completeEmission(&state, gesture: swipeGesture, timestamp: t, awaitLift: true)
                            return (swipeGesture, state.bindings[swipeGesture], state.gestureObserver)
                        }
                    }
                }
            }

            return (nil, nil, nil)
    }

    // MARK: - Helpers

    private static func isPalmContact(_ contact: MultitouchContact, thresholds: TrackpadRecognitionThresholds) -> Bool {
        if contact.size > thresholds.palmMaxSize || contact.majorAxis > thresholds.palmMaxMajorAxis {
            return true
        }
        let p = contact.normalizedPosition
        let inBottomCorner = p.y < thresholds.cornerPalmZone
            && (p.x < thresholds.cornerPalmZone || p.x > (1.0 - thresholds.cornerPalmZone))
        if inBottomCorner && contact.size > thresholds.cornerPalmMinSize {
            return true
        }
        return false
    }

    private static func evaluateActiveTipTap(
        session: inout TipTapSession,
        surfaceContacts: [MultitouchContact],
        releaseContacts: [MultitouchContact],
        timestamp: TimeInterval,
        thresholds: TrackpadRecognitionThresholds
    ) -> TrackpadGesture? {
        let contactByID = Dictionary(uniqueKeysWithValues: surfaceContacts.map { ($0.id, $0) })

        // Verify all base fingers are still touching and haven't drifted
        var basePositions: [CGPoint] = []
        for baseID in session.baseFingerIDs {
            guard let baseContact = contactByID[baseID],
                  let anchor = session.baseAnchors[baseID] else {
                session.disarmed = true
                return nil
            }
            let drift = hypot(baseContact.normalizedPosition.x - anchor.x, baseContact.normalizedPosition.y - anchor.y)
            if drift > thresholds.tipTapMaxBaseDrift {
                session.disarmed = true
                return nil
            }
            basePositions.append(baseContact.normalizedPosition)
        }

        if let tapperContact = contactByID[session.tapperID] {
            session.tapperCurrentPosition = tapperContact.normalizedPosition
            let travel = hypot(
                tapperContact.normalizedPosition.x - session.tapperStartPosition.x,
                tapperContact.normalizedPosition.y - session.tapperStartPosition.y
            )
            session.tapperMaxTravel = max(session.tapperMaxTravel, travel)
            return nil
        }

        // Tapper is no longer in surfaceContacts -> check release
        if let releaseContact = releaseContacts.first(where: { $0.id == session.tapperID }) {
            let travel = hypot(
                releaseContact.normalizedPosition.x - session.tapperStartPosition.x,
                releaseContact.normalizedPosition.y - session.tapperStartPosition.y
            )
            session.tapperMaxTravel = max(session.tapperMaxTravel, travel)
            session.tapperCurrentPosition = releaseContact.normalizedPosition
        }

        guard !session.disarmed else { return nil }

        let tapDuration = timestamp - session.tapperStartTimestamp
        guard tapDuration >= thresholds.tipTapMinDuration,
              tapDuration <= thresholds.tipTapMaxDuration,
              session.tapperMaxTravel <= thresholds.tipTapMaxTapTravel else {
            return nil
        }

        let sortedBaseX = basePositions.map(\.x).sorted()
        let tapX = session.tapperCurrentPosition.x
        let sep = thresholds.tipTapMinHorizontalSeparation

        switch sortedBaseX.count {
        case 1:
            let baseX = sortedBaseX[0]
            if tapX <= baseX - sep { return .tipTapLeft }
            if tapX >= baseX + sep { return .tipTapRight }
            return nil

        case 2:
            let leftBase = sortedBaseX[0]
            let rightBase = sortedBaseX[1]
            if tapX <= leftBase - sep { return .tipTapTwoFingerLeft }
            if tapX >= rightBase + sep { return .tipTapTwoFingerRight }
            if tapX >= leftBase + sep * 0.5 && tapX <= rightBase - sep * 0.5 { return .tipTapMiddle }
            return nil

        case 3:
            let leftBase = sortedBaseX[0]
            let rightBase = sortedBaseX[2]
            if tapX >= leftBase + sep * 0.5 && tapX <= rightBase - sep * 0.5 {
                return .tipTapThreeFingerMiddle
            }
            return nil

        default:
            return nil
        }
    }

    private static func evaluateLiftTap(
        state: State,
        timestamp: TimeInterval,
        thresholds: TrackpadRecognitionThresholds
    ) -> TrackpadGesture? {
        guard let cohort = state.cohort,
              cohort.allLandedWithinWindow,
              !state.clickEmittedInCohort else {
            return nil
        }

        let episodeFingers = Array(state.episodeFingers.values)
        let activeFingers = Array(state.activeFingers.values)
        let fingers = episodeFingers.count == cohort.peakFingerCount ? episodeFingers : activeFingers
        guard fingers.count == cohort.peakFingerCount else { return nil }

        let earliest = fingers.map(\.firstSeenTimestamp).min() ?? timestamp
        let duration = timestamp - earliest
        let effectiveMaxDuration = fingers.count >= 4 ? max(thresholds.tapMaxDuration, 0.42) : thresholds.tapMaxDuration
        guard duration <= effectiveMaxDuration else { return nil }
        // All fingers in a chord tap must also lift within a tight window (rejects sequential TipTap lifts).
        let earliestLastSeen = fingers.map(\.lastSeenTimestamp).min() ?? timestamp
        let liftSpread = timestamp - earliestLastSeen
        let effectiveLiftWindow = fingers.count >= 4 ? max(thresholds.multiFingerLandWindow, 0.24) : thresholds.multiFingerLandWindow
        guard liftSpread <= effectiveLiftWindow else { return nil }
        // Tolerate minor single-finger 120Hz sensor jitter when the multi-finger centroid stayed stationary.
        let jitterDeadband: CGFloat = 0.008
        let startCentroid = centroid(of: fingers.map(\.startPosition))
        let endCentroid = centroid(of: fingers.map(\.currentPosition))
        let centroidDrift = hypot(endCentroid.x - startCentroid.x, endCentroid.y - startCentroid.y)
        guard centroidDrift <= thresholds.tapMaxTravel else { return nil }
        let jitterExceededCount = fingers.filter { max(0, $0.maxTravel - jitterDeadband) > thresholds.tapMaxTravel }.count
        let maxAllowedSingleJitter = fingers.count >= 4 ? 1 : 0
        guard jitterExceededCount <= maxAllowedSingleJitter,
              fingers.allSatisfy({ max(0, $0.maxTravel - jitterDeadband) <= thresholds.tapMaxTravel * 1.45 }) else {
            return nil
        }

        switch fingers.count {
        case 2: return .twoFingerTap
        case 3: return .threeFingerTap
        case 4: return .fourFingerTap
        case 5: return .fiveFingerTap
        default: return nil
        }
    }

    private static func evaluateEdgeSwipe(
        finger: TrackedFinger,
        duration: TimeInterval,
        thresholds: TrackpadRecognitionThresholds
    ) -> TrackpadGesture? {
        guard duration <= thresholds.edgeMaxDuration else { return nil }
        let start = finger.startPosition
        let end = finger.currentPosition
        let dx = end.x - start.x
        let dy = end.y - start.y

        if start.x <= thresholds.edgeMargin && dx >= thresholds.edgeMinTravel && abs(dx) > abs(dy) * 1.3 {
            return .edgeSwipeLeft
        }
        if start.x >= (1.0 - thresholds.edgeMargin) && dx <= -thresholds.edgeMinTravel && abs(dx) > abs(dy) * 1.3 {
            return .edgeSwipeRight
        }
        if start.y >= (1.0 - thresholds.edgeMargin) && dy <= -thresholds.edgeMinTravel && abs(dy) > abs(dx) * 1.3 {
            return .edgeSwipeTop
        }
        if start.y <= thresholds.edgeMargin && dy >= thresholds.edgeMinTravel && abs(dy) > abs(dx) * 1.3 {
            return .edgeSwipeBottom
        }
        return nil
    }

    private static func clickGesture(for fingerCount: Int) -> TrackpadGesture? {
        switch fingerCount {
        case 2: return .twoFingerClick
        case 3: return .threeFingerClick
        case 4: return .fourFingerClick
        case 5: return .fiveFingerClick
        default: return nil
        }
    }

    private static func pinchGesture(fingerCount: Int, isPinchOut: Bool) -> TrackpadGesture? {
        switch (fingerCount, isPinchOut) {
        case (3, false): return .threeFingerPinchIn
        case (3, true): return .threeFingerPinchOut
        case (4, false): return .fourFingerPinchIn
        case (4, true): return .fourFingerPinchOut
        case (5, false): return .fiveFingerPinchIn
        case (5, true): return .fiveFingerPinchOut
        default: return nil
        }
    }

    private static func swipeGesture(
        fingerCount: Int,
        isHorizontal: Bool,
        positiveDirection: Bool
    ) -> TrackpadGesture? {
        switch (fingerCount, isHorizontal, positiveDirection) {
        case (2, true, false): return .twoFingerSwipeLeft
        case (2, true, true): return .twoFingerSwipeRight
        case (2, false, true): return .twoFingerSwipeUp
        case (2, false, false): return .twoFingerSwipeDown
        case (3, true, false): return .threeFingerSwipeLeft
        case (3, true, true): return .threeFingerSwipeRight
        case (3, false, true): return .threeFingerSwipeUp
        case (3, false, false): return .threeFingerSwipeDown
        case (4, true, false): return .fourFingerSwipeLeft
        case (4, true, true): return .fourFingerSwipeRight
        case (4, false, true): return .fourFingerSwipeUp
        case (4, false, false): return .fourFingerSwipeDown
        default: return nil
        }
    }

    private static func centroid(of points: [CGPoint]) -> CGPoint {
        guard !points.isEmpty else { return .zero }
        let sum = points.reduce(CGPoint.zero) { acc, pt in
            CGPoint(x: acc.x + pt.x, y: acc.y + pt.y)
        }
        let count = CGFloat(points.count)
        return CGPoint(x: sum.x / count, y: sum.y / count)
    }

    private static func meanRadius(of points: [CGPoint], around center: CGPoint) -> CGFloat {
        guard !points.isEmpty else { return 0 }
        let total = points.reduce(CGFloat(0)) { acc, pt in
            acc + hypot(pt.x - center.x, pt.y - center.y)
        }
        return total / CGFloat(points.count)
    }

    private static func pairAngle(_ sortedPair: [CGPoint]) -> CGFloat {
        guard sortedPair.count == 2 else { return 0 }
        return atan2(sortedPair[1].y - sortedPair[0].y, sortedPair[1].x - sortedPair[0].x)
    }

    private static func normalizeAngleDelta(_ delta: CGFloat) -> CGFloat {
        var value = delta
        while value > .pi { value -= 2 * .pi }
        while value < -.pi { value += 2 * .pi }
        return value
    }

    private static func completeEmission(
        _ state: inout State,
        gesture: TrackpadGesture,
        timestamp: TimeInterval,
        awaitLift: Bool
    ) {
        state.cooldownUntilTimestamp = timestamp + state.thresholds.gestureCooldown
        state.awaitingAllLiftAfterEmit = awaitLift
        state.tipTap = nil
        state.cohort = nil
        if awaitLift {
            state.activeFingers.removeAll()
            state.episodeFingers.removeAll()
        }
    }

    private static func resetTrackingState(_ state: inout State) {
        state.activeFingers.removeAll()
        state.episodeFingers.removeAll()
        state.cohort = nil
        state.tipTap = nil
        state.clickEmittedInCohort = false
    }
}
