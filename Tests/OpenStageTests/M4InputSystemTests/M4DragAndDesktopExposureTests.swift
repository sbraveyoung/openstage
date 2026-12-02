@testable import OpenStageSystem
import CoreGraphics
import Foundation
import os
import Testing

@Suite("M4 Desktop Exposure (Red Line 4) & Drag Coordination")
struct M4DragAndDesktopExposureTests {
    @Test("DesktopExposureMonitor tracks Mission Control, Show Desktop, and Space settle windows with MutableClock")
    func desktopExposureTransitionsAndObservers() {
        let sampler = FakeDesktopExposureSampler(initialState: .none)
        let clock = MutableClock()
        let monitor = DesktopExposureMonitor(
            sampler: sampler,
            spaceTransitionSettleDuration: 0.45,
            now: { clock.now }
        )

        let transitions = BoolTransitionRecorder()
        let token = monitor.addObserver { active in
            transitions.record(active)
        }
        defer { monitor.removeObserver(token) }

        #expect(monitor.isExposureActive == false)
        #expect(monitor.evaluateNow() == false)

        // Dock Mission Control overlay appears
        sampler.setState(.missionControl)
        #expect(monitor.evaluateNow() == true)
        #expect(monitor.isExposureActive == true)
        #expect(monitor.activeState == .missionControl)

        // Overlay dismisses
        sampler.setState(.none)
        #expect(monitor.evaluateNow() == false)
        #expect(monitor.isExposureActive == false)
        #expect(monitor.activeState == .none)

        // Native fullscreen / Space transition settle window
        monitor.notifyActiveSpaceDidChange()
        #expect(monitor.isExposureActive == true)
        #expect(monitor.activeState == .nativeFullscreenTransition)

        clock.advance(by: 0.50)
        #expect(monitor.evaluateNow() == false)
        #expect(monitor.isExposureActive == false)
        #expect(transitions.values == [true, false, true, false])
    }

