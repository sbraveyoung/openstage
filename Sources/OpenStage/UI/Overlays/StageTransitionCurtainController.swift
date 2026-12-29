import AppKit
import CoreGraphics
import Foundation
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import QuartzCore
import os

/// Holds a single 5K Retina snapshot frame per participating display in a borderless click-through
/// `NSWindow` strictly below the macOS Menu Bar while `StageManager` performs `unhide` / `hide` /
/// `edgePark` / TabBar replacement behind it, dissolving cleanly once incoming windows are ready.
@MainActor
public final class StageTransitionCurtainController {
    private struct UnsafeWindowSendableBox: @unchecked Sendable {
        let windows: [NSWindow]
    }

    private struct TeardownBox: @unchecked Sendable {
        var windowsByDisplayID: [CGDirectDisplayID: NSWindow] = [:]
        var releaseTask: Task<Void, Never>?
        var watchdogTask: Task<Void, Never>?
        var fadeTask: Task<Void, Never>?
    }

    public private(set) var isPresented: Bool = false

    private let capturer: any DisplaySnapshotCapturing
    private let orderPanelsOnScreen: Bool
    private let reduceMotionProvider: @MainActor () -> Bool
    private let windowInfosLookup: @Sendable ([WindowID]) -> [WindowID: WindowServerWindowInfo]
    private let maxLifetime: TimeInterval
    private let fadeDuration: TimeInterval

    private let teardownLock = OSAllocatedUnfairLock<TeardownBox>(initialState: TeardownBox())
    private var windowsByDisplayID: [CGDirectDisplayID: NSWindow] = [:] {
        didSet {
            let copy = windowsByDisplayID
            teardownLock.withLock { $0.windowsByDisplayID = copy }
        }
    }
    private var presentedDisplayIDs: Set<CGDirectDisplayID> = []
    private var releaseTask: Task<Void, Never>? {
        didSet {
            let copy = releaseTask
            teardownLock.withLock { $0.releaseTask = copy }
        }
    }
    private var watchdogTask: Task<Void, Never>? {
        didSet {
            let copy = watchdogTask
            teardownLock.withLock { $0.watchdogTask = copy }
        }
    }
    private var fadeTask: Task<Void, Never>? {
        didSet {
            let copy = fadeTask
            teardownLock.withLock { $0.fadeTask = copy }
        }
    }
    private var generation: UInt64 = 0

