import AppKit
import Foundation
import os

// MARK: - ActivationPolicyCoordinator (P3-3)

/// Reference-counted coordinator cleanly switching `NSApp` between `.accessory` (background menu-bar app)
/// and `.regular` (Dock icon visible while Settings / Onboarding / AIStaging windows are open) (P3-3).
@MainActor
public final class ActivationPolicyCoordinator {
    private var openInteractiveWindowTokens: Set<String> = []
    private let applyPolicy: (NSApplication.ActivationPolicy) -> Void

    public var currentPolicy: NSApplication.ActivationPolicy {
        openInteractiveWindowTokens.isEmpty ? .accessory : .regular
    }

    public var activeWindowCount: Int {
        openInteractiveWindowTokens.count
    }

    public init(
        applyPolicy: ((NSApplication.ActivationPolicy) -> Void)? = nil
    ) {
        self.applyPolicy = applyPolicy ?? { policy in
            _ = NSApp?.setActivationPolicy(policy)
        }
    }

    public func acquireRegularPolicy(token: String) {
        let wasEmpty = openInteractiveWindowTokens.isEmpty
        openInteractiveWindowTokens.insert(token)
        if wasEmpty {
            applyPolicy(.regular)
        }
    }

    public func releaseRegularPolicy(token: String) {
        guard openInteractiveWindowTokens.remove(token) != nil else { return }
        if openInteractiveWindowTokens.isEmpty {
            applyPolicy(.accessory)
        }
    }
}

// MARK: - InputResponsivenessMonitor (P3-3)

public struct InputResponsivenessSample: Sendable, Equatable {
    public let latencySeconds: TimeInterval
    public let timestamp: TimeInterval
    public let isDegraded: Bool

    public init(latencySeconds: TimeInterval, timestamp: TimeInterval, isDegraded: Bool) {
        self.latencySeconds = latencySeconds
        self.timestamp = timestamp
        self.isDegraded = isDegraded
    }
}

/// Lightweight watchdog measuring main-thread dispatch / EventTap responsiveness so stalls are detected
/// and logged without blocking the UI thread (P3-3).
public final class InputResponsivenessMonitor: @unchecked Sendable {
    private struct State: Sendable {
        var isRunning: Bool = false
        var lastSample: InputResponsivenessSample?
        var degradedCount: Int = 0
        var timer: DispatchSourceTimer?
    }

    private let lock = OSAllocatedUnfairLock<State>(initialState: State())
    public let degradedThresholdSeconds: TimeInterval
    public let probeIntervalSeconds: TimeInterval
    private let onDegraded: (@Sendable (InputResponsivenessSample) -> Void)?

    public init(
        degradedThresholdSeconds: TimeInterval = 0.25,
        probeIntervalSeconds: TimeInterval = 5.0,
        onDegraded: (@Sendable (InputResponsivenessSample) -> Void)? = nil
    ) {
        self.degradedThresholdSeconds = max(0.05, degradedThresholdSeconds)
        self.probeIntervalSeconds = max(0.5, probeIntervalSeconds)
        self.onDegraded = onDegraded
    }

    deinit {
        stop()
    }

    public var lastSample: InputResponsivenessSample? {
        lock.withLock { $0.lastSample }
    }

    public var degradedCount: Int {
        lock.withLock { $0.degradedCount }
    }

    public func recordSample(latencySeconds: TimeInterval, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> InputResponsivenessSample {
        let clamped = max(0, latencySeconds)
        let degraded = clamped >= degradedThresholdSeconds
        let sample = InputResponsivenessSample(
            latencySeconds: clamped,
            timestamp: now,
            isDegraded: degraded
        )
        lock.withLock { state in
            state.lastSample = sample
            if degraded {
                state.degradedCount += 1
            }
        }
        if degraded {
            onDegraded?(sample)
        }
        return sample
    }

    public func start() {
        let queue = DispatchQueue(label: "com.openstage.input-responsiveness", qos: .utility)
        lock.withLock { state in
            guard !state.isRunning else { return }
            state.isRunning = true
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(
                deadline: .now() + probeIntervalSeconds,
                repeating: probeIntervalSeconds,
                leeway: .milliseconds(200)
            )
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                let sentAt = ProcessInfo.processInfo.systemUptime
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    let latency = ProcessInfo.processInfo.systemUptime - sentAt
                    _ = self.recordSample(latencySeconds: latency)
                }
            }
            state.timer = timer
            timer.resume()
        }
    }

    public func stop() {
        let timer = lock.withLock { state -> DispatchSourceTimer? in
            state.isRunning = false
            let existing = state.timer
            state.timer = nil
            return existing
        }
        timer?.cancel()
    }
}
