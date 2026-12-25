@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import Testing

@Suite("Stage 1 Divider Snap-Back & Mowen Activation Regression", .serialized)
struct Stage1DividerAndMowenActivationTests {
    private func makeSingle2560Display() -> [RawDisplayInfo] {
        [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Dell U2725QE",
                appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
                primaryDisplayHeight: 1440,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
    }

    // MARK: - Bug #2: Stage 1 divider drag must update managedPaneTargetsByWindowID & clear stale fallback

    @Test("Bug #2: Tabbed layout commitSplitResize and commitSplitResizeLive update managed targets, clear stale fallback, and prevent snap-back")
    @MainActor
    func tabbedLayoutSplitResizeSticksWithoutSnapBack() async throws {
        let harness = M8AppTestHarness(displays: makeSingle2560Display())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.attachedSubwindowStepDelayNanoseconds = 0
        container.driftConvergenceDebounceNanoseconds = 10_000_000

        let pidWeChat: pid_t = 14737
        let widWeChat = WindowID(154363)
        let widMowen = WindowID(154371)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "WeChat",
                isRegularActivationPolicy: true,
                isActive: true
            )
        ])

        let presetID = UUID()
        let leftPaneID = UUID()
        let rightPaneID = UUID()
        let splitID = UUID()
        let preset = BentoPreset(
            id: presetID,
            name: "Split 50/50",
            isBuiltIn: false,
            isLockedStructure: false,
            rootNode: .split(
                id: splitID,
                axis: .horizontal,
                ratio: 0.50,
                first: .pane(id: leftPaneID, title: "WeChat", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: rightPaneID, title: "Mowen", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 0, y: 25, width: 1276, height: 1380),
                isMain: true,
                isFocused: true
            ),
            AXWindowSnapshot(
                windowID: widMowen,
                pid: pidWeChat,
                title: "墨问",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 1284, y: 25, width: 1276, height: 1380),
                isMain: false,
                isFocused: false
            )
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        try container.tabbedPresetStore.upsertPreset(preset, persist: false)
        try container.tabbedPresetStore.assignPreset(presetID, to: stageID, persist: false)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            leftPaneID: BentoPaneRuntimeState(id: leftPaneID, title: "WeChat", windowIDs: [widWeChat], activeTabIndex: 0),
            rightPaneID: BentoPaneRuntimeState(id: rightPaneID, title: "Mowen", windowIDs: [widMowen], activeTabIndex: 0)
        ]
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let oldLeftTarget = try #require(container.managedPaneTargetsByWindowID[widWeChat]?.targetPaneFrame)
        let oldRightTarget = try #require(container.managedPaneTargetsByWindowID[widMowen]?.targetPaneFrame)
        #expect(abs(oldLeftTarget.width - oldRightTarget.width) <= 24)

        // Seed stale fallback, rebalance signature, post-close restore, and proven size caches for both panes.
        let staleFallback = CGRect(x: 100, y: 25, width: 1500, height: 1380)
        container.attachedSubwindowFallbackByWindowID[widWeChat] = AppContainer.AttachedSubwindowFallbackRecord(
            windowID: widWeChat,
            pid: pidWeChat,
            stageID: stageID,
            displayKey: mon.stableKey,
            targetPaneFrame: oldLeftTarget,
            fallbackFrame: staleFallback,
            attachedWindowID: WindowID(99999)
        )
        let staleSig = AppContainer.RebalancedAttachedSubwindowSignature(
            windowID: widWeChat,
            attachedWindowID: WindowID(99999),
            targetPaneX: Int(oldLeftTarget.minX.rounded()),
            targetPaneY: Int(oldLeftTarget.minY.rounded()),
            targetPaneWidth: Int(oldLeftTarget.width.rounded()),
            targetPaneHeight: Int(oldLeftTarget.height.rounded())
        )
        container.completedAttachedSubwindowRebalances.insert(staleSig)
        container.provenConvergedPaneSizeByWindowID[widWeChat] = oldLeftTarget.size
        container.provenConvergedPaneSizeByWindowID[widMowen] = oldRightTarget.size
        container.postSubwindowCloseRestoreUntilByWindowID[widWeChat] = ProcessInfo.processInfo.systemUptime + 10.0
        container.postSubwindowCloseRestoreAttemptsByWindowID[widWeChat] = 1
        container.standaloneUnderflowSnapAttemptsByWindowID[widMowen] = 1
        container.exhaustedStandaloneUnderflowSnapByWindowID[widMowen] = oldRightTarget
        container.exhaustedStandaloneOverflowSnapByWindowID[widWeChat] = oldLeftTarget

        let overlaySplitID = container.overlayToRealSplitID.first(where: { $0.value.realSplitID == splitID })?.key ?? splitID
        container.windowServerSubwindowsProvider = {
            [widWeChat, widMowen].compactMap { wid in
                guard let snap = try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wid) else { return nil }
                return WindowServerSubwindowEntry(windowID: wid, ownerPID: pidWeChat, frame: snap.frame, layer: 0, isOnScreen: true)
            }
        }

        // First test live drag path (commitSplitResizeLive)
        await container.commitSplitResizeLive(splitID: overlaySplitID, ratio: 0.65)
        let liveLeftFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
        let liveRightFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widMowen)?.frame)
        #expect(liveLeftFrame.width > oldLeftTarget.width + 200)
        #expect(liveRightFrame.width < oldRightTarget.width - 200)
        #expect(container.attachedSubwindowFallbackByWindowID[widWeChat] == nil)
        #expect(abs((container.managedPaneTargetsByWindowID[widWeChat]?.targetPaneFrame.width ?? 0) - liveLeftFrame.width) <= 4)
        #expect(abs((container.managedPaneTargetsByWindowID[widMowen]?.targetPaneFrame.width ?? 0) - liveRightFrame.width) <= 4)

        // Then commit final drag ratio (commitSplitResize)
        await container.commitSplitResize(splitID: overlaySplitID, ratio: 0.70)
        let finalLeftFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
        let finalRightFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widMowen)?.frame)
        #expect(finalLeftFrame.width > oldLeftTarget.width + 300)
        #expect(finalRightFrame.width < oldRightTarget.width - 300)
        #expect(abs((container.managedPaneTargetsByWindowID[widWeChat]?.targetPaneFrame.width ?? 0) - finalLeftFrame.width) <= 4)
        #expect(abs((container.managedPaneTargetsByWindowID[widMowen]?.targetPaneFrame.width ?? 0) - finalRightFrame.width) <= 4)
        #expect(container.completedAttachedSubwindowRebalances.isEmpty)
        #expect(container.postSubwindowCloseRestoreUntilByWindowID[widWeChat] == nil)
        #expect(container.postSubwindowCloseRestoreAttemptsByWindowID[widWeChat] == nil)
        #expect(container.standaloneUnderflowSnapAttemptsByWindowID[widMowen] == nil)
        #expect(container.exhaustedStandaloneUnderflowSnapByWindowID[widMowen] == nil)
        #expect(container.exhaustedStandaloneOverflowSnapByWindowID[widWeChat] == nil)
        #expect(container.provenConvergedPaneSizeByWindowID[widWeChat] != oldLeftTarget.size)
        #expect(container.provenConvergedPaneSizeByWindowID[widMowen] != oldRightTarget.size)
        let provenLeft = try #require(container.provenConvergedPaneSizeByWindowID[widWeChat])
        let provenRight = try #require(container.provenConvergedPaneSizeByWindowID[widMowen])
        #expect(abs(provenLeft.width - finalLeftFrame.width) <= 4)
        #expect(abs(provenRight.width - finalRightFrame.width) <= 4)

        // Simulate 1-second health loop and drift observer — neither may schedule or snap windows back.
        await container.windowTracker.refreshAll()
        let trackedSnapshot = container.windowTracker.windows
        #expect(container.shouldScheduleManagedDriftConvergenceForSnapshot(trackedSnapshot) == false)
        await container.checkActiveManagedWindowsForAttachedSubwindowHealth()
        let afterHealthLeft = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
        let afterHealthRight = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widMowen)?.frame)
        #expect(abs(afterHealthLeft.width - finalLeftFrame.width) <= 4)
        #expect(abs(afterHealthRight.width - finalRightFrame.width) <= 4)
    }

    @Test("Bug #2: TileGrid (bentoBox) commitSplitResize updates managed targets and prevents snap-back")
    @MainActor
    func bentoBoxSplitResizeSticksWithoutSnapBack() async throws {
        let harness = M8AppTestHarness(displays: makeSingle2560Display())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.attachedSubwindowStepDelayNanoseconds = 0
        container.driftConvergenceDebounceNanoseconds = 10_000_000

        let pidA: pid_t = 2201
        let pidB: pid_t = 2202
        let widA = WindowID(22011)
        let widB = WindowID(22022)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidA, bundleIdentifier: "com.apple.Finder", localizedName: "Finder", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidB, bundleIdentifier: "com.apple.TextEdit", localizedName: "TextEdit", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widA, pid: pidA, title: "Docs", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 25, width: 1276, height: 1380), isMain: true, isFocused: true)
        ], for: pidA)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widB, pid: pidB, title: "Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 1284, y: 25, width: 1276, height: 1380), isMain: true, isFocused: false)
        ], for: pidB)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .bentoBox)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let tree = try #require(container.tileTreesByStageDisplay[sdKey])
        let realSplitID: UUID
        switch tree.root {
        case let .split(splitNode):
            realSplitID = splitNode.id
        case .leaf, .none:
            Issue.record("Expected split tree for two bentoBox windows")
            return
        }
        let oldLeftWidth = try #require(container.managedPaneTargetsByWindowID[widA]?.targetPaneFrame.width)
        let overlaySplitID = container.overlayToRealSplitID.first(where: { $0.value.realSplitID == realSplitID })?.key ?? realSplitID
        container.windowServerSubwindowsProvider = {
            [
                (widA, pidA),
                (widB, pidB)
            ].compactMap { wid, pid in
                guard let snap = try? harness.axClient.readWindowSnapshot(pid: pid, windowID: wid) else { return nil }
                return WindowServerSubwindowEntry(windowID: wid, ownerPID: pid, frame: snap.frame, layer: 0, isOnScreen: true)
            }
        }

        await container.commitSplitResize(splitID: overlaySplitID, ratio: 0.68)
        let newLeftFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidA, windowID: widA)?.frame)
        #expect(newLeftFrame.width > oldLeftWidth + 250)
        #expect(abs((container.managedPaneTargetsByWindowID[widA]?.targetPaneFrame.width ?? 0) - newLeftFrame.width) <= 4)

        await container.windowTracker.refreshAll()
        #expect(container.shouldScheduleManagedDriftConvergenceForSnapshot(container.windowTracker.windows) == false)
        await container.checkActiveManagedWindowsForAttachedSubwindowHealth()
        let afterHealthLeft = try #require(try? harness.axClient.readWindowSnapshot(pid: pidA, windowID: widA)?.frame)
        #expect(abs(afterHealthLeft.width - newLeftFrame.width) <= 4)
    }

    // MARK: - Bug #3A: Same-PID non-companion sibling above Mowen must NOT skip AXRaise

    @Test("Bug #3A: Same-PID sibling window or unrelated child process above Mowen forces AXRaise and re-raises Mowen's own companion")
    func evaluateParentRaiseZOrderRaisesWhenSamePIDSiblingOccludes() {
        let pidWeChat: pid_t = 14737
        let pidMowenAppEx: pid_t = 14781
        let pidOtherAppEx: pid_t = 14782
        let selfPID: pid_t = 99999

        let widWeChatMain = WindowID(154363)
        let widMowenAppEx = WindowID(154370)
        let widOtherAppEx = WindowID(154399)
        let widMowen = WindowID(154371)

        let entryWeChatMain = WindowServerSubwindowEntry(
            windowID: widWeChatMain,
            ownerPID: pidWeChat,
            frame: CGRect(x: 0, y: 25, width: 1598, height: 1380),
            layer: 0,
            isOnScreen: true
        )
        let entryMowenAppEx = WindowServerSubwindowEntry(
            windowID: widMowenAppEx,
            ownerPID: pidMowenAppEx,
            frame: CGRect(x: 1598, y: 25, width: 962, height: 1380),
            layer: 0,
            isOnScreen: true
        )
        let entryOtherAppEx = WindowServerSubwindowEntry(
            windowID: widOtherAppEx,
            ownerPID: pidOtherAppEx,
            frame: CGRect(x: 0, y: 25, width: 1598, height: 1380),
            layer: 0,
            isOnScreen: true
        )
        let entryMowen = WindowServerSubwindowEntry(
            windowID: widMowen,
            ownerPID: pidWeChat,
            frame: CGRect(x: 1598, y: 25, width: 962, height: 1380),
            layer: 0,
            isOnScreen: true
        )

        let isChild: (pid_t) -> Bool = { $0 == pidMowenAppEx || $0 == pidOtherAppEx }

        // Case 1: WeChat main (same PID, NOT in companions) sits above Mowen & Mowen's WeChatAppEx.
        let occludedBySamePIDSibling = AttachedSubwindowGeometry.evaluateParentRaiseZOrder(
            parentWindowID: widMowen,
            parentPID: pidWeChat,
            frontToBackEntries: [entryWeChatMain, entryMowenAppEx, entryMowen],
            companions: [entryMowenAppEx],
            selfPID: selfPID,
            childProcessCheck: isChild
        )
        #expect(occludedBySamePIDSibling.shouldSkipParentRaise == false)
        #expect(occludedBySamePIDSibling.companionsToReRaiseBackToFront.map(\.windowID) == [widMowenAppEx])

        // Case 2: Sibling's unrelated child overlay (NOT in Mowen's companions) sits above Mowen.
        let occludedByOtherChild = AttachedSubwindowGeometry.evaluateParentRaiseZOrder(
            parentWindowID: widMowen,
            parentPID: pidWeChat,
            frontToBackEntries: [entryOtherAppEx, entryMowenAppEx, entryMowen],
            companions: [entryMowenAppEx],
            selfPID: selfPID,
            childProcessCheck: isChild
        )
        #expect(occludedByOtherChild.shouldSkipParentRaise == false)
        #expect(occludedByOtherChild.companionsToReRaiseBackToFront.map(\.windowID) == [widMowenAppEx])

        // Case 3: Healthy order [MowenAppEx, Mowen] still skips parent raise so AppEx stays on top.
        let healthy = AttachedSubwindowGeometry.evaluateParentRaiseZOrder(
            parentWindowID: widMowen,
            parentPID: pidWeChat,
            frontToBackEntries: [entryMowenAppEx, entryMowen],
            companions: [entryMowenAppEx],
            selfPID: selfPID,
            childProcessCheck: isChild
        )
        #expect(healthy.shouldSkipParentRaise == true)
        #expect(healthy.companionsToReRaiseBackToFront.isEmpty)
    }

    // MARK: - Bug #3B: Stranded bottom-edge offscreen window detection & rescue

    @Test("Bug #3B: isFrameCornerParked catches stranded bottom-edge frames and ensureWindowVisible rescues even when savedFrame is poisoned")
    @MainActor
    func strandedBottomEdgeWindowIsDetectedAndRescued() async throws {
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let strandedBottomLeft = CGRect(x: 0, y: 1401, width: 962, height: 1380)
        let strandedBottomRight = CGRect(x: 2558, y: 1401, width: 962, height: 1380)
        let smallBottomRightPiP = CGRect(x: 2500, y: 1370, width: 60, height: 70)
        let intentionallyPeekingTitlebar = CGRect(x: 400, y: 1370, width: 900, height: 900)
        let normalWindow = CGRect(x: 1598, y: 25, width: 962, height: 1380)

        #expect(LiveWindowFrameParker.isFrameCornerParked(strandedBottomLeft, in: [display]) == true)
        #expect(LiveWindowFrameParker.isFrameCornerParked(strandedBottomRight, in: [display]) == true)
        #expect(LiveWindowFrameParker.isFrameCornerParked(smallBottomRightPiP, in: [display]) == false)
        #expect(LiveWindowFrameParker.isFrameCornerParked(intentionallyPeekingTitlebar, in: [display]) == false)
        #expect(LiveWindowFrameParker.isFrameCornerParked(normalWindow, in: [display]) == false)
        #expect(LiveWindowFrameParker.rescuedOnscreenFrame(for: CGRect(x: CGFloat.nan, y: 0, width: 200, height: 150), in: [display]) == nil)
        let smallRescued = LiveWindowFrameParker.rescuedOnscreenFrame(for: CGRect(x: 0, y: 1410, width: 180, height: 120), in: [display])
        #expect(smallRescued?.width == 180 && smallRescued?.height == 120)

        let harness = M8AppTestHarness(displays: makeSingle2560Display())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pidWeChat: pid_t = 14737
        let widMowen = WindowID(154371)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "WeChat",
                isRegularActivationPolicy: true,
                isActive: true
            )
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widMowen,
                pid: pidWeChat,
                title: "墨问",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: strandedBottomRight,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        // Re-strand the live window and poison saved lastKnownFrame (matching the live journal bug).
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widMowen,
                pid: pidWeChat,
                title: "墨问",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: strandedBottomRight,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()
        container.stageManager.updateWindowFrameRecord(
            widMowen,
            inStageID: stageID,
            frame: PersistedRect(strandedBottomLeft)
        )
        let rescuedCandidate = LiveWindowFrameParker.rescuedOnscreenFrame(
            for: strandedBottomRight,
            in: [CGRect(x: 0, y: 25, width: 2560, height: 1415)]
        )
        #expect(rescuedCandidate != nil)
        if let rescuedCandidate {
            #expect(LiveWindowFrameParker.isFrameCornerParked(rescuedCandidate, in: [display]) == false)
        }

        await container.stageManager.ensureWindowVisible(widMowen)
        let rescuedLive = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widMowen)?.frame)
        #expect(LiveWindowFrameParker.isFrameCornerParked(rescuedLive, in: [display]) == false)
        #expect(display.intersection(rescuedLive).height >= 500)
        #expect(display.intersection(rescuedLive).width >= 500)

        let healedSaved = container.stageManager.stage(for: stageID)?.windowRecords[widMowen]?.lastKnownFrame?.cgRect
        #expect(healedSaved != nil)
        if let healedSaved {
            #expect(LiveWindowFrameParker.isFrameCornerParked(healedSaved, in: [display]) == false)
        }
    }
}
