@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import os

// MARK: - M3 WindowFrameApplying Test Double (Supports Deterministic Gating for Red Line 5 Tests)

public final class GatedWindowFrameApplier: WindowFrameApplying, @unchecked Sendable {
    private struct State: Sendable {
        var appliedSingleFrames: [(windowID: WindowID, frame: CGRect, animated: Bool)] = []
        var appliedBatches: [[WindowFrameMutation]] = []
        var latestFramesByWindow: [WindowID: CGRect] = [:]
        var raisedWindows: [WindowID] = []
        var focusedWindows: [WindowID] = []
        var closedWindows: [WindowID] = []
        var shouldFailWrites: Bool = false

        var gateEnabled: Bool = false
        var waitingForBatchEntry: CheckedContinuation<Void, Never>?
        var pendingBatchGate: CheckedContinuation<Void, Never>?
        var inFlightBatchCount: Int = 0
        var maxInFlightBatchCount: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var appliedBatches: [[WindowFrameMutation]] {
        lock.withLock { $0.appliedBatches }
    }

    public var appliedSingleFrames: [(windowID: WindowID, frame: CGRect, animated: Bool)] {
        lock.withLock { $0.appliedSingleFrames }
    }

    public var latestFramesByWindow: [WindowID: CGRect] {
        lock.withLock { $0.latestFramesByWindow }
    }

    public var raisedWindows: [WindowID] {
        lock.withLock { $0.raisedWindows }
    }

    public var focusedWindows: [WindowID] {
        lock.withLock { $0.focusedWindows }
    }

    public var closedWindows: [WindowID] {
        lock.withLock { $0.closedWindows }
    }

    public var maxInFlightBatchCount: Int {
        lock.withLock { $0.maxInFlightBatchCount }
    }

    public func setShouldFailWrites(_ fail: Bool) {
        lock.withLock { $0.shouldFailWrites = fail }
    }

    /// Enables or disables holding inside `applyBatchFrames` until `releaseNextBatchGate()` is called.
    public func setBatchGateEnabled(_ enabled: Bool) {
        let gateToRelease = lock.withLock { state -> CheckedContinuation<Void, Never>? in
            state.gateEnabled = enabled
            if !enabled {
                let pending = state.pendingBatchGate
                state.pendingBatchGate = nil
                return pending
            }
            return nil
        }
        gateToRelease?.resume()
    }

    /// Waits until a caller enters `applyBatchFrames` while the batch gate is enabled.
    public func waitUntilBatchEntered() async {
        let alreadyEntered = lock.withLock { $0.pendingBatchGate != nil }
        if alreadyEntered { return }

        await withCheckedContinuation { continuation in
            let shouldResumeImmediately = lock.withLock { state -> Bool in
                if state.pendingBatchGate != nil {
                    return true
                }
                state.waitingForBatchEntry = continuation
                return false
            }
            if shouldResumeImmediately {
                continuation.resume()
            }
        }
    }

    /// Releases the currently gated `applyBatchFrames` call.
    public func releaseNextBatchGate() {
        let gate = lock.withLock { state -> CheckedContinuation<Void, Never>? in
            let current = state.pendingBatchGate
            state.pendingBatchGate = nil
            return current
        }
        gate?.resume()
    }

    public func applyFrame(_ frame: CGRect, to windowID: WindowID, animated: Bool) async throws -> AXMutationResult {
        let shouldFail = lock.withLock { state -> Bool in
            if state.shouldFailWrites { return true }
            state.appliedSingleFrames.append((windowID, frame, animated))
            state.latestFramesByWindow[windowID] = frame
            return false
        }
        if shouldFail {
            throw AXClientError.cannotComplete(1)
        }
        return AXMutationResult(
            windowID: windowID,
            pid: 1,
            requestedFrame: frame,
            appliedFrame: frame,
            succeeded: true,
            durationNanoseconds: 500
        )
    }

    public func applyBatchFrames(_ mutations: [WindowFrameMutation]) async throws -> [AXMutationResult] {
        let shouldGate = lock.withLock { state -> Bool in
            state.inFlightBatchCount += 1
            state.maxInFlightBatchCount = max(state.maxInFlightBatchCount, state.inFlightBatchCount)
            return state.gateEnabled
        }

        if shouldGate {
            await withCheckedContinuation { continuation in
                let entryWaiter = lock.withLock { state -> CheckedContinuation<Void, Never>? in
                    state.pendingBatchGate = continuation
                    let waiter = state.waitingForBatchEntry
                    state.waitingForBatchEntry = nil
                    return waiter
                }
                entryWaiter?.resume()
            }
        }

        let shouldFail = lock.withLock { state -> Bool in
            state.inFlightBatchCount = max(0, state.inFlightBatchCount - 1)
            if state.shouldFailWrites { return true }
            state.appliedBatches.append(mutations)
            for mutation in mutations {
                state.latestFramesByWindow[mutation.windowID] = mutation.frame
            }
            return false
        }

        if shouldFail {
            throw AXClientError.cannotComplete(1)
        }

        return mutations.map { mutation in
            AXMutationResult(
                windowID: mutation.windowID,
                pid: mutation.pid ?? 1,
                requestedFrame: mutation.frame,
                appliedFrame: mutation.frame,
                succeeded: true,
                durationNanoseconds: 500
            )
        }
    }

    public func raiseWindow(_ windowID: WindowID) async throws {
        lock.withLock { $0.raisedWindows.append(windowID) }
    }

    public func focusWindow(_ windowID: WindowID) async throws {
        lock.withLock { $0.focusedWindows.append(windowID) }
    }

