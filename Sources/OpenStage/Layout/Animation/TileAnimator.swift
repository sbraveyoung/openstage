import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import CoreVideo
import Foundation
import os

/// Damped harmonic spring parameters for `TileAnimator`.
public struct SpringConfiguration: Sendable, Equatable {
    public var stiffness: Double
    public var dampingRatio: Double
    public var convergenceThreshold: CGFloat
    public var maxDeltaTime: TimeInterval

    public init(
        stiffness: Double = 320.0,
        dampingRatio: Double = 0.88,
        convergenceThreshold: CGFloat = 0.75,
        maxDeltaTime: TimeInterval = 1.0 / 30.0
    ) {
        self.stiffness = max(10.0, stiffness)
        self.dampingRatio = max(0.1, dampingRatio)
        self.convergenceThreshold = max(0.1, convergenceThreshold)
        self.maxDeltaTime = max(1.0 / 240.0, maxDeltaTime)
    }
}

/// `CVDisplayLink`-driven spring animator publishing latest interpolated frames into `AnimationWriteMailbox`
/// (Red Line 5) while respecting Mission Control / Show Desktop / native Space pauses (Red Line 4).
public final class TileAnimator: @unchecked Sendable {
    private struct SpringAxisState: Sendable {
        var current: Double
        var target: Double
        var velocity: Double = 0
    }

    private struct WindowAnimationState: Sendable {
        var x: SpringAxisState
        var y: SpringAxisState
        var width: SpringAxisState
        var height: SpringAxisState
        var bundleIdentifier: String?

        var currentRect: CGRect {
            CGRect(x: x.current, y: y.current, width: max(0, width.current), height: max(0, height.current))
        }

        var targetRect: CGRect {
            CGRect(x: x.target, y: y.target, width: max(0, width.target), height: max(0, height.target))
        }

        var maxVelocity: Double {
            max(abs(x.velocity), abs(y.velocity), abs(width.velocity), abs(height.velocity))
        }

        var maxDisplacement: Double {
            max(
                abs(x.target - x.current),
                abs(y.target - y.current),
                abs(width.target - width.current),
                abs(height.target - height.current)
            )
        }
    }

    private final class DisplayLinkCallbackContext: @unchecked Sendable {
        private struct CallbackState: Sendable {
            weak var animator: TileAnimator?
            var activeThreadID: UInt?
        }

        private let lock = OSAllocatedUnfairLock(initialState: CallbackState())

        init(animator: TileAnimator) {
            lock.withLock { $0.animator = animator }
        }

        func invalidate() {
            lock.withLock { $0.animator = nil }
        }

        func isCurrentThreadInCallback() -> Bool {
            let current = UInt(bitPattern: pthread_self())
            return lock.withLock { state in
                state.activeThreadID == current
            }
        }

        func withAnimator(_ body: (TileAnimator) -> Void) {
            let current = UInt(bitPattern: pthread_self())
            var animator = lock.withLock { state -> TileAnimator? in
                guard let animator = state.animator else { return nil }
                state.activeThreadID = current
                return animator
            }
            guard animator != nil else { return }
            defer {
                // Release our strong reference before clearing activeThreadID so that if
                // TileAnimator.deinit runs on the CoreVideo callback thread,
                // isCurrentThreadInCallback() remains true and avoids synchronous CVDisplayLinkStop.
                animator = nil
                lock.withLock { $0.activeThreadID = nil }
            }
            if let activeAnimator = animator {
                body(activeAnimator)
            }
        }
    }

    private final class DisplayLinkBox: @unchecked Sendable {
        let link: CVDisplayLink
        let context: DisplayLinkCallbackContext
        private let retainedContextPointer: UnsafeMutableRawPointer
        private let stopped = OSAllocatedUnfairLock(initialState: false)

        init(
            link: CVDisplayLink,
            context: DisplayLinkCallbackContext,
            retainedContextPointer: UnsafeMutableRawPointer
        ) {
            self.link = link
            self.context = context
            self.retainedContextPointer = retainedContextPointer
        }

