@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import Testing

private final class Phase16WindowCycleDriver: SymbolicHotKeyDriving, @unchecked Sendable {
    private struct State: Sendable {
        var states: [SymbolicHotKeyID: Bool]
        var bindings: [SymbolicHotKeyID: SymbolicHotKeyBinding]
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(
        states: [SymbolicHotKeyID: Bool],
        bindings: [SymbolicHotKeyID: SymbolicHotKeyBinding] = [:]
    ) {
        self.lock = OSAllocatedUnfairLock(initialState: State(states: states, bindings: bindings))
    }

    func setBinding(_ binding: SymbolicHotKeyBinding?, for id: SymbolicHotKeyID) {
        lock.withLock {
            if let binding {
                $0.bindings[id] = binding
                $0.states[id] = binding.isEnabled
            } else {
                $0.bindings.removeValue(forKey: id)
            }
        }
    }

    func isEnabled(_ id: SymbolicHotKeyID) -> Bool? {
        lock.withLock { $0.states[id] }
    }

    @discardableResult
    func setEnabled(_ id: SymbolicHotKeyID, enabled: Bool) -> Bool {
        lock.withLock { state in
            state.states[id] = enabled
            if let existing = state.bindings[id] {
                state.bindings[id] = SymbolicHotKeyBinding(combo: existing.combo, isEnabled: enabled)
            }
            return true
        }
    }

    func symbolicHotKeyBinding(_ id: SymbolicHotKeyID) -> SymbolicHotKeyBinding? {
        lock.withLock { $0.bindings[id] }
    }
}

@Suite("Phase 16: Switcher 2.4 & Hotkey Guard E2E Tests (#19-#21)", .serialized)
@MainActor
struct Phase16SwitcherE2ETests {

    // MARK: - Helpers

