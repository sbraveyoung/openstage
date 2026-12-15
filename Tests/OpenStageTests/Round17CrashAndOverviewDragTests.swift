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

@Suite("Round 17: EventTap Stack Overflow & Overview Floating Drag-to-TabBar", .serialized)
struct Round17CrashAndOverviewDragTests {
    @Test("R17-1: DragForwardingEventTapManager deferred chrome check maintains constant stack depth across mouse clicks")
    func eventTapDeferredChromeCheckMaintainsConstantStackDepthAcrossThousandsOfClicks() throws {
        let fakeTap = FakeEventTapManager()
        let detector = TitleBarDragDetector(hitTester: FakeWindowHitTester())
        let exposure = FakeDesktopExposureProvider()
        let dragCoordinator = DragInteractionCoordinator(
            detector: detector,
            desktopExposure: exposure,
            screenBoundsProvider: FakeScreenBoundsProvider()
        )
        let chromeTracker = SystemChromeClickTracker()
        let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let safe = CGRect(x: 0, y: 38, width: 1440, height: 862)
        chromeTracker.updateMonitors([
            MonitorSnapshot(
                displayID: 1,
                fingerprint: DisplayFingerprint(
                    displayUUID: "disp-main",
                    hardwareSerial: "SN-1",
                    vendorID: 0x0610,
                    modelID: 0xA000
                ),
                index: 0,
                localizedName: "Main",
                nickname: nil,
                frame: frame,
                visibleFrame: safe,
                safeAreaFrame: safe,
                appKitFrame: frame,
                appKitVisibleFrame: safe,
                appKitSafeAreaFrame: safe,
                spacingRule: DisplaySpacingRule(),
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true,
                mirroredMasterDisplayID: nil
            )
        ])

        let manager = DragForwardingEventTapManager(
            wrapped: fakeTap,
            dragCoordinator: dragCoordinator,
            systemChromeClickTracker: chromeTracker
        )

        final class StackSampleRecorder: @unchecked Sendable {
            private struct State {
                var callCount: Int = 0
                var firstStackAddress: UInt = 0
                var lastStackAddress: UInt = 0
            }

            private let lock = OSAllocatedUnfairLock(initialState: State())

            @inline(never)
            func recordSample() {
                var stackProbe: UInt64 = 0xCAFE_BABE
                let address = withUnsafePointer(to: &stackProbe) { UInt(bitPattern: $0) }
                lock.withLock { state in
                    state.callCount += 1
                    if state.callCount == 1 {
                        state.firstStackAddress = address
                    }
                    state.lastStackAddress = address
                }
            }

            func snapshot() -> (callCount: Int, first: UInt, last: UInt) {
                lock.withLock { ($0.callCount, $0.firstStackAddress, $0.lastStackAddress) }
            }
        }

        let recorder = StackSampleRecorder()
        manager.setDeferredSystemChromeCheck { _, _, _ in
            recorder.recordSample()
        }
        try manager.start(eventMask: EventTapThread.defaultEventMask) { _ in .passThrough }
        defer { manager.stop() }

        let semaphore = DispatchSemaphore(value: 0)
        let iterationCount = 8_000
        let worker = Thread {
            for index in 0..<iterationCount {
                let kind: EventTapEventKind = (index % 2 == 0) ? .leftMouseDown : .leftMouseUp
                let snapshot = EventTapEventSnapshot(
                    kind: kind,
                    mouseLocation: CGPoint(x: 500, y: 500),
                    timestamp: TimeInterval(index) * 0.01
                )
                _ = fakeTap.emit(snapshot)
            }
            semaphore.signal()
        }
        worker.stackSize = 512 * 1024
        worker.start()
        #expect(semaphore.wait(timeout: .now() + .seconds(10)) == .success)

        let result = recorder.snapshot()
        #expect(result.callCount == iterationCount)
        #expect(result.first != 0)
        let delta = Int64(bitPattern: UInt64(result.first)) - Int64(bitPattern: UInt64(result.last))
        #expect(
            result.first == result.last,
            "Expected constant stack address across deferred chrome check calls, got first=\(result.first) last=\(result.last) (delta=\(delta) bytes)"
        )
    }

    @Test("R17-2: Overview drop-target geometry resolves horizontal, vertical, empty-pane, pane-body, and out-of-bounds drops")
    func overviewGeometryResolvesFloatingDropTargetAcrossHorizontalVerticalAndEmptyPanes() {
        let pHoriz = UUID()
        let pVert = UUID()
        let pEmpty = UUID()
        let w1 = WindowID(97101)
        let w2 = WindowID(97102)
        let w3 = WindowID(97103)
        let w4 = WindowID(97104)

        let horizPane = TabStackOverviewPaneItem(
            paneID: pHoriz,
            title: "Left",
            normalizedRect: CGRect(x: 0, y: 0, width: 0.4, height: 1),
            cgFrame: CGRect(x: 0, y: 0, width: 500, height: 700),
            appKitFrame: CGRect(x: 0, y: 200, width: 500, height: 700),
            activeWindowID: w1,
            tabs: [
                TabStackOverviewTabItem(windowID: w1, paneID: pHoriz, appName: "A", title: "A", bundleIdentifier: "com.ex.a", pid: 1, isActiveInPane: true, isFocused: true, isHidden: false),
                TabStackOverviewTabItem(windowID: w2, paneID: pHoriz, appName: "B", title: "B", bundleIdentifier: "com.ex.b", pid: 2, isActiveInPane: false, isFocused: false, isHidden: true)
            ],
            tabBarPlacement: .top
        )
        let vertPane = TabStackOverviewPaneItem(
            paneID: pVert,
            title: "Center",
            normalizedRect: CGRect(x: 0.4, y: 0, width: 0.3, height: 1),
            cgFrame: CGRect(x: 500, y: 0, width: 400, height: 700),
            appKitFrame: CGRect(x: 500, y: 200, width: 400, height: 700),
            activeWindowID: w3,
            tabs: [
                TabStackOverviewTabItem(windowID: w3, paneID: pVert, appName: "C", title: "C", bundleIdentifier: "com.ex.c", pid: 3, isActiveInPane: true, isFocused: false, isHidden: false),
                TabStackOverviewTabItem(windowID: w4, paneID: pVert, appName: "D", title: "D", bundleIdentifier: "com.ex.d", pid: 4, isActiveInPane: false, isFocused: false, isHidden: true)
            ],
            tabBarPlacement: .left
        )
        let emptyPane = TabStackOverviewPaneItem(
            paneID: pEmpty,
            title: "Right",
            normalizedRect: CGRect(x: 0.7, y: 0, width: 0.3, height: 1),
            cgFrame: CGRect(x: 900, y: 0, width: 400, height: 700),
            appKitFrame: CGRect(x: 900, y: 200, width: 400, height: 700),
            activeWindowID: nil,
            tabs: [],
            tabBarPlacement: .top
        )

        let panes = [horizPane, vertPane, emptyPane]
        // AppKit NSWindow coordinates (bottom-left origin: y grows upward)
        let paneCardRects: [UUID: CGRect] = [
            pHoriz: CGRect(x: 28, y: 220, width: 460, height: 580),
            pVert: CGRect(x: 504, y: 220, width: 380, height: 580),
            pEmpty: CGRect(x: 900, y: 220, width: 380, height: 580)
        ]
        let tabBarRects: [UUID: CGRect] = [
            pHoriz: CGRect(x: 40, y: 720, width: 436, height: 34),
            pVert: CGRect(x: 516, y: 240, width: 120, height: 500),
            pEmpty: CGRect(x: 912, y: 720, width: 356, height: 34)
        ]
        let chipRects: [TabStackOverviewPaneTabKey: CGRect] = [
            TabStackOverviewPaneTabKey(paneID: pHoriz, windowID: w1): CGRect(x: 44, y: 722, width: 100, height: 30),  // midX = 94
            TabStackOverviewPaneTabKey(paneID: pHoriz, windowID: w2): CGRect(x: 152, y: 722, width: 100, height: 30), // midX = 202
            // Vertical chips ordered top-to-bottom => descending midY in AppKit window coords
            TabStackOverviewPaneTabKey(paneID: pVert, windowID: w3): CGRect(x: 518, y: 700, width: 116, height: 30),  // midY = 715
            TabStackOverviewPaneTabKey(paneID: pVert, windowID: w4): CGRect(x: 518, y: 660, width: 116, height: 30)   // midY = 675
        ]

        // Horizontal tab bar: before first, between first & second, after last
        #expect(
            TabStackOverviewGeometry.resolveFloatingDropTarget(
                atWindowPoint: CGPoint(x: 60, y: 736),
                panes: panes,
                paneCardRectsInWindow: paneCardRects,
                tabBarRectsInWindow: tabBarRects,
                tabChipRectsInWindow: chipRects
            ) == TabStackOverviewDropTarget(paneID: pHoriz, insertionIndex: 0, isDirectTabBarHit: true)
        )
        #expect(
            TabStackOverviewGeometry.resolveFloatingDropTarget(
                atWindowPoint: CGPoint(x: 150, y: 736),
                panes: panes,
                paneCardRectsInWindow: paneCardRects,
                tabBarRectsInWindow: tabBarRects,
                tabChipRectsInWindow: chipRects
            ) == TabStackOverviewDropTarget(paneID: pHoriz, insertionIndex: 1, isDirectTabBarHit: true)
        )
        #expect(
            TabStackOverviewGeometry.resolveFloatingDropTarget(
                atWindowPoint: CGPoint(x: 340, y: 736),
                panes: panes,
                paneCardRectsInWindow: paneCardRects,
                tabBarRectsInWindow: tabBarRects,
                tabChipRectsInWindow: chipRects
            ) == TabStackOverviewDropTarget(paneID: pHoriz, insertionIndex: 2, isDirectTabBarHit: true)
        )

        // Vertical tab bar: above top chip (higher y), between chips, below bottom chip (lower y)
        #expect(
            TabStackOverviewGeometry.resolveFloatingDropTarget(
                atWindowPoint: CGPoint(x: 560, y: 730),
                panes: panes,
                paneCardRectsInWindow: paneCardRects,
                tabBarRectsInWindow: tabBarRects,
                tabChipRectsInWindow: chipRects
            ) == TabStackOverviewDropTarget(paneID: pVert, insertionIndex: 0, isDirectTabBarHit: true)
        )
        #expect(
            TabStackOverviewGeometry.resolveFloatingDropTarget(
                atWindowPoint: CGPoint(x: 560, y: 695),
                panes: panes,
                paneCardRectsInWindow: paneCardRects,
                tabBarRectsInWindow: tabBarRects,
                tabChipRectsInWindow: chipRects
            ) == TabStackOverviewDropTarget(paneID: pVert, insertionIndex: 1, isDirectTabBarHit: true)
        )
        #expect(
            TabStackOverviewGeometry.resolveFloatingDropTarget(
                atWindowPoint: CGPoint(x: 560, y: 500),
                panes: panes,
                paneCardRectsInWindow: paneCardRects,
                tabBarRectsInWindow: tabBarRects,
                tabChipRectsInWindow: chipRects
            ) == TabStackOverviewDropTarget(paneID: pVert, insertionIndex: 2, isDirectTabBarHit: true)
        )

        // Empty pane tab strip accepts drop at index 0
        #expect(
            TabStackOverviewGeometry.resolveFloatingDropTarget(
                atWindowPoint: CGPoint(x: 1000, y: 736),
                panes: panes,
                paneCardRectsInWindow: paneCardRects,
                tabBarRectsInWindow: tabBarRects,
                tabChipRectsInWindow: chipRects
            ) == TabStackOverviewDropTarget(paneID: pEmpty, insertionIndex: 0, isDirectTabBarHit: true)
        )

        // Pane card body (below horizontal tab bar) falls back to appending to that pane's tab bar
        #expect(
            TabStackOverviewGeometry.resolveFloatingDropTarget(
                atWindowPoint: CGPoint(x: 200, y: 400),
                panes: panes,
                paneCardRectsInWindow: paneCardRects,
                tabBarRectsInWindow: tabBarRects,
                tabChipRectsInWindow: chipRects
            ) == TabStackOverviewDropTarget(paneID: pHoriz, insertionIndex: 2, isDirectTabBarHit: false)
        )

        // Bottom floating tray / outside all panes cancels drop
        #expect(
            TabStackOverviewGeometry.resolveFloatingDropTarget(
                atWindowPoint: CGPoint(x: 240, y: 90),
                panes: panes,
                paneCardRectsInWindow: paneCardRects,
                tabBarRectsInWindow: tabBarRects,
                tabChipRectsInWindow: chipRects
            ) == nil
        )
    }

    @Test("R17-3: OverviewFirstMouseClickNSView streams first-mouse drag lifecycle without firing click")
    @MainActor
    func overviewFirstMouseViewStreamsDragLifecycleWithoutFiringClick() throws {
        let panel = LiquidGlassPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.borderless, .nonactivatingPanel],
            cornerRadius: 0,
            glassStyle: .hud,
            forceVisualEffectFallback: true
        )
        defer { panel.detachContentAndClose() }

        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 400, height: 150))
        let docView = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 150))
        let dragView = OverviewFirstMouseClickNSView(frame: NSRect(x: 20, y: 15, width: 180, height: 110))
        var clickCount = 0
        var beganPoints: [NSPoint] = []
        var movedPoints: [NSPoint] = []
        var endedPoints: [NSPoint] = []
        dragView.onClick = { clickCount += 1 }
        dragView.onDragBegan = { beganPoints.append($0) }
        dragView.onDragMoved = { movedPoints.append($0) }
        dragView.onDragEnded = { endedPoints.append($0) }
        docView.addSubview(dragView)
        scrollView.documentView = docView
        panel.setGlassContent(scrollView)
        panel.layoutIfNeeded()

        func makeMouseEvent(_ type: NSEvent.EventType, windowPoint: NSPoint, number: Int) throws -> NSEvent {
            try #require(NSEvent.mouseEvent(
                with: type,
                location: windowPoint,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber,
                context: nil,
                eventNumber: number,
                clickCount: 1,
                pressure: type == .leftMouseUp ? 0.0 : 1.0
            ))
        }

        let startInWindow = dragView.convert(NSPoint(x: 90, y: 55), to: nil)
        let smallMove = dragView.convert(NSPoint(x: 93, y: 57), to: nil)
        dragView.mouseDown(with: try makeMouseEvent(.leftMouseDown, windowPoint: startInWindow, number: 1))
        dragView.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, windowPoint: smallMove, number: 2))
        dragView.mouseUp(with: try makeMouseEvent(.leftMouseUp, windowPoint: smallMove, number: 3))
        #expect(clickCount == 1)
        #expect(beganPoints.isEmpty)
        #expect(movedPoints.isEmpty)
        #expect(endedPoints.isEmpty)

        let dragStep1 = NSPoint(x: startInWindow.x, y: startInWindow.y + 18)
        let dragStep2 = NSPoint(x: startInWindow.x + 25, y: startInWindow.y + 160)
        dragView.mouseDown(with: try makeMouseEvent(.leftMouseDown, windowPoint: startInWindow, number: 4))
        dragView.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, windowPoint: dragStep1, number: 5))
        dragView.mouseDragged(with: try makeMouseEvent(.leftMouseDragged, windowPoint: dragStep2, number: 6))
        dragView.mouseUp(with: try makeMouseEvent(.leftMouseUp, windowPoint: dragStep2, number: 7))

        #expect(clickCount == 1)
        #expect(beganPoints.count == 1)
        #expect(beganPoints.first == dragStep1)
        #expect(movedPoints == [dragStep2])
        #expect(endedPoints == [dragStep2])
    }

    @Test("R17-4: Docking floating windows from Mission Control overview updates tab bar live and survives exposure exit retile")
    @MainActor
    func dockingFloatingWindowsFromMissionControlOverviewUpdatesTabBarLiveAndSurvivesExposureRecovery() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidTab: pid_t = 9910
        let pidFloat: pid_t = 9911
        let pidDialog: pid_t = 9912
        let pidExcluded: pid_t = 9913

        let wTab = WindowID(99101)
        let wFloat = WindowID(99111)
        let wDialog = WindowID(99121)
        let wExcluded = WindowID(99131)

        try container.stageExcludedApps.add(bundleIdentifier: "com.example.r17excluded")

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidTab, bundleIdentifier: "com.example.r17tab", localizedName: "Editor", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidFloat, bundleIdentifier: "com.example.r17float", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidDialog, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidExcluded, bundleIdentifier: "com.example.r17excluded", localizedName: "PopupTool", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wTab, pid: pidTab, title: "Main.swift", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: true)
        ], for: pidTab)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFloat, pid: pidFloat, title: "Scratchpad", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 200, y: 180, width: 480, height: 360), isMain: true, isFocused: false)
        ], for: pidFloat)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wDialog, pid: pidDialog, title: "知识星球", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 700, y: 120, width: 414, height: 736), isMain: false, isFocused: false, isResizable: false)
        ], for: pidDialog)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wExcluded, pid: pidExcluded, title: "Translator", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 340, y: 220, width: 420, height: 300), isMain: true, isFocused: false)
        ], for: pidExcluded)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)

        // Scenario A: All-floating TabStack stage (0 pane tabs initially) still shows panes and allows docking first floating tab
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [], activeTabIndex: 0)
        ]
        container.presentTabStackOverview(openedByMissionControl: true)
        let allFloatingSnap = try #require(container.tabStackOverviewController.viewModel.selectedSnapshot)
        #expect(!allFloatingSnap.panes.isEmpty)
        #expect(allFloatingSnap.floatingWindows.contains(where: { $0.windowID == wFloat }))

        await container.dockFloatingWindowFromTabStackOverview(
            windowID: wFloat,
            targetPaneID: paneID,
            insertionIndex: 0,
            stageID: stageID,
            displayKey: mon.stableKey,
            wasMissionControlActive: true
        )
        #expect(container.tabStackOverviewController.isShowing == true)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wFloat])
        #expect(container.tabStackOverviewController.viewModel.selectedSnapshot?.panes.first?.tabs.map(\.windowID) == [wFloat])
        #expect(container.tabStackOverviewController.viewModel.selectedSnapshot?.floatingWindows.contains(where: { $0.windowID == wFloat }) == false)

        // Scenario B: Reset pane to [wTab], keep wFloat/wDialog/wExcluded floating, then dock all three at explicit indices
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [wTab], activeTabIndex: 0, mruWindowIDs: [wTab])
        ]
        container.windowBehaviorRules.setWindowBehaviorOverride(.keepFloating, for: wFloat)
        container.presentTabStackOverview(openedByMissionControl: true)

        await container.dockFloatingWindowFromTabStackOverview(
            windowID: wFloat,
            targetPaneID: paneID,
            insertionIndex: 0,
            stageID: stageID,
            displayKey: mon.stableKey,
            wasMissionControlActive: true
        )
        await container.dockFloatingWindowFromTabStackOverview(
            windowID: wDialog,
            targetPaneID: paneID,
            insertionIndex: 1,
            stageID: stageID,
            displayKey: mon.stableKey,
            wasMissionControlActive: true
        )
        await container.dockFloatingWindowFromTabStackOverview(
            windowID: wExcluded,
            targetPaneID: paneID,
            insertionIndex: 3,
            stageID: stageID,
            displayKey: mon.stableKey,
            wasMissionControlActive: true
        )

        #expect(container.tabStackOverviewController.isShowing == true)
        let liveSnap = try #require(container.tabStackOverviewController.viewModel.selectedSnapshot)
        #expect(liveSnap.panes.first?.tabs.map(\.windowID) == [wFloat, wDialog, wTab, wExcluded])
        #expect(liveSnap.panes.first?.activeWindowID == wExcluded)
        #expect(liveSnap.floatingWindows.isEmpty)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wFloat, wDialog, wTab, wExcluded])

        // Simulate Mission Control exit recovery while AX focus still points to old wTab
        container.tabStackOverviewController.dismiss()
        let shouldActivate = container.consumePendingOverviewDockedTabFocus()
        #expect(shouldActivate == true)
        #expect(container.consumePendingOverviewDockedTabFocus() == false)

        harness.axClient.resetOperationLog()
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, activateFocusedTab: shouldActivate)

        // None of the docked windows (including non-resizable AXDialog and stageExcluded app) may be evicted back to floating
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wFloat, wDialog, wTab, wExcluded])
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wExcluded)
        #expect(harness.axClient.operationLog.contains("focus:\(wExcluded.rawValue)"))
        // Displaced sibling tab wTab must be hidden/minimized (via SkyLight or SIP-fallback app-hide/minimize)
        #expect(
            container.tabStackHiddenWindowIDs.contains(wTab)
                || driver.hiddenPIDs.contains(pidTab)
                || (try? harness.axClient.readWindowSnapshot(pid: pidTab, windowID: wTab))?.isMinimized == true
        )
    }

    @Test("R17-5: Real LiquidGlassPanel supports sequential multi-drag of 3+ floating windows in one Mission Control session")
    @MainActor
    func realPanelSupportsSequentialMultiDragInOneOverviewSession() async throws {
        let controller = TabStackOverviewController(
            thumbnailProvider: nil,
            permissionCheck: { false },
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        let stageID = StageID()
        let leftPaneID = UUID()
        let rightPaneID = UUID()
        let wBase = WindowID(88101)
        let wFloat1 = WindowID(88201)
        let wFloat2 = WindowID(88202)
        let wFloat3 = WindowID(88203)
        let wFloat4 = WindowID(88204)

        func makeItem(_ wid: WindowID, paneID: UUID, title: String, isFloating: Bool) -> TabStackOverviewTabItem {
            TabStackOverviewTabItem(
                windowID: wid,
                paneID: paneID,
                appName: "App\(wid.rawValue)",
                title: title,
                bundleIdentifier: "com.example.app\(wid.rawValue)",
                pid: pid_t(wid.rawValue % 10000),
                isActiveInPane: !isFloating && wid == wBase,
                isFocused: false,
                isHidden: false,
                isFloating: isFloating
            )
        }

        var leftTabs = [makeItem(wBase, paneID: leftPaneID, title: "Editor", isFloating: false)]
        var rightTabs: [TabStackOverviewTabItem] = []
        var floating = [
            makeItem(wFloat1, paneID: TabStackOverviewDefaults.floatingPaneID, title: "Float 1", isFloating: true),
            makeItem(wFloat2, paneID: TabStackOverviewDefaults.floatingPaneID, title: "Float 2", isFloating: true),
            makeItem(wFloat3, paneID: TabStackOverviewDefaults.floatingPaneID, title: "Float 3", isFloating: true),
            makeItem(wFloat4, paneID: TabStackOverviewDefaults.floatingPaneID, title: "Float 4", isFloating: true)
        ]

        func buildSnapshot() -> TabStackOverviewDisplaySnapshot {
            TabStackOverviewDisplaySnapshot(
                displayKey: "disp-main",
                displayID: 1,
                displayName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1200, height: 800),
                cgFrame: CGRect(x: 0, y: 0, width: 1200, height: 800),
                stageID: stageID,
                stageName: "工作",
                presetName: "Dual",
                isTabbedMode: true,
                panes: [
                    TabStackOverviewPaneItem(
                        paneID: leftPaneID,
                        title: "Left",
                        normalizedRect: CGRect(x: 0, y: 0, width: 0.5, height: 1),
                        cgFrame: CGRect(x: 0, y: 0, width: 600, height: 800),
                        appKitFrame: CGRect(x: 0, y: 0, width: 600, height: 800),
                        activeWindowID: leftTabs.last?.windowID,
                        tabs: leftTabs,
                        tabBarPlacement: .top
                    ),
                    TabStackOverviewPaneItem(
                        paneID: rightPaneID,
                        title: "Right",
                        normalizedRect: CGRect(x: 0.5, y: 0, width: 0.5, height: 1),
                        cgFrame: CGRect(x: 600, y: 0, width: 600, height: 800),
                        appKitFrame: CGRect(x: 600, y: 0, width: 600, height: 800),
                        activeWindowID: rightTabs.last?.windowID,
                        tabs: rightTabs,
                        tabBarPlacement: .top
                    )
                ],
                floatingWindows: floating
            )
        }

        var dockedOrder: [(WindowID, UUID)] = []
        controller.onDockFloatingWindow = { [weak controller] wid, paneID, insertionIndex, _, _, _ in
            guard let idx = floating.firstIndex(where: { $0.windowID == wid }) else { return }
            let moved = floating.remove(at: idx)
            let dockedTab = makeItem(moved.windowID, paneID: paneID, title: moved.title, isFloating: false)
            if paneID == leftPaneID {
                let targetIdx = min(max(0, insertionIndex ?? leftTabs.count), leftTabs.count)
                leftTabs.insert(dockedTab, at: targetIdx)
            } else {
                let targetIdx = min(max(0, insertionIndex ?? rightTabs.count), rightTabs.count)
                rightTabs.insert(dockedTab, at: targetIdx)
            }
            dockedOrder.append((wid, paneID))
            controller?.refreshSnapshots([buildSnapshot()], focusWindowID: wid)
        }

        controller.show(snapshots: [buildSnapshot()], preferThumbnails: false, openedByMissionControl: true)
        controller.activePanel?.layoutIfNeeded()
        controller.activePanel?.contentView?.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(30))
        controller.activePanel?.contentView?.layoutSubtreeIfNeeded()

        let leftTabBarRect = try #require(controller.viewModel.tabBarRectsInWindow[leftPaneID])
        let rightTabBarRect = try #require(controller.viewModel.tabBarRectsInWindow[rightPaneID])
        let leftDropPoint = CGPoint(x: leftTabBarRect.midX, y: leftTabBarRect.midY)
        let rightDropPoint = CGPoint(x: rightTabBarRect.midX, y: rightTabBarRect.midY)

        // Drag #1 -> left pane
        controller.beginFloatingDrag(item: floating[0], atWindowPoint: CGPoint(x: 150, y: 80))
        controller.updateFloatingDrag(toWindowPoint: leftDropPoint)
        #expect(controller.viewModel.activeFloatingDrag?.dropTarget?.paneID == leftPaneID)
        controller.endFloatingDrag(atWindowPoint: leftDropPoint)
        controller.activePanel?.contentView?.layoutSubtreeIfNeeded()

        // Drag #2 -> left pane (must STILL have live pane/tabBar rects after refreshSnapshots!)
        controller.beginFloatingDrag(item: floating[0], atWindowPoint: CGPoint(x: 150, y: 80))
        controller.updateFloatingDrag(toWindowPoint: leftDropPoint)
        #expect(controller.viewModel.activeFloatingDrag?.dropTarget?.paneID == leftPaneID)
        controller.endFloatingDrag(atWindowPoint: leftDropPoint)
        controller.activePanel?.contentView?.layoutSubtreeIfNeeded()

        // Drag #3 -> right pane (empty pane)
        controller.beginFloatingDrag(item: floating[0], atWindowPoint: CGPoint(x: 150, y: 80))
        controller.updateFloatingDrag(toWindowPoint: rightDropPoint)
        #expect(controller.viewModel.activeFloatingDrag?.dropTarget?.paneID == rightPaneID)
        controller.endFloatingDrag(atWindowPoint: rightDropPoint)

        #expect(controller.isShowing == true)
        #expect(dockedOrder.map(\.0) == [wFloat1, wFloat2, wFloat3])
        #expect(dockedOrder.map(\.1) == [leftPaneID, leftPaneID, rightPaneID])
        #expect(floating.map(\.windowID) == [wFloat4])
    }

    @Test("R17-6: Multi-select floating cards and batch drag dock all selected windows together while Esc clears selection first")
    @MainActor
    func multiSelectFloatingCardsAndBatchDragDockTogether() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidTab: pid_t = 9920
        let pidF1: pid_t = 9921
        let pidF2: pid_t = 9922
        let pidF3: pid_t = 9923
        let pidF4: pid_t = 9924

        let wTab = WindowID(99201)
        let wF1 = WindowID(99211)
        let wF2 = WindowID(99221)
        let wF3 = WindowID(99231)
        let wF4 = WindowID(99241)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidTab, bundleIdentifier: "com.example.r17b.tab", localizedName: "Editor", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidF1, bundleIdentifier: "com.example.r17b.f1", localizedName: "Mail", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidF2, bundleIdentifier: "com.example.r17b.f2", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidF3, bundleIdentifier: "com.example.r17b.f3", localizedName: "Chat", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidF4, bundleIdentifier: "com.example.r17b.f4", localizedName: "Calc", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wTab, pid: pidTab, title: "Code", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: true)
        ], for: pidTab)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wF1, pid: pidF1, title: "Inbox", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 120, width: 500, height: 360), isMain: true, isFocused: false)
        ], for: pidF1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wF2, pid: pidF2, title: "Memo", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 200, y: 140, width: 500, height: 360), isMain: true, isFocused: false)
        ], for: pidF2)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wF3, pid: pidF3, title: "Slack", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 300, y: 160, width: 500, height: 360), isMain: true, isFocused: false)
        ], for: pidF3)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wF4, pid: pidF4, title: "Calc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 400, y: 180, width: 320, height: 320), isMain: true, isFocused: false)
        ], for: pidF4)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [wTab], activeTabIndex: 0, mruWindowIDs: [wTab])
        ]

        container.presentTabStackOverview(openedByMissionControl: true)
        let controller = container.tabStackOverviewController
        controller.activePanel?.layoutIfNeeded()
        controller.activePanel?.contentView?.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(30))
        controller.activePanel?.contentView?.layoutSubtreeIfNeeded()

        let initialFloating = try #require(controller.viewModel.selectedSnapshot?.floatingWindows)
        #expect(initialFloating.count == 4)

        // Multi-select via toggle + Shift range select, then verify Esc clears selection before dismissing overview
        controller.toggleFloatingSelection(initialFloating[0].windowID)
        controller.toggleFloatingSelection(initialFloating[2].windowID, extendRange: true)
        #expect(controller.viewModel.selectedFloatingWindowIDs == Set(initialFloating[0...2].map(\.windowID)))

        let escSnap = EventTapEventSnapshot(kind: .keyDown, keyCode: 53, modifiers: [])
        #expect(controller.handleEventTapSnapshot(escSnap) == .consume)
        try? await Task.sleep(for: .milliseconds(30))
        #expect(controller.isShowing == true)
        #expect(controller.viewModel.selectedFloatingWindowIDs.isEmpty)

        // Select first 3 floating windows again and drag one of them onto the pane tab bar
        let batchIDs = initialFloating[0...2].map(\.windowID)
        let remainingID = initialFloating[3].windowID
        controller.toggleFloatingSelection(batchIDs[0])
        controller.toggleFloatingSelection(batchIDs[2], extendRange: true)
        #expect(controller.viewModel.selectedFloatingWindowIDs == Set(batchIDs))

        let tabBarRect = try #require(controller.viewModel.tabBarRectsInWindow[paneID])
        let dropPoint = CGPoint(x: tabBarRect.maxX - 10, y: tabBarRect.midY)

        controller.beginFloatingDrag(item: initialFloating[1], atWindowPoint: CGPoint(x: 160, y: 80))
        #expect(controller.viewModel.activeFloatingDrag?.windowIDs == batchIDs)
        controller.updateFloatingDrag(toWindowPoint: dropPoint)
        #expect(controller.viewModel.activeFloatingDrag?.dropTarget?.paneID == paneID)
        controller.endFloatingDrag(atWindowPoint: dropPoint)

        await container.overviewFloatingDockTask?.value

        #expect(controller.isShowing == true)
        #expect(controller.viewModel.selectedFloatingWindowIDs.isEmpty)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wTab] + batchIDs)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == batchIDs.last)
        #expect(controller.viewModel.selectedSnapshot?.floatingWindows.map(\.windowID) == [remainingID])

        // Immediately drag the 4th remaining floating window in the same Mission Control session
        let fourthItem = try #require(controller.viewModel.selectedSnapshot?.floatingWindows.first)
        controller.beginFloatingDrag(item: fourthItem, atWindowPoint: CGPoint(x: 160, y: 80))
        controller.updateFloatingDrag(toWindowPoint: dropPoint)
        #expect(controller.viewModel.activeFloatingDrag?.dropTarget?.paneID == paneID)
        controller.endFloatingDrag(atWindowPoint: dropPoint)

        await container.overviewFloatingDockTask?.value

        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wTab] + batchIDs + [remainingID])
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == remainingID)
        #expect(controller.viewModel.selectedSnapshot?.floatingWindows.isEmpty == true)

        // Exit Mission Control and verify recovery retile focuses the final docked tab
        controller.dismiss()
        let shouldActivate = container.consumePendingOverviewDockedTabFocus()
        #expect(shouldActivate == true)
        harness.axClient.resetOperationLog()
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, activateFocusedTab: shouldActivate)
        #expect(harness.axClient.operationLog.contains("focus:\(remainingID.rawValue)"))
    }

    @Test("R17-7: Preempted TabStack unminimize and hide-declined cross-PID sibling never oscillate or evict tab")
    @MainActor
    func crossPIDHideDeclineAndPreemptedUnminimizeNeverOscillatesOrEvictsTab() async throws {
        let harness = M8AppTestHarness()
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

        let driver = FakeTabStackVisibilityDriver()
        let pidHerdr: pid_t = 9931
        let pidOrca: pid_t = 9932
        let wHerdr = WindowID(99311)
        let wOrca = WindowID(99321)
        driver.configure { _, declineHidePIDs in
            declineHidePIDs.insert(pidOrca)
        }

        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidHerdr, bundleIdentifier: "dev.herdr.app", localizedName: "Herdr", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: pidOrca, bundleIdentifier: "com.stablyai.orca", localizedName: "Orca", isRegularActivationPolicy: true, isHidden: false, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wHerdr, pid: pidHerdr, title: "Herdr", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: true)
        ], for: pidHerdr)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wOrca, pid: pidOrca, title: "Orca", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: false)
        ], for: pidOrca)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        var states = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        states[paneID] = BentoPaneRuntimeState(
            id: paneID,
            title: "Sidebar",
            windowIDs: [wHerdr, wOrca],
            activeTabIndex: 0,
            mruWindowIDs: [wHerdr, wOrca]
        )
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: states, activeWindowID: wHerdr)

        // Wait for 80ms declined-hide retry to minimize wOrca
        let deadline1 = ContinuousClock.now + .milliseconds(1200)
        while ContinuousClock.now < deadline1 {
            if container.tabStackMinimizedWindowIDs.contains(wOrca),
               (try? harness.axClient.readWindowSnapshot(pid: pidOrca, windowID: wOrca))?.isMinimized == true {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect(container.tabStackMinimizedWindowIDs.contains(wOrca))
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidOrca, windowID: wOrca))?.isMinimized == true)

        // Simulate rapid bounce Herdr -> Orca -> Herdr BEFORE async unminimizeWindow(wOrca) executes.
        // Allow driver to accept hide on the second pass (or re-decline) — either way, wOrca stays
        // physically minimized in AX while its pending unminimize epoch is cancelled.
        driver.configure { _, declineHidePIDs in
            declineHidePIDs.remove(pidOrca)
        }
        let bounceToOrca = container.syncTabStackInactiveVisibility(
            activeWindows: [wOrca],
            inactiveWindows: [wHerdr]
        )
        let bounceBackToHerdr = container.syncTabStackInactiveVisibility(
            activeWindows: [wHerdr],
            inactiveWindows: [wOrca]
        )
        await bounceToOrca.task?.value
        await bounceBackToHerdr.task?.value

        // Even after the 3.5s recent-unminimize grace expires and Orca reports isMinimized == true
        // with app.isHidden == false, retile MUST preserve TabStack minimized ownership and NEVER evict wOrca.
        container.lastTabStackUnminimizeUptimeByWindowID[wOrca] = ProcessInfo.processInfo.systemUptime - 5.0
        await container.windowTracker.refreshAll()
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)

        #expect((try? harness.axClient.readWindowSnapshot(pid: pidOrca, windowID: wOrca))?.isMinimized == true)
        #expect(container.isWindowMinimizedByTabStack(wOrca) == true)
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wHerdr, wOrca])
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wHerdr)

        // Stale !isMinimized tracker snapshot right after retain/hide MUST NOT false-trigger Dock-unminimize bounce.
        container.lastTabStackMinimizeUptimeByWindowID.removeValue(forKey: wOrca)
        container.lastTabStackHideUptimeByPID[pidOrca] = ProcessInfo.processInfo.systemUptime
        try harness.axClient.setMinimized(false, pid: pidOrca, windowID: wOrca)
        await container.windowTracker.refreshAll()
        try? await Task.sleep(for: .milliseconds(40))
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == wHerdr)
        #expect(container.isWindowMinimizedByTabStack(wOrca) == true)
    }

    @Test("R17-8: Cross-PID implicit activation raises and focuses newly unminimized tab and preserves overview-docked tabs")
    @MainActor
    func crossPIDActivationRaisesAndFocusesUnminimizedTabAndPreservesOverviewDockedTabs() async throws {
        let harness = M8AppTestHarness()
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

        let driver = FakeTabStackVisibilityDriver()
        let pidHerdr: pid_t = 9941
        let pidOrca: pid_t = 9942
        let pidRex: pid_t = 9943
        let wHerdr = WindowID(99411)
        let wOrca = WindowID(99421)
        let wRex = WindowID(99431)
        driver.configure { _, declineHidePIDs in
            declineHidePIDs.insert(pidOrca)
        }

        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidHerdr, bundleIdentifier: "dev.herdr.app", localizedName: "Herdr", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pidOrca, bundleIdentifier: "com.stablyai.orca", localizedName: "Orca", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidRex, bundleIdentifier: "com.superlogical.rex", localizedName: "Rex", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wHerdr, pid: pidHerdr, title: "Herdr", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 0, y: 40, width: 1200, height: 800), isMain: true, isFocused: true)
        ], for: pidHerdr)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wOrca, pid: pidOrca, title: "Orca", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 120, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pidOrca)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wRex, pid: pidRex, title: "Rex", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 150, y: 140, width: 800, height: 600), isMain: true, isFocused: false)
        ], for: pidRex)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Sidebar", windowIDs: [wHerdr], activeTabIndex: 0, mruWindowIDs: [wHerdr])
        ]

        await container.dockFloatingWindowsFromTabStackOverview(
            windowIDs: [wOrca, wRex],
            targetPaneID: paneID,
            insertionIndex: 1,
            stageID: stageID,
            displayKey: mon.stableKey,
            wasMissionControlActive: true
        )

        var selectHerdr = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        selectHerdr[paneID]?.activeTabIndex = 0
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: selectHerdr, activeWindowID: wHerdr)

        // Wait for declined-hide retry to minimize wOrca
        let deadline1 = ContinuousClock.now + .milliseconds(1200)
        while ContinuousClock.now < deadline1 {
            if container.tabStackMinimizedWindowIDs.contains(wOrca),
               (try? harness.axClient.readWindowSnapshot(pid: pidOrca, windowID: wOrca))?.isMinimized == true {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidOrca, windowID: wOrca))?.isMinimized == true)

        // Cross-PID activation via activateTabbedPaneForWindowIfNeeded MUST unminimize, raise, AND focus wOrca
        harness.axClient.resetOperationLog()
        container.activateTabbedPaneForWindowIfNeeded(windowID: wOrca, stageID: stageID, isExplicitSelection: true)
        let deadline2 = ContinuousClock.now + .milliseconds(1200)
        while ContinuousClock.now < deadline2 {
            if (try? harness.axClient.readWindowSnapshot(pid: pidOrca, windowID: wOrca))?.isMinimized == false,
               harness.axClient.operationLog.contains("focus:\(wOrca.rawValue)") {
                break
            }
            try? await Task.sleep(for: .milliseconds(15))
        }

        #expect((try? harness.axClient.readWindowSnapshot(pid: pidOrca, windowID: wOrca))?.isMinimized == false)
        #expect(harness.axClient.operationLog.contains("raise:\(wOrca.rawValue)"))
        #expect(harness.axClient.operationLog.contains("focus:\(wOrca.rawValue)"))
        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs == [wHerdr, wOrca, wRex])
    }
}
