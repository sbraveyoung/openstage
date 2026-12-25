@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import os
import Testing

private final class InAppDragEventRecorder: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[DragInteractionEvent]>(initialState: [])

    func append(_ event: DragInteractionEvent) {
        lock.withLock { $0.append(event) }
    }

    var events: [DragInteractionEvent] {
        lock.withLock { $0 }
    }
}

private final class MutableLiveFrameStore: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<[UInt32: CGRect]>

    init(_ initial: [UInt32: CGRect] = [:]) {
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    func setFrame(_ frame: CGRect, for windowID: UInt32) {
        lock.withLock { $0[windowID] = frame }
    }

    func frame(for windowID: UInt32) -> CGRect? {
        lock.withLock { $0[windowID] }
    }
}

private final class MutableUptimeClock: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<TimeInterval>

    init(_ initial: TimeInterval = 100.0) {
        self.lock = OSAllocatedUnfairLock(initialState: initial)
    }

    var now: TimeInterval {
        lock.withLock { $0 }
    }

    func advance(by delta: TimeInterval) {
        lock.withLock { $0 += delta }
    }
}

@Suite("In-App Tab Drag Suppression & TabStack Self-Pane Guard", .serialized)
struct InAppTabDragSuppressionTests {
    @Test("T1: Dragging an in-app tab across a stationary window titlebar band never triggers window drag")
    func stationaryInAppTabDragNeverTriggersDrag() {
        let paseoWID: UInt32 = 14729
        let initialFrame = CGRect(x: 910, y: 60, width: 1650, height: 1380)
        let candidate = DraggedWindowCandidate(windowID: paseoWID, frame: initialFrame)
        let hitTester = FakeWindowHitTester(windows: [candidate])
        let frameStore = MutableLiveFrameStore([paseoWID: initialFrame])
        let clock = MutableUptimeClock(100.0)
        let detector = TitleBarDragDetector(
            hitTester: hitTester,
            configuration: TitleBarDragConfiguration(liveFrameProbeMinInterval: 0.012),
            liveWindowFrameProvider: { wid in frameStore.frame(for: wid) },
            uptimeProvider: { clock.now }
        )
        let exposure = FakeDesktopExposureProvider(initialState: .none)
        let coordinator = DragInteractionCoordinator(
            detector: detector,
            desktopExposure: exposure,
            screenBoundsProvider: FakeScreenBoundsProvider(frames: [CGRect(x: 0, y: 0, width: 2560, height: 1440)])
        )
        let recorder = InAppDragEventRecorder()
        let token = coordinator.addListener { event in recorder.append(event) }
        defer { coordinator.removeListener(token) }

        let downPoint = CGPoint(x: 1050, y: 82)
        let p1 = detector.processPointerEvent(kind: .leftMouseDown, location: downPoint)
        #expect(p1 == .candidate(startLocation: downPoint, window: candidate))

        // Drag horizontally inside Paseo's internal tab bar, up into OpenStage's tab bar strip,
        // and over into sibling pane — Paseo OS window stays stationary on WindowServer.
        clock.advance(by: 0.02)
        let drag1 = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 1280, y: 82))
        #expect(drag1 == nil)
        #expect(detector.currentPhase == .candidate(startLocation: downPoint, window: candidate))

        clock.advance(by: 0.02)
        let drag2 = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 1280, y: 38))
        #expect(drag2 == nil)
        #expect(detector.currentPhase == .candidate(startLocation: downPoint, window: candidate))

        clock.advance(by: 0.02)
        let drag3 = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 400, y: 200))
        #expect(drag3 == nil)
        #expect(detector.currentPhase == .candidate(startLocation: downPoint, window: candidate))

        let up = coordinator.processPointerEvent(kind: .leftMouseUp, location: CGPoint(x: 400, y: 200))
        #expect(up == nil)
        #expect(detector.currentPhase == .idle)
        #expect(coordinator.isDragging == false)
        #expect(recorder.events.isEmpty)
    }

    @Test("T2: Genuine OS titlebar drag transitions to dragging once live window origin moves")
    func genuineWindowMoveTransitionsToDragging() {
        let paseoWID: UInt32 = 14729
        let initialFrame = CGRect(x: 910, y: 60, width: 1650, height: 1380)
        let movedFrame = CGRect(x: 924, y: 68, width: 1650, height: 1380)
        let hitTester = FakeWindowHitTester(windows: [DraggedWindowCandidate(windowID: paseoWID, frame: initialFrame)])
        let frameStore = MutableLiveFrameStore([paseoWID: initialFrame])
        let clock = MutableUptimeClock(200.0)
        let detector = TitleBarDragDetector(
            hitTester: hitTester,
            configuration: TitleBarDragConfiguration(liveFrameProbeMinInterval: 0.012),
            liveWindowFrameProvider: { wid in frameStore.frame(for: wid) },
            uptimeProvider: { clock.now }
        )
        let exposure = FakeDesktopExposureProvider(initialState: .none)
        let coordinator = DragInteractionCoordinator(
            detector: detector,
            desktopExposure: exposure,
            screenBoundsProvider: FakeScreenBoundsProvider(frames: [CGRect(x: 0, y: 0, width: 2560, height: 1440)])
        )
        let recorder = InAppDragEventRecorder()
        let token = coordinator.addListener { event in recorder.append(event) }
        defer { coordinator.removeListener(token) }

        let downPoint = CGPoint(x: 1120, y: 80)
        let downEvent = coordinator.processPointerEvent(kind: .leftMouseDown, location: downPoint)
        #expect(downEvent == nil)

        // Frame 1: pointer crosses 6pt threshold, OS window frame still stationary -> stays .candidate
        clock.advance(by: 0.02)
        let dragStill = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 1128, y: 82))
        #expect(dragStill == nil)
        #expect(coordinator.isDragging == false)

        // Frame 2: WindowServer reports OS window actually moved -> emits .began
        clock.advance(by: 0.02)
        frameStore.setFrame(movedFrame, for: paseoWID)
        let dragBegan = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 1134, y: 88))
        #expect(dragBegan?.kind == .began)
        #expect(dragBegan?.window.frame == movedFrame)
        #expect(coordinator.isDragging == true)

        clock.advance(by: 0.02)
        let dragMoved = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 1160, y: 110))
        #expect(dragMoved?.kind == .moved)

        let dragEnded = coordinator.processPointerEvent(kind: .leftMouseUp, location: CGPoint(x: 1160, y: 110))
        #expect(dragEnded?.kind == .ended)
        #expect(coordinator.isDragging == false)
        let kinds = recorder.events.map(\.kind)
        #expect(kinds == [.began, .moved, .ended])
    }

    @Test("T3: Top-edge resize changes window size alongside origin and resets detector without emitting drag events")
    func topEdgeWindowResizeResetsWithoutEmittingDrag() {
        let paseoWID: UInt32 = 14729
        let initialFrame = CGRect(x: 910, y: 60, width: 1650, height: 1380)
        let resizedFrame = CGRect(x: 910, y: 44, width: 1650, height: 1396)
        let hitTester = FakeWindowHitTester(windows: [DraggedWindowCandidate(windowID: paseoWID, frame: initialFrame)])
        let frameStore = MutableLiveFrameStore([paseoWID: initialFrame])
        let clock = MutableUptimeClock(300.0)
        let detector = TitleBarDragDetector(
            hitTester: hitTester,
            configuration: TitleBarDragConfiguration(liveFrameProbeMinInterval: 0.012),
            liveWindowFrameProvider: { wid in frameStore.frame(for: wid) },
            uptimeProvider: { clock.now }
        )
        let exposure = FakeDesktopExposureProvider(initialState: .none)
        let coordinator = DragInteractionCoordinator(
            detector: detector,
            desktopExposure: exposure,
            screenBoundsProvider: FakeScreenBoundsProvider(frames: [CGRect(x: 0, y: 0, width: 2560, height: 1440)])
        )
        let recorder = InAppDragEventRecorder()
        let token = coordinator.addListener { event in recorder.append(event) }
        defer { coordinator.removeListener(token) }

        _ = coordinator.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 1200, y: 72))
        clock.advance(by: 0.02)
        frameStore.setFrame(resizedFrame, for: paseoWID)

        let drag1 = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 1200, y: 56))
        #expect(drag1 == nil)
        #expect(detector.currentPhase == .idle)

        clock.advance(by: 0.02)
        let drag2 = coordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 1200, y: 40))
        #expect(drag2 == nil)
        #expect(detector.currentPhase == .idle)
        #expect(coordinator.isDragging == false)
        #expect(recorder.events.isEmpty)
    }

    @Test("T4: Self-pane TabStack drag suppresses orange locked-structure frosted overlay while sibling-pane drop remains active")
    @MainActor
    func selfPaneTabStackDragSuppressesOrangeOverlayAndAllowsSiblingDrop() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.bentoTabBarPlacement = .top
        container.preferencesStore.bentoReserveTabBarSpace = true

        let pane1ID = UUID()
        let pane2ID = UUID()
        let lockedPreset = BentoPreset(
            id: UUID(),
            name: "Focus + Sidebar (65/35) 副本",
            isBuiltIn: false,
            isLockedStructure: true,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.65,
                first: .pane(id: pane1ID, title: "Main Focus", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: pane2ID, title: "Sidebar", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )

        let pidEditor: pid_t = 9610
        let pidPaseo: pid_t = 9611
        let pidRex: pid_t = 9612
        let wEditor = WindowID(96101)
        let wPaseo = WindowID(96111)
        let wRex = WindowID(96121)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidEditor, bundleIdentifier: "dev.herdr.app", localizedName: "Herdr", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidPaseo, bundleIdentifier: "sh.paseo.desktop", localizedName: "Paseo", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidRex, bundleIdentifier: "com.superlogical.rex", localizedName: "Rex", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wEditor, pid: pidEditor, title: "Editor", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 60, width: 900, height: 800), isMain: true, isFocused: false)
        ], for: pidEditor)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPaseo, pid: pidPaseo, title: "Paseo", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 910, y: 60, width: 520, height: 800), isMain: true, isFocused: true)
        ], for: pidPaseo)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wRex, pid: pidRex, title: "Rex", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 910, y: 60, width: 520, height: 800), isMain: true, isFocused: false)
        ], for: pidRex)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        await Task.yield()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        try container.tabbedPresetStore.upsertPreset(lockedPreset, persist: false)
        try container.tabbedPresetStore.assignPreset(lockedPreset.id, to: stageID, persist: false)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            pane1ID: BentoPaneRuntimeState(id: pane1ID, title: "Main Focus", windowIDs: [wEditor], activeTabIndex: 0),
            pane2ID: BentoPaneRuntimeState(id: pane2ID, title: "Sidebar", windowIDs: [wPaseo, wRex], activeTabIndex: 0)
        ]
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let overlay = container.presetPaneTabOverlayController
        let dropOverlay = container.tabStackDropOverlayController
        let pane1Frame = try #require(overlay.paneFramesCGByID[pane1ID])
        let pane2Frame = try #require(overlay.paneFramesCGByID[pane2ID])
        let paseoCandidate = DraggedWindowCandidate(windowID: wPaseo.rawValue, frame: pane2Frame)

        // 1. Locked preset: dragging Paseo near top edge of its own pane2 MUST NOT show orange locked overlay.
        let selfTopEdge = CGPoint(x: pane2Frame.midX, y: pane2Frame.minY + 36)
        container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: selfTopEdge,
                startLocation: CGPoint(x: pane2Frame.minX + 120, y: pane2Frame.minY + 36),
                window: paseoCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(dropOverlay.activeModel == nil)
        #expect(overlay.dropHighlights[pane2ID] == nil)

        // 2. Locked preset: dragging Paseo inside center of its own pane2 MUST NOT show Join-as-Tab overlay.
        let selfCenter = CGPoint(x: pane2Frame.midX, y: pane2Frame.midY)
        container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: selfCenter,
                startLocation: CGPoint(x: pane2Frame.minX + 120, y: pane2Frame.minY + 36),
                window: paseoCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(dropOverlay.activeModel == nil)
        #expect(overlay.dropHighlights[pane2ID] == nil)

        // Releasing over self-pane leaves Paseo in pane2 cleanly.
        container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: selfCenter,
                startLocation: CGPoint(x: pane2Frame.minX + 120, y: pane2Frame.minY + 36),
                window: paseoCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        try? await Task.sleep(for: .milliseconds(50))
        let pane2IDsAfterSelfDrop = container.bentoPaneStatesByStageDisplay[sdKey]?[pane2ID]?.windowIDs
        #expect(pane2IDsAfterSelfDrop == [wPaseo, wRex])

        // 3. Dragging Paseo into sibling pane1 center MUST still preview Join as Tab on pane1.
        let siblingCenter = CGPoint(x: pane1Frame.midX, y: pane1Frame.midY)
        container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: siblingCenter,
                startLocation: CGPoint(x: pane2Frame.minX + 120, y: pane2Frame.minY + 36),
                window: paseoCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        let siblingModel = try #require(dropOverlay.activeModel)
        #expect(siblingModel.paneID == pane1ID)
        #expect(siblingModel.resolution.highlight == .joinAsTab)
        #expect(overlay.dropHighlights[pane1ID] == .mergeTab)

        container.handleDragEvent(
            DragInteractionEvent(
                kind: .cancelled,
                location: siblingCenter,
                startLocation: CGPoint(x: pane2Frame.minX + 120, y: pane2Frame.minY + 36),
                window: paseoCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(dropOverlay.activeModel == nil)

        // 4. Unlocked multi-tab pane: self-pane center Join-as-Tab stays suppressed, while outer split edge still shows .split.
        var unlockedPreset = lockedPreset
        unlockedPreset.isLockedStructure = false
        try container.tabbedPresetStore.upsertPreset(unlockedPreset, persist: false)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: selfCenter,
                startLocation: CGPoint(x: pane2Frame.minX + 120, y: pane2Frame.minY + 36),
                window: paseoCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        #expect(dropOverlay.activeModel == nil)
        #expect(overlay.dropHighlights[pane2ID] == nil)

        let selfRightEdge = CGPoint(x: pane2Frame.maxX - 10, y: pane2Frame.midY)
        container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: selfRightEdge,
                startLocation: CGPoint(x: pane2Frame.minX + 120, y: pane2Frame.minY + 36),
                window: paseoCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
        let unlockedSplitModel = try #require(dropOverlay.activeModel)
        #expect(unlockedSplitModel.paneID == pane2ID)
        #expect(unlockedSplitModel.resolution.highlight == .split)
        container.handleDragEvent(
            DragInteractionEvent(
                kind: .cancelled,
                location: selfRightEdge,
                startLocation: CGPoint(x: pane2Frame.minX + 120, y: pane2Frame.minY + 36),
                window: paseoCandidate,
                modifiers: [],
                edgeProximity: nil
            )
        )
    }

    @Test("T5: Post-retile applyTargetFrames syncs lastObservedWindowFrameByID so title updates never trigger false observed-move drags")
    @MainActor
    func postRetileSyncsObservedWindowFrameBaseline() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pane1ID = UUID()
        let pane2ID = UUID()
        let preset = BentoPreset(
            id: UUID(),
            name: "Focus + Sidebar",
            isBuiltIn: false,
            isLockedStructure: true,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.65,
                first: .pane(id: pane1ID, title: "Main Focus", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: pane2ID, title: "Sidebar", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )

        let pidPaseo: pid_t = 9620
        let wPaseo = WindowID(96201)
        let initialFrame = CGRect(x: 200, y: 140, width: 800, height: 600)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidPaseo, bundleIdentifier: "sh.paseo.desktop", localizedName: "Paseo", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wPaseo, pid: pidPaseo, title: "Paseo - Tab 1", role: "AXWindow", subrole: "AXStandardWindow", frame: initialFrame, isMain: true, isFocused: true)
        ], for: pidPaseo)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        await Task.yield()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        try container.tabbedPresetStore.upsertPreset(preset, persist: false)
        try container.tabbedPresetStore.assignPreset(preset.id, to: stageID, persist: false)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            pane1ID: BentoPaneRuntimeState(id: pane1ID, title: "Main Focus", windowIDs: [], activeTabIndex: 0),
            pane2ID: BentoPaneRuntimeState(id: pane2ID, title: "Sidebar", windowIDs: [wPaseo], activeTabIndex: 0)
        ]

        // Retile snaps Paseo into pane2's solved contentFrame and must update lastObservedWindowFrameByID.
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let solvedFrame = try #require(container.lastRequestedFrameByWindowID[wPaseo])
        #expect(solvedFrame != initialFrame)
        let syncedObserved = try #require(container.lastObservedWindowFrameByID[wPaseo])
        let deltaOrigin = hypot(syncedObserved.origin.x - solvedFrame.origin.x, syncedObserved.origin.y - solvedFrame.origin.y)
        let deltaSize = abs(syncedObserved.width - solvedFrame.width) + abs(syncedObserved.height - solvedFrame.height)
        #expect(deltaOrigin <= 1.0)
        #expect(deltaSize <= 1.0)

        // A late `.windowAdded` or `.snapshotUpdated` carrying the pre-retile frame must NOT regress
        // `lastObservedWindowFrameByID` back to `initialFrame`.
        let stalePreRetile = TrackedWindow(
            windowID: wPaseo,
            pid: pidPaseo,
            bundleIdentifier: "sh.paseo.desktop",
            appName: "Paseo",
            title: "Paseo - Tab 1",
            frame: initialFrame,
            displayStableKey: mon.stableKey,
            displayID: mon.displayID,
            isMinimized: false,
            isFocused: true,
            isMain: true,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: WindowFingerprint(
                bundleIdentifier: "sh.paseo.desktop",
                processName: "Paseo",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                axIdentifier: nil,
                normalizedTitle: "Paseo - Tab 1",
                approximateSize: initialFrame.size
            ),
            lastSeenAt: Date(),
            documentURL: nil
        )
        container.handleTrackerEventForAutoRetile(.windowAdded(stalePreRetile))
        container.handleTrackerEventForAutoRetile(.snapshotUpdated([stalePreRetile]))
        let postStaleObserved = try #require(container.lastObservedWindowFrameByID[wPaseo])
        #expect(hypot(postStaleObserved.origin.x - solvedFrame.origin.x, postStaleObserved.origin.y - solvedFrame.origin.y) <= 1.0)

        // Simulate a title-only update at the same frame; dragCoordinator must remain idle.
        let trackedTitleChanged = TrackedWindow(
            windowID: wPaseo,
            pid: pidPaseo,
            bundleIdentifier: "sh.paseo.desktop",
            appName: "Paseo",
            title: "Paseo - Tab 2",
            frame: solvedFrame,
            displayStableKey: mon.stableKey,
            displayID: mon.displayID,
            isMinimized: false,
            isFocused: true,
            isMain: true,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: WindowFingerprint(
                bundleIdentifier: "sh.paseo.desktop",
                processName: "Paseo",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                axIdentifier: nil,
                normalizedTitle: "Paseo - Tab 2",
                approximateSize: solvedFrame.size
            ),
            lastSeenAt: Date(),
            documentURL: nil
        )
        container.handleTrackerEventForAutoRetile(.windowUpdated(trackedTitleChanged))
        #expect(container.dragCoordinator.isDragging == false)
    }
}