        func stopAndRelease() {
            let shouldStop = stopped.withLock { flag -> Bool in
                guard !flag else { return false }
                flag = true
                return true
            }
            guard shouldStop else { return }

            context.invalidate()
            if context.isCurrentThreadInCallback() {
                // Avoid calling CVDisplayLinkStop synchronously on CoreVideo's own callback thread.
                DispatchQueue.global(qos: .utility).async { [self] in
                    CVDisplayLinkStop(self.link)
                    Unmanaged<DisplayLinkCallbackContext>.fromOpaque(self.retainedContextPointer).release()
                }
            } else {
                CVDisplayLinkStop(link)
                Unmanaged<DisplayLinkCallbackContext>.fromOpaque(retainedContextPointer).release()
            }
        }
    }

    private struct PendingConvergedState: Sendable {
        var targetRect: CGRect
        var publishedGeneration: UInt64?
    }

    private struct State: Sendable {
        var configuration: SpringConfiguration
        var animations: [WindowID: WindowAnimationState] = [:]
        var pendingConverged: [WindowID: PendingConvergedState] = [:]
        var epoch: UInt64 = 0
        var stepSequence: UInt64 = 0
        var lastDisplayLinkTimestamp: UInt64?
        var displayLink: DisplayLinkBox?
        var isDisplayLinkRunning: Bool = false
    }

    public var configuration: SpringConfiguration {
        lock.withLock { $0.configuration }
    }

    public func updateConfiguration(_ newConfiguration: SpringConfiguration) {
        lock.withLock { $0.configuration = newConfiguration }
    }