    public init(
        capturer: any DisplaySnapshotCapturing = LiveDisplaySnapshotCapturer(),
        orderPanelsOnScreen: Bool = true,
        reduceMotionProvider: @escaping @MainActor () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        },
        windowInfosLookup: @escaping @Sendable ([WindowID]) -> [WindowID: WindowServerWindowInfo] = {
            WindowServerWindowQuery.windowInfos(for: $0)
        },
        maxLifetime: TimeInterval = 0.45,
        fadeDuration: TimeInterval = 0.05
    ) {
        self.capturer = capturer
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.reduceMotionProvider = reduceMotionProvider
        self.windowInfosLookup = windowInfosLookup
        self.maxLifetime = max(0.05, maxLifetime)
        self.fadeDuration = max(0.0, fadeDuration)
    }

    deinit {
        let taken = teardownLock.withLock { state -> TeardownBox in
            let prev = state
            state = TeardownBox()
            return prev
        }
        taken.releaseTask?.cancel()
        taken.watchdogTask?.cancel()
        taken.fadeTask?.cancel()
        let windows = Array(taken.windowsByDisplayID.values)
        guard !windows.isEmpty else { return }
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                for window in windows {
                    window.orderOut(nil)
                    window.contentView = nil
                    window.close()
                }
            }
        } else {
            let box = UnsafeWindowSendableBox(windows: windows)
            Task { @MainActor in
                for window in box.windows {
                    window.orderOut(nil)
                    window.contentView = nil
                    window.close()
                }
            }
        }
    }

    /// Captures all participating displays below the Menu Bar concurrently and presents the pooled
    /// curtain windows synchronously. On rapid back-to-back switches while already presented, reuses
    /// the current frame in 0ms instead of capturing an intermediate transition frame.
    @discardableResult
    public func captureAndPresent(
        monitors: [MonitorSnapshot],
        primaryDisplayHeight: CGFloat
    ) async -> Bool {
        let nonMirrored = monitors.filter { !$0.isMirrored }
        let targetMonitors = nonMirrored.isEmpty ? monitors : nonMirrored
        guard !targetMonitors.isEmpty else {
            return false
        }

        let targetDisplayIDs = Set(targetMonitors.map(\.displayID))
        let monitorsToCapture: [MonitorSnapshot]
        if isPresented {
            monitorsToCapture = targetMonitors.filter { !presentedDisplayIDs.contains($0.displayID) }
        } else {
            monitorsToCapture = targetMonitors
        }

        if isPresented && monitorsToCapture.isEmpty {
            generation &+= 1
            releaseTask?.cancel()
            releaseTask = nil
            fadeTask?.cancel()
            fadeTask = nil
            resetCurtainOpacityToOpaque()
            armWatchdog(expectedGeneration: generation)
            return true
        }

        guard capturer.hasPermission else {
            if isPresented {
                dismissImmediately()
            }
            return false
        }

        generation &+= 1
        let captureGeneration = generation

        let specs: [(displayID: CGDirectDisplayID, cgRect: CGRect, appKitRect: CGRect)] = monitorsToCapture.map { monitor in
            let topY = max(monitor.frame.minY, monitor.visibleFrame.minY)
            let cgRect = CGRect(
                x: monitor.frame.minX,
                y: topY,
                width: max(1, monitor.frame.width),
                height: max(1, monitor.frame.maxY - topY)
            )
            let appKitRect = SafeAreaCalculator.toAppKitCoordinates(
                cgRect,
                primaryDisplayHeight: primaryDisplayHeight
            )
            return (displayID: monitor.displayID, cgRect: cgRect, appKitRect: appKitRect)
        }

        let capturer = self.capturer
        let captured = await withTaskGroup(of: (CGDirectDisplayID, CGImage?)?.self) { group in
            for spec in specs {
                group.addTask {
                    let img = await capturer.captureRect(spec.cgRect)
                    return (spec.displayID, img)
                }
            }
            var map: [CGDirectDisplayID: CGImage] = [:]
            for await item in group {
                if let item, let image = item.1 {
                    map[item.0] = image
                }
            }
            return map
        }

        guard captureGeneration == generation else {
            return isPresented
        }
        guard captured.count == specs.count else {
            if isPresented {
                dismissImmediately()
            }
            return false
        }

        releaseTask?.cancel()
        releaseTask = nil
        fadeTask?.cancel()
        fadeTask = nil

        let keptDisplayIDs = isPresented ? presentedDisplayIDs.intersection(targetDisplayIDs) : []
        let nextPresentedDisplayIDs = keptDisplayIDs.union(specs.map(\.displayID))

        if orderPanelsOnScreen {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for displayID in keptDisplayIDs {
                if let layer = windowsByDisplayID[displayID]?.contentView?.layer {
                    layer.removeAllAnimations()
                    layer.opacity = 1.0
                }
            }
            for spec in specs {
                guard let image = captured[spec.displayID] else { continue }
                let window = ensureCurtainWindow(displayID: spec.displayID, frame: spec.appKitRect)
                window.setFrame(spec.appKitRect, display: false)
                if let contentView = window.contentView {
                    contentView.frame = NSRect(origin: .zero, size: spec.appKitRect.size)
                    contentView.wantsLayer = true
                    if let layer = contentView.layer {
                        layer.removeAllAnimations()
                        layer.contents = image
                        layer.contentsGravity = .resize
                        layer.opacity = 1.0
                    }
                }
                window.orderFrontRegardless()
            }
            for (displayID, window) in windowsByDisplayID where !nextPresentedDisplayIDs.contains(displayID) {
                window.orderOut(nil)
            }
            CATransaction.commit()
            CATransaction.flush()
        }

        presentedDisplayIDs = nextPresentedDisplayIDs
        isPresented = true
        armWatchdog(expectedGeneration: captureGeneration)
        return true
    }

    /// Polls WindowServer readiness for `expectedVisibleWindowIDs` (including checking non-parked
    /// frames when `usedEdgePark == true`), waits a 1-frame settle cushion, then dissolves cleanly.
    public func releaseWhenReady(
        expectedVisibleWindowIDs: Set<WindowID>,
        expectedHiddenOrParkedWindowIDs: Set<WindowID> = [],
        hasInFlightReopen: Bool,
        usedEdgePark: Bool,
        monitorBounds: [CGRect]
    ) {
        guard isPresented else { return }
        releaseTask?.cancel()
        releaseTask = nil
        fadeTask?.cancel()
        fadeTask = nil

        let expectedGeneration = generation
        let maxWaitMs = hasInFlightReopen ? 320 : 160
        let pollIntervalMs = 10
        let lookup = self.windowInfosLookup
        let visibleTargetIDs = Array(expectedVisibleWindowIDs)
        let hiddenTargetIDs = Array(expectedHiddenOrParkedWindowIDs)
        let allPollIDs = Array(expectedVisibleWindowIDs.union(expectedHiddenOrParkedWindowIDs))

        releaseTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.generation == expectedGeneration {
                    self.releaseTask = nil
                }
            }
            if !allPollIDs.isEmpty {
                let startUptime = ProcessInfo.processInfo.systemUptime
                let maxWaitSeconds = TimeInterval(maxWaitMs) / 1000.0
                while !Task.isCancelled && self.generation == expectedGeneration {
                    let infos = lookup(allPollIDs)
                    let allVisibleReady = visibleTargetIDs.allSatisfy { wid in
                        guard let info = infos[wid] else { return false }
                        guard info.layer == 0, info.isOnscreen, info.alpha >= 0.05 else {
                            return false
                        }
                        if usedEdgePark,
                           !monitorBounds.isEmpty,
                           LiveWindowFrameParker.isFrameCornerParked(info.frame, in: monitorBounds) {
                            return false
                        }
                        return true
                    }
                    let allHiddenOrParkedReady = hiddenTargetIDs.allSatisfy { wid in
                        guard let info = infos[wid] else { return true }
                        if !info.isOnscreen || info.alpha < 0.05 {
                            return true
                        }
                        if !monitorBounds.isEmpty,
                           LiveWindowFrameParker.isFrameCornerParked(info.frame, in: monitorBounds) {
                            return true
                        }
                        return false
                    }
                    if allVisibleReady && allHiddenOrParkedReady {
                        break
                    }
                    if (ProcessInfo.processInfo.systemUptime - startUptime) >= maxWaitSeconds {
                        break
                    }
                    try? await Task.sleep(for: .milliseconds(pollIntervalMs))
                }
            }
            guard !Task.isCancelled, self.generation == expectedGeneration else { return }
            try? await Task.sleep(for: .milliseconds(16))
            guard !Task.isCancelled, self.generation == expectedGeneration else { return }
            self.dissolveAndOrderOut(expectedGeneration: expectedGeneration)
        }
    }

    public func dismissImmediately() {
        generation &+= 1
        releaseTask?.cancel()
        releaseTask = nil
        watchdogTask?.cancel()
        watchdogTask = nil
        fadeTask?.cancel()
        fadeTask = nil
        if orderPanelsOnScreen {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for window in windowsByDisplayID.values {
                window.contentView?.layer?.removeAllAnimations()
                window.contentView?.layer?.contents = nil
                window.orderOut(nil)
            }
            CATransaction.commit()
        }
        presentedDisplayIDs.removeAll()
        isPresented = false
    }

    public func teardown() {
        dismissImmediately()
        let windows = Array(windowsByDisplayID.values)
        windowsByDisplayID.removeAll()
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
            window.close()
        }
    }

    private func armWatchdog(expectedGeneration: UInt64) {
        watchdogTask?.cancel()
        let lifetime = self.maxLifetime
        watchdogTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(lifetime))
            guard let self,
                  !Task.isCancelled,
                  self.generation == expectedGeneration,
                  self.isPresented else {
                return
            }
            self.dismissImmediately()
        }
    }

    private func resetCurtainOpacityToOpaque() {
        guard orderPanelsOnScreen else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for window in windowsByDisplayID.values {
            window.contentView?.layer?.removeAllAnimations()
            window.contentView?.layer?.opacity = 1.0
        }
        CATransaction.commit()
    }

    private func dissolveAndOrderOut(expectedGeneration: UInt64) {
        guard generation == expectedGeneration, isPresented else { return }
        if !orderPanelsOnScreen || reduceMotionProvider() || fadeDuration <= 0.001 {
            dismissImmediately()
            return
        }
        let duration = fadeDuration
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for displayID in presentedDisplayIDs {
            guard let layer = windowsByDisplayID[displayID]?.contentView?.layer else { continue }
            layer.removeAllAnimations()
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = layer.presentation()?.opacity ?? layer.opacity
            fade.toValue = 0.0
            fade.duration = duration
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.fillMode = .forwards
            fade.isRemovedOnCompletion = false
            layer.opacity = 0.0
            layer.add(fade, forKey: "curtainFadeOut")
        }
        CATransaction.commit()

        fadeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(duration + 0.01))
            guard let self,
                  !Task.isCancelled,
                  self.generation == expectedGeneration else {
                return
            }
            self.dismissImmediately()
        }
    }

    private func ensureCurtainWindow(displayID: CGDirectDisplayID, frame: NSRect) -> NSWindow {
        if let existing = windowsByDisplayID[displayID] {
            return existing
        }
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.sharingType = .none
        window.animationBehavior = .none
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.level = NSWindow.Level(rawValue: NSWindow.Level.popUpMenu.rawValue + 2)
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenNone]
        let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
        view.wantsLayer = true
        window.contentView = view
        windowsByDisplayID[displayID] = window
        return window
    }
}
