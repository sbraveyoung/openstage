@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import Testing

@Suite("Phase 16: NativeStack E2E Tests (#14)", .serialized)
@MainActor
struct Phase16NativeStackE2ETests {

    // MARK: - Helpers

    private func singleDisplayInfo(width: CGFloat = 1920, height: CGFloat = 1080) -> [RawDisplayInfo] {
        [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: width, height: height),
                appKitVisibleFrame: CGRect(x: 0, y: 40, width: width, height: height - 65),
                primaryDisplayHeight: height,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
    }

    private func dualDisplayInfos() -> [RawDisplayInfo] {
        [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary Display",
                appKitFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
    }

    private func seedThreeWindowHarness(
        prefix: String,
        displays: [RawDisplayInfo]? = nil,
        existingWorkspace: E2ETempWorkspace? = nil
    ) async throws -> (
        harness: E2EM8AppHarness,
        pid1: pid_t,
        pid2: pid_t,
        pid3: pid_t,
        w1: WindowID,
        w2: WindowID,
        w3: WindowID,
        f1: CGRect,
        f2: CGRect,
        f3: CGRect
    ) {
        let harness = E2EM8AppHarness(
            prefix: prefix,
            existingWorkspace: existingWorkspace,
            displays: displays ?? singleDisplayInfo()
        )
        let pid1: pid_t = 7101
        let pid2: pid_t = 7102
        let pid3: pid_t = 7103
        let w1 = WindowID(71011)
        let w2 = WindowID(71021)
        let w3 = WindowID(71031)
        let f1 = CGRect(x: 80, y: 100, width: 1000, height: 720)
        let f2 = CGRect(x: 420, y: 140, width: 900, height: 680)
        let f3 = CGRect(x: 780, y: 160, width: 860, height: 640)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.openstage.native.app1", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.openstage.native.app2", localizedName: "Safari", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.openstage.native.app3", localizedName: "Terminal", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid1, title: "Design Spec", role: "AXWindow", subrole: "AXStandardWindow", frame: f1, isMain: true, isFocused: true)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: pid2, title: "API Reference", role: "AXWindow", subrole: "AXStandardWindow", frame: f2)
        ], for: pid2)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w3, pid: pid3, title: "Build Shell", role: "AXWindow", subrole: "AXStandardWindow", frame: f3)
        ], for: pid3)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        harness.preferencesStore.tilingAutoBSPEnabled = false
        await harness.container.windowTracker.refreshAll()

        return (harness, pid1, pid2, pid3, w1, w2, w3, f1, f2, f3)
    }

    private func waitUntil(
        timeoutSeconds: Double = 1.5,
        condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now + .milliseconds(Int(timeoutSeconds * 1000))
        while ContinuousClock.now < deadline {
            if condition() {
                return true
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return condition()
    }

    // MARK: - Tier 1: Feature Coverage (5 Tests)

    @Test("T1-P16-F14-01: Option-drag stacks windows into NativeTabGroup, syncs floating strip overlay, and switches/cycles tabs")
    func tier1OptionDragStackStripAndTabCycling() async throws {
        let (harness, _, pid2, pid3, w1, w2, w3, f1, f2, f3) = try await seedThreeWindowHarness(prefix: "t1-f14-01")
        defer { harness.teardown() }

        harness.preferencesStore.nativeStackEnabled = true
        #expect(harness.preferencesStore.nativeStackModifier == .option)

        let dropPointOnW1 = CGPoint(x: f1.midX, y: f1.midY)
        let candidateW2 = DraggedWindowCandidate(windowID: w2.rawValue, frame: f2)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: dropPointOnW1,
                startLocation: CGPoint(x: f2.midX, y: f2.minY + 12),
                window: candidateW2,
                modifiers: [.option],
                edgeProximity: nil
            )
        )
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: dropPointOnW1,
                startLocation: CGPoint(x: f2.midX, y: f2.minY + 12),
                window: candidateW2,
                modifiers: [.option],
                edgeProximity: nil
            )
        )

        let didStackPair = await waitUntil {
            guard let g = harness.container.nativeTabGroupController.group(containing: w1),
                  let model = harness.container.nativeTabGroupStripOverlayController.activeModels[g.id] else {
                return false
            }
            let frameApplied = (try? harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame) == f1
            return harness.container.nativeTabGroupStripOverlayController.isShowing
                && model.windowIDs == [w1, w2]
                && frameApplied
        }
        #expect(didStackPair == true)

        let group = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        #expect(group.windowIDs == [w1, w2])
        #expect(group.activeWindowID == w2)
        #expect(group.frame == f1)
        #expect(try harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame == f1)

        let strip = harness.container.nativeTabGroupStripOverlayController
        #expect(strip.isShowing == true)
        #expect(strip.activeModels[group.id]?.windowIDs == [w1, w2])
        #expect(strip.activeModels[group.id]?.activeWindowID == w2)
        #expect(strip.activePanels[group.id]?.level == .floating)

        // Stack a 3rd window onto the existing group via Option-drag.
        let candidateW3 = DraggedWindowCandidate(windowID: w3.rawValue, frame: f3)
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: dropPointOnW1,
                startLocation: CGPoint(x: f3.midX, y: f3.minY + 12),
                window: candidateW3,
                modifiers: [.option],
                edgeProximity: nil
            )
        )

        let didAddThird = await waitUntil {
            guard let g = harness.container.nativeTabGroupController.group(id: group.id),
                  let model = harness.container.nativeTabGroupStripOverlayController.activeModels[group.id] else {
                return false
            }
            let frameApplied = (try? harness.axClient.readWindowSnapshot(pid: pid3, windowID: w3)?.frame) == f1
            return g.windowIDs == [w1, w2, w3]
                && model.windowIDs == [w1, w2, w3]
                && frameApplied
        }
        #expect(didAddThird == true)
        let threeTabGroup = try #require(harness.container.nativeTabGroupController.group(id: group.id))
        #expect(threeTabGroup.windowIDs == [w1, w2, w3])
        #expect(threeTabGroup.activeWindowID == w3)

        // Select w1 via strip overlay callback and verify active tab & AX raise.
        let priorRaises = harness.axClient.raisedWindows.count
        strip.onSelectTab?(group.id, w1)
        let didRaiseW1 = await waitUntil {
            harness.axClient.raisedWindows.count > priorRaises && harness.axClient.raisedWindows.last == w1
        }
        #expect(didRaiseW1 == true)
        #expect(harness.container.nativeTabGroupController.group(id: group.id)?.activeWindowID == w1)
        #expect(strip.activeModels[group.id]?.activeWindowID == w1)

        // Cycle tabs via ShortcutActions (.nextTabInPane / .previousTabInPane).
        try await harness.container.windowAccessibility.focusWindow(w1)
        await harness.container.windowTracker.refreshNow()
        await harness.container.dispatchShortcutAction(.nextTabInPane)
        #expect(harness.container.nativeTabGroupController.group(id: group.id)?.activeWindowID == w2)

        try await harness.container.windowAccessibility.focusWindow(w2)
        await harness.container.windowTracker.refreshNow()
        await harness.container.dispatchShortcutAction(.previousTabInPane)
        #expect(harness.container.nativeTabGroupController.group(id: group.id)?.activeWindowID == w1)

        // Verify direct controller activation with WindowFrameApplying double.
        let applier = E2EGatedWindowFrameApplier()
        let activated = try await harness.container.nativeTabGroupController.activateTab(w3, inGroup: group.id, using: applier)
        #expect(activated.activeWindowID == w3)
        #expect(applier.latestFramesByWindow[w3] == f1)
        #expect(applier.raisedWindows.contains(w3))
        #expect(applier.focusedWindows.contains(w3))
    }

    @Test("T1-P16-F14-02: Hover-stacking merges after configured delay, group drag moves frame cleanly, and detach tears off tab")
    func tier1HoverStackDragGroupAndDetach() async throws {
        let (harness, pid1, pid2, pid3, w1, w2, w3, f1, f2, _) = try await seedThreeWindowHarness(prefix: "t1-f14-02")
        defer { harness.teardown() }

        harness.preferencesStore.nativeStackEnabled = true
        harness.preferencesStore.nativeStackHoverEnabled = true
        harness.preferencesStore.nativeStackHoverDelay = 0.3

        let hoverPointOnW1 = CGPoint(x: f1.midX, y: f1.midY)
        let candidateW2 = DraggedWindowCandidate(windowID: w2.rawValue, frame: f2)

        // Begin and move over w1 WITHOUT any modifier held; hover timer should stack after >= 0.3s.
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .began,
                location: CGPoint(x: f2.midX, y: f2.minY + 10),
                startLocation: CGPoint(x: f2.midX, y: f2.minY + 10),
                window: candidateW2,
                modifiers: [],
                edgeProximity: nil
            )
        )
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: hoverPointOnW1,
                startLocation: CGPoint(x: f2.midX, y: f2.minY + 10),
                window: candidateW2,
                modifiers: [],
                edgeProximity: nil
            )
        )

        let didHoverStack = await waitUntil(timeoutSeconds: 1.5) {
            guard let g = harness.container.nativeTabGroupController.group(containing: w1),
                  let model = harness.container.nativeTabGroupStripOverlayController.activeModels[g.id] else {
                return false
            }
            let frameApplied = (try? harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame) == f1
            return harness.container.nativeTabGroupStripOverlayController.isShowing
                && model.windowIDs == [w1, w2]
                && frameApplied
        }
        #expect(didHoverStack == true)

        let group = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        #expect(group.windowIDs == [w1, w2])
        #expect(harness.container.nativeTabGroupStripOverlayController.isShowing == true)

        // Add w3 so detaching one tab keeps the group alive, then drag the entire group.
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w3, onto: w1) == true)
        await harness.container.windowTracker.refreshNow()

        let strip = harness.container.nativeTabGroupStripOverlayController
        let dragDelta = CGSize(width: 90, height: 50)
        let expectedMovedFrame = CGRect(
            x: f1.origin.x + dragDelta.width,
            y: f1.origin.y + dragDelta.height,
            width: f1.width,
            height: f1.height
        )
        strip.onDragGroupEnded?(group.id, dragDelta)

        let didMoveGroup = await waitUntil {
            (try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame) == expectedMovedFrame
                && (try? harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame) == expectedMovedFrame
                && (try? harness.axClient.readWindowSnapshot(pid: pid3, windowID: w3)?.frame) == expectedMovedFrame
        }
        #expect(didMoveGroup == true)
        #expect(strip.activeModels[group.id]?.cgGroupFrame == expectedMovedFrame)

        // Detach w3 via strip callback -> w3 leaves group; [w1, w2] remain grouped.
        strip.onDetachTab?(group.id, w3)
        #expect(harness.container.nativeTabGroupController.isWindowGrouped(w3) == false)
        #expect(harness.container.nativeTabGroupController.group(id: group.id)?.windowIDs == [w1, w2])
        #expect(strip.activeModels[group.id]?.windowIDs == [w1, w2])

        // Tear off w2 via controller.detachWindow(using:) -> dissolves group cleanly and applies independent frame.
        let tearOffFrame = CGRect(x: 920, y: 200, width: 640, height: 480)
        let applier = E2EGatedWindowFrameApplier()
        let detachResult = try await harness.container.nativeTabGroupController.detachWindow(
            w2,
            newFrame: tearOffFrame,
            using: applier
        )
        #expect(detachResult.detachedWindowID == w2)
        #expect(detachResult.newFrame == tearOffFrame)
        #expect(detachResult.removalOutcome == .dissolved(groupID: group.id, remainingWindowID: w1))
        #expect(applier.latestFramesByWindow[w2] == tearOffFrame)
        #expect(applier.focusedWindows.contains(w2))
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
    }

    @Test("T1-P16-F14-03: In-stack 2-tab Split View tiles pair, resizes via divider, evens out to 50/50, and closes back to group frame")
    func tier1InStackTwoTabSplitViewResizeEvenOutAndClose() async throws {
        let (harness, pid1, pid2, _, w1, w2, w3, f1, _, _) = try await seedThreeWindowHarness(prefix: "t1-f14-03")
        defer { harness.teardown() }

        harness.preferencesStore.nativeStackEnabled = true
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w3, onto: w1) == true)

        let group = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        let strip = harness.container.nativeTabGroupStripOverlayController

        // Open 2-tab Split View for (w1, w2) via strip overlay callback.
        strip.onSplitTabs?(group.id, w1, w2)

        let pair = try #require(harness.container.nativeTabGroupController.splitPair(containing: w1, inGroup: group.id))
        #expect(pair.leftWindowID == w1)
        #expect(pair.rightWindowID == w2)
        #expect(abs(pair.ratio - 0.5) < 0.001)
        #expect(strip.splitDividerPanels[pair.id] != nil)
        #expect(strip.splitDividerPanels[pair.id]?.level == .floating)
        #expect(strip.activeModels[group.id]?.splitPair(containing: w1)?.id == pair.id)

        let expectedInitial = NativeTabGroupController.resolvedSplitFrames(for: pair, in: f1)
        let didTileSplit = await waitUntil {
            (try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame) == expectedInitial.left
                && (try? harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame) == expectedInitial.right
        }
        #expect(didTileSplit == true)
        #expect(expectedInitial.left.intersection(expectedInitial.right).isEmpty)

        // Resize divider by +0.2 -> ratio becomes 0.7, left widens, divider panel shifts right.
        let initialDividerMinX = try #require(strip.splitDividerPanels[pair.id]?.frame.minX)
        strip.onResizeSplitPair?(group.id, pair.id, 0.2)
        strip.onResizeSplitPairEnded?(group.id, pair.id)

        let resizedPair = try #require(harness.container.nativeTabGroupController.splitPair(containing: w1, inGroup: group.id))
        #expect(abs(resizedPair.ratio - 0.7) < 0.001)
        let expectedResized = NativeTabGroupController.resolvedSplitFrames(for: resizedPair, in: f1)
        let didResize = await waitUntil {
            (try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame) == expectedResized.left
                && (try? harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame) == expectedResized.right
        }
        #expect(didResize == true)
        let resizedDividerMinX = try #require(strip.splitDividerPanels[pair.id]?.frame.minX)
        #expect(resizedDividerMinX > initialDividerMinX)

        // Selecting non-split tab w3 hides the (w1, w2) divider; selecting w1 restores it.
        strip.onSelectTab?(group.id, w3)
        #expect(strip.splitDividerPanels[pair.id] == nil)
        strip.onSelectTab?(group.id, w1)
        #expect(strip.splitDividerPanels[pair.id] != nil)

        // Even Out Split resets ratio to 0.5 and equalizes widths.
        strip.onEvenOutSplitPair?(group.id, pair.id)
        let evenedPair = try #require(harness.container.nativeTabGroupController.splitPair(containing: w1, inGroup: group.id))
        #expect(abs(evenedPair.ratio - 0.5) < 0.001)
        let expectedEvened = NativeTabGroupController.resolvedSplitFrames(for: evenedPair, in: f1)
        let didEvenOut = await waitUntil {
            (try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame) == expectedEvened.left
                && (try? harness.axClient.readWindowSnapshot(pid: pid2, windowID: w2)?.frame) == expectedEvened.right
        }
        #expect(didEvenOut == true)
        #expect(abs(expectedEvened.left.width - expectedEvened.right.width) <= 1.0)

        // Close Split View restores active window back to full group frame and removes divider panel.
        strip.onCloseSplitPair?(group.id, pair.id)
        #expect(harness.container.nativeTabGroupController.group(id: group.id)?.splitPairs.isEmpty == true)
        #expect(strip.splitDividerPanels[pair.id] == nil)
        let didRestoreFull = await waitUntil {
            (try? harness.axClient.readWindowSnapshot(pid: pid1, windowID: w1)?.frame) == f1
        }
        #expect(didRestoreFull == true)
    }

    @Test("T1-P16-F14-04: Bidirectional tab transfer between NativeStack and TabStack across mixed displays plus SettingsBackup persistence")
    func tier1MixedDisplayTransferBetweenNativeStackAndTabStackAndBackupRoundTrip() async throws {
        let displays = dualDisplayInfos()
        let harness = E2EM8AppHarness(prefix: "t1-f14-04", displays: displays)
        defer { harness.teardown() }

        let pid1: pid_t = 7201
        let pid2: pid_t = 7202
        let pid3: pid_t = 7203
        let w1 = WindowID(72011)
        let w2 = WindowID(72021)
        let w3 = WindowID(72031)
        let f1 = CGRect(x: 80, y: 120, width: 920, height: 700)
        let f2 = CGRect(x: 400, y: 160, width: 880, height: 660)
        let f3 = CGRect(x: 2040, y: 120, width: 960, height: 720)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.openstage.mix.a", localizedName: "AppA", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.openstage.mix.b", localizedName: "AppB", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.openstage.mix.c", localizedName: "AppC", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([AXWindowSnapshot(windowID: w1, pid: pid1, title: "MainA", role: "AXWindow", subrole: "AXStandardWindow", frame: f1, isMain: true, isFocused: true)], for: pid1)
        harness.axClient.setWindows([AXWindowSnapshot(windowID: w2, pid: pid2, title: "MainB", role: "AXWindow", subrole: "AXStandardWindow", frame: f2)], for: pid2)
        harness.axClient.setWindows([AXWindowSnapshot(windowID: w3, pid: pid3, title: "SecC", role: "AXWindow", subrole: "AXStandardWindow", frame: f3)], for: pid3)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        harness.preferencesStore.tilingAutoBSPEnabled = false
        harness.preferencesStore.nativeStackEnabled = true
        harness.preferencesStore.nativeStackModifier = .command
        harness.preferencesStore.nativeStackHoverEnabled = true
        harness.preferencesStore.nativeStackHoverDelay = 1.25
        await harness.container.windowTracker.refreshAll()

        let monitors = harness.container.monitorManager.connectedMonitors()
        let primaryMon = try #require(monitors.first(where: { $0.isMain }))
        let secondaryMon = try #require(monitors.first(where: { !$0.isMain }))
        let activeStage = try #require(harness.container.stageManager.activeStage)

        // Configure mixed displays: Display 1 = .native, Display 2 = .tabbedLayout.
        harness.settingsViewModel.setDisplayModeOverride(.tabbedLayout, forStableKey: secondaryMon.stableKey)
        let didRetileMixed = await waitUntil {
            let sdKey = AppContainer.StageDisplayKey(stageID: activeStage.id, displayKey: secondaryMon.stableKey)
            return harness.container.bentoPaneStatesByStageDisplay[sdKey]?.values.contains(where: { $0.windowIDs.contains(w3) }) == true
        }
        #expect(didRetileMixed == true)

        // Stack [w1, w2] into a NativeTabGroup on Display 1.
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        let group = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        #expect(group.windowIDs == [w1, w2])
        #expect(harness.container.nativeTabGroupStripOverlayController.isShowing == true)

        // Transfer w2 from NativeStack (Display 1) into TabStack (Display 2).
        harness.container.nativeTabGroupStripOverlayController.onDetachTab?(group.id, w2)
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.isShowing == false)

        let movedToTabStack = await harness.container.moveWindow(w2, toDisplayKey: secondaryMon.stableKey, crossingDirection: .right)
        #expect(movedToTabStack == true)

        let secondarySDKey = AppContainer.StageDisplayKey(stageID: activeStage.id, displayKey: secondaryMon.stableKey)
        let secondaryWindows = Set(
            harness.container.bentoPaneStatesByStageDisplay[secondarySDKey]?.values.flatMap(\.windowIDs) ?? []
        )
        #expect(secondaryWindows.contains(w2))
        #expect(secondaryWindows.contains(w3))

        // Transfer w2 back from TabStack (Display 2) to NativeStack (Display 1) and restack onto w1.
        let movedBackToNative = await harness.container.moveWindow(w2, toDisplayKey: primaryMon.stableKey, crossingDirection: .left)
        #expect(movedBackToNative == true)
        let remainingSecondaryWindows = Set(
            harness.container.bentoPaneStatesByStageDisplay[secondarySDKey]?.values.flatMap(\.windowIDs) ?? []
        )
        #expect(!remainingSecondaryWindows.contains(w2))
        #expect(remainingSecondaryWindows.contains(w3))

        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        let restackedGroup = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        #expect(restackedGroup.windowIDs == [w1, w2])
        #expect(harness.container.nativeTabGroupStripOverlayController.isShowing == true)

        // Verify SettingsBackup exports and restores all NativeStack settings cleanly.
        let backupURL = harness.workspace.rootURL.appendingPathComponent("nativestack-backup.json")
        _ = try harness.backupCoordinator.exportBackup(to: backupURL)

        harness.preferencesStore.nativeStackEnabled = false
        harness.preferencesStore.nativeStackModifier = .shift
        harness.preferencesStore.nativeStackHoverEnabled = false
        harness.preferencesStore.nativeStackHoverDelay = 0.4

        _ = try harness.backupCoordinator.importBackup(from: backupURL)
        #expect(harness.preferencesStore.nativeStackEnabled == true)
        #expect(harness.preferencesStore.nativeStackModifier == .command)
        #expect(harness.preferencesStore.nativeStackHoverEnabled == true)
        #expect(abs(harness.preferencesStore.nativeStackHoverDelay - 1.25) < 0.001)
    }

    @Test("T1-P16-F14-05: Lossless TabStack <-> Native conversion preserves groups, active tab, Stage switches, and relaunch state")
    func tier1LosslessTabStackNativeConversionAndRelaunch() async throws {
        let (harness1, pid1, pid2, pid3, w1, w2, w3, f1, f2, f3) = try await seedThreeWindowHarness(prefix: "t1-f14-05")
        var activeHarness: E2EM8AppHarness? = harness1
        defer { activeHarness?.teardown() }

        harness1.preferencesStore.nativeStackEnabled = true
        let stage1 = try #require(harness1.container.stageManager.stages.first)
        let dualSplit = try #require(harness1.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneIDs = dualSplit.rootNode.allPaneIDs
        let paneA = try #require(paneIDs.first)
        let paneB = try #require(paneIDs.last)
        #expect(paneA != paneB)

        try harness1.container.tabbedPresetStore.assignPreset(dualSplit.id, to: stage1.id, persist: true)
        await harness1.container.dispatchShortcutAction(.setModeTabbedLayout)

        // Arrange Pane A = [w1, w2] with w2 active, Pane B = [w3].
        await harness1.container.handlePresetMergeDrop(windowID: w3, sourcePaneID: nil, targetPaneID: paneB)
        await harness1.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: nil, targetPaneID: paneA)
        await harness1.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: nil, targetPaneID: paneA)

        let mon = try #require(harness1.container.monitorManager.connectedMonitors().first(where: { $0.isMain }))
        let sdKey1 = AppContainer.StageDisplayKey(stageID: stage1.id, displayKey: mon.stableKey)
        let preConvertPaneA = try #require(harness1.container.bentoPaneStatesByStageDisplay[sdKey1]?[paneA])
        #expect(preConvertPaneA.windowIDs == [w1, w2])
        #expect(preConvertPaneA.activeWindowID == w2)
        #expect(harness1.container.windowSpaceBridge.getWindowAlpha(for: w1) == 0.0)
        #expect(harness1.container.windowSpaceBridge.getWindowAlpha(for: w2) == 1.0)

        // 1. TabStack -> Native converts multi-tab Pane A into a NativeTabGroup preserving [w1, w2] and active w2.
        await harness1.container.dispatchShortcutAction(.setModeNative)
        let convertedGroup = try #require(harness1.container.nativeTabGroupController.group(containing: w1))
        #expect(convertedGroup.windowIDs == [w1, w2])
        #expect(convertedGroup.activeWindowID == w2)
        #expect(harness1.container.nativeTabGroupController.isWindowGrouped(w3) == false)
        #expect(harness1.container.nativeTabGroupStripOverlayController.isShowing == true)
        #expect(harness1.container.tabStackHiddenWindowIDs.isEmpty)
        #expect(harness1.container.windowSpaceBridge.getWindowAlpha(for: w1) == 1.0)

        // 2. Stage switch Stage 1 -> Stage 2 -> Stage 1 preserves Stage 1's NativeTabGroup.
        let pid4: pid_t = 7104
        let w4 = WindowID(71041)
        harness1.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.openstage.native.app1", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.openstage.native.app2", localizedName: "Safari", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.openstage.native.app3", localizedName: "Terminal", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pid4, bundleIdentifier: "com.openstage.native.app4", localizedName: "Finder", isRegularActivationPolicy: true)
        ])
        harness1.axClient.setWindows([AXWindowSnapshot(windowID: w4, pid: pid4, title: "Docs", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 150, y: 150, width: 700, height: 500))], for: pid4)
        await harness1.container.windowTracker.refreshNow()

        let stage2 = try await harness1.container.stageManager.createStage(name: "Secondary", mode: .native, switchToNewStage: false)
        try await harness1.container.stageManager.moveWindow(w4, toStageID: stage2.id, atZIndex: nil)
        _ = try await harness1.container.stageManager.switchToStage(stage2.id, reason: .userAction)
        #expect(harness1.container.nativeTabGroupController.group(id: convertedGroup.id)?.windowIDs == [w1, w2])

        _ = try await harness1.container.stageManager.switchToStage(stage1.id, reason: .userAction)
        #expect(harness1.container.nativeTabGroupController.group(id: convertedGroup.id)?.activeWindowID == w2)

        // 3. Native -> TabStack converts NativeTabGroup back into TabStack Pane A losslessly.
        await harness1.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness1.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness1.container.nativeTabGroupStripOverlayController.isShowing == false)
        let roundTrippedPaneA = try #require(harness1.container.bentoPaneStatesByStageDisplay[sdKey1]?[paneA])
        #expect(roundTrippedPaneA.windowIDs == [w1, w2])
        #expect(roundTrippedPaneA.activeWindowID == w2)

        // 4. Relaunch container on same workspace -> preferences & TabStack pane state persist and reconvert to NativeTabGroup.
        let workspace = harness1.workspace
        harness1.teardown(cleanupWorkspace: false)
        activeHarness = nil

        let harness2 = E2EM8AppHarness(
            prefix: "t1-f14-05-relaunch",
            existingWorkspace: workspace,
            displays: singleDisplayInfo()
        )
        activeHarness = harness2
        harness2.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.openstage.native.app1", localizedName: "Notes", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.openstage.native.app2", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.openstage.native.app3", localizedName: "Terminal", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pid4, bundleIdentifier: "com.openstage.native.app4", localizedName: "Finder", isRegularActivationPolicy: true)
        ])
        harness2.axClient.setWindows([AXWindowSnapshot(windowID: w1, pid: pid1, title: "Design Spec", role: "AXWindow", subrole: "AXStandardWindow", frame: f1)], for: pid1)
        harness2.axClient.setWindows([AXWindowSnapshot(windowID: w2, pid: pid2, title: "API Reference", role: "AXWindow", subrole: "AXStandardWindow", frame: f2, isMain: true, isFocused: true)], for: pid2)
        harness2.axClient.setWindows([AXWindowSnapshot(windowID: w3, pid: pid3, title: "Build Shell", role: "AXWindow", subrole: "AXStandardWindow", frame: f3)], for: pid3)
        harness2.axClient.setWindows([AXWindowSnapshot(windowID: w4, pid: pid4, title: "Docs", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 150, y: 150, width: 700, height: 500))], for: pid4)

        await harness2.start()
        harness2.preferencesStore.springAnimationEnabled = false
        harness2.preferencesStore.tilingAutoBSPEnabled = false

        #expect(harness2.preferencesStore.nativeStackEnabled == true)
        let relaunchedPaneA = try #require(harness2.container.bentoPaneStatesByStageDisplay[sdKey1]?[paneA])
        #expect(relaunchedPaneA.windowIDs == [w1, w2])
        #expect(relaunchedPaneA.activeWindowID == w2)

        await harness2.container.dispatchShortcutAction(.setModeNative)
        let relaunchedNativeGroup = try #require(harness2.container.nativeTabGroupController.group(containing: w1))
        #expect(relaunchedNativeGroup.windowIDs == [w1, w2])
        #expect(relaunchedNativeGroup.activeWindowID == w2)
    }

    // MARK: - Tier 2: Boundary & Negative Cases (5 Tests)

    @Test("T2-P16-F14-01: Default disabled state rejects Option-drag, modifier mismatch ignores Option, and hover delay clamps bounds")
    func tier2DefaultsDisabledModifierMismatchAndDelayClamping() async throws {
        let (harness, _, _, _, w1, w2, _, f1, f2, _) = try await seedThreeWindowHarness(prefix: "t2-f14-01")
        defer { harness.teardown() }

        // Defaults: NativeStack is OFF by default.
        #expect(harness.preferencesStore.nativeStackEnabled == false)
        #expect(harness.preferencesStore.nativeStackModifier == .option)
        #expect(harness.preferencesStore.nativeStackHoverEnabled == false)
        #expect(abs(harness.preferencesStore.nativeStackHoverDelay - 0.8) < 0.001)

        let dropPoint = CGPoint(x: f1.midX, y: f1.midY)
        let candidateW2 = DraggedWindowCandidate(windowID: w2.rawValue, frame: f2)

        // Option-drag while disabled does NOT stack.
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: dropPoint,
                startLocation: CGPoint(x: f2.midX, y: f2.minY + 12),
                window: candidateW2,
                modifiers: [.option],
                edgeProximity: nil
            )
        )
        try? await Task.sleep(for: .milliseconds(60))
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.isShowing == false)

        // When modifier is set to .command, .option-only drop does NOT stack; .command drop DOES stack.
        harness.preferencesStore.nativeStackEnabled = true
        harness.preferencesStore.nativeStackModifier = .command
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: dropPoint,
                startLocation: CGPoint(x: f2.midX, y: f2.minY + 12),
                window: candidateW2,
                modifiers: [.option],
                edgeProximity: nil
            )
        )
        try? await Task.sleep(for: .milliseconds(60))
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)

        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: dropPoint,
                startLocation: CGPoint(x: f2.midX, y: f2.minY + 12),
                window: candidateW2,
                modifiers: [.command],
                edgeProximity: nil
            )
        )
        let didCommandStack = await waitUntil {
            harness.container.nativeTabGroupController.group(containing: w1) != nil
        }
        #expect(didCommandStack == true)

        // Hover delay clamps strictly within [0.3, 3.0].
        harness.preferencesStore.nativeStackHoverDelay = 0.05
        #expect(abs(harness.preferencesStore.nativeStackHoverDelay - 0.3) < 0.001)
        harness.preferencesStore.nativeStackHoverDelay = 9.0
        #expect(abs(harness.preferencesStore.nativeStackHoverDelay - 3.0) < 0.001)
        harness.preferencesStore.nativeStackHoverDelay = 0.3
        #expect(abs(harness.preferencesStore.nativeStackHoverDelay - 0.3) < 0.001)
        harness.preferencesStore.nativeStackHoverDelay = 3.0
        #expect(abs(harness.preferencesStore.nativeStackHoverDelay - 3.0) < 0.001)
    }

    @Test("T2-P16-F14-02: NativeTabGroupController enforces min size 2, rejects invalid mutations, and dissolves on last pair close")
    func tier2MinGroupSizeErrorsAndDissolution() throws {
        let w1 = WindowID(7301)
        let w2 = WindowID(7302)
        let w3 = WindowID(7303)
        let frame = CGRect(x: 100, y: 100, width: 800, height: 600)

        let seeded = NativeTabGroupController(initialGroups: [
            NativeTabGroup(displayStableKey: "primary", frame: frame, windowIDs: []),
            NativeTabGroup(displayStableKey: "primary", frame: frame, windowIDs: [w1])
        ])
        #expect(seeded.allGroups().isEmpty)

        let controller = NativeTabGroupController()
        #expect(throws: NativeTabGroupError.insufficientWindows) {
            try controller.createGroup(windowIDs: [], frame: frame, displayStableKey: "primary")
        }
        #expect(throws: NativeTabGroupError.insufficientWindows) {
            try controller.createGroup(windowIDs: [w1], frame: frame, displayStableKey: "primary")
        }
        #expect(throws: NativeTabGroupError.insufficientWindows) {
            try controller.createGroup(windowIDs: [w1, w1], frame: frame, displayStableKey: "primary")
        }

        let group = try controller.createGroup(windowIDs: [w1, w2], frame: frame, displayStableKey: "primary")
        #expect(throws: NativeTabGroupError.windowAlreadyGrouped(w1)) {
            try controller.createGroup(windowIDs: [w1, w3], frame: frame, displayStableKey: "primary")
        }
        #expect(throws: NativeTabGroupError.cannotMergeSameGroup(group.id)) {
            try controller.mergeGroups(sourceID: group.id, into: group.id)
        }

        let missingGroupID = UUID()
        let missingPairID = UUID()
        #expect(throws: NativeTabGroupError.groupNotFound(missingGroupID)) {
            try controller.switchTab(to: w1, inGroup: missingGroupID)
        }
        #expect(throws: NativeTabGroupError.windowNotInGroup(w3)) {
            try controller.switchTab(to: w3, inGroup: group.id)
        }
        #expect(throws: NativeTabGroupError.invalidIndex(5)) {
            try controller.reorderTab(w1, toIndex: 5, inGroup: group.id)
        }
        #expect(throws: NativeTabGroupError.splitPairNotFound(missingPairID)) {
            try controller.closeSplitPair(pairID: missingPairID, inGroup: group.id)
        }

        // Duplicate add is idempotent without growing windowIDs.
        let idempotent = try controller.addWindow(w1, toGroup: group.id, atIndex: nil, activate: true)
        #expect(idempotent.windowIDs == [w1, w2])
        #expect(idempotent.activeWindowID == w1)

        // Closing one window of a 2-window group dissolves it and dismisses synced strip overlay.
        let strip = NativeTabGroupStripOverlayController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer { strip.teardown() }
        strip.sync(groups: controller.allGroups(), windowTitles: [:], primaryDisplayHeight: 1080)
        #expect(strip.isShowing == true)

        let outcome = controller.handleWindowClosed(w2)
        #expect(outcome == .dissolved(groupID: group.id, remainingWindowID: w1))
        #expect(controller.allGroups().isEmpty)
        strip.sync(groups: controller.allGroups(), windowTitles: [:], primaryDisplayHeight: 1080)
        #expect(strip.isShowing == false)
    }

    @Test("T2-P16-F14-03: In-stack Split View rejects splitTooWide cleanly and clamps extreme/non-finite split ratios")
    func tier2SplitTooWideAndRatioClamping() async throws {
        let controller = NativeTabGroupController()
        let w1 = WindowID(7401)
        let w2 = WindowID(7402)
        let w3 = WindowID(7403)
        let narrowFrame = CGRect(x: 20, y: 60, width: 580, height: 600)
        let group = try controller.createGroup(windowIDs: [w1, w2], frame: narrowFrame, displayStableKey: "narrow")

        #expect(throws: NativeTabGroupError.splitTooWide(minCombinedWidth: 640, availableWidth: 580)) {
            try controller.openSplitPair(
                leftWindowID: w1,
                rightWindowID: w2,
                inGroup: group.id,
                availableWidth: 580,
                minCombinedWidth: 640
            )
        }
        #expect(controller.group(id: group.id)?.splitPairs.isEmpty == true)

        #expect(throws: NativeTabGroupError.insufficientWindows) {
            try controller.openSplitPair(leftWindowID: w1, rightWindowID: w1, inGroup: group.id)
        }
        #expect(throws: NativeTabGroupError.windowNotInGroup(w3)) {
            try controller.openSplitPair(leftWindowID: w1, rightWindowID: w3, inGroup: group.id)
        }

        // Clamp bounds on NativeTabSplitPair and resizeSplitPair.
        #expect(NativeTabSplitPair.clampRatio(-0.5) == NativeTabSplitPair.minRatio)
        #expect(NativeTabSplitPair.clampRatio(0.19) == NativeTabSplitPair.minRatio)
        #expect(NativeTabSplitPair.clampRatio(0.20) == 0.20)
        #expect(NativeTabSplitPair.clampRatio(0.80) == 0.80)
        #expect(NativeTabSplitPair.clampRatio(1.50) == NativeTabSplitPair.maxRatio)
        #expect(NativeTabSplitPair.clampRatio(.nan) == 0.5)
        #expect(NativeTabSplitPair.clampRatio(.infinity) == 0.5)

        let (_, validPair) = try controller.openSplitPair(
            leftWindowID: w1,
            rightWindowID: w2,
            inGroup: group.id,
            availableWidth: 1200,
            minCombinedWidth: 640
        )
        let clampedLow = try controller.resizeSplitPair(pairID: validPair.id, ratio: 0.05, inGroup: group.id)
        #expect(clampedLow.splitPairs.first?.ratio == NativeTabSplitPair.minRatio)
        let clampedHigh = try controller.resizeSplitPair(pairID: validPair.id, ratio: 0.99, inGroup: group.id)
        #expect(clampedHigh.splitPairs.first?.ratio == NativeTabSplitPair.maxRatio)

        // Verify AppContainer.openNativeSplitPair aborts cleanly on a narrow 600pt-wide monitor.
        let narrowDisplays = singleDisplayInfo(width: 600, height: 800)
        let (harness, _, _, _, hw1, hw2, _, _, _, _) = try await seedThreeWindowHarness(
            prefix: "t2-f14-03",
            displays: narrowDisplays
        )
        defer { harness.teardown() }
        harness.preferencesStore.nativeStackEnabled = true
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: hw2, onto: hw1) == true)
        let hGroup = try #require(harness.container.nativeTabGroupController.group(containing: hw1))
        harness.container.openNativeSplitPair(inGroup: hGroup.id, left: hw1, right: hw2)
        #expect(harness.container.nativeTabGroupController.group(id: hGroup.id)?.splitPairs.isEmpty == true)
        #expect(harness.container.nativeTabGroupStripOverlayController.splitDividerPanels.isEmpty)
    }

    @Test("T2-P16-F14-04: Hover-stack cancels on early move away, Red Line 4 blocks Option-stack, Retile preserves NativeStack, Bento dissolves it")
    func tier2HoverCancelExposureGateRetilePreserveAndBentoDissolve() async throws {
        let (harness, _, _, _, w1, w2, _, f1, f2, _) = try await seedThreeWindowHarness(prefix: "t2-f14-04")
        defer { harness.teardown() }

        harness.preferencesStore.nativeStackEnabled = true
        harness.preferencesStore.nativeStackHoverEnabled = true
        harness.preferencesStore.nativeStackHoverDelay = 0.35

        let candidateW2 = DraggedWindowCandidate(windowID: w2.rawValue, frame: f2)

        // 1. Hover briefly (< 0.35s) then move away and end without modifier -> no stack formed.
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: CGPoint(x: f1.midX, y: f1.midY),
                startLocation: CGPoint(x: f2.midX, y: f2.minY + 12),
                window: candidateW2,
                modifiers: [],
                edgeProximity: nil
            )
        )
        try? await Task.sleep(for: .milliseconds(70))
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .moved,
                location: CGPoint(x: 1850, y: 900),
                startLocation: CGPoint(x: f2.midX, y: f2.minY + 12),
                window: candidateW2,
                modifiers: [],
                edgeProximity: nil
            )
        )
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: CGPoint(x: 1850, y: 900),
                startLocation: CGPoint(x: f2.midX, y: f2.minY + 12),
                window: candidateW2,
                modifiers: [],
                edgeProximity: nil
            )
        )
        try? await Task.sleep(for: .milliseconds(360))
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)

        // 2. Valid Option-stack in .native survives Retile, then dissolves cleanly on .bentoBox.
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        await harness.container.dispatchShortcutAction(.retileStage)
        #expect(harness.container.nativeTabGroupController.group(containing: w1)?.windowIDs == [w1, w2])

        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.isShowing == false)

        await harness.container.dispatchShortcutAction(.setModeNative)

        // 3. Red Line 4: while DesktopExposureMonitor is active, Option-drag does NOT stack.
        harness.container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        #expect(harness.container.desktopExposureMonitor.isExposureActive == true)
        harness.container.handleDragEvent(
            DragInteractionEvent(
                kind: .ended,
                location: CGPoint(x: f1.midX, y: f1.midY),
                startLocation: CGPoint(x: f2.midX, y: f2.minY + 12),
                window: candidateW2,
                modifiers: [.option],
                edgeProximity: nil
            )
        )
        try? await Task.sleep(for: .milliseconds(60))
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
    }

    @Test("T2-P16-F14-05: Keep Floating removes window from NativeTabGroup, and TabStack <-> Native skips NativeStack creation when disabled")
    func tier2KeepFloatingExclusionAndDisabledConversionGuard() async throws {
        let (harness, _, _, _, w1, w2, w3, _, _, _) = try await seedThreeWindowHarness(prefix: "t2-f14-05")
        defer { harness.teardown() }

        harness.preferencesStore.nativeStackEnabled = true
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w2, onto: w1) == true)
        #expect(await harness.container.stackNativeTabGroup(draggedWindowID: w3, onto: w1) == true)
        let group = try #require(harness.container.nativeTabGroupController.group(containing: w1))
        #expect(group.windowIDs == [w1, w2, w3])

        // Mark w2 Keep Floating -> w2 leaves NativeTabGroup, [w1, w3] stay grouped.
        let beforeW2 = harness.container.windowBehaviorDecision(for: w2)
        #expect(harness.container.windowBehaviorRules.toggleWindowFloat(w2) == true)
        await harness.container.applyWindowBehaviorTransition(for: w2, beforeDecision: beforeW2)
        #expect(harness.container.nativeTabGroupController.isWindowGrouped(w2) == false)
        #expect(harness.container.nativeTabGroupController.group(id: group.id)?.windowIDs == [w1, w3])
        #expect(harness.container.nativeTabGroupStripOverlayController.isShowing == true)

        // Mark w3 Keep Floating -> group drops below 2 and dissolves completely.
        let beforeW3 = harness.container.windowBehaviorDecision(for: w3)
        #expect(harness.container.windowBehaviorRules.toggleWindowFloat(w3) == true)
        await harness.container.applyWindowBehaviorTransition(for: w3, beforeDecision: beforeW3)
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.isShowing == false)

        // Restore w2 to tile-eligible, turn nativeStackEnabled OFF, create a multi-tab TabStack pane,
        // and verify .tabbedLayout -> .native does NOT create NativeTabGroups while disabled.
        let beforeRestoreW2 = harness.container.windowBehaviorDecision(for: w2)
        #expect(harness.container.windowBehaviorRules.toggleWindowFloat(w2) == false)
        await harness.container.applyWindowBehaviorTransition(for: w2, beforeDecision: beforeRestoreW2)

        harness.preferencesStore.nativeStackEnabled = false
        let stage1 = try #require(harness.container.stageManager.stages.first)
        let dualSplit = try #require(harness.container.tabbedPresetStore.preset(id: TabbedLayoutPresetStore.dualSplitPresetID))
        let paneA = try #require(dualSplit.rootNode.allPaneIDs.first)
        let paneB = try #require(dualSplit.rootNode.allPaneIDs.last)
        try harness.container.tabbedPresetStore.assignPreset(dualSplit.id, to: stage1.id, persist: true)

        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        await harness.container.handlePresetMergeDrop(windowID: w3, sourcePaneID: nil, targetPaneID: paneB)
        await harness.container.handlePresetMergeDrop(windowID: w1, sourcePaneID: nil, targetPaneID: paneA)
        await harness.container.handlePresetMergeDrop(windowID: w2, sourcePaneID: nil, targetPaneID: paneA)

        let mon = try #require(harness.container.monitorManager.connectedMonitors().first(where: { $0.isMain }))
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1.id, displayKey: mon.stableKey)
        #expect(harness.container.bentoPaneStatesByStageDisplay[sdKey]?[paneA]?.windowIDs == [w1, w2])

        await harness.container.dispatchShortcutAction(.setModeNative)
        #expect(harness.container.nativeTabGroupController.allGroups().isEmpty)
        #expect(harness.container.nativeTabGroupStripOverlayController.isShowing == false)
    }
}