    public let mailbox: AnimationWriteMailbox
    private let nativeSpaceCoordinator: NativeSpaceCoordinator?
    private let exposureProvider: (any DesktopExposureProviding)?
    private let enableDisplayLink: Bool
    private let onAnimationSessionEndedLock = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)
    // Lock hierarchy (strictly ordered to prevent ABBA deadlocks):
    // 1. `displayLinkLifecycleLock` -> `lock` (never acquires `publishLock`, never calls `CVDisplayLinkStop` under lock).
    // 2. `publishLock` -> `lock` -> `mailbox.lock` (never acquires `displayLinkLifecycleLock` or calls `stopDisplayLink()`).
    private let displayLinkLifecycleLock = NSLock()
    private let publishLock = NSLock()
    private let lock: OSAllocatedUnfairLock<State>

    public init(
        configuration: SpringConfiguration = SpringConfiguration(),
        mailbox: AnimationWriteMailbox = AnimationWriteMailbox(),
        nativeSpaceCoordinator: NativeSpaceCoordinator? = nil,
        exposureProvider: (any DesktopExposureProviding)? = nil,
        enableDisplayLink: Bool = true
    ) {
        self.lock = OSAllocatedUnfairLock(initialState: State(configuration: configuration))
        self.mailbox = mailbox
        self.nativeSpaceCoordinator = nativeSpaceCoordinator
        self.exposureProvider = exposureProvider
        self.enableDisplayLink = enableDisplayLink
    }

    deinit {
        stopDisplayLink()
    }

    public var isAnimating: Bool {
        lock.withLock { !$0.animations.isEmpty }
    }

    public var activeWindowCount: Int {
        lock.withLock { $0.animations.count }
    }

    public var activeWindowIDs: Set<WindowID> {
        lock.withLock { Set($0.animations.keys) }
    }

    public var isDisplayLinkRunning: Bool {
        lock.withLock { $0.isDisplayLinkRunning }
    }

    /// Sets new target frames for windows.
    /// - If Red Line 4 pause is active (`exposureProvider` or `nativeSpaceCoordinator`), animation is aborted/suppressed.
    /// - If `animated == false`, cancels in-flight springs and publishes one immediate batch to `mailbox`.
    /// - If `animated == true`, initializes/retargets damped springs (preserving velocity on retarget) and starts `CVDisplayLink`.
    @discardableResult
    public func setTargets(
        _ targets: [WindowID: CGRect],
        currentFrames: [WindowID: CGRect] = [:],
        bundleIDs: [WindowID: String?] = [:],
        animated: Bool = true
    ) -> Bool {
        guard !isRelayoutPaused() else {
            cancelAll()
            return false
        }

        guard !targets.isEmpty else {
            cancelAll()
            return true
        }

        if !animated || OpenStageMotionPreferences.shouldReduceMotion {
            let targetEpoch = lock.withLock { state -> UInt64 in
                state.animations.removeAll()
                state.pendingConverged.removeAll()
                state.epoch &+= 1
                state.lastDisplayLinkTimestamp = nil
                return state.epoch
            }
            stopDisplayLink(onlyIfIdle: true)
            let immediateMutations = targets.keys
                .sorted { $0.rawValue < $1.rawValue }
                .compactMap { windowID -> WindowFrameMutation? in
                    guard let frame = targets[windowID] else { return nil }
                    return WindowFrameMutation(windowID: windowID, frame: frame, animated: false)
                }
            if !immediateMutations.isEmpty {
                publishLock.withLock {
                    let isCurrentEpoch = lock.withLock { $0.epoch == targetEpoch }
                    guard isCurrentEpoch else { return }
                    mailbox.publish(immediateMutations)
                }
            }
            return true
        }

        lock.withLock { state in
            state.pendingConverged.removeAll()
            state.epoch &+= 1

            // Remove windows no longer targeted.
            let targetSet = Set(targets.keys)
            for existingID in state.animations.keys where !targetSet.contains(existingID) {
                state.animations.removeValue(forKey: existingID)
            }

            for (windowID, target) in targets {
                let bundleID = bundleIDs[windowID] ?? nil
                if var existing = state.animations[windowID] {
                    existing.x.target = Double(target.origin.x)
                    existing.y.target = Double(target.origin.y)
                    existing.width.target = Double(target.size.width)
                    existing.height.target = Double(target.size.height)
                    if let bundleID {
                        existing.bundleIdentifier = bundleID
                    }
                    state.animations[windowID] = existing
                } else {
                    let start = currentFrames[windowID] ?? target
                    state.animations[windowID] = WindowAnimationState(
                        x: SpringAxisState(current: Double(start.origin.x), target: Double(target.origin.x)),
                        y: SpringAxisState(current: Double(start.origin.y), target: Double(target.origin.y)),
                        width: SpringAxisState(current: Double(start.size.width), target: Double(target.size.width)),
                        height: SpringAxisState(current: Double(start.size.height), target: Double(target.size.height)),
                        bundleIdentifier: bundleID
                    )
                }
            }
            state.lastDisplayLinkTimestamp = nil
        }

        if enableDisplayLink {
            startDisplayLinkIfNeeded()
        }
        return true
    }

    public func setOnAnimationSessionEnded(_ handler: (@Sendable () -> Void)?) {
        onAnimationSessionEndedLock.withLock { $0 = handler }
    }

    /// Cancels all active spring animations and stops `CVDisplayLink`.
    public func cancelAll() {
        let hadActive = lock.withLock { state -> Bool in
            let wasActive = !state.animations.isEmpty || !state.pendingConverged.isEmpty
            state.animations.removeAll()
            state.pendingConverged.removeAll()
            state.epoch &+= 1
            state.lastDisplayLinkTimestamp = nil
            return wasActive
        }
        stopDisplayLink(onlyIfIdle: true)
        // Serialization barrier: wait for any in-flight `step(dt:)` that already passed
        // its epoch check to finish `mailbox.publish` before `cancelAll()` returns.
        publishLock.withLock {}
        if hadActive {
            let handler = onAnimationSessionEndedLock.withLock { $0 }
            handler?()
        }
    }

    /// Cancels active and pending-converged spring animations for specific `windowIDs`
    /// without interrupting sibling window animations.
    public func cancel(windowIDs: Set<WindowID>) {
        guard !windowIDs.isEmpty else { return }
        let outcome = lock.withLock { state -> (removedAny: Bool, becameIdle: Bool) in
            let wasActive = !state.animations.isEmpty || !state.pendingConverged.isEmpty
            var removed = false
            for wid in windowIDs {
                if state.animations.removeValue(forKey: wid) != nil {
                    removed = true
                }
                if state.pendingConverged.removeValue(forKey: wid) != nil {
                    removed = true
                }
            }
            if removed {
                state.epoch &+= 1
            }
            let nowIdle = state.animations.isEmpty && state.pendingConverged.isEmpty
            if nowIdle {
                state.lastDisplayLinkTimestamp = nil
            }
            return (removed, wasActive && nowIdle)
        }
        guard outcome.removedAny else { return }
        stopDisplayLink(onlyIfIdle: true)
        publishLock.withLock {
            mailbox.stripPendingMutations(for: windowIDs)
        }
        if outcome.becameIdle {
            let handler = onAnimationSessionEndedLock.withLock { $0 }
            handler?()
        }
    }

    /// Advances all active springs by `dt` (clamped to `configuration.maxDeltaTime`),
    /// publishes a single consolidated `AnimationFrameBatch` to `mailbox`, and returns the emitted mutations.
    @discardableResult
    public func step(dt rawDeltaTime: TimeInterval) -> [WindowFrameMutation] {
        if isRelayoutPaused() {
            cancelAll()
            return []
        }

        let signpost = Signpost.begin(.animationFrame, name: "TileAnimator.step")
        defer { Signpost.end(signpost) }

        let cfg = configuration
        let dt = min(max(1.0 / 240.0, rawDeltaTime), cfg.maxDeltaTime)
        let stiffness = cfg.stiffness
        let omega = sqrt(stiffness)
        let damping = 2.0 * cfg.dampingRatio * omega
        let threshold = Double(cfg.convergenceThreshold)
        let velocityThreshold = threshold * 4.0

        // Sub-step large deltas so stiff springs stay unconditionally stable.
        let subSteps = dt > (1.0 / 90.0) ? 2 : 1
        let subDt = dt / Double(subSteps)

        // Sample delivered generation before acquiring `lock` so `TileAnimator.lock`
        // and `mailbox.lock` are never nested.
        let deliveredGeneration = mailbox.lastDeliveredGeneration

        let stepPlan = lock.withLock {
            state -> (mutations: [WindowFrameMutation], hasRemaining: Bool, stepEpoch: UInt64, stepSeq: UInt64, trackedConvergedIDs: [WindowID])? in
            guard !state.animations.isEmpty else {
                return nil
            }

            // Prune previously converged entries whose published batch has already been consumed.
            if !state.pendingConverged.isEmpty {
                let prunedIDs = state.pendingConverged.compactMap { windowID, entry -> WindowID? in
                    guard let publishedGen = entry.publishedGeneration, publishedGen <= deliveredGeneration else {
                        return nil
                    }
                    return windowID
                }
                for windowID in prunedIDs {
                    state.pendingConverged.removeValue(forKey: windowID)
                }
            }

            var mutationsByID: [WindowID: WindowFrameMutation] = [:]
            mutationsByID.reserveCapacity(state.animations.count + state.pendingConverged.count)
            var convergedIDs: [WindowID] = []

            let sortedIDs = state.animations.keys.sorted { $0.rawValue < $1.rawValue }
            for windowID in sortedIDs {
                guard var anim = state.animations[windowID] else { continue }
                // Maintain invariant: `animations.keys` and `pendingConverged.keys` are disjoint.
                state.pendingConverged.removeValue(forKey: windowID)

                for _ in 0..<subSteps {
                    Self.advanceAxis(&anim.x, stiffness: stiffness, damping: damping, dt: subDt)
                    Self.advanceAxis(&anim.y, stiffness: stiffness, damping: damping, dt: subDt)
                    Self.advanceAxis(&anim.width, stiffness: stiffness, damping: damping, dt: subDt)
                    Self.advanceAxis(&anim.height, stiffness: stiffness, damping: damping, dt: subDt)
                }

                let currentRect = anim.currentRect
                let targetRect = anim.targetRect

                let springConverged = anim.maxDisplacement <= threshold && anim.maxVelocity <= velocityThreshold
                let coordinatorConverged = nativeSpaceCoordinator?.isFrameConverged(
                    actual: currentRect,
                    expected: targetRect,
                    bundleIdentifier: anim.bundleIdentifier,
                    windowID: windowID
                ) ?? false

                if springConverged || coordinatorConverged {
                    mutationsByID[windowID] = WindowFrameMutation(windowID: windowID, frame: targetRect, animated: true)
                    convergedIDs.append(windowID)
                    state.pendingConverged[windowID] = PendingConvergedState(
                        targetRect: targetRect,
                        publishedGeneration: nil
                    )
                } else {
                    let snapped = LayoutGeometry.pixelSnap(currentRect, backingScaleFactor: 1.0)
                    mutationsByID[windowID] = WindowFrameMutation(windowID: windowID, frame: snapped, animated: true)
                    state.animations[windowID] = anim
                }
            }

            for wid in convergedIDs {
                state.animations.removeValue(forKey: wid)
            }

            // Re-emit unconsumed previously converged windows so Red Line 5 mailbox overwrites
            // cannot drop their final `targetRect` while sibling windows keep animating.
            for (windowID, entry) in state.pendingConverged where mutationsByID[windowID] == nil {
                mutationsByID[windowID] = WindowFrameMutation(
                    windowID: windowID,
                    frame: entry.targetRect,
                    animated: true
                )
            }

            let emitted = mutationsByID.keys
                .sorted { $0.rawValue < $1.rawValue }
                .compactMap { mutationsByID[$0] }

            let remaining = !state.animations.isEmpty
            let trackedIDs: [WindowID]
            if remaining {
                trackedIDs = Array(state.pendingConverged.keys)
            } else {
                // Final batch carries all remaining unconsumed converged windows and cannot be
                // overwritten by a subsequent step(dt:), so reset pendingConverged and advance epoch.
                state.pendingConverged.removeAll()
                state.epoch &+= 1
                trackedIDs = []
            }
            let stepEpoch = state.epoch
            state.stepSequence &+= 1
            let stepSeq = state.stepSequence

            return (emitted, remaining, stepEpoch, stepSeq, trackedIDs)
        }

        guard let stepPlan else {
            return []
        }

        let publishedMutations: [WindowFrameMutation] = publishLock.withLock {
            let isCurrentEpoch = lock.withLock { state in
                state.epoch == stepPlan.stepEpoch && state.stepSequence == stepPlan.stepSeq
            }
            guard isCurrentEpoch else {
                return []
            }

            let publishedGeneration: UInt64?
            if !stepPlan.mutations.isEmpty {
                publishedGeneration = mailbox.publish(
                    stepPlan.mutations,
                    isFinalBatch: !stepPlan.hasRemaining
                )
            } else {
                publishedGeneration = nil
            }

            if stepPlan.hasRemaining, let publishedGeneration, !stepPlan.trackedConvergedIDs.isEmpty {
                lock.withLock { state in
                    guard state.epoch == stepPlan.stepEpoch, !state.animations.isEmpty else { return }
                    for windowID in stepPlan.trackedConvergedIDs {
                        if var entry = state.pendingConverged[windowID] {
                            entry.publishedGeneration = publishedGeneration
                            state.pendingConverged[windowID] = entry
                        }
                    }
                }
            }

            return stepPlan.mutations
        }

        if !stepPlan.hasRemaining {
            stopDisplayLink(onlyIfIdle: true)
        }

        return publishedMutations
    }

    // MARK: - CVDisplayLink Driver

    public func startDisplayLinkIfNeeded() {
        let uncommittedBox: DisplayLinkBox? = displayLinkLifecycleLock.withLock {
            let shouldStart = lock.withLock { state -> Bool in
                guard !state.animations.isEmpty else { return false }
                return !state.isDisplayLinkRunning && state.displayLink == nil
            }
            guard shouldStart else { return nil }

            var maybeLink: CVDisplayLink?
            let createStatus = CVDisplayLinkCreateWithActiveCGDisplays(&maybeLink)
            guard createStatus == kCVReturnSuccess, let link = maybeLink else {
                OpenStageLog.layout.warning("CVDisplayLinkCreateWithActiveCGDisplays failed with status \(createStatus)")
                return nil
            }

            let context = DisplayLinkCallbackContext(animator: self)
            let retainedPointer = Unmanaged.passRetained(context).toOpaque()
            let callbackStatus = CVDisplayLinkSetOutputCallback(link, Self.displayLinkCallback, retainedPointer)
            guard callbackStatus == kCVReturnSuccess else {
                context.invalidate()
                Unmanaged<DisplayLinkCallbackContext>.fromOpaque(retainedPointer).release()
                OpenStageLog.layout.warning("CVDisplayLinkSetOutputCallback failed with status \(callbackStatus)")
                return nil
            }

            let startStatus = CVDisplayLinkStart(link)
            guard startStatus == kCVReturnSuccess else {
                context.invalidate()
                Unmanaged<DisplayLinkCallbackContext>.fromOpaque(retainedPointer).release()
                OpenStageLog.layout.warning("CVDisplayLinkStart failed with status \(startStatus)")
                return nil
            }

            let box = DisplayLinkBox(link: link, context: context, retainedContextPointer: retainedPointer)
            let committed = lock.withLock { state -> Bool in
                guard !state.animations.isEmpty else {
                    return false
                }
                state.displayLink = box
                state.isDisplayLinkRunning = true
                return true
            }
            return committed ? nil : box
        }

        // Always stop/release outside displayLinkLifecycleLock to avoid ABBA deadlock
        // with CoreVideo callback threads entering stopDisplayLink().
        uncommittedBox?.stopAndRelease()
    }

    public func stopDisplayLink() {
        stopDisplayLink(onlyIfIdle: false)
    }

    private func stopDisplayLink(onlyIfIdle: Bool) {
        let box = displayLinkLifecycleLock.withLock {
            lock.withLock { state -> DisplayLinkBox? in
                if onlyIfIdle && !state.animations.isEmpty {
                    return nil
                }
                state.isDisplayLinkRunning = false
                state.lastDisplayLinkTimestamp = nil
                let existing = state.displayLink
                state.displayLink = nil
                return existing
            }
        }
        // Always stop/release outside displayLinkLifecycleLock so CVDisplayLinkStop
        // never blocks a callback thread trying to acquire displayLinkLifecycleLock.
        box?.stopAndRelease()
    }

    internal func handleDisplayLinkTick(
        nowTimestamp: UInt64,
        outputPeriod: Int64,
        timeScale: Int32,
        hostFrequency: Double = CVGetHostClockFrequency()
    ) {
        let dt = lock.withLock { state -> TimeInterval in
            let previous = state.lastDisplayLinkTimestamp
            state.lastDisplayLinkTimestamp = nowTimestamp
            if let previous, nowTimestamp > previous, hostFrequency > 0 {
                let rawDt = Double(nowTimestamp - previous) / hostFrequency
                return min(max(rawDt, 1.0 / 240.0), 0.05)
            }
            if outputPeriod > 0 && timeScale > 0 {
                let rawDt = Double(outputPeriod) / Double(timeScale)
                return min(max(rawDt, 1.0 / 240.0), 0.05)
            }
            return 1.0 / 60.0
        }
        _ = step(dt: dt)
    }

    private static let displayLinkCallback: CVDisplayLinkOutputCallback = { _, inNow, _, _, _, userInfo in
        guard let userInfo else { return kCVReturnSuccess }
        let context = Unmanaged<DisplayLinkCallbackContext>.fromOpaque(userInfo).takeUnretainedValue()
        context.withAnimator { animator in
            animator.handleDisplayLinkTick(
                nowTimestamp: inNow.pointee.hostTime,
                outputPeriod: inNow.pointee.videoRefreshPeriod,
                timeScale: inNow.pointee.videoTimeScale
            )
        }
        return kCVReturnSuccess
    }

    private func isRelayoutPaused() -> Bool {
        if exposureProvider?.isExposureActive == true {
            return true
        }
        if nativeSpaceCoordinator?.isRelayoutPaused == true {
            return true
        }
        return false
    }

    private static func advanceAxis(
        _ axis: inout SpringAxisState,
        stiffness: Double,
        damping: Double,
        dt: TimeInterval
    ) {
        let displacement = axis.current - axis.target
        let acceleration = -stiffness * displacement - damping * axis.velocity
        axis.velocity += acceleration * dt
        axis.current += axis.velocity * dt
    }
}