    public func closeWindow(_ windowID: WindowID) async throws {
        lock.withLock { $0.closedWindows.append(windowID) }
    }
}

// MARK: - Eligibility Test Double

public final class FakeWindowLayoutEligibility: WindowLayoutEligibility, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[WindowID: WindowLayoutDisposition]>(initialState: [:])

    public init(_ dispositions: [WindowID: WindowLayoutDisposition] = [:]) {
        lock.withLock { $0 = dispositions }
    }

    public func setDisposition(_ disposition: WindowLayoutDisposition, for windowID: WindowID) {
        lock.withLock { $0[windowID] = disposition }
    }

    public func evaluate(
        _ candidate: WindowLayoutCandidate,
        stageMode: DefaultWindowMode,
        displayStableKey: String?
    ) -> WindowLayoutDecision {
        let disposition = lock.withLock { $0[candidate.windowID] ?? .tile }
        return WindowLayoutDecision(
            disposition: disposition,
            reason: "fake disposition",
            effectiveMode: stageMode,
            targetDisplayStableKey: displayStableKey ?? candidate.displayStableKey
        )
    }
}

// MARK: - Blocking DesktopExposureProviding Double (for CVDisplayLink Concurrency Tests)

public final class BlockingDesktopExposureProvider: DesktopExposureProviding, @unchecked Sendable {
    private struct GatePair: @unchecked Sendable {
        let entered: DispatchSemaphore
        let release: DispatchSemaphore
        let excludedThreadID: UInt?
    }

    private struct State: Sendable {
        var activeState: DesktopExposureState = .none
        var activeGate: GatePair?
        var lastGate: GatePair?
        var observers: [UUID: @Sendable (Bool) -> Void] = [:]
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(initialState: DesktopExposureState = .none) {
        lock.withLock { $0.activeState = initialState }
    }

    public var activeState: DesktopExposureState {
        lock.withLock { $0.activeState }
    }

    public var isExposureActive: Bool {
        let currentThreadID = UInt(bitPattern: pthread_self())
        let (paused, gate) = lock.withLock { state -> (Bool, GatePair?) in
            let paused = state.activeState != .none
            if let activeGate = state.activeGate, activeGate.excludedThreadID != currentThreadID {
                state.activeGate = nil
                return (paused, activeGate)
            }
            return (paused, nil)
        }

        if let gate {
            gate.entered.signal()
            _ = gate.release.wait(timeout: .now() + 10.0)
        }
        return paused
    }

    public func armNextCallbackGate(excludingCurrentThread: Bool = true) {
        let excluded = excludingCurrentThread ? UInt(bitPattern: pthread_self()) : nil
        let pair = GatePair(
            entered: DispatchSemaphore(value: 0),
            release: DispatchSemaphore(value: 0),
            excludedThreadID: excluded
        )
        lock.withLock { state in
            state.activeGate = pair
            state.lastGate = pair
        }
    }

    @discardableResult
    public func waitForCallbackEntry(timeout: TimeInterval = 5.0) -> Bool {
        let pair = lock.withLock { $0.lastGate }
        guard let pair else { return false }
        return pair.entered.wait(timeout: .now() + timeout) == .success
    }

    public func releaseCallbackGate() {
        let pair = lock.withLock { $0.lastGate }
        pair?.release.signal()
    }

    @discardableResult
    public func addObserver(_ observer: @escaping @Sendable (Bool) -> Void) -> UUID {
        let id = UUID()
        lock.withLock { $0.observers[id] = observer }
        return id
    }

    public func removeObserver(_ token: UUID) {
        lock.withLock { _ = $0.observers.removeValue(forKey: token) }
    }
}

// MARK: - M3 Geometry & Monitor Fixtures

public enum M3TestFixtures {
    public static func makeMonitor(
        displayID: CGDirectDisplayID = 1,
        index: Int = 1,
        uuid: String = "PRIMARY-UUID",
        hardwareSerial: String? = "SER001",
        appKitFrame: CGRect = CGRect(x: 0, y: 0, width: 1920, height: 1080),
        appKitVisibleFrame: CGRect = CGRect(x: 0, y: 40, width: 1920, height: 1015),
        primaryDisplayHeight: CGFloat = 1080,
        spacingRule: DisplaySpacingRule = .zero,
        backingScaleFactor: CGFloat = 2.0,
        isMain: Bool = true
    ) -> MonitorSnapshot {
        let safeArea = SafeAreaCalculator.compute(
            appKitFrame: appKitFrame,
            appKitVisibleFrame: appKitVisibleFrame,
            primaryDisplayHeight: primaryDisplayHeight,
            spacing: spacingRule
        )
        return MonitorSnapshot(
            displayID: displayID,
            fingerprint: DisplayFingerprint(
                displayUUID: uuid,
                hardwareSerial: hardwareSerial,
                vendorID: 0x10AC,
                modelID: 0xA001
            ),
            index: index,
            localizedName: "Display \(index)",
            nickname: nil,
            frame: safeArea.cgFrame,
            visibleFrame: safeArea.cgVisibleFrame,
            safeAreaFrame: safeArea.cgSafeArea,
            appKitFrame: safeArea.appKitFrame,
            appKitVisibleFrame: safeArea.appKitVisibleFrame,
            appKitSafeAreaFrame: safeArea.appKitSafeArea,
            spacingRule: spacingRule,
            backingScaleFactor: backingScaleFactor,
            isMain: isMain,
            isBuiltIn: isMain,
            mirroredMasterDisplayID: nil
        )
    }

    public static func makeTempDirectory(prefix: String = "openstage-m3-tests") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}
