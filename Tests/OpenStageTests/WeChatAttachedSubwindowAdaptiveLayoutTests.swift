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

private final class WeChatQSplitterSimulator: @unchecked Sendable {
    enum StretchMode: Sendable {
        case rightAttachedStretches
        case leftMainStretchesFixedRight
    }

    struct State: Sendable {
        let parentWindowID: WindowID
        let attachedWindowID: WindowID
        let pid: pid_t
        let stretchMode: StretchMode
        var parentFrame: CGRect
        var leadingWidth: CGFloat
        var attachedOpen: Bool
        var minLeadingWidth: CGFloat
        var minAttachedWidth: CGFloat
        var previousObservedWidth: CGFloat
        var refuseLeftCompressionBelow: CGFloat?
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(
        parentWindowID: WindowID,
        attachedWindowID: WindowID,
        pid: pid_t,
        initialParentFrame: CGRect,
        initialLeadingWidth: CGFloat,
        attachedOpen: Bool = false,
        minLeadingWidth: CGFloat = 720,
        minAttachedWidth: CGFloat = 360,
        refuseLeftCompressionBelow: CGFloat? = nil,
        stretchMode: StretchMode = .rightAttachedStretches
    ) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                parentWindowID: parentWindowID,
                attachedWindowID: attachedWindowID,
                pid: pid,
                stretchMode: stretchMode,
                parentFrame: initialParentFrame,
                leadingWidth: initialLeadingWidth,
                attachedOpen: attachedOpen,
                minLeadingWidth: minLeadingWidth,
                minAttachedWidth: minAttachedWidth,
                previousObservedWidth: initialParentFrame.width,
                refuseLeftCompressionBelow: refuseLeftCompressionBelow
            )
        )
    }

    func openAttachedSubwindow(expandedParentFrame: CGRect, leadingWidth: CGFloat) {
        lock.withLock { state in
            state.attachedOpen = true
            state.parentFrame = expandedParentFrame
            state.leadingWidth = leadingWidth
            state.previousObservedWidth = expandedParentFrame.width
        }
    }

    func closeAttachedSubwindow(standaloneParentFrame: CGRect? = nil) {
        lock.withLock { state in
            state.attachedOpen = false
            if let standaloneParentFrame {
                state.parentFrame = standaloneParentFrame
                state.leadingWidth = standaloneParentFrame.width
                state.previousObservedWidth = standaloneParentFrame.width
            }
        }
    }

    @discardableResult
    func dragSplitterHandle(fromLocalX: CGFloat, toLocalX: CGFloat) -> Bool {
        lock.withLock { state in
            guard state.attachedOpen else { return false }
            guard abs(fromLocalX - state.leadingWidth) <= 6 else { return false }
            let effectiveMinLeading = max(state.minLeadingWidth, state.refuseLeftCompressionBelow ?? 0)
            let maxLeading = max(effectiveMinLeading, state.parentFrame.width - state.minAttachedWidth - 4)
            state.leadingWidth = min(maxLeading, max(effectiveMinLeading, toLocalX))
            return true
        }
    }

    func applyParentFrame(_ requestedFrame: CGRect) -> CGRect {
        lock.withLock { state in
            let nextOrigin = requestedFrame.origin
            var appliedWidth = requestedFrame.width
            if state.attachedOpen {
                let effectiveMinLeading = max(state.minLeadingWidth, state.refuseLeftCompressionBelow ?? 0)
                let minTotal = effectiveMinLeading + state.minAttachedWidth
                if appliedWidth < minTotal {
                    appliedWidth = minTotal
                }
                if appliedWidth < state.previousObservedWidth {
                    // Qt QSplitter shrinking behavior:
                    // Left pane tries to keep leadingWidth first; right pane absorbs shrink down to minAttachedWidth.
                    let remainingForAttached = appliedWidth - state.leadingWidth
                    if remainingForAttached < state.minAttachedWidth {
                        state.leadingWidth = max(effectiveMinLeading, appliedWidth - state.minAttachedWidth)
                    }
                } else if appliedWidth > state.previousObservedWidth {
                    switch state.stretchMode {
                    case .rightAttachedStretches:
                        // Legacy (0, 1) stretch: left chat pane stays fixed; right stretch pane absorbs expansion.
                        state.leadingWidth = min(state.leadingWidth, max(effectiveMinLeading, appliedWidth - state.minAttachedWidth))
                    case .leftMainStretchesFixedRight:
                        // Real WeChat 4.2.1 (1, 0) stretch: left chat pane absorbs 100% of expansion; right pane width stays fixed.
                        let delta = appliedWidth - state.previousObservedWidth
                        let maxLeading = max(effectiveMinLeading, appliedWidth - state.minAttachedWidth)
                        state.leadingWidth = min(maxLeading, state.leadingWidth + delta)
                    }
                }
                state.previousObservedWidth = appliedWidth
            } else {
                state.leadingWidth = appliedWidth
                state.previousObservedWidth = appliedWidth
            }
            let result = CGRect(
                x: nextOrigin.x,
                y: nextOrigin.y,
                width: appliedWidth,
                height: requestedFrame.height
            )
            state.parentFrame = result
            return result
        }
    }

    func currentSnapshot() -> (
        parentFrame: CGRect,
        leadingWidth: CGFloat,
        attachedWidth: CGFloat,
        attachedFrame: CGRect?,
        entries: [WindowServerSubwindowEntry]
    ) {
        lock.withLock { state in
            var entries: [WindowServerSubwindowEntry] = [
                WindowServerSubwindowEntry(
                    windowID: state.parentWindowID,
                    ownerPID: state.pid,
                    frame: state.parentFrame,
                    layer: 0,
                    isOnScreen: true
                )
            ]
            guard state.attachedOpen else {
                return (state.parentFrame, state.leadingWidth, 0, nil, entries)
            }
            let rightEdge = state.parentFrame.maxX - 4
            let attachedX = state.parentFrame.minX + state.leadingWidth
            let attachedW = max(0, rightEdge - attachedX)
            let attachedRect = CGRect(
                x: attachedX,
                y: state.parentFrame.minY + 4,
                width: attachedW,
                height: max(100, state.parentFrame.height - 8)
            )
            entries.append(
                WindowServerSubwindowEntry(
                    windowID: state.attachedWindowID,
                    ownerPID: state.pid,
                    frame: attachedRect,
                    layer: 0,
                    isOnScreen: true
                )
            )
            return (state.parentFrame, state.leadingWidth, attachedW, attachedRect, entries)
        }
    }
}

private func waitUntilCondition(
    timeoutSeconds: TimeInterval = 2.0,
    condition: @MainActor () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeoutSeconds)
    while Date() < deadline {
        if await MainActor.run(body: condition) {
            return true
        }
        try? await Task.sleep(nanoseconds: 15_000_000)
    }
    return await MainActor.run(body: condition)
}

@Suite("WeChat Attached Subwindow Adaptive Layout", .serialized)
struct WeChatAttachedSubwindowAdaptiveLayoutTests {
    private func makeSingle5KDisplay() -> [RawDisplayInfo] {
        [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main 5K Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
                primaryDisplayHeight: 1440,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
    }

    @Test("T1: detectRightDockedSubwindow matches attached layer-0 subwindow and excludes helpers, mini-programs, overlays, and top-level windows")
    func detectRightDockedSubwindowAndExclusions() {
        let parentID = WindowID(711)
        let parentPID: pid_t = 1388
        let expandedParentFrame = CGRect(x: 307, y: 158, width: 2252, height: 1184)
        let clampedParentFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)
        let targetPaneFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)

        let attachedEntry = WindowServerSubwindowEntry(
            windowID: WindowID(47464),
            ownerPID: parentPID,
            frame: CGRect(x: 1897, y: 162, width: 658, height: 1176),
            layer: 0
        )
        let crossPIDHelper = WindowServerSubwindowEntry(
            windowID: WindowID(47463),
            ownerPID: 4014,
            frame: CGRect(x: 307, y: 158, width: 1946, height: 1184),
            layer: 0
        )
        let fullWidthSamePID = WindowServerSubwindowEntry(
            windowID: WindowID(47470),
            ownerPID: parentPID,
            frame: CGRect(x: 307, y: 158, width: 2252, height: 1184),
            layer: 0
        )
        let floatingMiniProgram = WindowServerSubwindowEntry(
            windowID: WindowID(42235),
            ownerPID: parentPID,
            frame: CGRect(x: 1550, y: 300, width: 700, height: 640),
            layer: 0
        )
        let elevatedOverlay = WindowServerSubwindowEntry(
            windowID: WindowID(47999),
            ownerPID: parentPID,
            frame: CGRect(x: 1897, y: 162, width: 658, height: 1176),
            layer: 8
        )

        let detected = AttachedSubwindowGeometry.detectRightDockedSubwindow(
            parentWindowID: parentID,
            parentPID: parentPID,
            parentFrame: expandedParentFrame,
            entries: [
                WindowServerSubwindowEntry(windowID: parentID, ownerPID: parentPID, frame: expandedParentFrame, layer: 0),
                crossPIDHelper,
                fullWidthSamePID,
                floatingMiniProgram,
                elevatedOverlay,
                attachedEntry
            ],
            excludedTopLevelWindowIDs: [parentID]
        )
        #expect(detected?.entry.windowID == WindowID(47464))
        #expect(detected?.leadingWidth == 1590)
        #expect(detected?.attachedWidth == 658)
        let overflowNeedsWork = detected.map {
            AttachedSubwindowGeometry.needsRebalanceOrFallback(
                parentFrame: expandedParentFrame,
                targetPaneFrame: targetPaneFrame,
                match: $0
            )
        } ?? false
        #expect(overflowNeedsWork == true)

        // Exclusions when attachedEntry itself is absent or listed in excludedTopLevelWindowIDs.
        let excludedOnly = AttachedSubwindowGeometry.detectRightDockedSubwindow(
            parentWindowID: parentID,
            parentPID: parentPID,
            parentFrame: expandedParentFrame,
            entries: [crossPIDHelper, fullWidthSamePID, floatingMiniProgram, elevatedOverlay, attachedEntry],
            excludedTopLevelWindowIDs: [parentID, WindowID(47464)]
        )
        #expect(excludedOnly == nil)

        // Clamped crushed state (1946pt parent, 360pt attached subwindow) triggers needsRebalanceOrFallback.
        let crushedMatch = AttachedSubwindowGeometry.detectRightDockedSubwindow(
            parentWindowID: parentID,
            parentPID: parentPID,
            parentFrame: clampedParentFrame,
            entries: [
                WindowServerSubwindowEntry(
                    windowID: WindowID(47464),
                    ownerPID: parentPID,
                    frame: CGRect(x: 1889, y: 162, width: 360, height: 1176),
                    layer: 0
                )
            ],
            excludedTopLevelWindowIDs: [parentID]
        )
        #expect(crushedMatch != nil)
        let crushedNeedsWork = crushedMatch.map {
            AttachedSubwindowGeometry.needsRebalanceOrFallback(
                parentFrame: clampedParentFrame,
                targetPaneFrame: targetPaneFrame,
                match: $0
            )
        } ?? false
        #expect(crushedNeedsWork == true)

