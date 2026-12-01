@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import os
import Testing

@Suite("Round 10 SnapDeck & Stage Isolation Regressions", .serialized)
@MainActor
struct Round10SnapDeckAndIsolationTests {
    @Test("1. Transient Chrome PWA permission bubble & small AXDialog are excluded from window management")
    func pwaPermissionBubbleAndSmallDialogExcluded() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()
        defer { harness.container.shutdown() }

        let policy = harness.container.stageWindowPolicy

        // A: AXWindowSnapshot level (non-resizable small PWA popup + AXDialog)
        let smallNonResizableBubble = AXWindowSnapshot(
            windowID: WindowID(573),
            pid: 12458,
            title: "polymarket.com 想要",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 2233, y: 91, width: 320, height: 154),
            isMinimized: false,
            isMain: false,
            isFocused: false,
            isFullscreen: false,
            isResizable: false,
            isMovable: true
        )
        #expect(LiveAXClient.isUserManageableAXWindow(smallNonResizableBubble) == false)

        let compactDialog = AXWindowSnapshot(
            windowID: WindowID(574),
            pid: 12458,
            title: "Permission",
            role: "AXWindow",
            subrole: "AXDialog",
            frame: CGRect(x: 400, y: 300, width: 380, height: 220),
            isMinimized: false,
            isMain: false,
            isFocused: false,
            isFullscreen: false,
            isResizable: true,
            isMovable: true
        )
        #expect(LiveAXClient.isUserManageableAXWindow(compactDialog) == false)

        let normalMainWindow = AXWindowSnapshot(
            windowID: WindowID(561),
            pid: 12458,
            title: "Polymarket",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 640, y: 40, width: 1280, height: 1380),
            isMinimized: false,
            isMain: true,
            isFocused: true,
            isFullscreen: false,
            isResizable: true,
            isMovable: true
        )
        #expect(LiveAXClient.isUserManageableAXWindow(normalMainWindow) == true)

        // B: RuleBackedStageWindowPolicy level (Chromium PWA non-main 320x154 bubble vs main 1280x1380 window)
        let pwaBubbleTracked = M7TestFixtures.makeTrackedWindow(
            id: 573,
            pid: 12458,
            bundleIdentifier: "com.google.Chrome.app.mmalionclfilbbblncockcpagjklblpk",
            appName: "Polymarket",
            title: "polymarket.com 想要",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 2233, y: 91, width: 320, height: 154),
            isFocused: false
        )
        #expect(policy.shouldManageWindow(pwaBubbleTracked) == false)

        let pwaMainTracked = M7TestFixtures.makeTrackedWindow(
            id: 561,
            pid: 12458,
            bundleIdentifier: "com.google.Chrome.app.mmalionclfilbbblncockcpagjklblpk",
            appName: "Polymarket",
            title: "Polymarket",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 640, y: 40, width: 1280, height: 1380),
            isFocused: true
        )
        #expect(policy.shouldManageWindow(pwaMainTracked) == true)
    }

    @Test("2. Unfocused secondary window of inactive-stage PID routes back to its inactive Stage while focused new window joins active Stage")
    func unfocusedSecondaryWindowOfInactivePIDRoutesBackToInactiveStage() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wechatPID: pid_t = 98101
        let wechatWID = WindowID(98685)
        let pwaPID: pid_t = 98102
        let pwaMainWID = WindowID(98561)
        let pwaSecondaryWID = WindowID(98575)
        let newActiveAppPID: pid_t = 98103
        let newActiveWID = WindowID(98999)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: wechatPID, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pwaPID, bundleIdentifier: "com.google.Chrome.app.mmalionclfilbbblncockcpagjklblpk", localizedName: "Polymarket", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wechatWID,
                pid: wechatPID,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 120, y: 80, width: 1200, height: 900),
                isMain: true,
                isFocused: true
            )
        ], for: wechatPID)

        await harness.container.start()
        defer { harness.container.shutdown() }
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.stages.first)
        #expect(stage1.windows.contains(wechatWID))

        // Create Stage 3 ("投资") and place Polymarket main window inside it, then switch back to Stage 1 ("个人").
        await harness.container.settingsViewModel.createStage(name: "投资", mode: .native)
        let stage3 = try #require(harness.container.stageManager.stages.last)
        #expect(harness.container.stageManager.activeStageID == stage3.id)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: wechatPID, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pwaPID, bundleIdentifier: "com.google.Chrome.app.mmalionclfilbbblncockcpagjklblpk", localizedName: "Polymarket", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: pwaMainWID,
                pid: pwaPID,
                title: "Polymarket",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 320, y: 40, width: 1280, height: 960),
                isMain: true,
                isFocused: true
            )
        ], for: pwaPID)
        await harness.container.windowTracker.refreshAll()
        for _ in 0..<40 where harness.container.stageManager.stage(for: stage3.id)?.windows.contains(pwaMainWID) != true {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(harness.container.stageManager.stage(for: stage3.id)?.windows.contains(pwaMainWID) == true)

        _ = try await harness.container.stageManager.switchToStage(stage1.id, scope: .global, reason: .userAction)
        harness.container.stageManager.inactiveLeakGuardGraceSeconds = 0
        #expect(harness.container.stageManager.activeStageID == stage1.id)

        // While Stage 1 is active, Polymarket spawns an unfocused secondary window (e.g. auxiliary helper window).
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: wechatPID, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pwaPID, bundleIdentifier: "com.google.Chrome.app.mmalionclfilbbblncockcpagjklblpk", localizedName: "Polymarket", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: newActiveAppPID, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: pwaMainWID,
                pid: pwaPID,
                title: "Polymarket",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 320, y: 40, width: 1280, height: 960),
                isMain: true,
                isFocused: false
            ),
            AXWindowSnapshot(
                windowID: pwaSecondaryWID,
                pid: pwaPID,
                title: "Wallet Popup",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 360, y: 120, width: 520, height: 420),
                isMain: false,
                isFocused: false
            )
        ], for: pwaPID)
        await harness.container.windowTracker.refreshAll()
        for _ in 0..<40 where (
            harness.container.stageManager.stage(for: stage3.id)?.windows.contains(pwaSecondaryWID) != true
            || !harness.container.stashJournal.cachedStashedWindowIDs().contains(pwaSecondaryWID)
        ) {
            try await Task.sleep(for: .milliseconds(15))
        }

        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(pwaSecondaryWID) == false)
        #expect(harness.container.stageManager.stage(for: stage3.id)?.windows.contains(pwaSecondaryWID) == true)
        #expect(harness.container.stashJournal.cachedStashedWindowIDs().contains(pwaSecondaryWID) == true)

        // Meanwhile a genuinely focused new window still opens in the active Stage (Stage 1).
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: newActiveWID,
                pid: newActiveAppPID,
                title: "Notes",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 200, y: 100, width: 900, height: 700),
                isMain: true,
                isFocused: true
            )
        ], for: newActiveAppPID)
        await harness.container.windowTracker.refreshAll()
        for _ in 0..<40 where harness.container.stageManager.stage(for: stage1.id)?.windows.contains(newActiveWID) != true {
            try await Task.sleep(for: .milliseconds(15))
        }

        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(newActiveWID) == true)
        #expect(harness.container.stageManager.stage(for: stage3.id)?.windows.contains(newActiveWID) == false)
    }

    @Test("3. liveWindowIDs prunes offscreen compact ghost bubbles absent from live AX while preserving full-sized stashed windows")
    func liveWindowIDsPrunesCompactGhostBubblePreservingStashedMain() {
        let pwaPID: pid_t = 12458
        let ghostBubbleID = WindowID(573)
        let stashedMainID = WindowID(561)

        let windowInfoList: [[String: Any]] = [
            [
                kCGWindowNumber as String: NSNumber(value: ghostBubbleID.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowIsOnscreen as String: NSNumber(value: false),
                kCGWindowOwnerPID as String: NSNumber(value: pwaPID),
                kCGWindowBounds as String: CGRect(x: 2233, y: 91, width: 320, height: 154).dictionaryRepresentation as NSDictionary
            ],
            [
                kCGWindowNumber as String: NSNumber(value: stashedMainID.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowIsOnscreen as String: NSNumber(value: false),
                kCGWindowOwnerPID as String: NSNumber(value: pwaPID),
                kCGWindowBounds as String: CGRect(x: 640, y: 40, width: 1280, height: 1380).dictionaryRepresentation as NSDictionary
            ]
        ]

        let liveIDs = AppContainer.liveWindowIDs(
            from: windowInfoList,
            stashedWindowIDs: [ghostBubbleID, stashedMainID],
            liveAXWindowIDsByPID: [pwaPID: [WindowID(560)]]
        )

        #expect(!liveIDs.contains(ghostBubbleID))
        #expect(liveIDs.contains(stashedMainID))
    }

    @Test("4. TrackedWindowHitTester prefers frontmost WindowServer window over underlying focused window")
    func hitTesterPrefersFrontmostWindowOverUnderlyingFocused() {
        let widBackFocused = WindowID(685)
        let widFront = WindowID(561)

        let hitTester = TrackedWindowHitTester(
            liveFrontToBackWindowIDsProvider: { [widFront, widBackFocused] }
        )

        let backFocused = M7TestFixtures.makeTrackedWindow(
            id: widBackFocused.rawValue,
            pid: 6801,
            bundleIdentifier: "com.tencent.xinWeChat",
            appName: "微信",
            title: "微信",
            frame: CGRect(x: 0, y: 0, width: 1200, height: 900),
            isFocused: true
        )
        let frontUnfocused = M7TestFixtures.makeTrackedWindow(
            id: widFront.rawValue,
            pid: 12458,
            bundleIdentifier: "com.google.Chrome.app.mmalionclfilbbblncockcpagjklblpk",
            appName: "Polymarket",
            title: "Polymarket",
            frame: CGRect(x: 0, y: 0, width: 1200, height: 900),
            isFocused: false
        )

        hitTester.update(
            windows: [backFocused, frontUnfocused],
            activeStageZOrder: [widBackFocused]
        )

        let picked = hitTester.windowCandidate(at: CGPoint(x: 400, y: 400))
        #expect(picked?.windowID == widFront.rawValue)
    }

    @Test("5. Rectangular SnapDeck geometry, downward corridor grace, click-to-pin submenu, and close/outside dismiss")
    func snapDeckGeometryCorridorGracePinningAndDismiss() async throws {
        // A: Geometry sizes & spatial layout
        let twoRing = SnapWheelConfiguration.twoRingPreset
        #expect(SnapDeckLayoutGeometry.deckSize(for: twoRing) == CGSize(width: 560, height: 488))
        var singleRing = SnapWheelConfiguration.defaultPreset
        singleRing.outerSectors = []
        #expect(SnapDeckLayoutGeometry.deckSize(for: singleRing) == CGSize(width: 488, height: 376))

        let twoRingLayout = SnapDeckLayoutGeometry.layout(for: twoRing, activeSubmenuParent: .outer(3))
        #expect(twoRingLayout.innerTileRects.count == 8)
        #expect(twoRingLayout.outerTileRects.count == 8)
        #expect(twoRingLayout.submenuItemRects.count == twoRing.outerSectors[3].subItems.count)

        // B: Live controller interaction
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let wechatWID = WindowID(685)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 6801, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wechatWID,
                pid: 6801,
                title: "微信 — 工作群",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 100, y: 100, width: 1000, height: 800),
                isMain: true,
                isFocused: true
            )
        ], for: 6801)

        await harness.container.start()
        defer { harness.container.shutdown() }
        await harness.container.windowTracker.refreshAll()
        try harness.container.snapWheelConfigStore.update(twoRing, persist: false)

        let deck = harness.container.snapWheelController
        #expect(deck.show(atAppKitPoint: CGPoint(x: 700, y: 500), targetWindowID: wechatWID, triggerMode: .toggle) == true)
        #expect(deck.wheelFrame.size == CGSize(width: 560, height: 488))
        #expect(deck.viewModel.targetWindowInfo?.windowID == wechatWID)
        #expect(deck.viewModel.targetWindowInfo?.appName == "微信")

        // Hover Row 0 "Move to Stage…" (outer[3]) -> opens submenu drawer
        let moveRect = try #require(twoRingLayout.outerTileRects[3])
        let modesRect = try #require(twoRingLayout.outerTileRects[7])
        deck.handleDeckLocalPointerMoved(
            deckLocalPoint: CGPoint(x: moveRect.midX, y: moveRect.midY),
            timestamp: 100.00
        )
        #expect(deck.viewModel.activeDeckSubmenuParent == .outer(3))

        // Immediately move downward through Row 1 "Window Modes…" (outer[7]) toward bottom drawer -> corridor grace preserves .outer(3)
        deck.handleDeckLocalPointerMoved(
            deckLocalPoint: CGPoint(x: modesRect.midX, y: modesRect.midY),
            timestamp: 100.03
        )
        #expect(deck.viewModel.activeDeckSubmenuParent == .outer(3))

        // Click Row 0 "More Actions…" (outer[1], .submenuOnly) in toggle mode -> pins without dismissing
        let moreRect = try #require(twoRingLayout.outerTileRects[1])
        deck.handleDeckLocalPointerMoved(
            deckLocalPoint: CGPoint(x: moreRect.midX, y: moreRect.midY),
            timestamp: 101.00
        )
        let pinOutcome = await deck.commitSelection()
        #expect(pinOutcome == .cancelled)
        #expect(deck.isShowing == true)
        #expect(deck.viewModel.pinnedDeckSubmenuParent == .outer(1))
        #expect(deck.viewModel.activeDeckSubmenuParent == .outer(1))

        // Hovering another card while pinned keeps .outer(1) submenu open
        let settingsRect = try #require(twoRingLayout.outerTileRects[5])
        deck.handleDeckLocalPointerMoved(
            deckLocalPoint: CGPoint(x: settingsRect.midX, y: settingsRect.midY),
            timestamp: 101.50
        )
        #expect(deck.viewModel.activeDeckSubmenuParent == .outer(1))

        // Clicking "More Actions…" again unpins it cleanly
        deck.handleDeckLocalPointerMoved(
            deckLocalPoint: CGPoint(x: moreRect.midX, y: moreRect.midY),
            timestamp: 101.60
        )
        _ = await deck.commitSelection()
        #expect(deck.isShowing == true)
        #expect(deck.viewModel.pinnedDeckSubmenuParent == nil)
        #expect(deck.viewModel.activeDeckSubmenuParent == nil)

        // Clicking top-right close button dismisses SnapDeck
        let closeGlobal = CGPoint(
            x: deck.wheelFrame.minX + twoRingLayout.closeButtonRect.midX,
            y: deck.wheelFrame.maxY - twoRingLayout.closeButtonRect.midY
        )
        #expect(deck.handleLeftMouseDown(globalAppKitPoint: closeGlobal) == true)
        #expect(deck.isShowing == false)

        // Re-open and click outside rectangular frame dismisses SnapDeck
        #expect(deck.show(atAppKitPoint: CGPoint(x: 700, y: 500), targetWindowID: wechatWID, triggerMode: .toggle) == true)
        #expect(deck.handleLeftMouseDown(globalAppKitPoint: CGPoint(x: deck.wheelFrame.minX - 40, y: deck.wheelFrame.midY)) == true)
        #expect(deck.isShowing == false)
    }

    @Test("6. Persisted compact PWA bubble in Stage & WindowStashJournal is pruned on bootstrap while owning PID is hidden, preserving full-sized stashed window")
    func persistedCompactBubblePrunedWhileHiddenPreservingStashedMain() async throws {
        let pwaBundle = "com.google.Chrome.app.mmalionclfilbbblncockcpagjklblpk"

        // A: LiveAXClient.isUserManageableAXWindow with bundleIdentifier rejects resizable 320x154 PWA bubble
        // even when hidden Chromium promotes it to isMain=true (sole window left in kAXWindows).
        let resizableBubbleSnapshot = AXWindowSnapshot(
            windowID: WindowID(98573),
            pid: 98102,
            title: "polymarket.com 想要",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 2233, y: 91, width: 320, height: 154),
            isMinimized: false,
            isMain: false,
            isFocused: false,
            isFullscreen: false,
            isResizable: true,
            isMovable: true
        )
        #expect(LiveAXClient.isUserManageableAXWindow(resizableBubbleSnapshot, bundleIdentifier: pwaBundle) == false)

        let promotedMainBubbleSnapshot = AXWindowSnapshot(
            windowID: WindowID(98573),
            pid: 98102,
            title: nil,
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 2233, y: 91, width: 320, height: 154),
            isMinimized: false,
            isMain: true,
            isFocused: false,
            isFullscreen: false,
            isResizable: true,
            isMovable: true
        )
        #expect(LiveAXClient.isUserManageableAXWindow(promotedMainBubbleSnapshot, bundleIdentifier: pwaBundle) == false)

        let mainSnapshot = AXWindowSnapshot(
            windowID: WindowID(98561),
            pid: 98102,
            title: "Polymarket",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 640, y: 40, width: 1280, height: 1380),
            isMinimized: false,
            isMain: true,
            isFocused: false,
            isFullscreen: false,
            isResizable: true,
            isMovable: true
        )
        #expect(LiveAXClient.isUserManageableAXWindow(mainSnapshot, bundleIdentifier: pwaBundle) == true)

        // B: AppContainer.liveWindowIDs with kCGWindowIsOnscreen omitted (nil, matching .optionAll off-screen windows)
        let ghostBubbleID = WindowID(98573)
        let stashedMainID = WindowID(98561)
        let omittedOnscreenList: [[String: Any]] = [
            [
                kCGWindowNumber as String: NSNumber(value: ghostBubbleID.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowOwnerPID as String: NSNumber(value: Int32(98102)),
                kCGWindowBounds as String: CGRect(x: 2233, y: 91, width: 320, height: 154).dictionaryRepresentation as NSDictionary
            ],
            [
                kCGWindowNumber as String: NSNumber(value: stashedMainID.rawValue),
                kCGWindowLayer as String: NSNumber(value: 0),
                kCGWindowAlpha as String: NSNumber(value: 1.0),
                kCGWindowOwnerPID as String: NSNumber(value: Int32(98102)),
                kCGWindowBounds as String: CGRect(x: 640, y: 40, width: 1280, height: 1380).dictionaryRepresentation as NSDictionary
            ]
        ]
        let liveWithOmittedOnscreen = AppContainer.liveWindowIDs(
            from: omittedOnscreenList,
            stashedWindowIDs: [ghostBubbleID, stashedMainID],
            liveAXWindowIDsByPID: [98102: [WindowID(98560)]]
        )
        #expect(!liveWithOmittedOnscreen.contains(ghostBubbleID))
        #expect(liveWithOmittedOnscreen.contains(stashedMainID))

        // C: Persisted legacy Stage 1 + WindowStashJournal entries for hidden PID 98102 are pruned on bootstrap()
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let stage1ID = StageID()
        let stage3ID = StageID()
        let wechatPID: pid_t = 98101
        let wechatWID = WindowID(98685)
        let pwaPID: pid_t = 98102

        _ = try harness.container.stageStore.createStage(
            id: stage1ID,
            name: "个人",
            mode: .native,
            primaryDisplayKey: nil,
            isPinned: false
        )
        _ = try harness.container.stageStore.createStage(
            id: stage3ID,
            name: "投资",
            mode: .native,
            primaryDisplayKey: nil,
            isPinned: false
        )
        try harness.container.stageStore.setActiveStage(id: stage1ID, previousID: nil)

        let stage1BubbleRec = WindowIdentityRecord(
            windowID: ghostBubbleID,
            pid: pwaPID,
            bundleIdentifier: pwaBundle,
            appName: "Polymarket",
            title: "",
            subrole: nil,
            lastKnownFrame: PersistedRect(x: 2233, y: 91, width: 320, height: 154)
        )
        let stage3MainRec = WindowIdentityRecord(
            windowID: stashedMainID,
            pid: pwaPID,
            bundleIdentifier: pwaBundle,
            appName: "Polymarket",
            title: "Polymarket",
            subrole: nil,
            lastKnownFrame: PersistedRect(x: 640, y: 40, width: 1280, height: 1380)
        )
        let wechatRec = WindowIdentityRecord(
            windowID: wechatWID,
            pid: wechatPID,
            bundleIdentifier: "com.tencent.xinWeChat",
            appName: "微信",
            title: "微信",
            subrole: "AXStandardWindow",
            lastKnownFrame: PersistedRect(x: 100, y: 80, width: 1200, height: 900)
        )

        try harness.container.stageStore.assignWindow(wechatRec, toStageID: stage1ID, zIndex: 0)
        try harness.container.stageStore.assignWindow(stage1BubbleRec, toStageID: stage1ID, zIndex: 1)
        try harness.container.stageStore.assignWindow(stage3MainRec, toStageID: stage3ID, zIndex: 0)

        let savedLayout = RuntimeWorkspaceLayoutRecord(
            activeStageID: stage1ID,
            stageSnapshots: [
                PersistedStageLayoutSnapshot(
                    stageID: stage1ID,
                    windowRecords: [wechatRec, stage1BubbleRec]
                ),
                PersistedStageLayoutSnapshot(
                    stageID: stage3ID,
                    windowRecords: [stage3MainRec]
                )
            ]
        )
        try FileManager.default.createDirectory(at: harness.paths.rootURL, withIntermediateDirectories: true)
        try DurableFile().writeAtomically(savedLayout, to: harness.paths.workspaceLayoutURL)

        try harness.container.stashJournal.recordStashedWindows(
            [
                StashedWindowRecord(
                    windowID: ghostBubbleID,
                    pid: pwaPID,
                    bundleIdentifier: pwaBundle,
                    stageID: stage1ID,
                    stashMethod: .miniaturizeHide,
                    originalFrame: PersistedRect(x: 2233, y: 91, width: 320, height: 154),
                    wasMiniaturized: true
                ),
                StashedWindowRecord(
                    windowID: stashedMainID,
                    pid: pwaPID,
                    bundleIdentifier: pwaBundle,
                    stageID: stage3ID,
                    stashMethod: .miniaturizeHide,
                    originalFrame: PersistedRect(x: 640, y: 40, width: 1280, height: 1380),
                    wasMiniaturized: true
                )
            ],
            stashSpaceID: nil,
            method: .miniaturizeHide
        )

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: wechatPID, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: pwaPID, bundleIdentifier: pwaBundle, localizedName: "Polymarket", isRegularActivationPolicy: true, isHidden: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(
                windowID: wechatWID,
                pid: wechatPID,
                title: "微信",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 100, y: 80, width: 1200, height: 900),
                isMain: true,
                isFocused: true
            )
        ], for: wechatPID)
        harness.axClient.setWindows([promotedMainBubbleSnapshot], for: pwaPID)

        await harness.container.start()
        defer { harness.container.shutdown() }

        #expect(harness.container.windowTracker.window(for: ghostBubbleID) == nil)
        let stage1 = try #require(harness.container.stageManager.stage(for: stage1ID))
        let stage3 = try #require(harness.container.stageManager.stage(for: stage3ID))
        #expect(!stage1.windows.contains(ghostBubbleID))
        #expect(stage1.windows.contains(wechatWID))
        #expect(stage3.windows.contains(stashedMainID))

        let pendingStashIDs = Set((try harness.container.stashJournal.pendingRescueEntries()).map(\.windowID))
        #expect(!pendingStashIDs.contains(ghostBubbleID))
        #expect(pendingStashIDs.contains(stashedMainID))
    }
}