    @Test("LiveDesktopExposureSampler classifies Dock Mission Control, App Expose, and Show Desktop window dictionaries")
    func liveWindowListClassification() {
        let screens = [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        let regularDockBar: [[String: Any]] = [
            [
                kCGWindowOwnerName as String: "Dock",
                kCGWindowName as String: "Dock",
                kCGWindowLayer as String: 20,
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: CGRect(x: 0, y: 830, width: 1440, height: 70).dictionaryRepresentation
            ]
        ]
        #expect(LiveDesktopExposureSampler.classifyWindowList(regularDockBar, screenBounds: screens) == .none)

        let missionControlList: [[String: Any]] = [
            [
                kCGWindowOwnerName as String: "Dock",
                kCGWindowName as String: "Mission Control",
                kCGWindowLayer as String: 18,
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1440, height: 900).dictionaryRepresentation
            ]
        ]
        #expect(LiveDesktopExposureSampler.classifyWindowList(missionControlList, screenBounds: screens) == .missionControl)

        let showDesktopList: [[String: Any]] = [
            [
                kCGWindowOwnerName as String: "Dock",
                kCGWindowName as String: "Show Desktop",
                kCGWindowLayer as String: 21,
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 1440, height: 900).dictionaryRepresentation
            ]
        ]
        #expect(LiveDesktopExposureSampler.classifyWindowList(showDesktopList, screenBounds: screens) == .showDesktop)
    }

    @Test("TitleBarDragDetector enforces title-bar hit region, border exclusion, and drag hysteresis")
    func titleBarDragDetectorRules() {
        let window = DraggedWindowCandidate(
            windowID: 42,
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            titleBarHeight: 38
        )
        let hitTester = FakeWindowHitTester(windows: [window])
        let detector = TitleBarDragDetector(hitTester: hitTester)

        // Resize border exclusion (within top 6pt) is ignored
        #expect(detector.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 200, y: 103)) == .idle)

        // Window body (below 64pt default titlebar/toolbar) is ignored
        #expect(detector.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 200, y: 180)) == .idle)

        // Valid titlebar press enters candidate, below hysteresis stays candidate, >= 6pt transitions to dragging
        let start = CGPoint(x: 250, y: 120)
        #expect(detector.processPointerEvent(kind: .leftMouseDown, location: start) == .candidate(startLocation: start, window: window))
        #expect(detector.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 253, y: 121)) == .candidate(startLocation: start, window: window))

        let dragPoint = CGPoint(x: 265, y: 125)
        #expect(detector.processPointerEvent(kind: .leftMouseDragged, location: dragPoint) == .dragging(startLocation: start, currentLocation: dragPoint, window: window))
        #expect(detector.processPointerEvent(kind: .leftMouseUp, location: dragPoint) == .idle)
    }

    @Test("DragInteractionCoordinator gates drags during active DesktopExposure and cancels mid-drag on exposure activation (Red Line 4)")
    func dragCoordinatorRedLine4Gating() {
        let window = DraggedWindowCandidate(
            windowID: 77,
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            titleBarHeight: 38
        )
        let hitTester = FakeWindowHitTester(windows: [window])
        let detector = TitleBarDragDetector(hitTester: hitTester)
        let exposure = FakeDesktopExposureProvider(initialState: .missionControl)
        let screenProvider = FakeScreenBoundsProvider(frames: [CGRect(x: 0, y: 0, width: 1440, height: 900)])

        let coordinator = DragInteractionCoordinator(
            detector: detector,
            desktopExposure: exposure,
            screenBoundsProvider: screenProvider,
            edgeTriggerMargin: 20
        )

        let eventsBox = DragEventRecorder()
        let token = coordinator.addListener { eventsBox.append($0) }
        defer { coordinator.removeListener(token) }

        // While Mission Control is active, drags must be suppressed
        _ = coordinator.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 200, y: 120))
        _ = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 240, y: 120))
        #expect(coordinator.isDragging == false)
        #expect(eventsBox.events.isEmpty)

        // Clear exposure, begin drag and move to left screen edge
        exposure.setActiveState(.none)
        _ = coordinator.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 200, y: 120))
        let began = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 220, y: 120))
        #expect(began?.kind == .began)
        #expect(coordinator.isDragging == true)

        let movedToEdge = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 10, y: 300))
        #expect(movedToEdge?.kind == .moved)
        #expect(movedToEdge?.edgeProximity == .left)

        // Activating Show Desktop mid-drag cancels the drag immediately
        exposure.setActiveState(.showDesktop)
        #expect(coordinator.isDragging == false)
        #expect(eventsBox.events.last?.kind == .cancelled)
    }

    @Test("MultitouchDeviceWatcher debounces and refreshes device count through MultitouchFrameProviding")
    func multitouchDeviceWatcherRefresh() {
        let provider = FakeMultitouchFrameProvider(isFrameworkAvailable: true, deviceCount: 1)
        let watcher = MultitouchDeviceWatcher(frameProvider: provider, debounceInterval: 0)
        let countBox = IntRecorder()
        watcher.start { countBox.record($0) }
        #expect(watcher.isTrackpadConnected == true)

        provider.setDeviceCount(2)
        let updated = watcher.performRefreshNow()
        #expect(updated == 2)
        #expect(watcher.connectedDeviceCount == 2)
        #expect(provider.refreshCount == 1)
        #expect(countBox.values == [2])

        watcher.stop()
    }

    @Test("DragInteractionCoordinator rejects stale drag when DesktopExposure activates between screenFrames and lock (Red Line 4)")
    func dragCoordinatorRedLine4ConcurrentExposureRaceSuppressesBegan() {
        let window = DraggedWindowCandidate(
            windowID: 88,
            frame: CGRect(x: 100, y: 100, width: 600, height: 400),
            titleBarHeight: 38
        )
        let hitTester = FakeWindowHitTester(windows: [window])
        let detector = TitleBarDragDetector(hitTester: hitTester)
        let exposure = FakeDesktopExposureProvider(initialState: .none)
        let armed = OSAllocatedUnfairLock<Bool>(initialState: false)
        let screenProvider = HookedScreenBoundsProvider(
            frames: [CGRect(x: 0, y: 0, width: 1440, height: 900)]
        ) {
            let shouldTrigger = armed.withLock { flag -> Bool in
                guard flag else { return false }
                flag = false
                return true
            }
            if shouldTrigger {
                // Simulates Mission Control activating concurrently after detector.processPointerEvent
                // and inside screenFrames(), right before DragInteractionCoordinator acquires lock.
                exposure.setActiveState(.missionControl)
            }
        }

        let coordinator = DragInteractionCoordinator(
            detector: detector,
            desktopExposure: exposure,
            screenBoundsProvider: screenProvider,
            edgeTriggerMargin: 20
        )

        let eventsBox = DragEventRecorder()
        let token = coordinator.addListener { eventsBox.append($0) }
        defer { coordinator.removeListener(token) }

        _ = coordinator.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 200, y: 120))
        armed.withLock { $0 = true }
        let dragged = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 230, y: 120))

        #expect(exposure.isExposureActive == true)
        #expect(dragged == nil)
        #expect(coordinator.isDragging == false)
        #expect(eventsBox.events.isEmpty)
        #expect(detector.currentPhase == .idle)
    }
}

private struct HookedScreenBoundsProvider: ScreenBoundsProviding, Sendable {
    let frames: [CGRect]
    let onScreenFrames: @Sendable () -> Void

    func screenFrames() -> [CGRect] {
        onScreenFrames()
        return frames
    }
}

private final class BoolTransitionRecorder: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[Bool]>(initialState: [])
    func record(_ value: Bool) { lock.withLock { $0.append(value) } }
    var values: [Bool] { lock.withLock { $0 } }
}

private final class IntRecorder: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[Int]>(initialState: [])
    func record(_ value: Int) { lock.withLock { $0.append(value) } }
    var values: [Int] { lock.withLock { $0 } }
}

private final class DragEventRecorder: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[DragInteractionEvent]>(initialState: [])
    func append(_ event: DragInteractionEvent) { lock.withLock { $0.append(event) } }
    var events: [DragInteractionEvent] { lock.withLock { $0 } }
}