        // Balanced state inside Centered Focus (1946pt parent, 856pt attached subwindow) needs NO rebalance.
        let balancedMatch = AttachedSubwindowGeometry.detectRightDockedSubwindow(
            parentWindowID: parentID,
            parentPID: parentPID,
            parentFrame: clampedParentFrame,
            entries: [
                WindowServerSubwindowEntry(
                    windowID: WindowID(47464),
                    ownerPID: parentPID,
                    frame: CGRect(x: 1393, y: 162, width: 856, height: 1176),
                    layer: 0
                )
            ],
            excludedTopLevelWindowIDs: [parentID]
        )
        let balancedNeedsWork = balancedMatch.map {
            AttachedSubwindowGeometry.needsRebalanceOrFallback(
                parentFrame: clampedParentFrame,
                targetPaneFrame: targetPaneFrame,
                match: $0
            )
        } ?? true
        #expect(balancedNeedsWork == false)
    }

    @Test("T2: Opening attached subwindow in Centered Focus rebalances inside the pane, restores the standalone frame after close, and leaves Native mode untouched")
    @MainActor
    func centeredFocusTwoStepRebalanceAndNativeExclusion() async throws {
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.attachedSubwindowStepDelayNanoseconds = 0
        container.driftConvergenceDebounceNanoseconds = 10_000_000

        let pidWeChat: pid_t = 1388
        let widWeChat = WindowID(711)
        let widAttached = WindowID(47464)
        let widNative = WindowID(912)
        let pidNative: pid_t = 2912

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidNative, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat Native", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 307, y: 158, width: 1946, height: 1184),
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        await Task.yield()

        let stage1ID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let targetPaneFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
        #expect(abs(targetPaneFrame.width - 1946) <= 4)

        let sim = WeChatQSplitterSimulator(
            parentWindowID: widWeChat,
            attachedWindowID: widAttached,
            pid: pidWeChat,
            initialParentFrame: targetPaneFrame,
            initialLeadingWidth: targetPaneFrame.width
        )
        container.windowServerSubwindowsProvider = {
            sim.currentSnapshot().entries
        }
        harness.axClient.setFrameOverride { reqFrame, pid, wid in
            guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
            return sim.applyParentFrame(reqFrame)
        }
        harness.axClient.setSplitterAdjustHandler { _, _, _ in false }

        // User opens a link inside WeChat -> Qt widens WeChat out of Centered Focus to 2252pt.
        let expandedFrame = CGRect(
            x: targetPaneFrame.minX,
            y: targetPaneFrame.minY,
            width: 2252,
            height: targetPaneFrame.height
        )
        sim.openAttachedSubwindow(expandedParentFrame: expandedFrame, leadingWidth: 1590)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expandedFrame,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        let settled = await waitUntilCondition(timeoutSeconds: 2.0) {
            let snap = sim.currentSnapshot()
            return abs(snap.parentFrame.width - targetPaneFrame.width) <= 4
                && snap.attachedWidth >= AttachedSubwindowGeometry.minimumUnoccludedAttachedWidth
        }
        #expect(settled == true)

        let finalSnap = sim.currentSnapshot()
        let finalAXFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
        let splitterAttempts = harness.axClient.splitterAdjustCalls.count
        let usedCompressionStep = harness.axClient.setFrameHistory.contains { entry in
            entry.windowID == widWeChat && entry.frame.width < targetPaneFrame.width - 100
        }
        #expect(splitterAttempts >= 1)
        #expect(usedCompressionStep == true)
        #expect(abs(finalAXFrame.width - targetPaneFrame.width) <= 2)
        #expect(finalSnap.leadingWidth <= 1120)
        #expect(finalSnap.attachedWidth >= 800)
        #expect(container.attachedSubwindowFallbackByWindowID[widWeChat] == nil)

        container.autoRetileTask?.cancel()
        container.autoRetileTask = nil
        container.managedWindowFollowUpProbeTask?.cancel()
        container.managedWindowFollowUpProbeTask = nil
        container.managedWindowDriftConvergenceTask?.cancel()
        container.managedWindowDriftConvergenceTask = nil

        // The attached WindowServer window closes without ever becoming an AX-tracked window,
        // while WeChat leaves its top-level frame expanded.
        sim.closeAttachedSubwindow(standaloneParentFrame: expandedFrame)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expandedFrame,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        container.suppressAttachedSubwindowRebalance = true
        container.isDragInteractionActive = true
        await container.windowTracker.refreshAll()
        try? await Task.sleep(for: .milliseconds(50))
        container.autoRetileTask?.cancel()
        container.autoRetileTask = nil
        container.managedWindowFollowUpProbeTask?.cancel()
        container.managedWindowFollowUpProbeTask = nil
        container.managedWindowDriftConvergenceTask?.cancel()
        container.managedWindowDriftConvergenceTask = nil
        container.suppressAttachedSubwindowRebalance = false
        container.isDragInteractionActive = false

        #expect(sim.currentSnapshot().parentFrame == expandedFrame)
        await container.checkActiveManagedWindowsForAttachedSubwindowHealth()
        let restoredAfterClose = await waitUntilCondition(timeoutSeconds: 1.5) {
            let frame = sim.currentSnapshot().parentFrame
            return abs(frame.width - targetPaneFrame.width) <= 4
                && abs(frame.minX - targetPaneFrame.minX) <= 4
        }
        #expect(restoredAfterClose == true)
        #expect(container.completedAttachedSubwindowRebalances.contains(where: {
            $0.windowID == widWeChat
        }) == false)

        // Native mode check: switch to a Native-mode stage with an expanded attached window -> untouched.
        let nativeStage = try await container.stageManager.createStage(name: "Native", mode: .native)
        let nativeExpanded = CGRect(x: 120, y: 120, width: 2200, height: 1100)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widNative,
                pid: pidNative,
                title: "Native WeChat",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: nativeExpanded,
                isMain: true,
                isFocused: true
            )
        ], for: pidNative)
        let nativeSim = WeChatQSplitterSimulator(
            parentWindowID: widNative,
            attachedWindowID: WindowID(48888),
            pid: pidNative,
            initialParentFrame: nativeExpanded,
            initialLeadingWidth: 1550,
            attachedOpen: true
        )
        container.windowServerSubwindowsProvider = { nativeSim.currentSnapshot().entries }
        _ = try await container.stageManager.assignWindow(widNative, toStageID: nativeStage.id)
        _ = try await container.stageManager.switchToStage(nativeStage.id)
        await container.windowTracker.refreshAll()
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        await container.performManagedWindowDriftConvergence()
        let nativeHistory = harness.axClient.setFrameHistory.filter { $0.windowID == widNative }
        #expect(nativeHistory.isEmpty)
    }

    @Test("T3: Startup or stage switch heals already-clamped Centered Focus WeChat whose attached subwindow is crushed at 360pt")
    @MainActor
    func startupOrSwitchHealsAlreadyClampedCrushedSubwindow() async throws {
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.attachedSubwindowStepDelayNanoseconds = 0

        let pidWeChat: pid_t = 1388
        let widWeChat = WindowID(711)
        let widAttached = WindowID(47464)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true)
        ])
        let expectedPaneFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expectedPaneFrame,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stageID, persist: false)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let solvedPane = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
        let sim = WeChatQSplitterSimulator(
            parentWindowID: widWeChat,
            attachedWindowID: widAttached,
            pid: pidWeChat,
            initialParentFrame: solvedPane,
            initialLeadingWidth: solvedPane.width - 364,
            attachedOpen: true
        )
        container.windowServerSubwindowsProvider = { sim.currentSnapshot().entries }
        harness.axClient.setFrameOverride { reqFrame, pid, wid in
            guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
            return sim.applyParentFrame(reqFrame)
        }
        harness.axClient.setSplitterAdjustHandler { _, _, _ in false }

        // Simulate retileActiveStage on switch/startup when parent width already equals targetPaneFrame.width
        // while attached subwindow is crushed at 360pt.
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let healedSnap = sim.currentSnapshot()
        #expect(abs(healedSnap.parentFrame.width - solvedPane.width) <= 2)
        #expect(healedSnap.attachedWidth >= 800)
        #expect(healedSnap.leadingWidth <= 1120)
    }

    @Test("T4: Narrow pane or unyielding splitter enters horizontally symmetric centered fallback without looping and auto-restores when subwindow closes")
    @MainActor
    func symmetricCenteredFallbackAndAutoRestoreOnClose() async throws {
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.attachedSubwindowStepDelayNanoseconds = 0
        container.driftConvergenceDebounceNanoseconds = 10_000_000

        let pidWeChat: pid_t = 1388
        let widWeChat = WindowID(711)
        let widAttached = WindowID(47464)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true)
        ])

        let narrowPresetID = UUID()
        let leftPaneID = UUID()
        let rightPaneID = UUID()
        let dualNarrowPreset = BentoPreset(
            id: narrowPresetID,
            name: "Split 40/60",
            isBuiltIn: false,
            isLockedStructure: true,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.40,
                first: .pane(id: leftPaneID, title: "WeChat", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: rightPaneID, title: "Notes", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 0, y: 25, width: 1000, height: 1380),
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        try container.tabbedPresetStore.upsertPreset(dualNarrowPreset, persist: false)
        try container.tabbedPresetStore.assignPreset(narrowPresetID, to: stageID, persist: false)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            leftPaneID: BentoPaneRuntimeState(id: leftPaneID, title: "WeChat", windowIDs: [widWeChat], activeTabIndex: 0),
            rightPaneID: BentoPaneRuntimeState(id: rightPaneID, title: "Notes", windowIDs: [], activeTabIndex: 0)
        ]
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let narrowTargetFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
        #expect(narrowTargetFrame.width <= 1060)

        // App refuses to compress left pane below 820pt -> 1020pt pane cannot fit 820 + 580 without occlusion.
        let sim = WeChatQSplitterSimulator(
            parentWindowID: widWeChat,
            attachedWindowID: widAttached,
            pid: pidWeChat,
            initialParentFrame: narrowTargetFrame,
            initialLeadingWidth: narrowTargetFrame.width,
            minLeadingWidth: 820,
            minAttachedWidth: 360,
            refuseLeftCompressionBelow: 820
        )
        container.windowServerSubwindowsProvider = { sim.currentSnapshot().entries }
        harness.axClient.setFrameOverride { reqFrame, pid, wid in
            guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
            return sim.applyParentFrame(reqFrame)
        }
        harness.axClient.setSplitterAdjustHandler { _, _, _ in false }

        let expandedParent = CGRect(
            x: narrowTargetFrame.minX,
            y: narrowTargetFrame.minY,
            width: 1460,
            height: narrowTargetFrame.height
        )
        sim.openAttachedSubwindow(expandedParentFrame: expandedParent, leadingWidth: 820)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expandedParent,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()
        await container.performManagedWindowDriftConvergence()

        let fallbackRecord = container.attachedSubwindowFallbackByWindowID[widWeChat]
        let fallbackSnap = sim.currentSnapshot()
        let leftMargin = fallbackSnap.parentFrame.minX - mon.safeAreaFrame.minX
        let rightMargin = mon.safeAreaFrame.maxX - fallbackSnap.parentFrame.maxX
        #expect(fallbackRecord != nil)
        #expect(fallbackSnap.attachedWidth >= AttachedSubwindowGeometry.minimumUnoccludedAttachedWidth)
        #expect(abs(leftMargin - rightMargin) <= 2)

        // Repeated convergence + retileActiveStage while subwindow stays open MUST NOT shrink back or loop.
        let historyCountBefore = harness.axClient.setFrameHistory.filter { $0.windowID == widWeChat }.count
        await container.performManagedWindowDriftConvergence()
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        await container.performManagedWindowDriftConvergence()
        let historyCountAfter = harness.axClient.setFrameHistory.filter { $0.windowID == widWeChat }.count
        let preservedFrame = sim.currentSnapshot().parentFrame
        #expect(abs(preservedFrame.width - fallbackSnap.parentFrame.width) <= 2)
        #expect(historyCountAfter == historyCountBefore)

        // Closing attached subwindow auto-restores WeChat back to narrowTargetFrame cleanly.
        sim.closeAttachedSubwindow()
        await container.performManagedWindowDriftConvergence()
        let restoredFrame = sim.currentSnapshot().parentFrame
        #expect(container.attachedSubwindowFallbackByWindowID[widWeChat] == nil)
        #expect(abs(restoredFrame.width - narrowTargetFrame.width) <= 2)
        #expect(abs(restoredFrame.minX - narrowTargetFrame.minX) <= 2)
    }

    @Test("T5: DriftRepairScheduler resetUnchangedAttempts preserves exhaustion, small max-size window stops cleanly, and drag guard suppresses convergence")
    @MainActor
    func driftRepairExhaustionAndDragGuard() async throws {
        // Unit check on DriftRepairScheduler directly.
        let scheduler = DriftRepairScheduler(standardTolerance: 4.0, terminalTolerance: 24.0, maxAttemptsPerWindow: 2)
        let testWID = WindowID(8801)
        let target1 = CGRect(x: 307, y: 158, width: 1946, height: 1184)
        let driftedActual = CGRect(x: 307, y: 158, width: 900, height: 700)
        scheduler.recordExpectedFrames([testWID: target1], resetUnchangedAttempts: false)
        let firstRepairs = scheduler.driftedTargets(actualFrames: [testWID: driftedActual], bundleIDs: [:])
        #expect(firstRepairs[testWID] == target1)
        scheduler.recordExpectedFrames([testWID: target1], resetUnchangedAttempts: false)
        let secondRepairs = scheduler.driftedTargets(actualFrames: [testWID: driftedActual], bundleIDs: [:])
        #expect(secondRepairs[testWID] == target1)
        scheduler.recordExpectedFrames([testWID: target1], resetUnchangedAttempts: false)
        let thirdRepairs = scheduler.driftedTargets(actualFrames: [testWID: driftedActual], bundleIDs: [:])
        #expect(thirdRepairs.isEmpty)

        // Changed target resets attempts cleanly.
        let target2 = CGRect(x: 200, y: 100, width: 1600, height: 1000)
        scheduler.recordExpectedFrames([testWID: target2], resetUnchangedAttempts: false)
        let changedTargetRepairs = scheduler.driftedTargets(actualFrames: [testWID: driftedActual], bundleIDs: [:])
        #expect(changedTargetRepairs[testWID] == target2)

        // End-to-end check: small max-size window without attached subwindow stops within bounded repairs + drag guard.
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.attachedSubwindowStepDelayNanoseconds = 0

        let pidSmall: pid_t = 7701
        let widSmall = WindowID(77010)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidSmall, bundleIdentifier: "com.example.panel", localizedName: "SmallPanel", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setMaxSize(CGSize(width: 900, height: 700), for: widSmall)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widSmall,
                pid: pidSmall,
                title: "Panel",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 307, y: 158, width: 900, height: 700),
                isMain: true,
                isFocused: true
            )
        ], for: pidSmall)
        container.windowServerSubwindowsProvider = {
            [WindowServerSubwindowEntry(windowID: widSmall, ownerPID: pidSmall, frame: CGRect(x: 307, y: 158, width: 900, height: 700), layer: 0)]
        }

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stageID, persist: false)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        // While user drag is active, convergence MUST make zero AX calls.
        let beforeDragCount = harness.axClient.setFrameHistory.filter { $0.windowID == widSmall }.count
        container.isDragInteractionActive = true
        await container.performManagedWindowDriftConvergence()
        let duringDragCount = harness.axClient.setFrameHistory.filter { $0.windowID == widSmall }.count
        #expect(duringDragCount == beforeDragCount)
        container.isDragInteractionActive = false

        // Multiple drift repair passes stop cleanly within bounded attempts (never infinite loop).
        await container.performBoundedDriftRepairIfNeeded()
        await container.performBoundedDriftRepairIfNeeded()
        await container.performBoundedDriftRepairIfNeeded()
        await container.performBoundedDriftRepairIfNeeded()
        let afterLoopCount = harness.axClient.setFrameHistory.filter { $0.windowID == widSmall }.count
        let deltaWrites = afterLoopCount - duringDragCount
        #expect(deltaWrites <= 2)
    }

    @Test("T6: Switching away and back across multiple stage round-trips keeps Tier 3 fallback active cleanly with zero retry flicker and restores on close")
    @MainActor
    func repeatedStageRoundTripsPreserveTier3FallbackUntilSubwindowCloses() async throws {
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.attachedSubwindowStepDelayNanoseconds = 0

        let pidWeChat: pid_t = 1388
        let widWeChat = WindowID(711)
        let widAttached = WindowID(47464)
        let pidNotes: pid_t = 2400
        let widNotes = WindowID(2401)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidNotes, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])

        let narrowPresetID = UUID()
        let leftPaneID = UUID()
        let rightPaneID = UUID()
        let dualNarrowPreset = BentoPreset(
            id: narrowPresetID,
            name: "Split 40/60 RoundTrip",
            isBuiltIn: false,
            isLockedStructure: true,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.40,
                first: .pane(id: leftPaneID, title: "WeChat", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: rightPaneID, title: "Other", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 0, y: 25, width: 1000, height: 1380),
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widNotes,
                pid: pidNotes,
                title: "Notes",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 0, y: 25, width: 1200, height: 900),
                isMain: true,
                isFocused: false
            )
        ], for: pidNotes)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Stage 2", mode: .native)
        _ = try await container.stageManager.assignWindow(widNotes, toStageID: stage2.id)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        try container.tabbedPresetStore.upsertPreset(dualNarrowPreset, persist: false)
        try container.tabbedPresetStore.assignPreset(narrowPresetID, to: stage1ID, persist: false)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: mon.stableKey)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            leftPaneID: BentoPaneRuntimeState(id: leftPaneID, title: "WeChat", windowIDs: [widWeChat], activeTabIndex: 0),
            rightPaneID: BentoPaneRuntimeState(id: rightPaneID, title: "Other", windowIDs: [], activeTabIndex: 0)
        ]
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let narrowTargetFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
        let sim = WeChatQSplitterSimulator(
            parentWindowID: widWeChat,
            attachedWindowID: widAttached,
            pid: pidWeChat,
            initialParentFrame: narrowTargetFrame,
            initialLeadingWidth: narrowTargetFrame.width,
            minLeadingWidth: 820,
            minAttachedWidth: 360,
            refuseLeftCompressionBelow: 820
        )
        container.windowServerSubwindowsProvider = { sim.currentSnapshot().entries }
        harness.axClient.setFrameOverride { reqFrame, pid, wid in
            guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
            return sim.applyParentFrame(reqFrame)
        }
        harness.axClient.setSplitterAdjustHandler { _, _, _ in false }

        let expandedParent = CGRect(
            x: narrowTargetFrame.minX,
            y: narrowTargetFrame.minY,
            width: 1460,
            height: narrowTargetFrame.height
        )
        sim.openAttachedSubwindow(expandedParentFrame: expandedParent, leadingWidth: 820)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expandedParent,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()
        await container.performManagedWindowDriftConvergence()

        // Perform 3 full round-trips to Stage 2 and back to Stage 1 while widAttached remains open.
        for round in 1...3 {
            _ = try await container.stageManager.switchToStage(stage2.id)
            await container.stageActivationLayoutTask?.value

            let splitterCountBeforeReturn = harness.axClient.splitterAdjustCalls.count
            _ = try await container.stageManager.switchToStage(stage1ID)
            await container.stageActivationLayoutTask?.value
            let splitterCountAfterReturn = harness.axClient.splitterAdjustCalls.count

            let snap = sim.currentSnapshot()
            let fallbackRecord = container.attachedSubwindowFallbackByWindowID[widWeChat]
            let leftMargin = snap.parentFrame.minX - mon.safeAreaFrame.minX
            let rightMargin = mon.safeAreaFrame.maxX - snap.parentFrame.maxX
            #expect(fallbackRecord != nil)
            #expect(snap.attachedWidth >= AttachedSubwindowGeometry.minimumUnoccludedAttachedWidth)
            #expect(abs(leftMargin - rightMargin) <= 2)
            if round >= 2 {
                // On 3rd+ encounter (failureCount == 2 already recorded on round 1 -> 2), skips Tier 1/2 probing.
                #expect(splitterCountAfterReturn == splitterCountBeforeReturn)
            }
        }

        // Closing the attached subwindow restores back to narrowTargetFrame.
        sim.closeAttachedSubwindow()
        await container.performManagedWindowDriftConvergence()
        let restored = sim.currentSnapshot().parentFrame
        #expect(container.attachedSubwindowFallbackByWindowID[widWeChat] == nil)
        #expect(abs(restored.width - narrowTargetFrame.width) <= 2)
    }

    @Test("T7: Real (1,0) QSplitter + springAnimation + AX-tracked delayed subwindow auto-adapts live without Stage switch and avoids tab capture")
    @MainActor
    func realWeChatLeftStretchAndDelayedAXSubwindowAutoAdaptsLive() async throws {
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = true
        container.preferencesStore.tabStackNewWindowPlacement = .automatic
        container.attachedSubwindowStepDelayNanoseconds = 5_000_000
        container.driftConvergenceDebounceNanoseconds = 10_000_000

        let pidWeChat: pid_t = 1388
        let widWeChat = WindowID(711)
        let widAttached = WindowID(54933)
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
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 307, y: 158, width: 1946, height: 1184),
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        await Task.yield()

        let stage1ID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let targetPaneFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
        let sim = WeChatQSplitterSimulator(
            parentWindowID: widWeChat,
            attachedWindowID: widAttached,
            pid: pidWeChat,
            initialParentFrame: targetPaneFrame,
            initialLeadingWidth: targetPaneFrame.width,
            stretchMode: .leftMainStretchesFixedRight
        )
        let dragCountLock = OSAllocatedUnfairLock(initialState: 0)
        container.windowServerSubwindowsProvider = { sim.currentSnapshot().entries }
        container.targetedSplitterDragHandler = { pid, wid, _, fromX, toX in
            guard pid == pidWeChat, wid == widWeChat else { return false }
            let moved = sim.dragSplitterHandle(fromLocalX: fromX, toLocalX: toX)
            if moved {
                dragCountLock.withLock { $0 += 1 }
            }
            return moved
        }
        harness.axClient.setFrameOverride { reqFrame, pid, wid in
            guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
            return sim.applyParentFrame(reqFrame)
        }
        harness.axClient.setSplitterAdjustHandler { _, _, _ in false }

        // Step A: Main window widens FIRST before async QWindowContainer subwindow attaches.
        let expandedFrame = CGRect(
            x: targetPaneFrame.minX,
            y: targetPaneFrame.minY,
            width: 2252,
            height: targetPaneFrame.height
        )
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expandedFrame,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        // Step B: 80ms later, docked subwindow materializes (AND appears as an AXWindow in kAXWindowsAttribute!).
        try? await Task.sleep(for: .milliseconds(80))
        sim.openAttachedSubwindow(expandedParentFrame: expandedFrame, leadingWidth: 1582)
        let attachedInitRect = sim.currentSnapshot().attachedFrame ?? CGRect(x: 1889, y: 162, width: 658, height: 1176)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expandedFrame,
                isMain: true,
                isFocused: true
            ),
            AXWindowSnapshot(
                windowID: widAttached,
                pid: pidWeChat,
                title: "",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: attachedInitRect,
                isMain: false,
                isFocused: false
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        let settled = await waitUntilCondition(timeoutSeconds: 2.5) {
            let snap = sim.currentSnapshot()
            return abs(snap.parentFrame.width - targetPaneFrame.width) <= 4
                && snap.attachedWidth >= 800
                && snap.leadingWidth <= 1120
        }
        #expect(settled == true)

        let finalSnap = sim.currentSnapshot()
        let dragCallsAfterRebalance = dragCountLock.withLock { $0 }
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: mon.stableKey)
        let assignedPaneWIDs = Set(container.bentoPaneStatesByStageDisplay[sdKey]?.values.flatMap(\.windowIDs) ?? [])
        #expect(abs(finalSnap.parentFrame.width - targetPaneFrame.width) <= 4)
        #expect(finalSnap.attachedWidth >= 800)
        #expect(finalSnap.leadingWidth <= 1120)
        #expect(assignedPaneWIDs == Set([widWeChat]))
        #expect(dragCallsAfterRebalance >= 1)

        // Repeated convergence with no new overflow MUST NOT re-drag (preserves user splitter edits).
        await container.performManagedWindowDriftConvergence()
        let dragCallsAfterRepeat = dragCountLock.withLock { $0 }
        #expect(dragCallsAfterRepeat == dragCallsAfterRebalance)
    }

    @Test("T8: Narrow pane Tier 3 fallback under (1,0) stretch also drags splitter so attached subwindow stays unoccluded")
    @MainActor
    func narrowPaneTier3FallbackWithLeftMainStretchRebalancesAttachedWidth() async throws {
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.attachedSubwindowStepDelayNanoseconds = 5_000_000
        container.driftConvergenceDebounceNanoseconds = 10_000_000

        let pidWeChat: pid_t = 1388
        let widWeChat = WindowID(711)
        let widAttached = WindowID(54933)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true)
        ])

        let narrowPresetID = UUID()
        let leftPaneID = UUID()
        let rightPaneID = UUID()
        let dualNarrowPreset = BentoPreset(
            id: narrowPresetID,
            name: "Split 40/60 RealStretch",
            isBuiltIn: false,
            isLockedStructure: true,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.40,
                first: .pane(id: leftPaneID, title: "WeChat", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: rightPaneID, title: "Notes", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 0, y: 25, width: 1000, height: 1380),
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        try container.tabbedPresetStore.upsertPreset(dualNarrowPreset, persist: false)
        try container.tabbedPresetStore.assignPreset(narrowPresetID, to: stageID, persist: false)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            leftPaneID: BentoPaneRuntimeState(id: leftPaneID, title: "WeChat", windowIDs: [widWeChat], activeTabIndex: 0),
            rightPaneID: BentoPaneRuntimeState(id: rightPaneID, title: "Notes", windowIDs: [], activeTabIndex: 0)
        ]
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let narrowTargetFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
        let sim = WeChatQSplitterSimulator(
            parentWindowID: widWeChat,
            attachedWindowID: widAttached,
            pid: pidWeChat,
            initialParentFrame: narrowTargetFrame,
            initialLeadingWidth: narrowTargetFrame.width,
            minLeadingWidth: 720,
            minAttachedWidth: 360,
            refuseLeftCompressionBelow: 720,
            stretchMode: .leftMainStretchesFixedRight
        )
        let dragCountLock = OSAllocatedUnfairLock(initialState: 0)
        container.windowServerSubwindowsProvider = { sim.currentSnapshot().entries }
        container.targetedSplitterDragHandler = { pid, wid, _, fromX, toX in
            guard pid == pidWeChat, wid == widWeChat else { return false }
            let moved = sim.dragSplitterHandle(fromLocalX: fromX, toLocalX: toX)
            if moved {
                dragCountLock.withLock { $0 += 1 }
            }
            return moved
        }
        harness.axClient.setFrameOverride { reqFrame, pid, wid in
            guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
            return sim.applyParentFrame(reqFrame)
        }
        harness.axClient.setSplitterAdjustHandler { _, _, _ in false }

        let expandedParent = CGRect(x: narrowTargetFrame.minX, y: narrowTargetFrame.minY, width: 1460, height: narrowTargetFrame.height)
        sim.openAttachedSubwindow(expandedParentFrame: expandedParent, leadingWidth: 1100)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expandedParent,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()
        await container.performManagedWindowDriftConvergence()

        let fallbackSnap = sim.currentSnapshot()
        let fallbackRecord = container.attachedSubwindowFallbackByWindowID[widWeChat]
        let leftMargin = fallbackSnap.parentFrame.minX - mon.safeAreaFrame.minX
        let rightMargin = mon.safeAreaFrame.maxX - fallbackSnap.parentFrame.maxX
        let drags = dragCountLock.withLock { $0 }
        #expect(fallbackRecord != nil)
        #expect(abs(leftMargin - rightMargin) <= 2)
        #expect(fallbackSnap.attachedWidth >= AttachedSubwindowGeometry.minimumUnoccludedAttachedWidth)
        #expect(drags >= 1)

        sim.closeAttachedSubwindow()
        await container.performManagedWindowDriftConvergence()
        let restored = sim.currentSnapshot().parentFrame
        #expect(container.attachedSubwindowFallbackByWindowID[widWeChat] == nil)
        #expect(abs(restored.width - narrowTargetFrame.width) <= 2)
    }

    @Test("T9: Companion WeChatAppEx and subwindow Z-order policy protects against background auto-retile raises and detects inversions")
    @MainActor
    func companionOverlayZOrderProtectionAndBackgroundRetileSkip() async throws {
        // Part A: Pure companion detection & Z-order evaluation policy.
        let pidWeChat: pid_t = 1388
        let pidAppEx: pid_t = 4014
        let pidForeign: pid_t = 9001
        let selfPID: pid_t = 99999
        let widMain = WindowID(711)
        let widAppEx = WindowID(54932)
        let widAttached = WindowID(54933)
        let widForeign = WindowID(90001)
        let parentFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)

        let entryMain = WindowServerSubwindowEntry(windowID: widMain, ownerPID: pidWeChat, frame: parentFrame, layer: 0, isOnScreen: true)
        let entryAppEx = WindowServerSubwindowEntry(windowID: widAppEx, ownerPID: pidAppEx, frame: parentFrame, layer: 0, isOnScreen: true)
        let entryAttached = WindowServerSubwindowEntry(windowID: widAttached, ownerPID: pidWeChat, frame: CGRect(x: 1393, y: 162, width: 856, height: 1176), layer: 0, isOnScreen: true)
        let entryForeign = WindowServerSubwindowEntry(windowID: widForeign, ownerPID: pidForeign, frame: CGRect(x: 400, y: 200, width: 600, height: 600), layer: 0, isOnScreen: true)

        let childCheck: (pid_t) -> Bool = { $0 == pidAppEx }
        let companions = CompanionOverlayZOrderPolicy.companionOverlayEntries(
            parentWindowID: widMain,
            parentPID: pidWeChat,
            parentFrame: parentFrame,
            entries: [entryAttached, entryAppEx, entryMain, entryForeign],
            excludedManagedWindowIDs: [widMain],
            childProcessCheck: childCheck
        )
        let companionIDs = Set(companions.map(\.windowID))
        #expect(companionIDs == Set([widAttached, widAppEx]))

        // Healthy [54933, 54932, 711]: skip parent kAXRaiseAction so WeChatAppEx stays on top of MainWindow.
        let healthyEval = CompanionOverlayZOrderPolicy.evaluateParentRaiseZOrder(
            parentWindowID: widMain,
            parentPID: pidWeChat,
            frontToBackEntries: [entryAttached, entryAppEx, entryMain],
            companions: companions,
            selfPID: selfPID,
            childProcessCheck: childCheck
        )
        #expect(healthyEval.shouldSkipParentRaise == true)
        #expect(healthyEval.companionsToReRaiseBackToFront.isEmpty == true)

        // Foreign window in front: do not skip parent raise, and re-raise [54932, 54933] back-to-front after parent.
        let occludedEval = CompanionOverlayZOrderPolicy.evaluateParentRaiseZOrder(
            parentWindowID: widMain,
            parentPID: pidWeChat,
            frontToBackEntries: [entryForeign, entryAttached, entryAppEx, entryMain],
            companions: companions,
            selfPID: selfPID,
            childProcessCheck: childCheck
        )
        #expect(occludedEval.shouldSkipParentRaise == false)
        let occludedOrder = occludedEval.companionsToReRaiseBackToFront.map(\.windowID)
        #expect(occludedOrder == [widAppEx, widAttached])

        // Inverted [54933, 711, 54932] (MainWindow above WeChatAppEx): must re-raise [54932, 54933].
        let invertedEval = CompanionOverlayZOrderPolicy.evaluateParentRaiseZOrder(
            parentWindowID: widMain,
            parentPID: pidWeChat,
            frontToBackEntries: [entryAttached, entryMain, entryAppEx],
            companions: companions,
            selfPID: selfPID,
            childProcessCheck: childCheck
        )
        #expect(invertedEval.shouldSkipParentRaise == false)
        let invertedOrder = invertedEval.companionsToReRaiseBackToFront.map(\.windowID)
        #expect(invertedOrder == [widAppEx, widAttached])

        // Part B: Background inactive-Stage window events & non-activating retiles must NOT call raiseWindow(widMain)
        // when widMain is already ordered in front on screen.
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pidBg: pid_t = 3500
        let widBg = WindowID(35001)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidBg, bundleIdentifier: "com.example.bg", localizedName: "BgApp", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widMain,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: parentFrame,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Stage 2", mode: .tabbedLayout)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, activateFocusedTab: false)
        await container.stageModeTransitionTask?.value
        await container.stageManager.waitForPendingTrackerEvents()
        try? await Task.sleep(for: .milliseconds(30))

        container.windowServerSubwindowsProvider = {
            [entryAttached, entryAppEx, entryMain]
        }
        let raisesBeforeBackgroundNoise = harness.axClient.raisedWindows.filter { $0 == widMain }.count

        // Background app in inactive Stage 2 adds and closes a helper window + explicit background retile runs.
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widBg,
                pid: pidBg,
                title: "Background",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 100, y: 100, width: 800, height: 600),
                isMain: false,
                isFocused: false
            )
        ], for: pidBg)
        _ = try await container.stageManager.assignWindow(widBg, toStageID: stage2.id)
        await container.windowTracker.refresh(pid: pidBg)
        try? await Task.sleep(for: .milliseconds(140))

        harness.axClient.setWindows([], for: pidBg)
        await container.windowTracker.refresh(pid: pidBg)
        try? await Task.sleep(for: .milliseconds(140))

        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, activateFocusedTab: false)
        let raisesAfterBackgroundNoise = harness.axClient.raisedWindows.filter { $0 == widMain }.count
        #expect(raisesAfterBackgroundNoise == raisesBeforeBackgroundNoise)
    }

    @Test("T10: Mid-rebalance live AX storms never self-cancel rebalance and Tier 3 tolerates brief WindowServer subwindow lag")
    @MainActor
    func midRebalanceRefreshDoesNotSelfCancelAndTier3ToleratesSubwindowLag() async throws {
        // Part A: Async targeted drag + mid-rebalance live refreshAll storms never cancel rebalance.
        do {
            let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
            defer { harness.cleanup() }
            let container = harness.container
            container.preferencesStore.springAnimationEnabled = true
            container.attachedSubwindowStepDelayNanoseconds = 20_000_000
            container.driftConvergenceDebounceNanoseconds = 10_000_000

            let pidWeChat: pid_t = 1388
            let widWeChat = WindowID(711)
            let widAttached = WindowID(54933)
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true)
            ])
            harness.axClient.setWindows([
                AXWindowSnapshot(
                    windowID: widWeChat,
                    pid: pidWeChat,
                    title: "微信",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    frame: CGRect(x: 307, y: 158, width: 1946, height: 1184),
                    isMain: true,
                    isFocused: true
                )
            ], for: pidWeChat)

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()

            let stage1ID = try #require(container.stageManager.activeStageID)
            _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
            try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

            let targetPaneFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
            let sim = WeChatQSplitterSimulator(
                parentWindowID: widWeChat,
                attachedWindowID: widAttached,
                pid: pidWeChat,
                initialParentFrame: targetPaneFrame,
                initialLeadingWidth: targetPaneFrame.width,
                stretchMode: .leftMainStretchesFixedRight
            )
            let emitMidFlightRefresh = OSAllocatedUnfairLock(initialState: false)
            container.windowServerSubwindowsProvider = { sim.currentSnapshot().entries }
            container.targetedSplitterDragHandler = { pid, wid, _, fromX, toX in
                guard pid == pidWeChat, wid == widWeChat else { return false }
                try? await Task.sleep(for: .milliseconds(15))
                if Task.isCancelled {
                    return false
                }
                return sim.dragSplitterHandle(fromLocalX: fromX, toLocalX: toX)
            }
            harness.axClient.setFrameOverride { reqFrame, pid, wid in
                guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
                let applied = sim.applyParentFrame(reqFrame)
                if emitMidFlightRefresh.withLock({ $0 }) {
                    Task { @MainActor in
                        await container.windowTracker.refreshAll()
                    }
                }
                return applied
            }
            harness.axClient.setSplitterAdjustHandler { _, _, _ in false }

            let expandedFrame = CGRect(x: targetPaneFrame.minX, y: targetPaneFrame.minY, width: 2252, height: targetPaneFrame.height)
            sim.openAttachedSubwindow(expandedParentFrame: expandedFrame, leadingWidth: 1582)
            harness.axClient.setWindows([
                AXWindowSnapshot(
                    windowID: widWeChat,
                    pid: pidWeChat,
                    title: "微信",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    frame: expandedFrame,
                    isMain: true,
                    isFocused: true
                )
            ], for: pidWeChat)
            emitMidFlightRefresh.withLock { $0 = true }
            await container.windowTracker.refreshAll()

            let settled = await waitUntilCondition(timeoutSeconds: 2.5) {
                let snap = sim.currentSnapshot()
                return abs(snap.parentFrame.width - targetPaneFrame.width) <= 4
                    && snap.attachedWidth >= 800
            }
            emitMidFlightRefresh.withLock { $0 = false }
            #expect(settled == true)
            let snap = sim.currentSnapshot()
            #expect(snap.attachedWidth >= 800)
        }

        // Part B: Tier 3 post-applyFrame WindowServer settle delay handles brief subwindow telemetry lag.
        do {
            let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
            defer { harness.cleanup() }
            let container = harness.container
            container.preferencesStore.springAnimationEnabled = false
            container.attachedSubwindowStepDelayNanoseconds = 25_000_000
            container.driftConvergenceDebounceNanoseconds = 10_000_000

            let pidWeChat: pid_t = 1388
            let widWeChat = WindowID(711)
            let widAttached = WindowID(54933)
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true)
            ])
            let narrowPresetID = UUID()
            let leftPaneID = UUID()
            let rightPaneID = UUID()
            let dualNarrowPreset = BentoPreset(
                id: narrowPresetID,
                name: "Split 40/60 Lag",
                isBuiltIn: false,
                isLockedStructure: true,
                rootNode: .split(
                    axis: .horizontal,
                    ratio: 0.40,
                    first: .pane(id: leftPaneID, title: "WeChat", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: rightPaneID, title: "Notes", pinnedBundleIDs: [], activeTabIndex: 0)
                )
            )
            harness.axClient.setWindows([
                AXWindowSnapshot(
                    windowID: widWeChat,
                    pid: pidWeChat,
                    title: "微信",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    frame: CGRect(x: 0, y: 25, width: 1000, height: 1380),
                    isMain: true,
                    isFocused: true
                )
            ], for: pidWeChat)

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()

            let stageID = try #require(container.stageManager.activeStageID)
            _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
            try container.tabbedPresetStore.upsertPreset(dualNarrowPreset, persist: false)
            try container.tabbedPresetStore.assignPreset(narrowPresetID, to: stageID, persist: false)
            let mon = try #require(container.activeNonMirroredMonitors().first)
            let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
            container.bentoPaneStatesByStageDisplay[sdKey] = [
                leftPaneID: BentoPaneRuntimeState(id: leftPaneID, title: "WeChat", windowIDs: [widWeChat], activeTabIndex: 0),
                rightPaneID: BentoPaneRuntimeState(id: rightPaneID, title: "Notes", windowIDs: [], activeTabIndex: 0)
            ]
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

            let narrowTargetFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
            let sim = WeChatQSplitterSimulator(
                parentWindowID: widWeChat,
                attachedWindowID: widAttached,
                pid: pidWeChat,
                initialParentFrame: narrowTargetFrame,
                initialLeadingWidth: narrowTargetFrame.width,
                minLeadingWidth: 720,
                minAttachedWidth: 360,
                refuseLeftCompressionBelow: 720,
                stretchMode: .leftMainStretchesFixedRight
            )
            let lagUntilLock = OSAllocatedUnfairLock<ContinuousClock.Instant?>(initialState: nil)
            container.windowServerSubwindowsProvider = {
                let entries = sim.currentSnapshot().entries
                let lagged = lagUntilLock.withLock { deadline in
                    deadline.map { ContinuousClock.now < $0 } ?? false
                }
                if lagged {
                    return entries.filter { $0.windowID != widAttached }
                }
                return entries
            }
            container.targetedSplitterDragHandler = { pid, wid, _, fromX, toX in
                guard pid == pidWeChat, wid == widWeChat else { return false }
                return sim.dragSplitterHandle(fromLocalX: fromX, toLocalX: toX)
            }
            harness.axClient.setFrameOverride { reqFrame, pid, wid in
                guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
                if reqFrame.width >= 1200 {
                    lagUntilLock.withLock { $0 = ContinuousClock.now + .milliseconds(10) }
                }
                return sim.applyParentFrame(reqFrame)
            }
            harness.axClient.setSplitterAdjustHandler { _, _, _ in false }

            let expandedParent = CGRect(x: narrowTargetFrame.minX, y: narrowTargetFrame.minY, width: 1460, height: narrowTargetFrame.height)
            sim.openAttachedSubwindow(expandedParentFrame: expandedParent, leadingWidth: 1100)
            harness.axClient.setWindows([
                AXWindowSnapshot(
                    windowID: widWeChat,
                    pid: pidWeChat,
                    title: "微信",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    frame: expandedParent,
                    isMain: true,
                    isFocused: true
                )
            ], for: pidWeChat)
            await container.windowTracker.refreshAll()
            await container.performManagedWindowDriftConvergence()

            let finalSnap = sim.currentSnapshot()
            #expect(container.attachedSubwindowFallbackByWindowID[widWeChat] != nil)
            #expect(finalSnap.attachedWidth >= AttachedSubwindowGeometry.minimumUnoccludedAttachedWidth)
        }
    }

    @Test("T11: Min-width constrained window without subwindow stops snapping after bounded attempts instead of looping")
    @MainActor
    func minWidthConstrainedWindowWithoutSubwindowBoundsOverflowSnaps() async throws {
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.attachedSubwindowStepDelayNanoseconds = 5_000_000
        container.driftConvergenceDebounceNanoseconds = 10_000_000

        let pidMin: pid_t = 7901
        let widMin = WindowID(79010)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidMin, bundleIdentifier: "com.example.minwidth", localizedName: "MinWidthApp", isRegularActivationPolicy: true, isActive: true)
        ])

        let narrowPresetID = UUID()
        let leftPaneID = UUID()
        let rightPaneID = UUID()
        let dualNarrowPreset = BentoPreset(
            id: narrowPresetID,
            name: "Split 40/60 MinWidth",
            isBuiltIn: false,
            isLockedStructure: true,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.40,
                first: .pane(id: leftPaneID, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: rightPaneID, title: "Other", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        let clampedMinFrame = CGRect(x: 0, y: 25, width: 1150, height: 1380)
        harness.axClient.setFrameOverride { reqFrame, pid, wid in
            guard pid == pidMin, wid == widMin else { return reqFrame }
            return CGRect(x: reqFrame.minX, y: reqFrame.minY, width: max(1150, reqFrame.width), height: reqFrame.height)
        }
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widMin,
                pid: pidMin,
                title: "Main",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: clampedMinFrame,
                isMain: true,
                isFocused: true
            )
        ], for: pidMin)
        container.windowServerSubwindowsProvider = {
            let liveFrame = (try? harness.axClient.readWindowSnapshot(pid: pidMin, windowID: widMin)?.frame) ?? clampedMinFrame
            return [WindowServerSubwindowEntry(windowID: widMin, ownerPID: pidMin, frame: liveFrame, layer: 0, isOnScreen: true)]
        }

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        try container.tabbedPresetStore.upsertPreset(dualNarrowPreset, persist: false)
        try container.tabbedPresetStore.assignPreset(narrowPresetID, to: stageID, persist: false)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            leftPaneID: BentoPaneRuntimeState(id: leftPaneID, title: "Main", windowIDs: [widMin], activeTabIndex: 0),
            rightPaneID: BentoPaneRuntimeState(id: rightPaneID, title: "Other", windowIDs: [], activeTabIndex: 0)
        ]
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        await container.windowTracker.refreshAll()
        try? await Task.sleep(for: .milliseconds(620))
        await container.checkActiveManagedWindowsForAttachedSubwindowHealth()
        try? await Task.sleep(for: .milliseconds(120))

        let countAfterFirstCycle = harness.axClient.setFrameHistory.filter { $0.windowID == widMin }.count
        #expect(container.hasManagedPaneOverflow(for: container.windowTracker.windows) == false)

        await container.windowTracker.refreshAll()
        await container.checkActiveManagedWindowsForAttachedSubwindowHealth()
        try? await Task.sleep(for: .milliseconds(620))

        let countAfterSecondCycle = harness.axClient.setFrameHistory.filter { $0.windowID == widMin }.count
        #expect(countAfterSecondCycle == countAfterFirstCycle)
    }

    @Test("T12: Inactive Stage keeps Tier 3 fallback & completed rebalance state intact without background spin, and excludes independent same-PID windows from companion Z-order")
    @MainActor
    func inactiveStageTier3PreservationAndIndependentSamePIDZOrderExclusion() async throws {
        // Part A: Stage switch away/back preserves Tier 3 fallback & completed rebalance signatures without background spin.
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.attachedSubwindowStepDelayNanoseconds = 0
        container.driftConvergenceDebounceNanoseconds = 10_000_000

        let pidWeChat: pid_t = 1388
        let widWeChat = WindowID(711)
        let widAttached = WindowID(47464)
        let pidNotes: pid_t = 2400
        let widNotes = WindowID(2401)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidNotes, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])

        let narrowPresetID = UUID()
        let leftPaneID = UUID()
        let rightPaneID = UUID()
        let dualNarrowPreset = BentoPreset(
            id: narrowPresetID,
            name: "Split 40/60 SwitchSafe",
            isBuiltIn: false,
            isLockedStructure: true,
            rootNode: .split(
                axis: .horizontal,
                ratio: 0.40,
                first: .pane(id: leftPaneID, title: "WeChat", pinnedBundleIDs: [], activeTabIndex: 0),
                second: .pane(id: rightPaneID, title: "Notes", pinnedBundleIDs: [], activeTabIndex: 0)
            )
        )
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 25, width: 1000, height: 1380), isMain: true, isFocused: true)
        ], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widNotes, pid: pidNotes, title: "Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 25, width: 1200, height: 900), isMain: true, isFocused: false)
        ], for: pidNotes)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let stage2 = try await container.stageManager.createStage(name: "Stage 2", mode: .native)
        _ = try await container.stageManager.assignWindow(widNotes, toStageID: stage2.id)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        try container.tabbedPresetStore.upsertPreset(dualNarrowPreset, persist: false)
        try container.tabbedPresetStore.assignPreset(narrowPresetID, to: stage1ID, persist: false)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: mon.stableKey)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            leftPaneID: BentoPaneRuntimeState(id: leftPaneID, title: "WeChat", windowIDs: [widWeChat], activeTabIndex: 0),
            rightPaneID: BentoPaneRuntimeState(id: rightPaneID, title: "Notes", windowIDs: [], activeTabIndex: 0)
        ]
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let narrowTargetFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
        let sim = WeChatQSplitterSimulator(
            parentWindowID: widWeChat,
            attachedWindowID: widAttached,
            pid: pidWeChat,
            initialParentFrame: narrowTargetFrame,
            initialLeadingWidth: narrowTargetFrame.width,
            minLeadingWidth: 820,
            minAttachedWidth: 360,
            refuseLeftCompressionBelow: 820
        )
        let stage1OnScreenLock = OSAllocatedUnfairLock(initialState: true)
        container.windowServerSubwindowsProvider = {
            if stage1OnScreenLock.withLock({ $0 }) {
                return sim.currentSnapshot().entries
            }
            return [WindowServerSubwindowEntry(windowID: widNotes, ownerPID: pidNotes, frame: CGRect(x: 0, y: 25, width: 1200, height: 900), layer: 0, isOnScreen: true)]
        }
        container.isSubwindowAliveInWindowServer = { wid, pid in
            wid == widAttached && pid == pidWeChat
        }
        harness.axClient.setFrameOverride { reqFrame, pid, wid in
            guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
            return sim.applyParentFrame(reqFrame)
        }
        harness.axClient.setSplitterAdjustHandler { _, _, _ in false }

        let expandedParent = CGRect(x: narrowTargetFrame.minX, y: narrowTargetFrame.minY, width: 1460, height: narrowTargetFrame.height)
        sim.openAttachedSubwindow(expandedParentFrame: expandedParent, leadingWidth: 820)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: expandedParent, isMain: true, isFocused: true)
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()
        await container.performManagedWindowDriftConvergence()
        #expect(container.attachedSubwindowFallbackByWindowID[widWeChat] != nil)

        let manualEditSig = AppContainer.RebalancedAttachedSubwindowSignature(
            windowID: WindowID(9999),
            attachedWindowID: WindowID(9998),
            targetPaneX: 307,
            targetPaneY: 158,
            targetPaneWidth: 1946,
            targetPaneHeight: 1184
        )
        container.completedAttachedSubwindowRebalances.insert(manualEditSig)

        // Switch to Stage 2 while Stage 1 windows vanish from onScreen list.
        stage1OnScreenLock.withLock { $0 = false }
        _ = try await container.stageManager.switchToStage(stage2.id)
        await container.stageActivationLayoutTask?.value

        #expect(container.shouldScheduleManagedDriftConvergenceForSnapshot(container.windowTracker.windows) == false)
        #expect(container.completedAttachedSubwindowRebalances.contains(manualEditSig) == true)

        // Switch back to Stage 1 before onScreen list updates yet (still only WindowServer alive check sees widAttached).
        _ = try await container.stageManager.switchToStage(stage1ID)
        await container.stageActivationLayoutTask?.value
        #expect(container.attachedSubwindowFallbackByWindowID[widWeChat] != nil)

        // Part B: Independent same-PID right-aligned window excluded via excludedManagedWindowIDs is never treated as companion.
        let widMain = WindowID(711)
        let widIndependent = WindowID(1156)
        let mainFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)
        let independentFrame = CGRect(x: 1325, y: 162, width: 928, height: 1176)
        let entryMain = WindowServerSubwindowEntry(windowID: widMain, ownerPID: pidWeChat, frame: mainFrame, layer: 0, isOnScreen: true)
        let entryIndependent = WindowServerSubwindowEntry(windowID: widIndependent, ownerPID: pidWeChat, frame: independentFrame, layer: 0, isOnScreen: true)
        let filteredCompanions = CompanionOverlayZOrderPolicy.companionOverlayEntries(
            parentWindowID: widMain,
            parentPID: pidWeChat,
            parentFrame: mainFrame,
            entries: [entryIndependent, entryMain],
            excludedManagedWindowIDs: [widMain, widIndependent],
            childProcessCheck: { _ in false }
        )
        #expect(filteredCompanions.isEmpty == true)
        let eval = CompanionOverlayZOrderPolicy.evaluateParentRaiseZOrder(
            parentWindowID: widMain,
            parentPID: pidWeChat,
            frontToBackEntries: [entryIndependent, entryMain],
            companions: filteredCompanions,
            selfPID: 99999,
            childProcessCheck: { _ in false }
        )
        #expect(eval.shouldSkipParentRaise == false)
        #expect(eval.companionsToReRaiseBackToFront.isEmpty == true)
    }

    @Test("T13: Closing or undocking in-place rebalanced subwindow under springAnimation + liveAX shrink restores Centered Focus frame without false constrained-size poison")
    @MainActor
    func closingOrUndockingInPlaceRebalancedSubwindowRestoresCenteredFocus() async throws {
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = true
        container.attachedSubwindowStepDelayNanoseconds = 5_000_000
        container.driftConvergenceDebounceNanoseconds = 10_000_000
        container.simulateLiveAXConstrainedFrameReconciliationForTesting = true

        let pidWeChat: pid_t = 1388
        let widWeChat = WindowID(711)
        let widAttached = WindowID(54933)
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
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 307, y: 158, width: 1946, height: 1184),
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        await Task.yield()

        let stage1ID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let targetPaneFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
        #expect(abs(targetPaneFrame.width - 1946) <= 4)

        let sim = WeChatQSplitterSimulator(
            parentWindowID: widWeChat,
            attachedWindowID: widAttached,
            pid: pidWeChat,
            initialParentFrame: targetPaneFrame,
            initialLeadingWidth: targetPaneFrame.width,
            stretchMode: .leftMainStretchesFixedRight
        )
        let undockedAttachedFrameLock = OSAllocatedUnfairLock<CGRect?>(initialState: nil)
        container.windowServerSubwindowsProvider = {
            var entries = sim.currentSnapshot().entries
            if let undocked = undockedAttachedFrameLock.withLock({ $0 }) {
                entries.append(
                    WindowServerSubwindowEntry(
                        windowID: widAttached,
                        ownerPID: pidWeChat,
                        frame: undocked,
                        layer: 0,
                        isOnScreen: true
                    )
                )
            }
            return entries
        }
        container.targetedSplitterDragHandler = { pid, wid, _, fromX, toX in
            guard pid == pidWeChat, wid == widWeChat else { return false }
            return sim.dragSplitterHandle(fromLocalX: fromX, toLocalX: toX)
        }
        harness.axClient.setFrameOverride { reqFrame, pid, wid in
            guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
            return sim.applyParentFrame(reqFrame)
        }
        harness.axClient.setSplitterAdjustHandler { _, _, _ in false }

        // Scenario A: Open link -> rebalance in-place -> close attached subwindow while WeChat shrinks to left pane width.
        let expandedFrame = CGRect(
            x: targetPaneFrame.minX,
            y: targetPaneFrame.minY,
            width: 2252,
            height: targetPaneFrame.height
        )
        sim.openAttachedSubwindow(expandedParentFrame: expandedFrame, leadingWidth: 1582)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expandedFrame,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        let settledOpenA = await waitUntilCondition(timeoutSeconds: 2.5) {
            let snap = sim.currentSnapshot()
            return abs(snap.parentFrame.width - targetPaneFrame.width) <= 4
                && snap.attachedWidth >= 800
                && snap.leadingWidth <= 1120
                && container.completedAttachedSubwindowRebalances.contains(where: { $0.windowID == widWeChat })
        }
        #expect(settledOpenA == true)

        let snapA = sim.currentSnapshot()
        let shrunkFrameA = CGRect(
            x: targetPaneFrame.minX,
            y: targetPaneFrame.minY,
            width: snapA.leadingWidth,
            height: targetPaneFrame.height
        )
        sim.closeAttachedSubwindow(standaloneParentFrame: shrunkFrameA)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: shrunkFrameA,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        let restoredA = await waitUntilCondition(timeoutSeconds: 1.5) {
            let frame = sim.currentSnapshot().parentFrame
            return abs(frame.width - targetPaneFrame.width) <= 4
                && abs(frame.minX - targetPaneFrame.minX) <= 4
                && !container.completedAttachedSubwindowRebalances.contains(where: { $0.windowID == widWeChat })
        }
        #expect(restoredA == true)
        #expect(container.observedConstrainedFrameByWindowID[widWeChat] == nil)

        // Scenario B: Re-open attached subwindow, rebalance in-place, then undock it to an independent on-screen frame
        // while WeChat shrinks without triggering AX windowTracker.refreshAll().
        sim.openAttachedSubwindow(expandedParentFrame: expandedFrame, leadingWidth: 1582)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expandedFrame,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        let settledOpenB = await waitUntilCondition(timeoutSeconds: 2.5) {
            let snap = sim.currentSnapshot()
            return abs(snap.parentFrame.width - targetPaneFrame.width) <= 4
                && snap.attachedWidth >= 800
                && snap.leadingWidth <= 1120
                && container.completedAttachedSubwindowRebalances.contains(where: { $0.windowID == widWeChat })
        }
        #expect(settledOpenB == true)

        let snapB = sim.currentSnapshot()
        let shrunkFrameB = CGRect(
            x: targetPaneFrame.minX,
            y: targetPaneFrame.minY,
            width: snapB.leadingWidth,
            height: targetPaneFrame.height
        )
        undockedAttachedFrameLock.withLock { $0 = CGRect(x: 1325, y: 40, width: 932, height: 1184) }
        sim.closeAttachedSubwindow(standaloneParentFrame: shrunkFrameB)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: shrunkFrameB,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)

        let restoredB = await waitUntilCondition(timeoutSeconds: 1.5) {
            let frame = sim.currentSnapshot().parentFrame
            return abs(frame.width - targetPaneFrame.width) <= 4
                && abs(frame.minX - targetPaneFrame.minX) <= 4
                && !container.completedAttachedSubwindowRebalances.contains(where: { $0.windowID == widWeChat })
        }
        #expect(restoredB == true)
        #expect(container.observedConstrainedFrameByWindowID[widWeChat] == nil)

        // Scenario C: Delayed shrink — attached AX window closes while parentFrame is still 1946pt,
        // then 60ms later WeChat shrinks parentFrame to leadingWidth.
        undockedAttachedFrameLock.withLock { $0 = nil }
        sim.openAttachedSubwindow(expandedParentFrame: expandedFrame, leadingWidth: 1582)
        let expandedAttachedRect = try #require(sim.currentSnapshot().attachedFrame)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expandedFrame,
                isMain: true,
                isFocused: true
            ),
            AXWindowSnapshot(
                windowID: widAttached,
                pid: pidWeChat,
                title: "",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: expandedAttachedRect,
                isMain: false,
                isFocused: false
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        let settledOpenC = await waitUntilCondition(timeoutSeconds: 2.5) {
            let snap = sim.currentSnapshot()
            return abs(snap.parentFrame.width - targetPaneFrame.width) <= 4
                && snap.attachedWidth >= 800
                && snap.leadingWidth <= 1120
                && container.completedAttachedSubwindowRebalances.contains(where: { $0.windowID == widWeChat })
        }
        #expect(settledOpenC == true)

        let snapC = sim.currentSnapshot()
        let unshrunkFrameC = snapC.parentFrame
        let shrunkFrameC = CGRect(
            x: targetPaneFrame.minX,
            y: targetPaneFrame.minY,
            width: snapC.leadingWidth,
            height: targetPaneFrame.height
        )
        // Step C1: .windowClosed(widAttached) fires first while parent is still 1946pt.
        sim.closeAttachedSubwindow(standaloneParentFrame: unshrunkFrameC)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: unshrunkFrameC,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        // Step C2: 60ms later, WeChat shrinks its top-level frame to the leading chat pane width.
        try? await Task.sleep(for: .milliseconds(60))
        sim.closeAttachedSubwindow(standaloneParentFrame: shrunkFrameC)
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: shrunkFrameC,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        let restoredC = await waitUntilCondition(timeoutSeconds: 1.5) {
            let frame = sim.currentSnapshot().parentFrame
            return abs(frame.width - targetPaneFrame.width) <= 4
                && abs(frame.minX - targetPaneFrame.minX) <= 4
                && !container.completedAttachedSubwindowRebalances.contains(where: { $0.windowID == widWeChat })
        }
        #expect(restoredC == true)
        #expect(container.observedConstrainedFrameByWindowID[widWeChat] == nil)
    }

    @Test("T14: Pre-balanced startup registration, WindowServer lag / transient close-restore retry, tiled-to-tiled Stage preservation, and sibling spring isolation")
    @MainActor
    func reviewFindingsPreBalancedLagTiledSwitchAndSiblingSpringIsolation() async throws {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        // Sub-tests A & B: Pre-balanced registration [P2-3], transient restore retry [P1-1], and sibling spring isolation [P1-3].
        do {
            let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
            defer { harness.cleanup() }
            let container = harness.container
            container.preferencesStore.springAnimationEnabled = true
            container.attachedSubwindowStepDelayNanoseconds = 5_000_000
            container.driftConvergenceDebounceNanoseconds = 10_000_000
            container.simulateLiveAXConstrainedFrameReconciliationForTesting = true

            let pidWeChat: pid_t = 1388
            let widWeChat = WindowID(711)
            let widAttached = WindowID(54933)
            let widSibling = WindowID(2402)
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true)
            ])
            let initialFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)
            harness.axClient.setWindows([
                AXWindowSnapshot(
                    windowID: widWeChat,
                    pid: pidWeChat,
                    title: "微信",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    frame: initialFrame,
                    isMain: true,
                    isFocused: true
                )
            ], for: pidWeChat)

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()
            await Task.yield()

            let stage1ID = try #require(container.stageManager.activeStageID)
            _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
            try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

            let targetPaneFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
            let sim = WeChatQSplitterSimulator(
                parentWindowID: widWeChat,
                attachedWindowID: widAttached,
                pid: pidWeChat,
                initialParentFrame: targetPaneFrame,
                initialLeadingWidth: 1086,
                attachedOpen: true,
                stretchMode: .leftMainStretchesFixedRight
            )
            let shrunkFrame = CGRect(x: targetPaneFrame.minX, y: targetPaneFrame.minY, width: 1086, height: targetPaneFrame.height)
            let rejectOnceLock = OSAllocatedUnfairLock(initialState: false)
            container.windowServerSubwindowsProvider = { sim.currentSnapshot().entries }
            harness.axClient.setFrameOverride { reqFrame, pid, wid in
                guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
                let shouldReject = rejectOnceLock.withLock { flag -> Bool in
                    guard flag, reqFrame.width > 1500 else { return false }
                    flag = false
                    return true
                }
                if shouldReject {
                    return shrunkFrame
                }
                return sim.applyParentFrame(reqFrame)
            }

            // Re-retile while already balanced (1946pt parent, 856pt attached) -> must register rebalance & watcher [P2-3].
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
            #expect(container.completedAttachedSubwindowRebalances.contains(where: { $0.windowID == widWeChat }) == true)

            // Close subwindow while arming one transient restore rejection [P1-1].
            rejectOnceLock.withLock { $0 = true }
            sim.closeAttachedSubwindow(standaloneParentFrame: shrunkFrame)
            harness.axClient.setWindows([
                AXWindowSnapshot(
                    windowID: widWeChat,
                    pid: pidWeChat,
                    title: "微信",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    frame: shrunkFrame,
                    isMain: true,
                    isFocused: true
                )
            ], for: pidWeChat)
            await container.windowTracker.refreshAll()

            let restoredAfterTransientRejection = await waitUntilCondition(timeoutSeconds: 1.5) {
                let frame = sim.currentSnapshot().parentFrame
                return abs(frame.width - targetPaneFrame.width) <= 4
                    && abs(frame.minX - targetPaneFrame.minX) <= 4
                    && !container.completedAttachedSubwindowRebalances.contains(where: { $0.windowID == widWeChat })
            }
            #expect(restoredAfterTransientRejection == true)
            #expect(container.observedConstrainedFrameByWindowID[widWeChat] == nil)

            // Sub-test B: Sibling spring stays alive when direct restore cancels only widWeChat's spring [P1-3].
            let startedBoth = container.tileAnimator.setTargets(
                [
                    widWeChat: CGRect(x: 200, y: 120, width: 1400, height: 900),
                    widSibling: CGRect(x: 240, y: 140, width: 1500, height: 950)
                ],
                currentFrames: [
                    widWeChat: CGRect(x: 100, y: 100, width: 1000, height: 800),
                    widSibling: CGRect(x: 100, y: 100, width: 1000, height: 800)
                ],
                animated: true
            )
            #expect(startedBoth == true)
            #expect(container.tileAnimator.activeWindowIDs.contains(widWeChat) == true)
            #expect(container.tileAnimator.activeWindowIDs.contains(widSibling) == true)

            sim.closeAttachedSubwindow(standaloneParentFrame: shrunkFrame)
            harness.axClient.setWindows([
                AXWindowSnapshot(
                    windowID: widWeChat,
                    pid: pidWeChat,
                    title: "微信",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    frame: shrunkFrame,
                    isMain: true,
                    isFocused: true
                )
            ], for: pidWeChat)
            await container.windowTracker.refreshAll()
            container.markPostSubwindowCloseRestoreNeeded(for: widWeChat)
            await container.applyTargetFrames([widWeChat: targetPaneFrame], resetDriftAttempts: true)

            #expect(container.tileAnimator.activeWindowIDs.contains(widWeChat) == false)
            #expect(container.tileAnimator.activeWindowIDs.contains(widSibling) == true)
        }

        // Sub-test C: Tiled-to-tiled Stage switch preserves inactive Stage 1 Tier 3 fallback & managed target [P1-2].
        do {
            let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
            defer { harness.cleanup() }
            let container = harness.container
            container.preferencesStore.springAnimationEnabled = false
            container.attachedSubwindowStepDelayNanoseconds = 0

            let pidWeChat: pid_t = 1388
            let widWeChat = WindowID(711)
            let widAttached = WindowID(47464)
            let pidNotes: pid_t = 2400
            let widNotes = WindowID(2401)
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
                RunningApplicationDescriptor(pid: pidNotes, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
            ])

            let narrowPresetID = UUID()
            let leftPaneID = UUID()
            let rightPaneID = UUID()
            let dualNarrowPreset = BentoPreset(
                id: narrowPresetID,
                name: "Split 40/60 TiledSwitch",
                isBuiltIn: false,
                isLockedStructure: true,
                rootNode: .split(
                    axis: .horizontal,
                    ratio: 0.40,
                    first: .pane(id: leftPaneID, title: "WeChat", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: rightPaneID, title: "Notes", pinnedBundleIDs: [], activeTabIndex: 0)
                )
            )
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 25, width: 1000, height: 1380), isMain: true, isFocused: true)
            ], for: pidWeChat)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widNotes, pid: pidNotes, title: "Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 25, width: 1200, height: 900), isMain: true, isFocused: false)
            ], for: pidNotes)

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()

            let stage1ID = try #require(container.stageManager.activeStageID)
            let stage2 = try await container.stageManager.createStage(name: "Stage 2 Tiled", mode: .tabbedLayout)
            _ = try await container.stageManager.assignWindow(widNotes, toStageID: stage2.id)
            _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
            try container.tabbedPresetStore.upsertPreset(dualNarrowPreset, persist: false)
            try container.tabbedPresetStore.assignPreset(narrowPresetID, to: stage1ID, persist: false)
            try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage2.id, persist: false)
            let mon = try #require(container.activeNonMirroredMonitors().first)
            let sdKey = AppContainer.StageDisplayKey(stageID: stage1ID, displayKey: mon.stableKey)
            container.bentoPaneStatesByStageDisplay[sdKey] = [
                leftPaneID: BentoPaneRuntimeState(id: leftPaneID, title: "WeChat", windowIDs: [widWeChat], activeTabIndex: 0),
                rightPaneID: BentoPaneRuntimeState(id: rightPaneID, title: "Notes", windowIDs: [], activeTabIndex: 0)
            ]
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

            let narrowTargetFrame = try #require(try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame)
            let sim = WeChatQSplitterSimulator(
                parentWindowID: widWeChat,
                attachedWindowID: widAttached,
                pid: pidWeChat,
                initialParentFrame: narrowTargetFrame,
                initialLeadingWidth: narrowTargetFrame.width,
                minLeadingWidth: 820,
                minAttachedWidth: 360,
                refuseLeftCompressionBelow: 820
            )
            let stage1OnScreenLock = OSAllocatedUnfairLock(initialState: true)
            container.windowServerSubwindowsProvider = {
                if stage1OnScreenLock.withLock({ $0 }) {
                    return sim.currentSnapshot().entries
                }
                return [WindowServerSubwindowEntry(windowID: widNotes, ownerPID: pidNotes, frame: CGRect(x: 307, y: 158, width: 1946, height: 1184), layer: 0, isOnScreen: true)]
            }
            container.isSubwindowAliveInWindowServer = { wid, pid in
                wid == widAttached && pid == pidWeChat
            }
            harness.axClient.setFrameOverride { reqFrame, pid, wid in
                guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
                return sim.applyParentFrame(reqFrame)
            }
            harness.axClient.setSplitterAdjustHandler { _, _, _ in false }

            let expandedParent = CGRect(x: narrowTargetFrame.minX, y: narrowTargetFrame.minY, width: 1460, height: narrowTargetFrame.height)
            sim.openAttachedSubwindow(expandedParentFrame: expandedParent, leadingWidth: 820)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: expandedParent, isMain: true, isFocused: true)
            ], for: pidWeChat)
            await container.windowTracker.refreshAll()
            await container.performManagedWindowDriftConvergence()
            #expect(container.attachedSubwindowFallbackByWindowID[widWeChat] != nil)

            stage1OnScreenLock.withLock { $0 = false }
            _ = try await container.stageManager.switchToStage(stage2.id)
            await container.stageActivationLayoutTask?.value

            #expect(container.attachedSubwindowFallbackByWindowID[widWeChat] != nil)
            #expect(container.managedPaneTargetsByWindowID[widWeChat]?.stageID == stage1ID)
        }
    }

    @Test("T15: Live WeChat close-restore without Stage switch for pure internal Qt split shrink (2252->1946->1574 & 1946->1268), child-PID/header-offset subwindow, post-switch settle subwindow lag, and dynamic maxSize safety")
    @MainActor
    func liveWeChatCloseRestoreWithoutStageSwitchAndChildPIDDetection() async throws {
        // Scenario A: Pure in-window split panel without separate CGWindowID (exact live flight-recorder trace seq 57783->57786 and Test 1 1946->1268).
        do {
            let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
            defer { harness.cleanup() }
            let container = harness.container
            container.preferencesStore.springAnimationEnabled = true
            container.preferencesStore.tabStackNewWindowPlacement = .keepFloating
            container.attachedSubwindowStepDelayNanoseconds = 5_000_000
            container.driftConvergenceDebounceNanoseconds = 10_000_000
            container.simulateLiveAXConstrainedFrameReconciliationForTesting = true

            let pidWeChat: pid_t = 1388
            let pidAppEx: pid_t = 4014
            let widWeChat = WindowID(711)
            let widOverlay = WindowID(59989)
            let widFloatingDialog = WindowID(42234)
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true)
            ])
            let targetFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)
            let currentAXFrameLock = OSAllocatedUnfairLock(initialState: targetFrame)
            harness.axClient.setFrameOverride { reqFrame, pid, wid in
                guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
                currentAXFrameLock.withLock { $0 = reqFrame }
                return reqFrame
            }
            harness.axClient.setWindows([
                AXWindowSnapshot(
                    windowID: widWeChat,
                    pid: pidWeChat,
                    title: "微信",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    frame: targetFrame,
                    isMain: true,
                    isFocused: true
                )
            ], for: pidWeChat)

            container.windowServerSubwindowsProvider = {
                let parentFrame = currentAXFrameLock.withLock { $0 }
                return [
                    WindowServerSubwindowEntry(windowID: widWeChat, ownerPID: pidWeChat, frame: parentFrame, layer: 0, isOnScreen: true),
                    WindowServerSubwindowEntry(windowID: widOverlay, ownerPID: pidAppEx, frame: parentFrame, layer: 0, isOnScreen: true),
                    WindowServerSubwindowEntry(windowID: widFloatingDialog, ownerPID: pidAppEx, frame: CGRect(x: 930, y: 415, width: 700, height: 640), layer: 0, isOnScreen: true)
                ]
            }

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()
            await Task.yield()

            let stage1ID = try #require(container.stageManager.activeStageID)
            _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
            try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)
            for _ in 0..<240 where container.tileAnimator.isAnimating {
                container.tileAnimator.step(dt: 1.0 / 60.0)
            }
            try? await Task.sleep(for: .milliseconds(50))
            await container.windowTracker.refreshAll()

            let targetPaneFrame = try #require(container.managedPaneTargetsByWindowID[widWeChat]?.targetPaneFrame)
            #expect(abs(targetPaneFrame.width - 1946) <= 4)

            // Wait past the 0.4s direct-write cooldown so passive self-shrink enters reconcileObservedConstrainedFramesIfNeeded.
            try? await Task.sleep(for: .milliseconds(450))

            // seq 57784: Opening an in-window panel widens main window to 2252pt -> seq 57785: clamped back to 1946pt.
            let widenedFrame = CGRect(x: targetPaneFrame.minX, y: targetPaneFrame.minY, width: 2252, height: targetPaneFrame.height)
            currentAXFrameLock.withLock { $0 = widenedFrame }
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: widenedFrame, isMain: true, isFocused: true)
            ], for: pidWeChat)
            await container.windowTracker.refreshAll()

            let clampedToCentered = await waitUntilCondition(timeoutSeconds: 1.5) {
                let frame = currentAXFrameLock.withLock { $0 }
                return abs(frame.width - targetPaneFrame.width) <= 4
                    && abs(frame.minX - targetPaneFrame.minX) <= 4
            }
            #expect(clampedToCentered == true)

            // Wait past 0.4s direct-write cooldown, then simulate seq 57786: closing the internal panel shrinks widWeChat to 1574pt without switching Stages.
            try? await Task.sleep(for: .milliseconds(450))
            let shrunkAfterOpen = CGRect(x: targetPaneFrame.minX, y: targetPaneFrame.minY, width: 1574, height: targetPaneFrame.height)
            currentAXFrameLock.withLock { $0 = shrunkAfterOpen }
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: shrunkAfterOpen, isMain: true, isFocused: true)
            ], for: pidWeChat)
            await container.windowTracker.refreshAll()

            let restoredFrom1574 = await waitUntilCondition(timeoutSeconds: 1.5) {
                let frame = currentAXFrameLock.withLock { $0 }
                return abs(frame.width - targetPaneFrame.width) <= 4
                    && abs(frame.minX - targetPaneFrame.minX) <= 4
            }
            #expect(restoredFrom1574 == true)
            #expect(container.observedConstrainedFrameByWindowID[widWeChat] == nil)

            // Live Test 1 direct pre-converged shrink: 1946 -> 1268 without Stage switch must also restore immediately.
            try? await Task.sleep(for: .milliseconds(450))
            let shrunkDirect1268 = CGRect(x: targetPaneFrame.minX, y: targetPaneFrame.minY, width: 1268, height: targetPaneFrame.height)
            currentAXFrameLock.withLock { $0 = shrunkDirect1268 }
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: shrunkDirect1268, isMain: true, isFocused: true)
            ], for: pidWeChat)
            await container.windowTracker.refreshAll()

            let restoredFrom1268 = await waitUntilCondition(timeoutSeconds: 1.5) {
                let frame = currentAXFrameLock.withLock { $0 }
                return abs(frame.width - targetPaneFrame.width) <= 4
                    && abs(frame.minX - targetPaneFrame.minX) <= 4
            }
            #expect(restoredFrom1268 == true)
            #expect(container.observedConstrainedFrameByWindowID[widWeChat] == nil)
        }

        // Scenario B: Child-PID (WeChatAppEx) + 76pt header-offset subwindow detection & post-switch +220ms settle lag recovery.
        do {
            let parentID = WindowID(711)
            let parentPID: pid_t = 1388
            let appExPID: pid_t = 4014
            let parentFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)
            let childDocked = WindowServerSubwindowEntry(
                windowID: WindowID(60101),
                ownerPID: appExPID,
                frame: CGRect(x: 1877, y: parentFrame.minY + 76, width: 372, height: parentFrame.height - 80),
                layer: 0,
                isOnScreen: true
            )
            let fullOverlay = WindowServerSubwindowEntry(
                windowID: WindowID(59989),
                ownerPID: appExPID,
                frame: parentFrame,
                layer: 0,
                isOnScreen: true
            )
            let floatingDialog = WindowServerSubwindowEntry(
                windowID: WindowID(42234),
                ownerPID: appExPID,
                frame: CGRect(x: 930, y: 415, width: 700, height: 640),
                layer: 0,
                isOnScreen: true
            )
            let childMatch = AttachedSubwindowGeometry.detectRightDockedSubwindow(
                parentWindowID: parentID,
                parentPID: parentPID,
                parentFrame: parentFrame,
                entries: [
                    WindowServerSubwindowEntry(windowID: parentID, ownerPID: parentPID, frame: parentFrame, layer: 0, isOnScreen: true),
                    fullOverlay,
                    floatingDialog,
                    childDocked
                ],
                excludedTopLevelWindowIDs: [parentID],
                childProcessCheck: { $0 == appExPID }
            )
            #expect(childMatch?.entry.windowID == WindowID(60101))

            let floatingOnlyMatch = AttachedSubwindowGeometry.detectRightDockedSubwindow(
                parentWindowID: parentID,
                parentPID: parentPID,
                parentFrame: parentFrame,
                entries: [
                    WindowServerSubwindowEntry(windowID: parentID, ownerPID: parentPID, frame: parentFrame, layer: 0, isOnScreen: true),
                    fullOverlay,
                    floatingDialog
                ],
                excludedTopLevelWindowIDs: [parentID],
                childProcessCheck: { $0 == appExPID }
            )
            #expect(floatingOnlyMatch == nil)

            // Post-switch +220ms settle lag: widWeChat is already 1946pt on Stage 1 when switching Stage 2 -> Stage 1,
            // and pre-balanced subwindow widAttached only appears on screen 100ms after .stageSwitched.
            let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
            defer { harness.cleanup() }
            let container = harness.container
            container.preferencesStore.springAnimationEnabled = false
            container.attachedSubwindowStepDelayNanoseconds = 5_000_000
            container.driftConvergenceDebounceNanoseconds = 10_000_000

            let widAttached = WindowID(59990)
            let pidNotes: pid_t = 2400
            let widNotes = WindowID(2401)
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: parentPID, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: false),
                RunningApplicationDescriptor(pid: pidNotes, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: true)
            ])
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: parentID, pid: parentPID, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: parentFrame, isMain: true, isFocused: false)
            ], for: parentPID)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widNotes, pid: pidNotes, title: "Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 307, y: 158, width: 1946, height: 1184), isMain: true, isFocused: true)
            ], for: pidNotes)

            let sim = WeChatQSplitterSimulator(
                parentWindowID: parentID,
                attachedWindowID: widAttached,
                pid: parentPID,
                initialParentFrame: parentFrame,
                initialLeadingWidth: 1086,
                attachedOpen: true,
                stretchMode: .leftMainStretchesFixedRight
            )
            let delayedSubwindowVisibleLock = OSAllocatedUnfairLock(initialState: false)
            container.windowServerSubwindowsProvider = {
                if delayedSubwindowVisibleLock.withLock({ $0 }) {
                    return sim.currentSnapshot().entries
                }
                return [
                    WindowServerSubwindowEntry(windowID: parentID, ownerPID: parentPID, frame: sim.currentSnapshot().parentFrame, layer: 0, isOnScreen: true)
                ]
            }
            harness.axClient.setFrameOverride { reqFrame, pid, wid in
                guard pid == parentPID, wid == parentID else { return reqFrame }
                return sim.applyParentFrame(reqFrame)
            }

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()

            let stage1ID = try #require(container.stageManager.activeStageID)
            let stage2 = try await container.stageManager.createStage(name: "Stage 2 Notes", mode: .native)
            _ = try await container.stageManager.assignWindow(widNotes, toStageID: stage2.id)
            _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
            try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

            // Switch to Stage 2, then back to Stage 1 while subwindow is initially hidden and maps at +100ms.
            _ = try await container.stageManager.switchToStage(stage2.id)
            await container.stageActivationLayoutTask?.value
            delayedSubwindowVisibleLock.withLock { $0 = false }
            _ = try await container.stageManager.switchToStage(stage1ID)
            await container.stageActivationLayoutTask?.value
            try? await Task.sleep(for: .milliseconds(100))
            delayedSubwindowVisibleLock.withLock { $0 = true }

            let settledRegistered = await waitUntilCondition(timeoutSeconds: 1.0) {
                container.completedAttachedSubwindowRebalances.contains(where: { $0.windowID == parentID && $0.attachedWindowID == widAttached })
            }
            #expect(settledRegistered == true)
        }

        // Scenario C: Dynamic AXMaximumSize lock safety (no infinite restore loop when app refuses expansion).
        do {
            let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
            defer { harness.cleanup() }
            let container = harness.container
            container.preferencesStore.springAnimationEnabled = true
            container.attachedSubwindowStepDelayNanoseconds = 5_000_000
            container.driftConvergenceDebounceNanoseconds = 10_000_000
            container.simulateLiveAXConstrainedFrameReconciliationForTesting = true

            let pidWeChat: pid_t = 1388
            let widWeChat = WindowID(711)
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true)
            ])
            let initialFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: initialFrame, isMain: true, isFocused: true)
            ], for: pidWeChat)
            container.windowServerSubwindowsProvider = {
                let frame = (try? harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: widWeChat)?.frame) ?? initialFrame
                return [WindowServerSubwindowEntry(windowID: widWeChat, ownerPID: pidWeChat, frame: frame, layer: 0, isOnScreen: true)]
            }

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()
            let stage1ID = try #require(container.stageManager.activeStageID)
            _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
            try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
            for _ in 0..<240 where container.tileAnimator.isAnimating {
                container.tileAnimator.step(dt: 1.0 / 60.0)
            }
            try? await Task.sleep(for: .milliseconds(50))
            await container.windowTracker.refreshAll()

            try? await Task.sleep(for: .milliseconds(450))
            let cappedSize = CGSize(width: 800, height: 700)
            let cappedFrame = CGRect(x: 307, y: 158, width: cappedSize.width, height: cappedSize.height)
            harness.axClient.setMaxSize(cappedSize, for: widWeChat)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: cappedFrame, isMain: true, isFocused: true)
            ], for: pidWeChat)
            await container.windowTracker.refreshAll()

            let boundedStopped = await waitUntilCondition(timeoutSeconds: 2.0) {
                container.observedConstrainedFrameByWindowID[widWeChat] != nil
                    && container.provenConvergedPaneSizeByWindowID[widWeChat] == nil
            }
            #expect(boundedStopped == true)

            let writeCountAtStop = harness.axClient.setFrameHistory.filter { $0.windowID == widWeChat }.count
            await container.checkActiveManagedWindowsForAttachedSubwindowHealth()
            await container.checkActiveManagedWindowsForAttachedSubwindowHealth()
            try? await Task.sleep(for: .milliseconds(100))
            let writeCountAfterHealth = harness.axClient.setFrameHistory.filter { $0.windowID == widWeChat }.count
            #expect(writeCountAfterHealth == writeCountAtStop)
        }
    }

    @Test("T16: Transitioning active Stage or display from tabbedLayout to native clears managed subwindow/underflow state and performs zero background convergence polling")
    @MainActor
    func switchingFromTabbedToNativeClearsManagedUnderflowAndSubwindowState() async throws {
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.attachedSubwindowStepDelayNanoseconds = 5_000_000
        container.driftConvergenceDebounceNanoseconds = 10_000_000

        let pidWeChat: pid_t = 1388
        let widWeChat = WindowID(711)
        let widAttached = WindowID(59990)
        let nativeFrame = CGRect(x: 400, y: 200, width: 1200, height: 800)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: nativeFrame, isMain: true, isFocused: true)
        ], for: pidWeChat)

        let sim = WeChatQSplitterSimulator(
            parentWindowID: widWeChat,
            attachedWindowID: widAttached,
            pid: pidWeChat,
            initialParentFrame: nativeFrame,
            initialLeadingWidth: nativeFrame.width,
            attachedOpen: false,
            stretchMode: .leftMainStretchesFixedRight
        )
        let providerCallCount = OSAllocatedUnfairLock(initialState: 0)
        container.windowServerSubwindowsProvider = {
            providerCallCount.withLock { $0 += 1 }
            return sim.currentSnapshot().entries
        }
        harness.axClient.setFrameOverride { reqFrame, pid, wid in
            guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
            return sim.applyParentFrame(reqFrame)
        }

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stage1ID = try #require(container.stageManager.activeStageID)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        await container.handleStageModeTransition(stageID: stage1ID, oldMode: .native, newMode: .tabbedLayout)
        await container.windowTracker.refreshAll()

        #expect(container.managedPaneTargetsByWindowID[widWeChat] != nil)
        #expect(container.provenConvergedPaneSizeByWindowID[widWeChat] != nil)

        // Attach pre-balanced subwindow so completedAttachedSubwindowRebalances + watcher are also active.
        let targetPaneFrame = try #require(container.managedPaneTargetsByWindowID[widWeChat]?.targetPaneFrame)
        sim.openAttachedSubwindow(expandedParentFrame: targetPaneFrame, leadingWidth: 1086)
        await container.healManagedTargetsWithAttachedSubwindowsIfNeeded(targets: Array(container.managedPaneTargetsByWindowID.values))
        #expect(!container.completedAttachedSubwindowRebalances.isEmpty)

        // Switch Stage 1 back to .native -> must restore native 1200x800 AND clear all managed/underflow/rebalance state.
        sim.closeAttachedSubwindow(standaloneParentFrame: nil)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .native)
        await container.handleStageModeTransition(stageID: stage1ID, oldMode: .tabbedLayout, newMode: .native)
        await container.windowTracker.refreshAll()

        #expect(container.managedPaneTargetsByWindowID[widWeChat] == nil)
        #expect(container.provenConvergedPaneSizeByWindowID[widWeChat] == nil)
        #expect(container.completedAttachedSubwindowRebalances.isEmpty)
        #expect(container.attachedSubwindowCloseWatcherTask == nil)
        #expect(container.hasManagedPaneUnderflow(for: container.windowTracker.windows) == false)
        #expect(container.shouldScheduleManagedDriftConvergenceForSnapshot(container.windowTracker.windows) == false)

        providerCallCount.withLock { $0 = 0 }
        let writesBeforeHealth = harness.axClient.setFrameHistory.filter { $0.windowID == widWeChat }.count
        await container.checkActiveManagedWindowsForAttachedSubwindowHealth()
        if let tracked = container.windowTracker.window(for: widWeChat) {
            container.handleTrackerEventForAutoRetile(.windowUpdated(tracked))
        }
        try? await Task.sleep(for: .milliseconds(120))
        let writesAfterHealth = harness.axClient.setFrameHistory.filter { $0.windowID == widWeChat }.count
        #expect(writesAfterHealth == writesBeforeHealth)
        #expect(providerCallCount.withLock { $0 } == 0)
        #expect(container.managedWindowDriftConvergenceTask == nil)
        #expect(container.managedWindowFollowUpProbeTask == nil)

        // Also test display-mode override switching from .tabbedLayout -> .native cleanly clears state.
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        container.windowBehaviorRules.setDisplayModeOverride(.tabbedLayout, forDisplayStableKey: mon.stableKey)
        await container.handleDisplayModeOverrideChanged(displayKey: mon.stableKey)
        await container.windowTracker.refreshAll()
        #expect(container.managedPaneTargetsByWindowID[widWeChat] != nil)
        #expect(container.provenConvergedPaneSizeByWindowID[widWeChat] != nil)

        container.windowBehaviorRules.setDisplayModeOverride(.native, forDisplayStableKey: mon.stableKey)
        await container.handleDisplayModeOverrideChanged(displayKey: mon.stableKey)
        await container.windowTracker.refreshAll()
        #expect(container.managedPaneTargetsByWindowID[widWeChat] == nil)
        #expect(container.provenConvergedPaneSizeByWindowID[widWeChat] == nil)
        #expect(container.hasManagedPaneUnderflow(for: container.windowTracker.windows) == false)
        #expect(container.shouldScheduleManagedDriftConvergenceForSnapshot(container.windowTracker.windows) == false)
    }

    @Test("T17: Managed pane close-restore and overflow/fallback transitions animate smoothly with monotonic frames, respect Reduce Motion / spring toggle, and abort on .native switch")
    @MainActor
    func smoothManagedPaneCloseAndOpenTransitionAnimationWithReduceMotionFallback() async throws {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        // Scenario A: springAnimationEnabled = true, Reduce Motion = false -> multi-frame monotonic ease-out restore & overflow clamp.
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = true
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating
        container.attachedSubwindowStepDelayNanoseconds = 5_000_000
        container.driftConvergenceDebounceNanoseconds = 10_000_000
        container.simulateLiveAXConstrainedFrameReconciliationForTesting = true

        let pidWeChat: pid_t = 1388
        let widWeChat = WindowID(711)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                localizedName: "WeChat",
                isRegularActivationPolicy: true,
                isActive: true
            )
        ])

        let targetFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)
        let currentAXFrameLock = OSAllocatedUnfairLock(initialState: targetFrame)
        let stage1IDBox = OSAllocatedUnfairLock<StageID?>(initialState: nil)
        let nativeSwitchArmedLock = OSAllocatedUnfairLock(initialState: false)

        harness.axClient.setFrameOverride { [weak container] reqFrame, pid, wid in
            guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
            currentAXFrameLock.withLock { $0 = reqFrame }
            if reqFrame.width > 1582 && reqFrame.width < 1940 {
                let shouldTrigger = nativeSwitchArmedLock.withLock { armed -> Bool in
                    guard armed else { return false }
                    armed = false
                    return true
                }
                if shouldTrigger, let sid = stage1IDBox.withLock({ $0 }) {
                    Task { @MainActor in
                        _ = try? container?.stageManager.setStageMode(id: sid, mode: .native)
                    }
                }
            }
            return reqFrame
        }
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: targetFrame,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        container.windowServerSubwindowsProvider = {
            let parentFrame = currentAXFrameLock.withLock { $0 }
            return [
                WindowServerSubwindowEntry(windowID: widWeChat, ownerPID: pidWeChat, frame: parentFrame, layer: 0, isOnScreen: true)
            ]
        }

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        await Task.yield()

        let stage1ID = try #require(container.stageManager.activeStageID)
        stage1IDBox.withLock { $0 = stage1ID }
        try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
        _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
        await container.stageModeTransitionTask?.value
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)
        for _ in 0..<240 where container.tileAnimator.isAnimating {
            container.tileAnimator.step(dt: 1.0 / 60.0)
        }
        try? await Task.sleep(for: .milliseconds(80))
        await container.windowTracker.refreshAll()
        await container.postAnimationRaiseTask?.value

        let targetPaneFrame = try #require(container.managedPaneTargetsByWindowID[widWeChat]?.targetPaneFrame)
        #expect(abs(targetPaneFrame.width - 1946) <= 4)

        // Sleep past 0.4s direct-write cooldown.
        try? await Task.sleep(for: .milliseconds(450))
        let historyStartClose = harness.axClient.setFrameHistory.count

        // Close shrink 1946 -> 1582 without switching Stages.
        let shrunk1582 = CGRect(x: targetPaneFrame.minX, y: targetPaneFrame.minY, width: 1582, height: targetPaneFrame.height)
        currentAXFrameLock.withLock { $0 = shrunk1582 }
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: shrunk1582,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        let restoredClose = await waitUntilCondition(timeoutSeconds: 2.0) {
            let frame = currentAXFrameLock.withLock { $0 }
            return abs(frame.width - targetPaneFrame.width) <= 2
                && abs(frame.minX - targetPaneFrame.minX) <= 2
                && !container.isManagedPaneAnimationActive(for: widWeChat)
        }
        #expect(restoredClose == true)

        let restoreWrites = harness.axClient.setFrameHistory
            .dropFirst(historyStartClose)
            .filter { $0.windowID == widWeChat }
            .map(\.frame)
        #expect(restoreWrites.count >= 4)
        for pair in zip(restoreWrites, restoreWrites.dropFirst()) {
            #expect(pair.0.width <= pair.1.width + 0.5)
        }
        for rect in restoreWrites {
            #expect(rect.width <= targetPaneFrame.width + 0.5)
        }
        let intermediateRestoreWrites = restoreWrites.filter {
            $0.width > 1582 + 8 && $0.width < targetPaneFrame.width - 8
        }
        #expect(intermediateRestoreWrites.count >= 2)
        if let lastClose = restoreWrites.last {
            #expect(abs(lastClose.width - targetPaneFrame.width) <= 2)
            #expect(abs(lastClose.minX - targetPaneFrame.minX) <= 2)
        }

        // Standalone overflow clamp (1946 -> 2252) with no separate subwindow -> monotonic non-increasing smooth clamp.
        try? await Task.sleep(for: .milliseconds(450))
        let historyStartOverflow = harness.axClient.setFrameHistory.count
        let widened2252 = CGRect(x: targetPaneFrame.minX, y: targetPaneFrame.minY, width: 2252, height: targetPaneFrame.height)
        currentAXFrameLock.withLock { $0 = widened2252 }
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: widened2252,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        let restoredOverflow = await waitUntilCondition(timeoutSeconds: 2.0) {
            let frame = currentAXFrameLock.withLock { $0 }
            return abs(frame.width - targetPaneFrame.width) <= 2
                && abs(frame.minX - targetPaneFrame.minX) <= 2
                && !container.isManagedPaneAnimationActive(for: widWeChat)
        }
        #expect(restoredOverflow == true)

        let overflowWrites = harness.axClient.setFrameHistory
            .dropFirst(historyStartOverflow)
            .filter { $0.windowID == widWeChat }
            .map(\.frame)
        #expect(overflowWrites.count >= 4)
        for pair in zip(overflowWrites, overflowWrites.dropFirst()) {
            #expect(pair.0.width >= pair.1.width - 0.5)
        }
        for rect in overflowWrites {
            #expect(rect.width >= targetPaneFrame.width - 0.5)
        }
        let intermediateOverflowWrites = overflowWrites.filter {
            $0.width < 2252 - 8 && $0.width > targetPaneFrame.width + 8
        }
        #expect(intermediateOverflowWrites.count >= 2)
        if let lastOverflow = overflowWrites.last {
            #expect(abs(lastOverflow.width - targetPaneFrame.width) <= 2)
            #expect(abs(lastOverflow.minX - targetPaneFrame.minX) <= 2)
        }

        // Scenario B: Reduce Motion = true (while springAnimationEnabled = true) -> single-frame instant restore; then springAnimationEnabled = false -> single-frame instant restore.
        try? await Task.sleep(for: .milliseconds(450))
        OpenStageMotionPreferences.setOverrideForTesting(true)
        let historyStartReduce = harness.axClient.setFrameHistory.count
        currentAXFrameLock.withLock { $0 = shrunk1582 }
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: shrunk1582,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        let restoredReduce = await waitUntilCondition(timeoutSeconds: 2.0) {
            let frame = currentAXFrameLock.withLock { $0 }
            return abs(frame.width - targetPaneFrame.width) <= 2
                && !container.isManagedPaneAnimationActive(for: widWeChat)
        }
        #expect(restoredReduce == true)
        let reduceMotionWrites = harness.axClient.setFrameHistory
            .dropFirst(historyStartReduce)
            .filter { $0.windowID == widWeChat }
            .map(\.frame)
        #expect(reduceMotionWrites.count == 1)

        OpenStageMotionPreferences.setOverrideForTesting(false)
        container.preferencesStore.springAnimationEnabled = false
        try? await Task.sleep(for: .milliseconds(450))
        let historyStartDisabled = harness.axClient.setFrameHistory.count
        let shrunk1351 = CGRect(x: targetPaneFrame.minX, y: targetPaneFrame.minY, width: 1351, height: targetPaneFrame.height)
        currentAXFrameLock.withLock { $0 = shrunk1351 }
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: shrunk1351,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        let restoredDisabled = await waitUntilCondition(timeoutSeconds: 2.0) {
            let frame = currentAXFrameLock.withLock { $0 }
            return abs(frame.width - targetPaneFrame.width) <= 2
                && !container.isManagedPaneAnimationActive(for: widWeChat)
        }
        #expect(restoredDisabled == true)
        let disabledSpringWrites = harness.axClient.setFrameHistory
            .dropFirst(historyStartDisabled)
            .filter { $0.windowID == widWeChat }
            .map(\.frame)
        #expect(disabledSpringWrites.count == 1)

        // Scenario C: Mid-transition .native mode switch preemption cleanly aborts animation and clears state.
        container.preferencesStore.springAnimationEnabled = true
        OpenStageMotionPreferences.setOverrideForTesting(false)
        try? await Task.sleep(for: .milliseconds(450))
        nativeSwitchArmedLock.withLock { $0 = true }
        currentAXFrameLock.withLock { $0 = shrunk1582 }
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: widWeChat,
                pid: pidWeChat,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: shrunk1582,
                isMain: true,
                isFocused: true
            )
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        try? await Task.sleep(for: .milliseconds(350))
        await container.stageModeTransitionTask?.value
        #expect(container.stageManager.activeStage?.mode == .native)
        #expect(container.managedPaneTargetsByWindowID[widWeChat] == nil)
        #expect(container.provenConvergedPaneSizeByWindowID[widWeChat] == nil)
        #expect(container.isManagedPaneAnimationActive(for: widWeChat) == false)
    }

    @Test("T18: Animated Tier 3 fallback & close-restore, multi-axis partial clamp convergence, low-stiffness early clamp exit, post-write preemption guard, and post-rebalance pending recheck drain")
    @MainActor
    func animatedTier3MultiAxisClampLowStiffnessAndPendingRecheckDrain() async throws {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        // Sub-test A: Animated Tier 3 symmetric centered fallback (fbOutcome), post-rebalance pending recheck drain [P3-c],
        // and animated Tier 3 fallback close auto-restore (fallbackRestoreOutcome) [P3-d].
        do {
            let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
            defer { harness.cleanup() }
            let container = harness.container
            container.preferencesStore.springAnimationEnabled = true
            container.attachedSubwindowStepDelayNanoseconds = 5_000_000
            container.driftConvergenceDebounceNanoseconds = 40_000_000

            let pidWeChat: pid_t = 1388
            let widWeChat = WindowID(711)
            let widAttached = WindowID(47464)
            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(
                    pid: pidWeChat,
                    bundleIdentifier: "com.tencent.xinWeChat",
                    localizedName: "WeChat",
                    isRegularActivationPolicy: true,
                    isActive: true
                )
            ])

            let narrowPresetID = UUID()
            let leftPaneID = UUID()
            let rightPaneID = UUID()
            let dualNarrowPreset = BentoPreset(
                id: narrowPresetID,
                name: "Split 40/60 Animated T18",
                isBuiltIn: false,
                isLockedStructure: true,
                rootNode: .split(
                    axis: .horizontal,
                    ratio: 0.40,
                    first: .pane(id: leftPaneID, title: "WeChat", pinnedBundleIDs: [], activeTabIndex: 0),
                    second: .pane(id: rightPaneID, title: "Notes", pinnedBundleIDs: [], activeTabIndex: 0)
                )
            )
            harness.axClient.setWindows([
                AXWindowSnapshot(
                    windowID: widWeChat,
                    pid: pidWeChat,
                    title: "微信",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    frame: CGRect(x: 0, y: 25, width: 1000, height: 1380),
                    isMain: true,
                    isFocused: true
                )
            ], for: pidWeChat)

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()

            let stageID = try #require(container.stageManager.activeStageID)
            try container.tabbedPresetStore.upsertPreset(dualNarrowPreset, persist: false)
            try container.tabbedPresetStore.assignPreset(narrowPresetID, to: stageID, persist: false)
            _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
            await container.stageModeTransitionTask?.value
            let mon = try #require(container.activeNonMirroredMonitors().first)
            let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
            container.bentoPaneStatesByStageDisplay[sdKey] = [
                leftPaneID: BentoPaneRuntimeState(id: leftPaneID, title: "WeChat", windowIDs: [widWeChat], activeTabIndex: 0),
                rightPaneID: BentoPaneRuntimeState(id: rightPaneID, title: "Notes", windowIDs: [], activeTabIndex: 0)
            ]
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
            for _ in 0..<240 where container.tileAnimator.isAnimating {
                container.tileAnimator.step(dt: 1.0 / 60.0)
            }
            try? await Task.sleep(for: .milliseconds(80))
            await container.windowTracker.refreshAll()
            await container.postAnimationRaiseTask?.value

            let narrowTarget = try #require(container.managedPaneTargetsByWindowID[widWeChat]?.targetPaneFrame)
            #expect(narrowTarget.width <= 1060)

            let sim = WeChatQSplitterSimulator(
                parentWindowID: widWeChat,
                attachedWindowID: widAttached,
                pid: pidWeChat,
                initialParentFrame: CGRect(x: narrowTarget.minX, y: narrowTarget.minY, width: 1520, height: narrowTarget.height),
                initialLeadingWidth: 960,
                attachedOpen: true,
                minLeadingWidth: 900,
                minAttachedWidth: 520,
                refuseLeftCompressionBelow: 900
            )
            let armPendingRecheckLock = OSAllocatedUnfairLock(initialState: true)
            let expectedNarrowMinX = narrowTarget.minX
            container.windowServerSubwindowsProvider = { sim.currentSnapshot().entries }
            harness.axClient.setFrameOverride { [weak container] reqFrame, pid, wid in
                guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
                if abs(reqFrame.minX - expectedNarrowMinX) > 8 {
                    let shouldTrigger = armPendingRecheckLock.withLock { armed -> Bool in
                        guard armed else { return false }
                        armed = false
                        return true
                    }
                    if shouldTrigger {
                        Task { @MainActor in
                            container?.scheduleManagedWindowDriftConvergenceIfNeeded()
                        }
                    }
                }
                return sim.applyParentFrame(reqFrame)
            }

            let fbHistoryStart = harness.axClient.setFrameHistory.count
            await container.healManagedTargetsWithAttachedSubwindowsIfNeeded(
                targets: Array(container.managedPaneTargetsByWindowID.values)
            )

            let fbRecord = try #require(container.attachedSubwindowFallbackByWindowID[widWeChat])
            let fbWrites = harness.axClient.setFrameHistory
                .dropFirst(fbHistoryStart)
                .filter { $0.windowID == widWeChat }
                .map(\.frame)
            #expect(fbWrites.count >= 4)
            #expect(container.hasPendingPostConvergenceRecheck == false)
            #expect(container.managedWindowDriftConvergenceTask != nil)

            await container.managedWindowDriftConvergenceTask?.value
            container.managedWindowDriftConvergenceTask = nil
            container.hasPendingPostConvergenceRecheck = false

            sim.closeAttachedSubwindow()
            let restoreHistoryStart = harness.axClient.setFrameHistory.count
            await container.performManagedWindowDriftConvergence()

            #expect(container.attachedSubwindowFallbackByWindowID[widWeChat] == nil)
            let fbRestoreWrites = harness.axClient.setFrameHistory
                .dropFirst(restoreHistoryStart)
                .filter { $0.windowID == widWeChat }
                .map(\.frame)
            #expect(fbRestoreWrites.count >= 4)
            if let lastRestore = fbRestoreWrites.last {
                #expect(abs(lastRestore.width - narrowTarget.width) <= 2)
                #expect(abs(lastRestore.origin.x - narrowTarget.origin.x) <= 2)
            }
            #expect(abs(fbRecord.fallbackFrame.origin.x - narrowTarget.origin.x) > 8)
        }

        // Sub-tests B, C, D: Multi-axis partial clamp [P2], low-stiffness early clamp exit [P3-b],
        // and final-step post-await preemption guard [P3-a].
        do {
            let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
            defer { harness.cleanup() }
            let container = harness.container
            container.preferencesStore.springAnimationEnabled = true

            let pidWeChat: pid_t = 1388
            let widWeChat = WindowID(711)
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
                    windowID: widWeChat,
                    pid: pidWeChat,
                    title: "微信",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    frame: CGRect(x: 120, y: 154, width: 2252, height: 1187),
                    isMain: true,
                    isFocused: true
                )
            ], for: pidWeChat)

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()

            // Sub-test B [P2]: Width hits 1800 min-width clamp mid-transition while origin.x must still reach 307.
            harness.axClient.setFrameOverride { reqFrame, pid, wid in
                guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
                return CGRect(
                    x: reqFrame.origin.x,
                    y: reqFrame.origin.y,
                    width: max(reqFrame.width, 1800),
                    height: reqFrame.height
                )
            }
            let multiOutcome = await container.applyManagedPaneTransition(
                windowID: widWeChat,
                pid: pidWeChat,
                from: CGRect(x: 120, y: 154, width: 2252, height: 1187),
                to: CGRect(x: 307, y: 154, width: 1400, height: 1187),
                bundleIdentifier: "com.tencent.xinWeChat",
                requireActiveNonNativeTarget: false,
                recordResizeOutcome: false
            )
            #expect(abs((multiOutcome.appliedFrame?.origin.x ?? 0) - 307) <= 1.0)
            #expect(abs((multiOutcome.appliedFrame?.width ?? 0) - 1800) <= 1.0)

            // Sub-test C [P3-b]: Moderate 36pt delta + low stiffness (60) with hard max-width clamp exits early (<= 8 frames).
            container.preferencesStore.springStiffness = 60.0
            defer { container.preferencesStore.springStiffness = 320.0 }
            harness.axClient.setFrameOverride { reqFrame, pid, wid in
                guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
                return CGRect(
                    x: reqFrame.origin.x,
                    y: reqFrame.origin.y,
                    width: min(reqFrame.width, 1910),
                    height: reqFrame.height
                )
            }
            let clampOutcome = await container.applyManagedPaneTransition(
                windowID: widWeChat,
                pid: pidWeChat,
                from: CGRect(x: 307, y: 154, width: 1910, height: 1187),
                to: CGRect(x: 307, y: 154, width: 1946, height: 1187),
                bundleIdentifier: "com.tencent.xinWeChat",
                requireActiveNonNativeTarget: false,
                recordResizeOutcome: false
            )
            #expect(clampOutcome.hitConstraintOrRejection == true)
            #expect(clampOutcome.framesEmitted <= 8)

            // Sub-test D [P3-a]: Concurrent preemption during final-step AX write preserves preemptor's state.
            container.preferencesStore.springStiffness = 320.0
            container.observedConstrainedFrameByWindowID.removeAll()
            let preemptSentinel = CGRect(x: 40, y: 60, width: 900, height: 700)
            let armedFinalPreemptLock = OSAllocatedUnfairLock(initialState: true)
            harness.axClient.setFrameOverride { [weak container] reqFrame, pid, wid in
                guard pid == pidWeChat, wid == widWeChat else { return reqFrame }
                if abs(reqFrame.width - 1946) <= 1.0 {
                    let shouldPreempt = armedFinalPreemptLock.withLock { armed -> Bool in
                        guard armed else { return false }
                        armed = false
                        return true
                    }
                    if shouldPreempt {
                        Task { @MainActor in
                            _ = container?.activeManagedPaneTransitionTokenByWindowID.removeValue(forKey: wid)
                            container?.lastObservedWindowFrameByID[wid] = preemptSentinel
                        }
                        Thread.sleep(forTimeInterval: 0.025)
                    }
                    return CGRect(x: 307, y: 154, width: 1500, height: 1187)
                }
                return reqFrame
            }
            let preemptOutcome = await container.applyManagedPaneTransition(
                windowID: widWeChat,
                pid: pidWeChat,
                from: CGRect(x: 307, y: 154, width: 1700, height: 1187),
                to: CGRect(x: 307, y: 154, width: 1946, height: 1187),
                bundleIdentifier: "com.tencent.xinWeChat",
                requireActiveNonNativeTarget: false,
                recordResizeOutcome: true
            )
            #expect(preemptOutcome.wasPreempted == true)
            #expect(container.observedConstrainedFrameByWindowID[widWeChat] == nil)
            #expect(container.lastObservedWindowFrameByID[widWeChat] == preemptSentinel)
        }
    }

    private func configureSIPAlphaStash(_ bridge: FakeSkyLightBridge) {
        bridge.configure { state in
            state.capabilities = SkyLightCapabilities(
                frameworkLoaded: true,
                connection: true,
                updateFreeze: true,
                windowSpaces: false,
                windowAlpha: true,
                managedDisplaySpaces: true,
                privateSpaceLifecycle: false,
                menuBarDisplaySwitch: false,
                displayUUIDBridge: true
            )
            state.failSetWindowAlpha = false
        }
    }

    @MainActor
    private func makeMiniaturizeHideStageManager(
        prefix: String,
        windows: [TrackedWindow],
        focusedWindowID: WindowID?,
        driver: FakeTabStackVisibilityDriver
    ) throws -> (
        rootDir: URL,
        manager: StageManager,
        tracker: FakeWindowTracker,
        axClient: FakeAXClient,
        visibility: LiveWindowVisibilityController
    ) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let displayBounds = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let monitor = M2StageTestFixtures.makeMonitor(
            displayID: 101,
            displayUUID: "UUID-MAIN-WECHAT",
            frame: displayBounds
        )
        let paths = AppSupportPaths(rootURL: dir)
        let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let skyLight = FakeSkyLightBridge(
            capabilities: .unavailable,
            managedDisplays: [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: monitor.fingerprint.displayUUID,
                    currentSpaceID: CGSSpaceID(11),
                    spaces: [SkyLightSpaceDescriptor(spaceID: CGSSpaceID(11), type: .user, uuid: "S1")]
                )
            ]
        )
        skyLight.configure { state in
            state.displayUUIDByID[monitor.displayID] = monitor.fingerprint.displayUUID
        }
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let stashJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let axClient = FakeAXClient()
        let visibility = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver
        )
        let windowStash = WindowSpaceStash(
            spaceBridge: spaceBridge,
            journal: stashJournal,
            watchdog: nil,
            miniaturizer: visibility,
            frameParker: nil
        )
        let tracker = FakeWindowTracker(windows: windows, focusedWindowID: focusedWindowID)
        let manager = StageManager(
            stageStore: stageStore,
            windowStash: windowStash,
            spaceBridge: spaceBridge,
            nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
            desktopExposure: FakeDesktopExposureProvider(),
            topologyProvider: FakeDisplayTopologyProvider(monitors: [monitor]),
            windowTracker: tracker,
            windowAccessibility: FakeWindowFrameApplier(),
            policy: FakeStageWindowPolicy(),
            stashJournal: stashJournal
        )
        return (dir, manager, tracker, axClient, visibility)
    }

    @Test("T19: Duplicate or rapid switch back to Stage 1 still reopens Qt orderOut WeChat window without requiring a second round-trip")
    @MainActor
    func duplicateOrRapidSwitchBackToStage1StillReopensOrderOutWeChatWindowWithoutSecondRoundTrip() async throws {
        // Sub-test A: AppContainer + LayoutOrchestrator duplicate switch injected inside onDidCommitSwitchState.
        do {
            let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
            defer { harness.cleanup() }
            configureSIPAlphaStash(harness.skyLightBridge)
            let container = harness.container
            container.preferencesStore.springAnimationEnabled = false
            container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

            let pidWeChat: pid_t = 77388
            let widWeChat = WindowID(711)
            let pidPaseo: pid_t = 77864
            let widPaseo = WindowID(14729)
            let targetFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)
            let paseoFrame = CGRect(x: 910, y: 60, width: 1650, height: 1380)
            let weChatOnScreenLock = OSAllocatedUnfairLock(initialState: true)
            let reopenCallsLock = OSAllocatedUnfairLock<[(WindowID, pid_t)]>(initialState: [])
            let currentAXFrameLock = OSAllocatedUnfairLock(initialState: targetFrame)

            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true),
                RunningApplicationDescriptor(pid: pidPaseo, bundleIdentifier: "sh.paseo.desktop", localizedName: "Paseo", isRegularActivationPolicy: true, isActive: false)
            ])
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: targetFrame, isMain: true, isFocused: true)
            ], for: pidWeChat)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widPaseo, pid: pidPaseo, title: "Paseo", role: "AXWindow", subrole: "AXStandardWindow", frame: paseoFrame, isMain: true, isFocused: false)
            ], for: pidPaseo)
            harness.axClient.setFrameOverride { reqFrame, pid, wid in
                if pid == pidWeChat && wid == widWeChat {
                    currentAXFrameLock.withLock { $0 = reqFrame }
                }
                return reqFrame
            }

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()

            let stage1ID = try #require(container.stageManager.activeStageID)
            let stage2 = try await container.stageManager.createStage(name: "工作", mode: .tabbedLayout, switchToNewStage: false)
            try await container.stageManager.moveWindow(widPaseo, toStageID: stage2.id, atZIndex: nil)
            try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
            _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
            await container.stageModeTransitionTask?.value
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)
            await container.postAnimationRaiseTask?.value
            let targetPaneFrame = try #require(container.managedPaneTargetsByWindowID[widWeChat]?.targetPaneFrame)
            #expect(abs(targetPaneFrame.width - 1946) <= 4)

            container.stageManager.isWindowOnScreenInWindowServerOverride = { wid in
                wid == widWeChat ? weChatOnScreenLock.withLock { $0 } : true
            }
            container.stageManager.openApplicationReopenOverride = { wid, pid in
                reopenCallsLock.withLock { $0.append((wid, pid)) }
                if wid == widWeChat {
                    weChatOnScreenLock.withLock { $0 = true }
                }
            }

            // Switch Stage 1 -> Stage 2; simulate Qt QNSWindow explicit orderOut: on hide.
            _ = try await container.stageManager.switchToStage(stage2.id, reason: .shortcut)
            weChatOnScreenLock.withLock { $0 = false }

            // Inject duplicate switchToStage(stage1) mid-switch right after unstash commits activeStageID.
            let originalCommitHook = container.stageManager.onDidCommitSwitchState
            let duplicateFiredLock = OSAllocatedUnfairLock(initialState: false)
            var duplicateTask: Task<Void, Never>?
            container.stageManager.onDidCommitSwitchState = { [weak container] committedID in
                originalCommitHook?(committedID)
                guard committedID == stage1ID else { return }
                let shouldFire = duplicateFiredLock.withLock { fired -> Bool in
                    guard !fired else { return false }
                    fired = true
                    return true
                }
                if shouldFire {
                    duplicateTask = Task { @MainActor in
                        _ = try? await container?.stageManager.switchToStage(stage1ID, reason: .shortcut)
                    }
                }
            }
            defer { container.stageManager.onDidCommitSwitchState = originalCommitHook }

            _ = try await container.stageManager.switchToStage(stage1ID, reason: .shortcut)
            await duplicateTask?.value
            await container.stageActivationLayoutTask?.value
            await container.postAnimationRaiseTask?.value

            let reopenedA = await waitUntilCondition(timeoutSeconds: 1.5) {
                weChatOnScreenLock.withLock { $0 }
            }
            #expect(reopenedA == true)
            #expect(reopenCallsLock.withLock { $0.filter { $0.0 == widWeChat && $0.1 == pidWeChat }.count } >= 1)
            #expect(abs(currentAXFrameLock.withLock { $0.width } - targetPaneFrame.width) <= 4)

            // Sub-test B: Already-active Stage 1 with unmaterialized post-stash window still rescues on switchToStage(stage1).
            let allowReopenLock = OSAllocatedUnfairLock(initialState: false)
            container.stageManager.openApplicationReopenOverride = { wid, pid in
                reopenCallsLock.withLock { $0.append((wid, pid)) }
                if wid == widWeChat && allowReopenLock.withLock({ $0 }) {
                    weChatOnScreenLock.withLock { $0 = true }
                }
            }
            _ = try await container.stageManager.switchToStage(stage2.id, reason: .shortcut)
            weChatOnScreenLock.withLock { $0 = false }
            let callsBeforeSubB = reopenCallsLock.withLock { $0.count }
            _ = try await container.stageManager.switchToStage(stage1ID, reason: .shortcut)
            #expect(weChatOnScreenLock.withLock { $0 } == false)

            allowReopenLock.withLock { $0 = true }
            let repeatOutcome = try await container.stageManager.switchToStage(stage1ID, reason: .shortcut)
            #expect(repeatOutcome == .alreadyActive(stage1ID))
            #expect(weChatOnScreenLock.withLock { $0 } == true)
            #expect(reopenCallsLock.withLock { $0.dropFirst(callsBeforeSubB).filter { $0.0 == widWeChat }.count } >= 1)
        }

        // Sub-test C: Standalone StageManager under real .miniaturizeHide + FakeTabStackVisibilityDriver.
        do {
            let pidWeChat: pid_t = 77388
            let widWeChat = WindowID(711)
            let pidPaseo: pid_t = 77864
            let widPaseo = WindowID(14729)
            let driver = FakeTabStackVisibilityDriver()
            let wWeChat = M2StageTestFixtures.makeTrackedWindow(
                id: widWeChat.rawValue,
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                appName: "微信",
                title: "微信",
                frame: CGRect(x: 307, y: 158, width: 1946, height: 1184),
                displayID: 101,
                isFocused: true
            )
            let wPaseo = M2StageTestFixtures.makeTrackedWindow(
                id: widPaseo.rawValue,
                pid: pidPaseo,
                bundleIdentifier: "sh.paseo.desktop",
                appName: "Paseo",
                title: "Paseo",
                frame: CGRect(x: 910, y: 60, width: 1650, height: 1380),
                displayID: 101
            )
            let setup = try makeMiniaturizeHideStageManager(
                prefix: "t19-minhide",
                windows: [wWeChat, wPaseo],
                focusedWindowID: widWeChat,
                driver: driver
            )
            defer { try? FileManager.default.removeItem(at: setup.rootDir) }
            try await setup.manager.bootstrap()

            let stage1ID = setup.manager.stages[0].id
            let stage2ID = try await setup.manager.createStage(name: "工作", mode: .native, switchToNewStage: false).id
            try await setup.manager.moveWindow(widPaseo, toStageID: stage2ID)

            let weChatOnScreenLock = OSAllocatedUnfairLock(initialState: true)
            let reopenCallsLock = OSAllocatedUnfairLock<[(WindowID, pid_t)]>(initialState: [])
            setup.manager.isWindowOnScreenInWindowServerOverride = { wid in
                wid == widWeChat ? weChatOnScreenLock.withLock { $0 } : true
            }
            setup.manager.openApplicationReopenOverride = { (wid: WindowID, pid: pid_t) in
                reopenCallsLock.withLock { $0.append((wid, pid)) }
                if wid == widWeChat {
                    weChatOnScreenLock.withLock { $0 = true }
                }
            }

            _ = try await setup.manager.switchToStage(stage2ID)
            #expect(driver.visibilityStatus(for: pidWeChat) == .hidden)
            weChatOnScreenLock.withLock { $0 = false }

            let firedLock = OSAllocatedUnfairLock(initialState: false)
            var dupTask: Task<Void, Never>?
            let managerRef = setup.manager
            setup.manager.onDidCommitSwitchState = { [weak managerRef] committedID in
                guard committedID == stage1ID else { return }
                let shouldFire = firedLock.withLock { fired -> Bool in
                    guard !fired else { return false }
                    fired = true
                    return true
                }
                if shouldFire {
                    dupTask = Task { @MainActor in
                        _ = try? await managerRef?.switchToStage(stage1ID, reason: .shortcut)
                    }
                }
            }

            _ = try await setup.manager.switchToStage(stage1ID)
            await dupTask?.value

            #expect(driver.visibilityStatus(for: pidWeChat) == .visible)
            #expect(weChatOnScreenLock.withLock { $0 } == true)
            #expect(reopenCallsLock.withLock { $0.filter { $0.0 == widWeChat && $0.1 == pidWeChat }.count } >= 1)
        }
    }

    @Test("T20: Delayed WeChat reopen beyond initial switch is rescued automatically by post-switch sweep while respecting self-hiding and user-hidden guards")
    @MainActor
    func delayedWeChatReopenBeyondInitialSwitchIsRescuedAutomaticallyByPostSwitchSweepAndRespectsUserHiddenAndSelfHidingGuards() async throws {
        // Sub-test A: First reopen dropped by busy waking Qt main thread; second reopen from automatic sweep succeeds and resnaps shrunk frame.
        do {
            let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
            defer { harness.cleanup() }
            configureSIPAlphaStash(harness.skyLightBridge)
            let container = harness.container
            container.preferencesStore.springAnimationEnabled = false
            container.preferencesStore.tabStackNewWindowPlacement = .keepFloating
            container.stageManager.postSwitchVerificationDelay = .milliseconds(80)

            let pidWeChat: pid_t = 77388
            let widWeChat = WindowID(711)
            let pidPaseo: pid_t = 77864
            let widPaseo = WindowID(14729)
            let initialFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)
            let shrunkFrame = CGRect(x: 307, y: 158, width: 1403, height: 1184)
            let paseoFrame = CGRect(x: 910, y: 60, width: 1650, height: 1380)

            let weChatOnScreenLock = OSAllocatedUnfairLock(initialState: true)
            let reopenCountLock = OSAllocatedUnfairLock(initialState: 0)
            let currentAXFrameLock = OSAllocatedUnfairLock(initialState: initialFrame)

            harness.runningAppProvider.setApplications([
                RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true),
                RunningApplicationDescriptor(pid: pidPaseo, bundleIdentifier: "sh.paseo.desktop", localizedName: "Paseo", isRegularActivationPolicy: true, isActive: false)
            ])
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: initialFrame, isMain: true, isFocused: true)
            ], for: pidWeChat)
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: widPaseo, pid: pidPaseo, title: "Paseo", role: "AXWindow", subrole: "AXStandardWindow", frame: paseoFrame, isMain: true, isFocused: false)
            ], for: pidPaseo)
            harness.axClient.setFrameOverride { reqFrame, pid, wid in
                if pid == pidWeChat && wid == widWeChat {
                    currentAXFrameLock.withLock { $0 = reqFrame }
                }
                return reqFrame
            }

            await container.start()
            defer { container.shutdown() }
            await container.windowTracker.refreshAll()

            let stage1ID = try #require(container.stageManager.activeStageID)
            let stage2 = try await container.stageManager.createStage(name: "工作", mode: .tabbedLayout, switchToNewStage: false)
            try await container.stageManager.moveWindow(widPaseo, toStageID: stage2.id, atZIndex: nil)
            try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stage1ID, persist: false)
            _ = try container.stageManager.setStageMode(id: stage1ID, mode: .tabbedLayout)
            await container.stageModeTransitionTask?.value
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, seedUnassignedWindows: true)
            await container.postAnimationRaiseTask?.value
            let targetPaneFrame = try #require(container.managedPaneTargetsByWindowID[widWeChat]?.targetPaneFrame)
            #expect(abs(targetPaneFrame.width - 1946) <= 4)

            container.stageManager.isWindowOnScreenInWindowServerOverride = { wid in
                wid == widWeChat ? weChatOnScreenLock.withLock { $0 } : true
            }
            let axClientRef = harness.axClient
            container.stageManager.openApplicationReopenOverride = { wid, pid in
                guard wid == widWeChat, pid == pidWeChat else { return }
                let attempt = reopenCountLock.withLock { count -> Int in
                    count += 1
                    return count
                }
                if attempt >= 2 {
                    currentAXFrameLock.withLock { $0 = shrunkFrame }
                    axClientRef.setWindows([
                        AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: shrunkFrame, isMain: true, isFocused: true)
                    ], for: pidWeChat)
                    weChatOnScreenLock.withLock { $0 = true }
                }
            }

            // Switch Stage 1 -> Stage 2; simulate orderOut: removing 711 from AX & WindowServer.
            _ = try await container.stageManager.switchToStage(stage2.id, reason: .shortcut)
            weChatOnScreenLock.withLock { $0 = false }
            harness.axClient.setWindows([], for: pidWeChat)
            currentAXFrameLock.withLock { $0 = shrunkFrame }

            // Switch back once; first reopen is dropped, automatic post-switch sweep rescues & resnaps without another switch.
            _ = try await container.stageManager.switchToStage(stage1ID, reason: .shortcut)

            let rescued = await waitUntilCondition(timeoutSeconds: 1.8) {
                weChatOnScreenLock.withLock { $0 }
                    && reopenCountLock.withLock { $0 } == 2
                    && abs(currentAXFrameLock.withLock { $0.width } - targetPaneFrame.width) <= 2
            }
            #expect(rescued == true)
            #expect(reopenCountLock.withLock { $0 } == 2)
            #expect(abs(currentAXFrameLock.withLock { $0.width } - targetPaneFrame.width) <= 2)
        }

        // Sub-test B: Self-hiding suppressed PIDs and pre-existing user-hidden apps are NEVER reopened.
        do {
            let pidNormal: pid_t = 77388
            let widNormal = WindowID(711)
            let pidSuppressed: pid_t = 77389
            let widSuppressed = WindowID(712)
            let pidUserHidden: pid_t = 77390
            let widUserHidden = WindowID(713)
            let pidStage2: pid_t = 77864
            let widStage2 = WindowID(14729)

            let driver = FakeTabStackVisibilityDriver()
            // Mark pidUserHidden as hidden BEFORE OpenStage ever stashes it.
            _ = driver.hideApplication(pid: pidUserHidden)

            let wNormal = M2StageTestFixtures.makeTrackedWindow(
                id: widNormal.rawValue,
                pid: pidNormal,
                bundleIdentifier: "com.tencent.xinWeChat",
                appName: "微信",
                title: "微信",
                frame: CGRect(x: 307, y: 158, width: 1946, height: 1184),
                displayID: 101,
                isFocused: true
            )
            let wSuppressed = M2StageTestFixtures.makeTrackedWindow(
                id: widSuppressed.rawValue,
                pid: pidSuppressed,
                bundleIdentifier: "com.example.tray",
                appName: "TrayApp",
                title: "Tray",
                frame: CGRect(x: 100, y: 100, width: 600, height: 500),
                displayID: 101
            )
            let wUserHiddenBase = M2StageTestFixtures.makeTrackedWindow(
                id: widUserHidden.rawValue,
                pid: pidUserHidden,
                bundleIdentifier: "com.example.userhidden",
                appName: "UserHidden",
                title: "UserHidden",
                frame: CGRect(x: 120, y: 120, width: 600, height: 500),
                displayID: 101
            )
            let wUserHidden = TrackedWindow(
                windowID: wUserHiddenBase.windowID,
                pid: wUserHiddenBase.pid,
                bundleIdentifier: wUserHiddenBase.bundleIdentifier,
                appName: wUserHiddenBase.appName,
                title: wUserHiddenBase.title,
                frame: wUserHiddenBase.frame,
                displayStableKey: wUserHiddenBase.displayStableKey,
                displayID: wUserHiddenBase.displayID,
                isMinimized: wUserHiddenBase.isMinimized,
                isFocused: wUserHiddenBase.isFocused,
                isMain: wUserHiddenBase.isMain,
                isFullscreen: wUserHiddenBase.isFullscreen,
                isHiddenByApp: true,
                fingerprint: wUserHiddenBase.fingerprint,
                lastSeenAt: wUserHiddenBase.lastSeenAt
            )
            let wStage2 = M2StageTestFixtures.makeTrackedWindow(
                id: widStage2.rawValue,
                pid: pidStage2,
                bundleIdentifier: "sh.paseo.desktop",
                appName: "Paseo",
                title: "Paseo",
                frame: CGRect(x: 910, y: 60, width: 1650, height: 1380),
                displayID: 101
            )

            let setup = try makeMiniaturizeHideStageManager(
                prefix: "t20-guards",
                windows: [wNormal, wSuppressed, wUserHidden, wStage2],
                focusedWindowID: widNormal,
                driver: driver
            )
            defer { try? FileManager.default.removeItem(at: setup.rootDir) }
            setup.manager.postSwitchVerificationDelay = Duration.milliseconds(60)
            try await setup.manager.bootstrap()

            let stage1ID = setup.manager.stages[0].id
            let stage2ID = try await setup.manager.createStage(name: "工作", mode: .native, switchToNewStage: false).id
            try await setup.manager.moveWindow(widStage2, toStageID: stage2ID)

            // Mark pidSuppressed as self-hiding suppressed.
            let t0: TimeInterval = 5000.0
            setup.manager.recordOpenStageUnhide(pid: pidSuppressed, uptime: t0)
            setup.manager.recordApplicationSelfHidden(pid: pidSuppressed, uptime: t0 + 0.2)
            setup.manager.recordOpenStageUnhide(pid: pidSuppressed, uptime: t0 + 0.5)
            setup.manager.recordApplicationSelfHidden(pid: pidSuppressed, uptime: t0 + 0.7)
            #expect(setup.manager.selfHidingSuppressedPIDs.contains(pidSuppressed))

            let onScreenLock = OSAllocatedUnfairLock<Set<WindowID>>(initialState: [widNormal, widStage2])
            let reopenPIDsLock = OSAllocatedUnfairLock<[pid_t]>(initialState: [])
            setup.manager.isWindowOnScreenInWindowServerOverride = { wid in
                onScreenLock.withLock { $0.contains(wid) }
            }
            setup.manager.openApplicationReopenOverride = { (wid: WindowID, pid: pid_t) in
                reopenPIDsLock.withLock { $0.append(pid) }
                if wid == widNormal {
                    onScreenLock.withLock { _ = $0.insert(widNormal) }
                }
            }

            _ = try await setup.manager.switchToStage(stage2ID)
            onScreenLock.withLock { _ = $0.remove(widNormal) }

            _ = try await setup.manager.switchToStage(stage1ID)
            try? await Task.sleep(for: .milliseconds(300))

            let reopenedPIDs = reopenPIDsLock.withLock { $0 }
            #expect(reopenedPIDs.contains(pidNormal))
            #expect(!reopenedPIDs.contains(pidSuppressed))
            #expect(!reopenedPIDs.contains(pidUserHidden))
            #expect(driver.visibilityStatus(for: pidUserHidden) == .hidden)
        }
    }

    @Test("T21: Post-stash materialization enforces restore-relative TTL, preserves focused sibling Z-order, closes arbiter actor-hop races, bounds reopen attempts, and honors fresh Cmd+H")
    @MainActor
    func postStashMaterializationTTLFocusPreservationSwitchArbiterRacesAndAttemptBounds() async throws {
        // Sub-test A (P1-1): Staying >30s on Stage 2 before switching back with 1st reopen dropped still rescues via sweep.
        do {
            let pidWeChat: pid_t = 77388
            let widWeChat = WindowID(711)
            let pidPaseo: pid_t = 77864
            let widPaseo = WindowID(14729)
            let driver = FakeTabStackVisibilityDriver()
            let wWeChat = M2StageTestFixtures.makeTrackedWindow(
                id: widWeChat.rawValue,
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                appName: "微信",
                title: "微信",
                frame: CGRect(x: 307, y: 158, width: 1946, height: 1184),
                displayID: 101,
                isFocused: true
            )
            let wPaseo = M2StageTestFixtures.makeTrackedWindow(
                id: widPaseo.rawValue,
                pid: pidPaseo,
                bundleIdentifier: "sh.paseo.desktop",
                appName: "Paseo",
                title: "Paseo",
                frame: CGRect(x: 910, y: 60, width: 1650, height: 1380),
                displayID: 101
            )
            let setup = try makeMiniaturizeHideStageManager(
                prefix: "t21-ttl",
                windows: [wWeChat, wPaseo],
                focusedWindowID: widWeChat,
                driver: driver
            )
            defer { try? FileManager.default.removeItem(at: setup.rootDir) }

            let simulatedUptimeLock = OSAllocatedUnfairLock<TimeInterval>(initialState: 1000.0)
            setup.manager.uptimeProvider = { simulatedUptimeLock.withLock { $0 } }
            setup.manager.postSwitchVerificationDelay = Duration.milliseconds(50)
            setup.manager.postStashSweepReopenCooldownOverride = 0
            try await setup.manager.bootstrap()

            let stage1ID = setup.manager.stages[0].id
            let stage2ID = try await setup.manager.createStage(name: "工作", mode: .native, switchToNewStage: false).id
            try await setup.manager.moveWindow(widPaseo, toStageID: stage2ID)

            let onScreenLock = OSAllocatedUnfairLock(initialState: true)
            let reopenCountLock = OSAllocatedUnfairLock(initialState: 0)
            setup.manager.isWindowOnScreenInWindowServerOverride = { wid in
                wid == widWeChat ? onScreenLock.withLock { $0 } : true
            }
            setup.manager.openApplicationReopenOverride = { wid, pid in
                guard wid == widWeChat, pid == pidWeChat else { return }
                let attempt = reopenCountLock.withLock { count -> Int in
                    count += 1
                    return count
                }
                if attempt >= 2 {
                    onScreenLock.withLock { $0 = true }
                }
            }

            _ = try await setup.manager.switchToStage(stage2ID)
            onScreenLock.withLock { $0 = false }
            // Advance clock 45s (>30s stash age) while user stays on Stage 2.
            simulatedUptimeLock.withLock { $0 = 1045.0 }

            _ = try await setup.manager.switchToStage(stage1ID)
            let rescuedAfterLongStay = await waitUntilCondition(timeoutSeconds: 1.5) {
                onScreenLock.withLock { $0 } && reopenCountLock.withLock { $0 } == 2
            }
            #expect(rescuedAfterLongStay == true)
            #expect(reopenCountLock.withLock { $0 } == 2)
        }

        // Sub-test B (P1-2): Focused Safari (wid=100, on-screen) keeps final raise/focus after non-focused WeChat (wid=711) reopen.
        do {
            let pidSafari: pid_t = 77201
            let widSafari = WindowID(100)
            let pidWeChat: pid_t = 77388
            let widWeChat = WindowID(711)
            let pidPaseo: pid_t = 77864
            let widPaseo = WindowID(14729)
            let driver = FakeTabStackVisibilityDriver()
            let wWeChat = M2StageTestFixtures.makeTrackedWindow(
                id: widWeChat.rawValue,
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                appName: "微信",
                title: "微信",
                frame: CGRect(x: 40, y: 80, width: 900, height: 800),
                displayID: 101,
                isFocused: false
            )
            let wSafari = M2StageTestFixtures.makeTrackedWindow(
                id: widSafari.rawValue,
                pid: pidSafari,
                bundleIdentifier: "com.apple.Safari",
                appName: "Safari",
                title: "Safari",
                frame: CGRect(x: 960, y: 80, width: 1200, height: 900),
                displayID: 101,
                isFocused: true
            )
            let wPaseo = M2StageTestFixtures.makeTrackedWindow(
                id: widPaseo.rawValue,
                pid: pidPaseo,
                bundleIdentifier: "sh.paseo.desktop",
                appName: "Paseo",
                title: "Paseo",
                frame: CGRect(x: 910, y: 60, width: 1650, height: 1380),
                displayID: 101
            )
            let setup = try makeMiniaturizeHideStageManager(
                prefix: "t21-focus",
                windows: [wWeChat, wSafari, wPaseo],
                focusedWindowID: widSafari,
                driver: driver
            )
            defer { try? FileManager.default.removeItem(at: setup.rootDir) }
            let applier = try #require(setup.manager.windowAccessibility as? FakeWindowFrameApplier)
            setup.manager.postSwitchVerificationDelay = Duration.milliseconds(50)
            try await setup.manager.bootstrap()

            let stage1ID = setup.manager.stages[0].id
            let stage2ID = try await setup.manager.createStage(name: "工作", mode: .native, switchToNewStage: false).id
            try await setup.manager.moveWindow(widPaseo, toStageID: stage2ID)
            #expect(setup.manager.stage(for: stage1ID)?.focusedWindowID == widSafari)

            let onScreenLock = OSAllocatedUnfairLock<Set<WindowID>>(initialState: [widSafari, widWeChat, widPaseo])
            let reopenCountLock = OSAllocatedUnfairLock(initialState: 0)
            let opIndexAtReopenLock = OSAllocatedUnfairLock<Int?>(initialState: nil)
            let dropFirstReopenLock = OSAllocatedUnfairLock(initialState: false)

            setup.manager.isWindowOnScreenInWindowServerOverride = { wid in
                onScreenLock.withLock { $0.contains(wid) }
            }
            setup.manager.openApplicationReopenOverride = { wid, pid in
                guard wid == widWeChat, pid == pidWeChat else { return }
                let attempt = reopenCountLock.withLock { count -> Int in
                    count += 1
                    return count
                }
                let shouldMaterialize = !dropFirstReopenLock.withLock { $0 } || attempt >= 2
                if shouldMaterialize {
                    opIndexAtReopenLock.withLock { $0 = applier.operations.count }
                    onScreenLock.withLock { _ = $0.insert(widWeChat) }
                }
            }

            // Case B1: Immediate switch-in reopen of non-focused WeChat preserves Safari focus/Z-order.
            _ = try await setup.manager.switchToStage(stage2ID)
            onScreenLock.withLock { _ = $0.remove(widWeChat) }
            applier.clear()
            _ = try await setup.manager.switchToStage(stage1ID)

            let idxB1 = try #require(opIndexAtReopenLock.withLock { $0 })
            let opsAfterB1 = applier.operations.dropFirst(idxB1)
            let lastRaiseB1 = opsAfterB1.last(where: {
                if case .raise = $0 { return true }
                return false
            })
            let lastFocusB1 = opsAfterB1.last(where: {
                if case .focus = $0 { return true }
                return false
            })
            #expect(lastRaiseB1 == .raise(widSafari))
            #expect(lastFocusB1 == .focus(widSafari))

            // Case B2: Sweep reopen after dropped first reopen also preserves Safari focus/Z-order.
            reopenCountLock.withLock { $0 = 0 }
            opIndexAtReopenLock.withLock { $0 = nil }
            dropFirstReopenLock.withLock { $0 = true }
            _ = try await setup.manager.switchToStage(stage2ID)
            onScreenLock.withLock { _ = $0.remove(widWeChat) }
            applier.clear()
            _ = try await setup.manager.switchToStage(stage1ID)

            let rescuedB2 = await waitUntilCondition(timeoutSeconds: 1.5) {
                guard onScreenLock.withLock({ $0.contains(widWeChat) }),
                      reopenCountLock.withLock({ $0 }) == 2,
                      let idx = opIndexAtReopenLock.withLock({ $0 }) else {
                    return false
                }
                let ops = applier.operations.dropFirst(idx)
                let lastFocus = ops.last(where: {
                    if case .focus = $0 { return true }
                    return false
                })
                return lastFocus == .focus(widSafari)
            }
            #expect(rescuedB2 == true)
            let idxB2 = try #require(opIndexAtReopenLock.withLock { $0 })
            let opsAfterB2 = applier.operations.dropFirst(idxB2)
            let lastRaiseB2 = opsAfterB2.last(where: {
                if case .raise = $0 { return true }
                return false
            })
            let lastFocusB2 = opsAfterB2.last(where: {
                if case .focus = $0 { return true }
                return false
            })
            #expect(lastRaiseB2 == .raise(widSafari))
            #expect(lastFocusB2 == .focus(widSafari))
        }

        // Sub-test C (P1-3): Actor-hop opposite switch race and idle deferred-request cleanup.
        do {
            let w1 = M2StageTestFixtures.makeTrackedWindow(
                id: 801,
                pid: 4001,
                bundleIdentifier: "com.apple.Safari",
                appName: "Safari",
                title: "S1",
                frame: CGRect(x: 100, y: 100, width: 900, height: 700),
                displayID: 101,
                isFocused: true
            )
            let w2 = M2StageTestFixtures.makeTrackedWindow(
                id: 802,
                pid: 4002,
                bundleIdentifier: "com.apple.TextEdit",
                appName: "TextEdit",
                title: "S2",
                frame: CGRect(x: 200, y: 120, width: 900, height: 700),
                displayID: 101
            )
            let setup = try makeMiniaturizeHideStageManager(
                prefix: "t21-arbiter",
                windows: [w1, w2],
                focusedWindowID: w1.windowID,
                driver: FakeTabStackVisibilityDriver()
            )
            defer { try? FileManager.default.removeItem(at: setup.rootDir) }
            try await setup.manager.bootstrap()

            let stage1ID = setup.manager.stages[0].id
            let stage2ID = try await setup.manager.createStage(name: "工作", mode: .native, switchToNewStage: false).id
            try await setup.manager.moveWindow(w2.windowID, toStageID: stage2ID)

            // Back-to-back opposite switches without yielding must end on stage1ID, never stage2ID.
            let t1 = Task { @MainActor in try await setup.manager.switchToStage(stage2ID) }
            let t2 = Task { @MainActor in try await setup.manager.switchToStage(stage1ID) }
            _ = try await t1.value
            _ = try await t2.value
            #expect(setup.manager.activeStageID == stage1ID)

            // Calling switchToStage(stage1ID) when already active clears a stale deferred switch request.
            let exposure = try #require(setup.manager.desktopExposure as? FakeDesktopExposureProvider)
            exposure.setActiveState(.missionControl)
            let deferredResult = try await setup.manager.switchToStage(stage2ID)
            #expect(deferredResult == .deferred(.desktopExposureActive(.missionControl)))
            #expect(setup.manager.pendingDeferredStageID == stage2ID)

            exposure.setActiveState(.none)
            let cancelResult = try await setup.manager.switchToStage(stage1ID)
            #expect(cancelResult == .alreadyActive(stage1ID))
            #expect(setup.manager.pendingDeferredStageID == nil)
            try? await Task.sleep(for: .milliseconds(80))
            #expect(setup.manager.activeStageID == stage1ID)
        }

        // Sub-test D (P1-4, P2-1, P2-2): Permanent offscreen caps at 4 reopen attempts; single post-restore Cmd+H cancels sweep.
        do {
            let pidWeChat: pid_t = 77388
            let widWeChat = WindowID(711)
            let pidPaseo: pid_t = 77864
            let widPaseo = WindowID(14729)
            let driver = FakeTabStackVisibilityDriver()
            let wWeChat = M2StageTestFixtures.makeTrackedWindow(
                id: widWeChat.rawValue,
                pid: pidWeChat,
                bundleIdentifier: "com.tencent.xinWeChat",
                appName: "微信",
                title: "微信",
                frame: CGRect(x: 307, y: 158, width: 1946, height: 1184),
                displayID: 101,
                isFocused: true
            )
            let wPaseo = M2StageTestFixtures.makeTrackedWindow(
                id: widPaseo.rawValue,
                pid: pidPaseo,
                bundleIdentifier: "sh.paseo.desktop",
                appName: "Paseo",
                title: "Paseo",
                frame: CGRect(x: 910, y: 60, width: 1650, height: 1380),
                displayID: 101
            )
            let setup = try makeMiniaturizeHideStageManager(
                prefix: "t21-bounds",
                windows: [wWeChat, wPaseo],
                focusedWindowID: widWeChat,
                driver: driver
            )
            defer { try? FileManager.default.removeItem(at: setup.rootDir) }
            setup.manager.postSwitchVerificationDelay = Duration.milliseconds(40)
            setup.manager.postStashSweepReopenCooldownOverride = 0
            try await setup.manager.bootstrap()

            let stage1ID = setup.manager.stages[0].id
            let stage2ID = try await setup.manager.createStage(name: "工作", mode: .native, switchToNewStage: false).id
            try await setup.manager.moveWindow(widPaseo, toStageID: stage2ID)

            let onScreenLock = OSAllocatedUnfairLock(initialState: true)
            let reopenCountLock = OSAllocatedUnfairLock(initialState: 0)
            setup.manager.isWindowOnScreenInWindowServerOverride = { wid in
                wid == widWeChat ? onScreenLock.withLock { $0 } : true
            }
            setup.manager.openApplicationReopenOverride = { wid, pid in
                guard wid == widWeChat, pid == pidWeChat else { return }
                reopenCountLock.withLock { $0 += 1 }
            }

            // Permanently offscreen window must stop at 4 reopen attempts even after extra already-active switch calls.
            _ = try await setup.manager.switchToStage(stage2ID)
            onScreenLock.withLock { $0 = false }
            _ = try await setup.manager.switchToStage(stage1ID)
            _ = await waitUntilCondition(timeoutSeconds: 1.5) {
                reopenCountLock.withLock { $0 } >= 4
            }
            for _ in 0..<3 {
                _ = try await setup.manager.switchToStage(stage1ID)
                await setup.manager.performPostSwitchVerificationSweep()
            }
            #expect(reopenCountLock.withLock { $0 } == 4)

            // Fresh single Cmd+H right after switch-in cancels pending post-stash reopen sweep.
            reopenCountLock.withLock { $0 = 0 }
            setup.manager.postSwitchVerificationDelay = Duration.milliseconds(80)
            _ = try await setup.manager.switchToStage(stage2ID)
            onScreenLock.withLock { $0 = false }
            _ = try await setup.manager.switchToStage(stage1ID)
            #expect(reopenCountLock.withLock { $0 } == 1)
            setup.manager.recordApplicationSelfHidden(
                pid: pidWeChat,
                uptime: ProcessInfo.processInfo.systemUptime + 0.1
            )
            try? await Task.sleep(for: .milliseconds(260))
            #expect(reopenCountLock.withLock { $0 } == 1)
        }
    }

    @Test("BUG3: WeChat tab selected via commitTabStackSelection registers managed target and restores standalone pane width after attached subwindow close")
    @MainActor
    func weChatTabSelectedViaCommitTabStackSelectionRestoresAfterAttachedSubwindowClose() async throws {
        let harness = M8AppTestHarness(displays: makeSingle5KDisplay())
        defer { harness.cleanup() }
        harness.skyLightBridge.configure { state in
            state.capabilities = SkyLightCapabilities(
                frameworkLoaded: true,
                connection: true,
                updateFreeze: true,
                windowSpaces: false,
                windowAlpha: true,
                managedDisplaySpaces: true,
                privateSpaceLifecycle: false,
                menuBarDisplaySwitch: false,
                displayUUIDBridge: true
            )
            state.failSetWindowAlpha = true
        }

        let container = harness.container
        container.tabStackAppVisibilityDriver = FakeTabStackVisibilityDriver()
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false
        container.attachedSubwindowStepDelayNanoseconds = 0
        container.driftConvergenceDebounceNanoseconds = 10_000_000

        let pidWeChat: pid_t = 1388
        let pidNotes: pid_t = 1500
        let widMowen = WindowID(85029)
        let widWeChat = WindowID(711)
        let widNotes = WindowID(100840)
        let widAttached = WindowID(47464)
        let paneFrame = CGRect(x: 307, y: 158, width: 1946, height: 1184)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidNotes, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widMowen, pid: pidWeChat, title: "墨问", role: "AXWindow", subrole: "AXStandardWindow", frame: paneFrame, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: paneFrame, isMain: false, isFocused: false)
        ], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widNotes, pid: pidNotes, title: "备忘录", role: "AXWindow", subrole: "AXStandardWindow", frame: paneFrame, isMain: true, isFocused: false)
        ], for: pidNotes)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        try container.tabbedPresetStore.assignPreset(TabbedLayoutPresetStore.centeredFocusPresetID, to: stageID, persist: false)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Focus", windowIDs: [widMowen, widWeChat, widNotes], activeTabIndex: 0, mruWindowIDs: [widMowen, widWeChat, widNotes])
        ]
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        #expect(container.managedPaneTargetsByWindowID[widWeChat] == nil)

        // Select WeChat tab via commitTabStackSelection WITHOUT calling retileActiveStage.
        let selectWeChatStates: [UUID: BentoPaneRuntimeState] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Focus", windowIDs: [widMowen, widWeChat, widNotes], activeTabIndex: 1, mruWindowIDs: [widWeChat, widMowen, widNotes])
        ]
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: selectWeChatStates, activeWindowID: widWeChat)

        #expect(container.managedPaneTargetsByWindowID[widWeChat] != nil)
        let targetFrame = try #require(container.managedPaneTargetsByWindowID[widWeChat]?.targetPaneFrame)
        #expect(container.hasProvenConvergedPaneSize(for: widWeChat, matching: targetFrame.size))

        let sim = WeChatQSplitterSimulator(
            parentWindowID: widWeChat,
            attachedWindowID: widAttached,
            pid: pidWeChat,
            initialParentFrame: targetFrame,
            initialLeadingWidth: targetFrame.width
        )
        container.windowServerSubwindowsProvider = { sim.currentSnapshot().entries }
        harness.axClient.setFrameOverride { req, pid, wid in
            guard pid == pidWeChat, wid == widWeChat else { return req }
            return sim.applyParentFrame(req)
        }
        harness.axClient.setSplitterAdjustHandler { _, _, _ in false }

        // Open a balanced in-place attached subwindow, then close it so WeChat shrinks main window to 980pt.
        sim.openAttachedSubwindow(expandedParentFrame: targetFrame, leadingWidth: 1090)
        await container.performManagedWindowDriftConvergence()

        let shrunkFrame = CGRect(x: targetFrame.minX, y: targetFrame.minY, width: 980, height: targetFrame.height)
        sim.closeAttachedSubwindow(standaloneParentFrame: shrunkFrame)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: widMowen, pid: pidWeChat, title: "墨问", role: "AXWindow", subrole: "AXStandardWindow", frame: paneFrame, isMain: false, isFocused: false),
            AXWindowSnapshot(windowID: widWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: shrunkFrame, isMain: true, isFocused: true)
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()
        await container.checkActiveManagedWindowsForAttachedSubwindowHealth()

        let restored = await waitUntilCondition(timeoutSeconds: 1.5) {
            let f = sim.currentSnapshot().parentFrame
            return abs(f.width - targetFrame.width) <= 4 && abs(f.minX - targetFrame.minX) <= 4
        }
        #expect(restored == true)
    }
}
