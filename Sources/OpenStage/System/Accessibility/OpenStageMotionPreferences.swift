import AppKit
import Foundation
import os

/// Thread-safe cache and testing seam for macOS "Reduce Motion" (`accessibilityDisplayShouldReduceMotion`).
public enum OpenStageMotionPreferences {
    private struct ObserverBox: @unchecked Sendable {
        let token: NSObjectProtocol
    }

    private struct State: Sendable {
        var isObserving: Bool = false
        var isPrimed: Bool = false
        var cachedShouldReduceMotion: Bool = false
        var testingOverride: Bool?
        var observer: ObserverBox?
    }

    private static let stateLock = OSAllocatedUnfairLock(initialState: State())

    /// Returns `true` when Reduce Motion is enabled via test override or macOS Accessibility settings.
    public static var shouldReduceMotion: Bool {
        let snapshot = stateLock.withLock { state in
            (state.testingOverride, state.isPrimed, state.cachedShouldReduceMotion)
        }
        if let override = snapshot.0 {
            return override
        }
        if snapshot.1 {
            return snapshot.2
        }
        if Thread.isMainThread {
            let live = MainActor.assumeIsolated {
                NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
            stateLock.withLock { state in
                state.cachedShouldReduceMotion = live
                state.isPrimed = true
            }
            return live
        }
        return snapshot.2
    }

    /// Primes the cached value and subscribes to live macOS display accessibility option changes.
    @MainActor
    public static func startObserving() {
        let current = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let alreadyObserving = stateLock.withLock { state -> Bool in
            state.cachedShouldReduceMotion = current
            state.isPrimed = true
            if state.isObserving {
                return true
            }
            state.isObserving = true
            return false
        }
        guard !alreadyObserving else { return }

        let token = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: nil
        ) { _ in
            refreshFromWorkspace()
        }
        let boxed = ObserverBox(token: token)
        let previous = stateLock.withLock { state -> ObserverBox? in
            guard state.isObserving else { return boxed }
            let old = state.observer
            state.observer = boxed
            return old
        }
        if let previous {
            NSWorkspace.shared.notificationCenter.removeObserver(previous.token)
        }
    }

    /// Stops observing display accessibility notifications (primarily for clean shutdown/tests).
    public static func stopObserving() {
        let observer = stateLock.withLock { state -> ObserverBox? in
            state.isObserving = false
            let existing = state.observer
            state.observer = nil
            return existing
        }
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer.token)
        }
    }

    /// Deterministic override hook for unit and E2E tests (always reset to `nil` in `defer`).
    public static func setOverrideForTesting(_ override: Bool?) {
        stateLock.withLock { state in
            state.testingOverride = override
        }
    }

    private static func refreshFromWorkspace() {
        if Thread.isMainThread {
            let value = MainActor.assumeIsolated {
                NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
            stateLock.withLock { state in
                state.cachedShouldReduceMotion = value
                state.isPrimed = true
            }
        } else {
            Task { @MainActor in
                let value = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                stateLock.withLock { state in
                    state.cachedShouldReduceMotion = value
                    state.isPrimed = true
                }
            }
        }
    }
}