    private func seedThreeStagesHarness(
        prefix: String,
        axGranted: Bool = true,
        screenRecordingGranted: Bool = true,
        enableLiveInputHooks: Bool = true,
        displays: [RawDisplayInfo]? = nil
    ) async throws -> (
        harness: E2EM8AppHarness,
        stage1: Stage,
        stage2: Stage,
        stage3: Stage,
        win1: WindowID,
        win2: WindowID,
        win3: WindowID
    ) {
        let harness = E2EM8AppHarness(
            prefix: prefix,
            axGranted: axGranted,
            screenRecordingGranted: screenRecordingGranted,
            enableLiveInputHooks: enableLiveInputHooks,
            displays: displays
        )

        let pid1: pid_t = 6101
        let pid2: pid_t = 6102
        let pid3: pid_t = 6103
        let win1 = WindowID(61011)
        let win2 = WindowID(61021)
        let win3 = WindowID(61031)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid1, bundleIdentifier: "com.apple.dt.Xcode", localizedName: "Xcode", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: pid2, bundleIdentifier: "com.google.Chrome", localizedName: "Google Chrome", isRegularActivationPolicy: true),
            RunningApplicationDescriptor(pid: pid3, bundleIdentifier: "com.apple.Terminal", localizedName: "Terminal", isRegularActivationPolicy: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: win1, pid: pid1, title: "WorkspaceApp.xcodeproj", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 80, width: 900, height: 640), isMain: true, isFocused: true)
        ], for: pid1)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: win2, pid: pid2, title: "Release Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 100, width: 960, height: 680))
        ], for: pid2)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: win3, pid: pid3, title: "swift-test-runner", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 120, width: 820, height: 540))
        ], for: pid3)

        await harness.start()
        harness.preferencesStore.springAnimationEnabled = false
        await harness.container.windowTracker.refreshAll()

        let stage1 = try #require(harness.container.stageManager.stages.first)
        let stage2 = try await harness.container.stageManager.createStage(name: "Browser", mode: .native, switchToNewStage: false)
        let stage3 = try await harness.container.stageManager.createStage(name: "Shell", mode: .native, switchToNewStage: false)
        try await harness.container.stageManager.moveWindow(win2, toStageID: stage2.id, atZIndex: nil)
        try await harness.container.stageManager.moveWindow(win3, toStageID: stage3.id, atZIndex: nil)
        _ = try await harness.container.stageManager.switchToStage(stage1.id, reason: .userAction)

        return (harness, stage1, stage2, stage3, win1, win2, win3)
    }

    private func makeTestImage(width: Int = 32, height: Int = 20) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return nil
        }
        ctx.setFillColor(CGColor(red: 0.25, green: 0.55, blue: 0.90, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    // MARK: - Feature #19: Switcher ⌘⌥B, ⌘1–9 Stage Jump, App Launch

    @Test("T1-P16-F19-01: Command-Option-B Bring Here moves selected other-Stage window to active Stage without switching")
    func tier1BringHereMovesWindowWithoutStageSwitch() async throws {
        let (harness, stage1, stage2, _, _, win2, _) = try await seedThreeStagesHarness(prefix: "t1-f19-01")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.selectWindow(win2, interactive: true)
        #expect(switcher.selectedWindowID == win2)

        let brought = await switcher.bringSelectedWindowToActiveStage()
        #expect(brought == win2)
        #expect(harness.container.stageManager.activeStageID == stage1.id)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(win2) == true)
        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.contains(win2) == false)
        #expect(switcher.isShowing == true)
        #expect(switcher.flattenedItems.first(where: { $0.windowID == win2 })?.stageID == stage1.id)
    }

    @Test("T1-P16-F19-02: Command-1..9 with empty search jumps directly to target Stage in Stages Bar order")
    func tier1NumericJumpSwitchesStageWhenSearchEmpty() async throws {
        let (harness, stage1, _, stage3, _, _, _) = try await seedThreeStagesHarness(prefix: "t1-f19-02")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        #expect(harness.container.stageManager.activeStageID == stage1.id)
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        #expect(switcher.searchQuery.isEmpty)

        // ⌘3 (keyCode 20) -> index 2 -> stage3
        let event = try #require(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_3), modifiers: [.command]))
        #expect(event == .jumpToStage(2))
        #expect(switcher.handleKeyEvent(event, modifiers: [.command]) == true)

        for _ in 0..<100 where switcher.isShowing || harness.container.stageManager.activeStageID != stage3.id {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(harness.container.stageManager.activeStageID == stage3.id)
        #expect(switcher.isShowing == false)
    }

    @Test("T1-P16-F19-03: Searching non-running app surfaces launch item and launches in active Stage overriding App Routing")
    func tier1LaunchNonRunningAppOverridesAppRoutingIntoActiveStage() async throws {
        let (harness, stage1, stage2, _, _, _, _) = try await seedThreeStagesHarness(prefix: "t1-f19-03")
        defer { harness.teardown() }

        let notesBundleID = "com.apple.Notes"
        try harness.container.appRoutingRuleStore.upsertRule(
            AppRoutingRule(bundleIdentifier: notesBundleID, targetStageID: stage2.id)
        )

        let fakeApps = E2EFakeInstalledApplicationProvider(applications: [
            InstalledApplicationDescriptor(
                bundleIdentifier: notesBundleID,
                name: "Notes",
                bundleURL: URL(fileURLWithPath: "/System/Applications/Notes.app")
            )
        ])
        let switcher = harness.container.switcherController
        switcher.installedAppProvider = fakeApps

        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.setSearchQuery("Notes")

        #expect(switcher.appResults.map(\.bundleIdentifier) == [notesBundleID])
        let didLaunch = await switcher.launchApp(notesBundleID)
        #expect(didLaunch == true)
        #expect(switcher.isShowing == false)

        // Simulate Notes launching its first window immediately after launch
        let notesPID: pid_t = 6199
        let notesWin = WindowID(61991)
        harness.runningAppProvider.setApplications(
            harness.runningAppProvider.runningApplications() + [
                RunningApplicationDescriptor(pid: notesPID, bundleIdentifier: notesBundleID, localizedName: "Notes", isRegularActivationPolicy: true)
            ]
        )
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: notesWin, pid: notesPID, title: "Scratchpad", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 160, y: 140, width: 640, height: 480))
        ], for: notesPID)
        await harness.container.windowTracker.refreshAll()
        try await Task.sleep(for: .milliseconds(80))

        #expect(harness.container.stageManager.activeStageID == stage1.id)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(notesWin) == true)
    }

    @Test("T1-P16-F19-04: Typing letters with Command held filters via fuzzy subsequence matching")
    func tier1CommandHeldLettersFilterViaFuzzySubsequence() async throws {
        let (harness, _, _, _, win1, win2, _) = try await seedThreeStagesHarness(prefix: "t1-f19-04")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        #expect(switcher.show(scope: .allWindows, interactive: false) == true)

        // Translate ⌘+X then ⌘+C via LiveSwitcherInputMonitor.translateKeyCode -> "xc" -> matches Xcode
        let evX = try #require(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_X), modifiers: [.command]))
        let evC = try #require(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_C), modifiers: [.command]))
        #expect(switcher.handleKeyEvent(evX, modifiers: [.command]) == true)
        #expect(switcher.handleKeyEvent(evC, modifiers: [.command]) == true)

        #expect(switcher.searchQuery == "xc")
        #expect(switcher.isInteractiveMode == true)
        #expect(switcher.flattenedItems.map(\.windowID) == [win1])

        // Clear and match Google Chrome with "gc"
        switcher.setSearchQuery("gc")
        #expect(switcher.flattenedItems.map(\.windowID) == [win2])
    }

    @Test("T1-P16-F19-05: Selecting minimized window on another Stage switches Stage, unminimizes, and focuses it")
    func tier1SelectingMinimizedWindowOnOtherStageRestoresAndFocuses() async throws {
        let (harness, _, stage2, _, _, win2, _) = try await seedThreeStagesHarness(prefix: "t1-f19-05")
        defer { harness.teardown() }

        try harness.axClient.setMinimized(true, pid: 6102, windowID: win2)
        await harness.container.windowTracker.refreshAll()

        let switcher = harness.container.switcherController
        switcher.setIncludeMinimizedWindows(true)
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        #expect(switcher.flattenedItems.first(where: { $0.windowID == win2 })?.isMinimized == true)

        switcher.selectWindow(win2, interactive: true)
        let committed = await switcher.commitSelection()
        #expect(committed == win2)
        #expect(harness.container.stageManager.activeStageID == stage2.id)
        #expect(harness.axClient.minimizeHistory.contains { $0.windowID == win2 && $0.minimized == false })
        #expect(harness.axClient.focusedWindows.contains(win2))
    }

    @Test("T2-P16-F19-01: Command-1 when search query is non-empty appends '1' instead of jumping Stage")
    func tier2CommandDigitAppendsToNonEmptySearchQuery() async throws {
        let (harness, stage1, _, _, _, _, _) = try await seedThreeStagesHarness(prefix: "t1-f19-b1")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.setSearchQuery("a")
        #expect(switcher.handleKeyEvent(.jumpToStage(0), modifiers: [.command]) == true)
        try await Task.sleep(for: .milliseconds(50))

        #expect(switcher.isShowing == true)
        #expect(switcher.searchQuery == "a1")
        #expect(harness.container.stageManager.activeStageID == stage1.id)
    }

    @Test("T2-P16-F19-02: Command-9 when fewer than 9 Stages exist is a safe no-op")
    func tier2OutOfRangeStageJumpIsSafeNoOp() async throws {
        let (harness, stage1, _, _, _, _, _) = try await seedThreeStagesHarness(prefix: "t2-f19-02")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        let jumped = await switcher.jumpToStage(index: 8)
        #expect(jumped == false)
        #expect(harness.container.stageManager.activeStageID == stage1.id)
        #expect(switcher.isShowing == true)
    }

    @Test("T2-P16-F19-03: Bring Here on window already in active Stage preserves ownership without error")
    func tier2BringHereOnActiveStageWindowIsSafeNoOp() async throws {
        let (harness, stage1, _, _, win1, _, _) = try await seedThreeStagesHarness(prefix: "t2-f19-03")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.selectWindow(win1, interactive: true)

        let result = await switcher.bringSelectedWindowToActiveStage()
        #expect(result == win1)
        #expect(harness.container.stageManager.activeStageID == stage1.id)
        #expect(harness.container.stageManager.stage(for: stage1.id)?.windows.contains(win1) == true)
    }

    @Test("T2-P16-F19-04: Screenshot shortcut Command-Shift-4 passes through EventTap while Switcher is open")
    func tier2ScreenshotShortcutPassesThroughWhileSwitcherOpen() async throws {
        let (harness, _, _, _, _, _, _) = try await seedThreeStagesHarness(prefix: "t2-f19-04")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        #expect(switcher.show(scope: .allWindows, interactive: false) == true)

        let screenshotSnap = EventTapEventSnapshot(
            kind: .keyDown,
            keyCode: UInt16(kVK_ANSI_4),
            modifiers: [.command, .shift]
        )
        #expect(switcher.handleEventTapSnapshot(screenshotSnap) == .passThrough)
        #expect(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_4), modifiers: [.command, .shift]) == nil)
        #expect(switcher.isShowing == true)
    }

    @Test("T2-P16-F19-05: Searching by Stage name narrows results to that Stage and unmatched query yields empty safely")
    func tier2StageNameQueryAndUnmatchedQueryBehavior() async throws {
        let (harness, _, _, _, _, _, win3) = try await seedThreeStagesHarness(prefix: "t2-f19-05")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)

        switcher.setSearchQuery("Shell")
        #expect(switcher.flattenedItems.map(\.windowID) == [win3])

        switcher.setSearchQuery("zzzz_nonexistent_query_999")
        #expect(switcher.flattenedItems.isEmpty)
        #expect(switcher.selectedWindowID == nil)
        #expect(switcher.isShowing == true)
    }

    // MARK: - Feature #20: Switcher Grouping, Tint, Pre-Warm, Needs Attention

    @Test("T1-P16-F20-01: Command-Option-G cycles grouping mode across Stage, App, Display, and All")
    func tier1CycleGroupingModesViaShortcut() async throws {
        let (harness, _, _, _, _, win2, _) = try await seedThreeStagesHarness(prefix: "t1-f20-01")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        switcher.setGroupingMode(.byStage)
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.selectWindow(win2, interactive: true)

        let cycleEvent = try #require(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_G), modifiers: [.command, .option]))
        #expect(cycleEvent == .cycleGrouping)

        #expect(switcher.handleKeyEvent(cycleEvent, modifiers: [.command, .option]) == true)
        #expect(switcher.groupingMode == .byApp)
        #expect(switcher.selectedWindowID == win2)

        #expect(switcher.handleKeyEvent(cycleEvent, modifiers: [.command, .option]) == true)
        #expect(switcher.groupingMode == .byDisplay)
        #expect(switcher.selectedWindowID == win2)

        #expect(switcher.handleKeyEvent(cycleEvent, modifiers: [.command, .option]) == true)
        #expect(switcher.groupingMode == .ungrouped)
        #expect(switcher.groups.count == 1)

        #expect(switcher.handleKeyEvent(cycleEvent, modifiers: [.command, .option]) == true)
        #expect(switcher.groupingMode == .byStage)
    }

    @Test("T1-P16-F20-02: Stage grouping places active Stage first and lists shared windows under each assigned Stage")
    func tier1StageGroupingOrderingAndSharedWindows() async throws {
        let (harness, stage1, stage2, _, win1, _, _) = try await seedThreeStagesHarness(prefix: "t1-f20-02")
        defer { harness.teardown() }

        try await harness.container.stageManager.shareWindow(win1, toStageID: stage2.id)

        let switcher = harness.container.switcherController
        switcher.setGroupingMode(.byStage)
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)

        #expect(switcher.groups.first?.stageID == stage1.id)
        #expect(switcher.groups.first?.isActiveStage == true)
        let appearances = switcher.flattenedItems.filter { $0.windowID == win1 }
        #expect(Set(appearances.compactMap(\.stageID)) == Set([stage1.id, stage2.id]))
    }

    @Test("T1-P16-F20-03: Launch pre-warm populates ScreenCaptureKit thumbnail cache when Screen Recording is granted")
    func tier1LaunchPrewarmPopulatesThumbnailCache() async throws {
        let workspace = E2ETempWorkspace(prefix: "t1-f20-03")
        defer { workspace.cleanup() }
        let img = try #require(makeTestImage())
        let captureProvider = E2EFakeScreenCaptureProvider()
        let win1 = WindowID(61011)
        let win2 = WindowID(61021)
        captureProvider.setImage(img, for: win1)
        captureProvider.setImage(img, for: win2)

        let realProvider = WindowThumbnailProvider(
            captureProvider: captureProvider,
            permissionCheck: { true }
        )
        let axClient = E2EFakeAXClient(trusted: true)
        let runningAppProvider = E2EFakeRunningApplicationProvider()
        runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 6101, bundleIdentifier: "com.apple.dt.Xcode", localizedName: "Xcode", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 6102, bundleIdentifier: "com.google.Chrome", localizedName: "Google Chrome", isRegularActivationPolicy: true)
        ])
        axClient.setWindows([
            AXWindowSnapshot(windowID: win1, pid: 6101, title: "Main.xcodeproj", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 80, width: 900, height: 640), isMain: true, isFocused: true)
        ], for: 6101)
        axClient.setWindows([
            AXWindowSnapshot(windowID: win2, pid: 6102, title: "Release Notes", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 100, width: 960, height: 680))
        ], for: 6102)

        let container = AppContainer(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            secretStore: InMemorySecretStore(),
            permissionsManager: PermissionsManager(
                checker: FakeTCCChecker(axGranted: true, screenRecordingGranted: true, automationStatus: .granted),
                observeSystemNotifications: false
            ),
            userDefaults: workspace.userDefaults,
            runtimeConfiguration: AppRuntimeConfiguration(
                orderPanelsOnScreen: false,
                forceVisualEffectFallback: true,
                enableLiveInputHooks: false,
                enableDisplayLink: false,
                observeSystemNotifications: false,
                installStatusItem: false
            ),
            axClient: axClient,
            skyLightBridge: E2EFakeSkyLightBridge(),
            displayScreenReader: E2EFakeDisplayScreenReader(displays: [RawDisplayInfo(
                displayID: 101,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
                primaryDisplayHeight: 900,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )]),
            displaySerialReader: E2EFakeDisplayHardwareSerialReader(fingerprints: [:]),
            windowThumbnailProvider: realProvider,
            runningAppProvider: runningAppProvider
        )
        defer { container.shutdown() }
        await container.start()
        await container.windowTracker.refreshAll()
        container.preferencesStore.switcherEnableLiveThumbnails = true

        container.scheduleLaunchThumbnailPrewarmIfEligible()
        let prewarmTask = container.resources.lock.withLock { $0.thumbnailPrewarmTask }
        await prewarmTask?.value

        let cached1 = await realProvider.cachedThumbnail(windowID: win1, maxSize: container.switcherController.thumbnailMaxSize)
        let cached2 = await realProvider.cachedThumbnail(windowID: win2, maxSize: container.switcherController.thumbnailMaxSize)
        #expect(cached1 != nil)
        #expect(cached2 != nil)
        #expect(captureProvider.captureCount(for: win1) == 1)
        #expect(captureProvider.captureCount(for: win2) == 1)
    }

    @Test("T1-P16-F20-04: Background tint slider updates SwitcherViewModel immediately and clamps out-of-range values")
    func tier1BackgroundTintUpdatesAndClamps() async throws {
        let (harness, _, _, _, _, _, _) = try await seedThreeStagesHarness(prefix: "t1-f20-04")
        defer { harness.teardown() }

        let vm = harness.settingsViewModel
        let switcher = harness.container.switcherController

        vm.setSwitcherBackgroundTint(0.82)
        #expect(abs(harness.preferencesStore.switcherBackgroundTint - 0.82) < 0.001)
        #expect(abs(switcher.backgroundTint - 0.82) < 0.001)
        #expect(abs(switcher.viewModel.backgroundTint - 0.82) < 0.001)

        switcher.setBackgroundTint(1.75)
        #expect(switcher.backgroundTint == 1.0)
        switcher.setBackgroundTint(-0.25)
        #expect(switcher.backgroundTint == 0.0)
    }

    @Test("T1-P16-F20-05: Command-Option-W close on dirty window that remains open marks Needs Attention")
    func tier1CloseWindowRemainingOpenMarksNeedsAttention() async throws {
        let (harness, _, _, _, win1, win2, _) = try await seedThreeStagesHarness(prefix: "t1-f20-05")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        switcher.closeVerificationDelay = .milliseconds(25)
        // Simulate app showing Save sheet so window stays open after AXClose
        switcher.windowCloseVerifier = { wid in wid == win2 }

        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.selectWindow(win2, interactive: true)

        let closeEvent = try #require(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_W), modifiers: [.command, .option]))
        #expect(closeEvent == .closeWindow)
        #expect(switcher.handleKeyEvent(closeEvent, modifiers: [.command, .option]) == true)

        await Task.yield()
        try await Task.sleep(for: .milliseconds(40))
        await switcher.waitForPendingCloseVerifications()
        #expect(switcher.isShowing == true)
        let restoredItem = try #require(switcher.flattenedItems.first(where: { $0.windowID == win2 }))
        #expect(restoredItem.needsAttention == true)
        #expect(switcher.flattenedItems.contains(where: { $0.windowID == win1 }))
    }

    @Test("T2-P16-F20-01: Missing Screen Recording permission omits thumbnails cleanly without crash or prewarm capture")
    func tier2NoScreenRecordingPermissionRendersGracefully() async throws {
        let (harness, _, _, _, win1, _, _) = try await seedThreeStagesHarness(
            prefix: "t2-f20-01",
            screenRecordingGranted: false
        )
        defer { harness.teardown() }

        harness.container.scheduleLaunchThumbnailPrewarmIfEligible()
        let prewarmTask = harness.container.resources.lock.withLock { $0.thumbnailPrewarmTask }
        await prewarmTask?.value
        #expect(harness.thumbnailProvider.requestedCaptures.isEmpty)

        let switcher = harness.container.switcherController
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        await switcher.waitForPendingThumbnails()

        #expect(switcher.viewModel.hasScreenRecordingPermission == false)
        #expect(switcher.flattenedItems.contains(where: { $0.windowID == win1 }))
        #expect(switcher.thumbnails.isEmpty)
    }

    @Test("T2-P16-F20-02: Current display only excludes windows on other monitors")
    func tier2CurrentDisplayOnlyFiltersOtherDisplays() async throws {
        let displays = [
            RawDisplayInfo(
                displayID: 1,
                localizedName: "Main",
                appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
                primaryDisplayHeight: 900,
                isMain: true
            ),
            RawDisplayInfo(
                displayID: 2,
                localizedName: "External",
                appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                isMain: false
            )
        ]
        let harness = E2EM8AppHarness(prefix: "t2-f20-02", displays: displays)
        defer { harness.teardown() }

        let pid: pid_t = 6202
        let wMain = WindowID(62021)
        let wExt = WindowID(62022)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.openstage.t2f2002", localizedName: "DualApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pid, title: "MainDoc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 80, y: 80, width: 700, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wExt, pid: pid, title: "ExtDoc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 1600, y: 80, width: 700, height: 600))
        ], for: pid)

        await harness.start()
        await harness.container.windowTracker.refreshAll()

        let switcher = harness.container.switcherController
        switcher.pointerLocationProvider = { CGPoint(x: 300, y: 300) }
        harness.settingsViewModel.setSwitcherCurrentDisplayOnly(true)
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        #expect(switcher.flattenedItems.map(\.windowID) == [wMain])

        harness.settingsViewModel.setSwitcherCurrentDisplayOnly(false)
        #expect(Set(switcher.flattenedItems.map(\.windowID)) == Set([wMain, wExt]))
    }

    @Test("T2-P16-F20-03: Include minimized windows Off omits minimized windows and toggling On restores them")
    func tier2IncludeMinimizedToggleFiltersList() async throws {
        let (harness, _, _, _, win1, win2, _) = try await seedThreeStagesHarness(prefix: "t2-f20-03")
        defer { harness.teardown() }

        try harness.axClient.setMinimized(true, pid: 6102, windowID: win2)
        await harness.container.windowTracker.refreshAll()

        let switcher = harness.container.switcherController
        harness.settingsViewModel.setSwitcherIncludeMinimized(false)
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        #expect(!switcher.flattenedItems.contains(where: { $0.windowID == win2 }))
        #expect(switcher.flattenedItems.contains(where: { $0.windowID == win1 }))

        harness.settingsViewModel.setSwitcherIncludeMinimized(true)
        #expect(switcher.flattenedItems.contains(where: { $0.windowID == win2 }))
    }

    @Test("T2-P16-F20-04: Visible Spaces Only filters out windows on non-visible macOS Spaces")
    func tier2VisibleSpacesOnlyFiltersNonVisibleSpaces() async throws {
        let (harness, _, _, _, win1, win2, win3) = try await seedThreeStagesHarness(prefix: "t2-f20-04")
        defer { harness.teardown() }

        // Only win1 and win3 are on the current macOS Space (101); win2 is on hidden Space 102.
        harness.skyLightBridge.configure { state in
            state.windowSpaces[win1] = [101]
            state.windowSpaces[win2] = [102]
            state.windowSpaces[win3] = [101]
        }

        let switcher = harness.container.switcherController
        harness.settingsViewModel.setSwitcherVisibleSpacesOnly(true)
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)

        let ids = Set(switcher.flattenedItems.map(\.windowID))
        #expect(ids == Set([win1, win3]))
        #expect(!ids.contains(win2))

        harness.settingsViewModel.setSwitcherVisibleSpacesOnly(false)
        #expect(Set(switcher.flattenedItems.map(\.windowID)) == Set([win1, win2, win3]))
    }

    @Test("T2-P16-F20-05: Clean close removes window and keeps Switcher open advancing selection for multi-close")
    func tier2CleanCloseAdvancesSelectionWhileStayingOpen() async throws {
        let (harness, _, _, _, win1, win2, win3) = try await seedThreeStagesHarness(prefix: "t2-f20-05")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        switcher.closeVerificationDelay = .milliseconds(20)
        switcher.windowCloseVerifier = { _ in false }

        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.selectWindow(win2, interactive: true)

        await switcher.closeWindow(win2)
        await switcher.waitForPendingCloseVerifications()

        #expect(switcher.isShowing == true)
        #expect(harness.axClient.closedWindows.contains(win2))
        #expect(!switcher.flattenedItems.contains(where: { $0.windowID == win2 }))
        #expect(switcher.selectedWindowID == win3 || switcher.selectedWindowID == win1)
    }

    // MARK: - Feature #21: Dynamic Tab Rebind & Clean ⌘Tab Restore

    @Test("T1-P16-F21-01: Rebinding Switcher to Control-Tab restores system Command-Tab and activates on Control-Tab")
    func tier1RebindingSwitcherToControlTabRestoresCommandTab() async throws {
        let (harness, _, _, _, _, _, _) = try await seedThreeStagesHarness(prefix: "t1-f21-01")
        defer { harness.teardown() }

        let vm = harness.settingsViewModel
        vm.setSwitcherInterceptionEnabled(true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == false)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabBackward) == false)

        let ctrlTab = ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.control])
        vm.applySwitcherTriggerPreset(ctrlTab)

        // System ⌘Tab immediately restored when Switcher no longer uses ⌘Tab
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabBackward) == true)
        #expect(harness.container.hotkeyRouter.holdModifiers(for: .showSwitcher) == [.control])

        // Pressing ⌃Tab opens Switcher
        let disposition = harness.eventTapManager.emit(
            EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.control])
        )
        #expect(disposition == .consume)
        try await Task.sleep(for: .milliseconds(50))
        #expect(harness.container.switcherController.isShowing == true)
    }

    @Test("T1-P16-F21-02: Quick tap Command-Tab commits MRU previous window on Command release")
    func tier1QuickTapCommandReleaseCommitsSelection() async throws {
        let (harness, _, stage2, _, win1, win2, _) = try await seedThreeStagesHarness(prefix: "t1-f21-02")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        switcher.keepOpenAfterRelease = false
        switcher.triggerHoldModifiersProvider = { _ in [.command] }

        #expect(switcher.show(scope: .allWindows, backward: false, interactive: false) == true)
        #expect(switcher.isInteractiveMode == false)
        // Quick tap selects index 1 (second item after focused win1)
        let expectedTarget = try #require(switcher.selectedWindowID)
        #expect(expectedTarget != win1)

        // Release ⌘
        switcher.handleModifierFlagsChanged([])
        for _ in 0..<100 where switcher.isShowing || !harness.axClient.focusedWindows.contains(expectedTarget) {
            try await Task.sleep(for: .milliseconds(20))
        }

        #expect(switcher.isShowing == false)
        if expectedTarget == win2 {
            #expect(harness.container.stageManager.activeStageID == stage2.id)
        }
        #expect(harness.axClient.focusedWindows.contains(expectedTarget))
    }

    @Test("T1-P16-F21-03: Holding Command and tapping Option pins Switcher open; Escape dismisses without switching")
    func tier1OptionTapPinsOpenAndEscapeDismisses() async throws {
        let (harness, stage1, _, _, _, _, _) = try await seedThreeStagesHarness(prefix: "t1-f21-03")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        switcher.triggerHoldModifiersProvider = { _ in [.command] }
        #expect(switcher.show(scope: .allWindows, interactive: false) == true)
        #expect(switcher.isKeepOpenPinned == false)

        // Hold ⌘, tap ⌥ down then release ⌥, then release ⌘
        switcher.handleModifierFlagsChanged([.command, .option])
        switcher.handleModifierFlagsChanged([.command])
        #expect(switcher.isKeepOpenPinned == true)
        #expect(switcher.isInteractiveMode == true)

        switcher.handleModifierFlagsChanged([])
        try await Task.sleep(for: .milliseconds(50))
        #expect(switcher.isShowing == true)

        #expect(switcher.handleKeyEvent(.escape, modifiers: []) == true)
        #expect(switcher.isShowing == false)
        #expect(harness.container.stageManager.activeStageID == stage1.id)
    }

    @Test("T1-P16-F21-04: Toggling Use OpenStage Command-Tab Off restores macOS Command-Tab immediately")
    func tier1TogglingSwitcherInterceptionRestoresAndReacquires() async throws {
        let (harness, _, _, _, _, _, _) = try await seedThreeStagesHarness(prefix: "t1-f21-04")
        defer { harness.teardown() }

        let vm = harness.settingsViewModel
        vm.setSwitcherInterceptionEnabled(true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == false)

        vm.setSwitcherInterceptionEnabled(false)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabBackward) == true)

        vm.setSwitcherInterceptionEnabled(true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == false)
    }

    @Test("T1-P16-F21-05: Desktop exposure activation auto-dismisses pinned-open Switcher")
    func tier1DesktopExposureAutoDismissesPinnedSwitcher() async throws {
        let (harness, _, _, _, _, _, _) = try await seedThreeStagesHarness(prefix: "t1-f21-05")
        defer { harness.teardown() }

        let switcher = harness.container.switcherController
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.toggleKeepOpenPinned()
        #expect(switcher.isShowing == true)
        #expect(switcher.isKeepOpenPinned == true)

        harness.container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        try await Task.sleep(for: .milliseconds(50))
        #expect(switcher.isShowing == false)
    }

    @Test("T2-P16-F21-01: Conflicting hotkey check detects collisions cleanly without corrupting SymbolicHotKeyGuard")
    func tier2ConflictCheckPreservesGuardState() async throws {
        let (harness, _, _, _, _, _, _) = try await seedThreeStagesHarness(prefix: "t2-f21-01")
        defer { harness.teardown() }

        harness.settingsViewModel.setSwitcherInterceptionEnabled(true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == false)

        let retileCombo = try #require(harness.settingsViewModel.shortcutBinding(for: .retileStage))
        let conflict = harness.container.hotkeyRouter.conflictDescription(
            for: retileCombo,
            excluding: .showSwitcher
        )
        #expect(conflict != nil)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == false)

        // Spotlight ⌘Space is always flagged as conflicting
        let spotlightConflict = harness.container.hotkeyRouter.conflictDescription(
            for: ShortcutKeyCombo(keyCode: UInt16(kVK_Space), modifiers: [.command])
        )
        #expect(spotlightConflict?.contains("Spotlight") == true)
    }

    @Test("T2-P16-F21-02: Missing Accessibility permission disables switcher interception and restores Command-Tab")
    func tier2MissingAccessibilityRestoresCommandTab() async throws {
        let (harness, _, _, _, _, _, _) = try await seedThreeStagesHarness(
            prefix: "t2-f21-02",
            axGranted: true
        )
        defer { harness.teardown() }

        let vm = harness.settingsViewModel
        vm.setSwitcherInterceptionEnabled(true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == false)

        // Revoke Accessibility & refresh permissions
        harness.tccChecker.setAXGranted(false)
        _ = await harness.permissionsManager.refreshAll(includeAutomation: true)
        vm.setSwitcherInterceptionEnabled(true)

        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabBackward) == true)
    }

    @Test("T2-P16-F21-03: Clean shutdown restores every suppressed symbolic hotkey to its exact prior state")
    func tier2CleanShutdownRestoresExactPriorSymbolicStates() async throws {
        let workspace = E2ETempWorkspace(prefix: "t2-f21-03")
        defer { workspace.cleanup() }
        let driver = E2EFakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: false,
            .commandBacktick: true
        ])
        let guardURL = workspace.paths.rootURL.appendingPathComponent("symbolic-hotkey-guard.json")

        let hkGuard = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false, persistenceURL: guardURL)
        let suppressed = hkGuard.suppress([.commandTabForward, .commandTabBackward, .commandBacktick])
        #expect(suppressed == Set([.commandTabForward, .commandTabBackward, .commandBacktick]))
        #expect(driver.currentState(.commandTabForward) == false)
        #expect(driver.currentState(.commandBacktick) == false)

        hkGuard.restoreAll()
        #expect(driver.currentState(.commandTabForward) == true)
        #expect(driver.currentState(.commandTabBackward) == false)
        #expect(driver.currentState(.commandBacktick) == true)
        #expect(!FileManager.default.fileExists(atPath: guardURL.path))
    }

    @Test("T2-P16-F21-04: Crash recovery from persisted guard file restores Command-Tab on next launch")
    func tier2UncleanExitRecoveryRestoresCommandTab() async throws {
        let workspace = E2ETempWorkspace(prefix: "t2-f21-04")
        defer { workspace.cleanup() }
        let guardURL = workspace.paths.rootURL.appendingPathComponent("symbolic-hotkey-guard.json")

        // Simulate prior session that suppressed ⌘Tab and died via SIGKILL before restoring
        let crashedDriver = E2EFakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true
        ])
        let priorGuard = SymbolicHotKeyGuard(driver: crashedDriver, observeAppTermination: false, persistenceURL: guardURL)
        _ = priorGuard.suppress([.commandTabForward, .commandTabBackward])
        #expect(FileManager.default.fileExists(atPath: guardURL.path))
        // Copy persisted JSON so deinit of priorGuard doesn't erase our crash fixture
        let crashedData = try Data(contentsOf: guardURL)

        let relaunchURL = workspace.paths.rootURL.appendingPathComponent("symbolic-hotkey-guard-relaunch.json")
        try crashedData.write(to: relaunchURL, options: .atomic)
        let relaunchDriver = E2EFakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: false,
            .commandTabBackward: false
        ])
        let recoveredGuard = SymbolicHotKeyGuard(driver: relaunchDriver, observeAppTermination: false, persistenceURL: relaunchURL)
        recoveredGuard.recoverFromUncleanExitIfNeeded()

        #expect(relaunchDriver.currentState(.commandTabForward) == true)
        #expect(relaunchDriver.currentState(.commandTabBackward) == true)
        #expect(!FileManager.default.fileExists(atPath: relaunchURL.path))
    }

    @Test("T2-P16-F21-05: App window cycle follows system Command-Backtick / Command-LessThan and respects system disable")
    func tier2SystemWindowCycleBindingTrackingAndDisable() async throws {
        let driver = Phase16WindowCycleDriver(
            states: [
                .commandTabForward: true,
                .commandTabBackward: true,
                .commandBacktick: true
            ],
            bindings: [
                .commandBacktick: SymbolicHotKeyBinding(
                    combo: ShortcutKeyCombo(keyCode: UInt16(kVK_ISO_Section), modifiers: [.command]),
                    isEnabled: true
                )
            ]
        )
        let hkGuard = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false)
        let dispatcher = E2ERecordingActionDispatcher()
        let eventTap = E2EFakeEventTapManager()
        let carbon = E2EFakeCarbonHotKeyRegister()

        let router = HotkeyRouter(
            preset: ShortcutPreset.builtIn(.openStageDefault),
            carbonManager: carbon,
            eventTapManager: eventTap,
            symbolicHotKeyGuard: hkGuard,
            actionDispatcher: dispatcher
        )
        defer { router.stop() }

        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        let resolvedISO = router.resolvedSystemWindowCycleShortcut()
        #expect(resolvedISO.isSystemDefaultISO == true)
        #expect(resolvedISO.isEnabledInSystem == true)
        #expect(driver.isEnabled(.commandBacktick) == false)
        #expect(hkGuard.suppressedIDs.contains(.commandBacktick))

        // While suppressed, changing the system shortcut combo in driver updates resolved combo without losing original enabled state.
        driver.setBinding(
            SymbolicHotKeyBinding(
                combo: ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Grave), modifiers: [.command]),
                isEnabled: false
            ),
            for: .commandBacktick
        )
        let updatedCombo = router.resolvedSystemWindowCycleShortcut()
        #expect(updatedCombo.isSystemDefaultISO == false)
        #expect(updatedCombo.combo == ShortcutKeyCombo(keyCode: UInt16(kVK_ANSI_Grave), modifiers: [.command]))
        #expect(updatedCombo.isEnabledInSystem == true)

        // Restore switcher interception so macOS System Settings state is observable via single-bool CGSIsSymbolicHotKeyEnabled.
        router.setSwitcherInterceptionEnabled(false)
        #expect(!hkGuard.suppressedIDs.contains(.commandBacktick))
        #expect(driver.isEnabled(.commandBacktick) == true)

        // When user disables "Move focus to next window" in macOS System Settings, guard leaves it disabled and does not re-enable or intercept it.
        driver.setBinding(
            SymbolicHotKeyBinding(
                combo: ShortcutKeyCombo(keyCode: UInt16(kVK_ISO_Section), modifiers: [.command]),
                isEnabled: false
            ),
            for: .commandBacktick
        )
        router.setSwitcherInterceptionEnabled(true)
        router.syncSymbolicHotKeyGuard()
        #expect(router.resolvedSystemWindowCycleShortcut().isEnabledInSystem == false)
        #expect(!hkGuard.suppressedIDs.contains(.commandBacktick))
        #expect(driver.isEnabled(.commandBacktick) == false)
        #expect(router.holdModifiers(for: .showAppWindowsSwitcher).isEmpty)

        router.stop()
        #expect(driver.isEnabled(.commandBacktick) == false)
    }
}
