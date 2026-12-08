@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import SwiftUI
import Testing

@MainActor
private func countSystemGlassViewsInHierarchy(_ view: NSView?) -> Int {
    guard let view else { return 0 }
    let selfHit = (view is SystemGlassView) ? 1 : 0
    return selfHit + view.subviews.reduce(0) { $0 + countSystemGlassViewsInHierarchy($1) }
}

private final class M3FakeInstalledAppProvider: InstalledApplicationProviding, @unchecked Sendable {
    private let apps: [InstalledApplicationDescriptor]
    init(_ apps: [InstalledApplicationDescriptor]) { self.apps = apps }
    func installedApplications() -> [InstalledApplicationDescriptor] { apps }
}

private final class M3CountingCaptureProvider: ScreenCaptureProviding, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[WindowID]>(initialState: [])
    private let image: CGImage

    init(image: CGImage = M5TestImages.makeSolidCGImage(red: 40, green: 140, blue: 240)) {
        self.image = image
    }

    var capturedWindowIDs: [WindowID] {
        lock.withLock { $0 }
    }

    func captureWindowImage(
        windowID: WindowID,
        pixelSize: CGSize,
        options: ThumbnailCaptureOptions
    ) async throws -> CGImage {
        lock.withLock { $0.append(windowID) }
        return image
    }
}

private func makeM3TempDir(_ prefix: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("openstage_m3_\(prefix)_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite("Milestone M3 Features #19-#21: Switcher 2.4 & Dynamic Hotkey Guard")
@MainActor
struct M3Phase4SwitcherAndGuardTests {

    // MARK: - Feature #19: ⌘⌥B Bring Here, ⌘1–9 Stage Jump, ⌘-Typing, Windowless Launch, Keep-Open & ⌘⌥W

    @Test("F19: ⌘⌥B translates to .bringHere, restores hidden TabStack/minimized window into active Stage, and live-updates Switcher")
    func bringHereRestoresTabStackAndMinimizedWindowLive() async throws {
        let cmdOptB = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command, .option],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "b",
                charactersIgnoringModifiers: "b",
                isARepeat: false,
                keyCode: UInt16(kVK_ANSI_B)
            )
        )
        #expect(LiveSwitcherInputMonitor.translateKeyEvent(cmdOptB, modifiers: [.command, .option]) == .bringHere)
        #expect(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_B), modifiers: [.command, .option]) == .bringHere)
        #expect(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_B), modifiers: [.command]) == .character("b"))

        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let w1 = WindowID(1901)
        let w2 = WindowID(1902)
        let wHiddenTab = WindowID(1903)
        let wMinimized = WindowID(1904)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 910, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 911, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: 910, title: "S1 Main", frame: CGRect(x: 40, y: 40, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 910)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w2, pid: 911, title: "S2 Tab Front", frame: CGRect(x: 40, y: 40, width: 700, height: 500)),
            AXWindowSnapshot(windowID: wHiddenTab, pid: 911, title: "S2 Hidden Tab", frame: CGRect(x: 40, y: 40, width: 700, height: 500)),
            AXWindowSnapshot(windowID: wMinimized, pid: 911, title: "S2 Minimized", frame: CGRect(x: 100, y: 100, width: 500, height: 400), isMinimized: true)
        ], for: 911)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Stage 2", switchToNewStage: false)
        _ = try await harness.container.stageManager.assignWindow(w1, toStageID: stage1ID)
        _ = try await harness.container.stageManager.assignWindow(w2, toStageID: stage2.id)
        _ = try await harness.container.stageManager.assignWindow(wHiddenTab, toStageID: stage2.id)
        _ = try await harness.container.stageManager.assignWindow(wMinimized, toStageID: stage2.id)

        // Simulate wHiddenTab hidden via TabStack alpha 0 on Stage 2
        harness.container.tabStackHiddenWindowIDs.insert(wHiddenTab)
        _ = harness.container.windowSpaceBridge.setWindowAlpha(0.0, for: wHiddenTab)

        let switcher = harness.container.switcherController
        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.selectWindow(wHiddenTab)

        let brought = await switcher.bringSelectedWindowToActiveStage()
        #expect(brought == wHiddenTab)
        #expect(switcher.isShowing == true)
        #expect(switcher.selectedWindowID == wHiddenTab)
        #expect(harness.container.stageManager.activeStageID == stage1ID)
        #expect(harness.container.stageManager.stage(for: stage1ID)?.windows.contains(wHiddenTab) == true)
        #expect(!harness.container.tabStackHiddenWindowIDs.contains(wHiddenTab))
        #expect(harness.container.windowSpaceBridge.getWindowAlpha(for: wHiddenTab) == 1.0)
        #expect(switcher.flattenedItems.first(where: { $0.windowID == wHiddenTab })?.isInActiveStage == true)

        // Now bring minimized window via ⌘⌥B key event
        switcher.selectWindow(wMinimized)
        #expect(switcher.handleKeyEvent(.bringHere, modifiers: [.command, .option]) == true)
        for _ in 0..<8 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(30))
        #expect(harness.container.stageManager.stage(for: stage1ID)?.windows.contains(wMinimized) == true)
        let unminimizedTarget = harness.axClient.setMinimizedHistory.contains { $0.windowID == wMinimized && $0.minimized == false }
        #expect(unminimizedTarget)
    }

    @Test("F19: ⌘1–9 jumps Stage when search is empty, types digits when non-empty, ⌘-held letters always search, and ⌘⇧4 passes through")
    func numericStageJumpCommandHeldTypingAndScreenshotPassthrough() async throws {
        let dir = try makeM3TempDir("f19_keys")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Best Docs", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2, pid: 20, bundleIdentifier: "com.apple.Terminal", appName: "Terminal", title: "Shell 2")
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [w1, w2], focusedWindowID: w1.windowID)
        try await harness.manager.bootstrap()
        let stage1 = try #require(harness.manager.stages.first)
        let stage2 = try await harness.manager.createStage(name: "Stage Two", switchToNewStage: false)
        #expect(harness.manager.activeStageID == stage1.id)

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            currentModifiers: { [.command] },
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        // 1. Screenshot shortcuts always return nil / .passThrough while Switcher is open
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        #expect(LiveSwitcherInputMonitor.translateKeyCode(21, modifiers: [.command, .shift]) == nil)
        #expect(LiveSwitcherInputMonitor.translateKeyCode(20, modifiers: [.command, .shift]) == nil)
        #expect(LiveSwitcherInputMonitor.translateKeyCode(23, modifiers: [.command, .control, .shift]) == nil)
        #expect(controller.handleEventTapSnapshot(
            EventTapEventSnapshot(kind: .keyDown, keyCode: 21, modifiers: [.command, .shift])
        ) == .passThrough)

        // 2. Empty search + ⌘2 jumps directly to Stage 2 and dismisses Switcher
        #expect(LiveSwitcherInputMonitor.translateKeyCode(19, modifiers: [.command]) == .jumpToStage(1))
        #expect(controller.handleEventTapSnapshot(
            EventTapEventSnapshot(kind: .keyDown, keyCode: 19, modifiers: [.command])
        ) == .consume)
        for _ in 0..<8 { await Task.yield() }
        try await Task.sleep(for: .milliseconds(25))
        #expect(controller.isShowing == false)
        #expect(harness.manager.activeStageID == stage2.id)

        // 3. Typing "best" while holding ⌘ (including 'b', 'w', 'f') types into search instead of running commands
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        #expect(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_W), modifiers: [.command]) == .character("w"))
        #expect(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_B), modifiers: [.command]) == .character("b"))
        #expect(controller.handleKeyEvent(.character("b"), modifiers: [.command]) == true)
        #expect(controller.handleKeyEvent(.character("e"), modifiers: [.command]) == true)
        #expect(controller.handleKeyEvent(.character("s"), modifiers: [.command]) == true)
        #expect(controller.handleKeyEvent(.character("t"), modifiers: [.command]) == true)
        #expect(controller.searchQuery == "best")
        #expect(controller.isInteractiveMode == true)
        #expect(controller.flattenedItems.map(\.windowID) == [w1.windowID])

        // 4. Non-empty search + ⌘2 types "2" into search instead of switching Stage
        #expect(controller.handleKeyEvent(.jumpToStage(1), modifiers: [.command]) == true)
        #expect(controller.isShowing == true)
        #expect(controller.searchQuery == "best2")
        #expect(harness.manager.activeStageID == stage2.id)

        // 5. ⌘F still translates to .focusSearch (preserving M3 pin) AND appends "f" when command is held
        let cmdF = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: 0,
                context: nil,
                characters: "f",
                charactersIgnoringModifiers: "f",
                isARepeat: false,
                keyCode: 3
            )
        )
        #expect(LiveSwitcherInputMonitor.translateKeyEvent(cmdF, modifiers: [.command]) == .focusSearch)
        #expect(controller.handleKeyEvent(.focusSearch, modifiers: [.command]) == true)
        #expect(controller.searchQuery == "best2f")
    }

    @Test("F19: Windowless running app appears in Open in <Stage> and bypasses App Routing rule on launch")
    func windowlessRunningAppLaunchAndAppRoutingBypass() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wSafari = WindowID(1920)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 920, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true),
            // Mail is running with 0 open windows!
            RunningApplicationDescriptor(pid: 921, bundleIdentifier: "com.apple.mail", localizedName: "Mail", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wSafari, pid: 920, title: "Home", frame: CGRect(x: 40, y: 40, width: 700, height: 500), isMain: true, isFocused: true)
        ], for: 920)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let stage1ID = try #require(harness.container.stageManager.activeStageID)
        let stage2 = try await harness.container.stageManager.createStage(name: "Comms", switchToNewStage: false)

        // Add App Routing rule routing Mail to Stage 2
        try harness.container.appRoutingRuleStore.upsertRule(
            AppRoutingRule(bundleIdentifier: "com.apple.mail", targetStageID: stage2.id, isEnabled: true)
        )

        let switcher = harness.container.switcherController
        switcher.installedAppProvider = M3FakeInstalledAppProvider([
            InstalledApplicationDescriptor(bundleIdentifier: "com.apple.Safari", name: "Safari", bundleURL: URL(fileURLWithPath: "/Applications/Safari.app")),
            InstalledApplicationDescriptor(bundleIdentifier: "com.apple.mail", name: "Mail", bundleURL: URL(fileURLWithPath: "/System/Applications/Mail.app")),
            InstalledApplicationDescriptor(bundleIdentifier: "com.openstage.macos", name: "OpenStage", bundleURL: URL(fileURLWithPath: "/Applications/OpenStage.app"))
        ])

        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        switcher.setSearchQuery("Mail")
        // Mail has 0 windows -> MUST appear in appResults; OpenStage & windowed Safari must NOT
        #expect(switcher.appResults.map(\.bundleIdentifier) == ["com.apple.mail"])
        #expect(switcher.viewModel.activeStageName == "Stage 1")

        switcher.setSearchQuery("OpenStage")
        #expect(switcher.appResults.isEmpty)

        // Launch Mail from Switcher while on Stage 1
        switcher.setSearchQuery("Mail")
        #expect(await switcher.launchApp("com.apple.mail") == true)
        #expect(harness.container.stageManager.activeStageID == stage1ID)

        // Mail opens its first window -> App Routing bypass lands it in Stage 1 instead of Stage 2!
        let wMailFirst = WindowID(1921)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMailFirst, pid: 921, title: "Inbox", frame: CGRect(x: 60, y: 60, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: 921)
        await harness.container.windowTracker.refreshAll()
        for _ in 0..<8 { await Task.yield() }
        await harness.container.stageManager.waitForPendingTrackerEvents()
        #expect(harness.container.stageManager.stage(for: stage1ID)?.windows.contains(wMailFirst) == true)
        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.contains(wMailFirst) == false)

        // Subsequent new Mail window (bypass consumed) obeys App Routing rule -> Stage 2
        let wMailSecond = WindowID(1922)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMailFirst, pid: 921, title: "Inbox", frame: CGRect(x: 60, y: 60, width: 800, height: 600)),
            AXWindowSnapshot(windowID: wMailSecond, pid: 921, title: "Compose", frame: CGRect(x: 80, y: 80, width: 600, height: 500), isMain: true, isFocused: true)
        ], for: 921)
        await harness.container.windowTracker.refreshAll()
        for _ in 0..<8 { await Task.yield() }
        await harness.container.stageManager.waitForPendingTrackerEvents()
        #expect(harness.container.stageManager.stage(for: stage2.id)?.windows.contains(wMailSecond) == true)
    }

    @Test("F19: Second Option tap unpins Keep-Open cleanly and ⌘⌥W closes without plain ⌘W conflict")
    func optionTapUnpinsKeepOpenAndCmdOptWQuickClose() async throws {
        let dir = try makeM3TempDir("f19_keepopen")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, appName: "Safari", title: "One", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2, pid: 20, appName: "Notes", title: "Two")
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [w1, w2], focusedWindowID: w1.windowID)
        try await harness.manager.bootstrap()

        let inputMonitor = FakeSwitcherInputMonitor()
        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            inputMonitor: inputMonitor,
            currentModifiers: { [.command] },
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        #expect(controller.isKeepOpenPinned == false)

        // First Option tap -> pins Keep-Open ON
        inputMonitor.emitFlagsChanged([.command, .option])
        inputMonitor.emitFlagsChanged([.command])
        #expect(controller.isKeepOpenPinned == true)
        #expect(controller.isInteractiveMode == true)

        // Second Option tap -> unpins Keep-Open OFF cleanly!
        inputMonitor.emitFlagsChanged([.command, .option])
        inputMonitor.emitFlagsChanged([.command])
        #expect(controller.isKeepOpenPinned == false)
        #expect(controller.viewModel.isKeepOpenPinned == false)
        #expect(controller.isInteractiveMode == false)

        // ⌘⌥W closes selected window; plain ⌘W types "w"
        #expect(LiveSwitcherInputMonitor.translateKeyCode(13, modifiers: [.command, .option]) == .closeWindow)
        #expect(LiveSwitcherInputMonitor.translateKeyCode(13, modifiers: [.command]) == .character("w"))
        let selectedBefore = try #require(controller.selectedWindowID)
        #expect(inputMonitor.emitKeyDown(.closeWindow, modifiers: [.command, .option]) == true)
        for _ in 0..<6 { await Task.yield() }
        #expect(harness.windowAccessibility.operations.contains(.close(selectedBefore)))
        #expect(controller.isShowing == true)
    }

    @Test("F19: Second Option tap restores release-to-commit unless user entered search interactive mode")
    func secondOptionTapUnpinsToReleaseCommitAndPreservesSearchInteractiveMode() async throws {
        let dir = try makeM3TempDir("f19_unpin_commit")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, appName: "Safari", title: "Alpha", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2, pid: 20, appName: "Notes", title: "Beta")
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [w1, w2], focusedWindowID: w1.windowID)
        try await harness.manager.bootstrap()

        let activeMods = OSAllocatedUnfairLock<ShortcutModifiers>(initialState: [.command])
        let inputMonitor = FakeSwitcherInputMonitor()
        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            inputMonitor: inputMonitor,
            currentModifiers: { activeMods.withLock { $0 } },
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        // Case A: ⌘Tab -> 1st ⌥ tap (pin) -> 2nd ⌥ tap (unpin while ⌘ held) -> release ⌘ commits & dismisses
        #expect(controller.handleShortcutAction(.showSwitcher) == true)
        #expect(controller.isShowing == true)
        #expect(controller.isInteractiveMode == false)
        let expectedTarget = try #require(controller.selectedWindowID)

        inputMonitor.emitFlagsChanged([.command, .option])
        inputMonitor.emitFlagsChanged([.command])
        #expect(controller.isKeepOpenPinned == true)
        #expect(controller.isInteractiveMode == true)

        inputMonitor.emitFlagsChanged([.command, .option])
        inputMonitor.emitFlagsChanged([.command])
        #expect(controller.isKeepOpenPinned == false)
        #expect(controller.isInteractiveMode == false)

        activeMods.withLock { $0 = [] }
        inputMonitor.emitFlagsChanged([])
        for _ in 0..<8 { await Task.yield() }
        #expect(controller.isShowing == false)
        #expect(harness.windowAccessibility.operations.contains(.focus(expectedTarget)))

        // Case B: ⌘Tab -> 1st ⌥ tap -> user types search text -> 2nd ⌥ tap does NOT discard search interactive mode
        activeMods.withLock { $0 = [.command] }
        #expect(controller.handleShortcutAction(.showSwitcher) == true)
        inputMonitor.emitFlagsChanged([.command, .option])
        inputMonitor.emitFlagsChanged([.command])
        #expect(controller.isKeepOpenPinned == true)
        #expect(controller.isInteractiveMode == true)

        #expect(controller.handleKeyEvent(.character("N"), modifiers: [.command]) == true)
        #expect(controller.searchQuery == "N")

        inputMonitor.emitFlagsChanged([.command, .option])
        inputMonitor.emitFlagsChanged([.command])
        #expect(controller.isKeepOpenPinned == false)
        #expect(controller.isInteractiveMode == true)

        activeMods.withLock { $0 = [] }
        inputMonitor.emitFlagsChanged([])
        for _ in 0..<6 { await Task.yield() }
        #expect(controller.isShowing == true)
        controller.dismiss()
    }

    @Test("F19: ⌘⌥B in interactive mode keeps Switcher open, updates Stage group, and reclaims panel key focus")
    func bringHereInInteractiveModeReclaimsPanelFocus() async throws {
        let dir = try makeM3TempDir("f19_bring_reclaim")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, appName: "Safari", title: "S1", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2, pid: 20, appName: "Notes", title: "S2")
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [w1, w2], focusedWindowID: w1.windowID)
        try await harness.manager.bootstrap()

        let stage1ID = try #require(harness.manager.activeStageID)
        let stage2 = try await harness.manager.createStage(name: "Stage 2", switchToNewStage: false)
        try await harness.manager.moveWindow(w2.windowID, toStageID: stage2.id)

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: true) == true)
        controller.selectWindow(w2.windowID, interactive: true)
        let reclaimBefore = controller.panelFocusReclaimCount

        let brought = await controller.bringSelectedWindowToActiveStage()
        #expect(brought == w2.windowID)
        #expect(controller.isShowing == true)
        #expect(controller.isInteractiveMode == true)
        #expect(controller.selectedWindowID == w2.windowID)
        #expect(harness.manager.stage(for: stage1ID)?.windows.contains(w2.windowID) == true)
        #expect(controller.flattenedItems.first(where: { $0.windowID == w2.windowID })?.isInActiveStage == true)
        #expect(controller.panelFocusReclaimCount == reclaimBefore + 1)
        #expect(controller.activePanel?.allowsKeyFocus == true)
        #expect(harness.windowAccessibility.operations.contains(.raise(w2.windowID)))
        // StageManager.moveWindow performs 1 focus during restore; bringSelectedWindowToActiveStage skips redundant focus in interactive mode
        #expect(harness.windowAccessibility.operations.filter { $0 == .focus(w2.windowID) }.count == 1)

        // Calling bringSelectedWindowToActiveStage when NOT in interactive mode does not trigger interactive panel focus reclaim
        controller.dismiss()
        #expect(controller.show(scope: .allWindows, interactive: false) == true)
        controller.selectWindow(w2.windowID, interactive: false)
        let reclaimNonInteractive = controller.panelFocusReclaimCount
        _ = await controller.bringSelectedWindowToActiveStage()
        #expect(controller.panelFocusReclaimCount == reclaimNonInteractive)
        #expect(controller.activePanel?.allowsKeyFocus == false)
        #expect(harness.windowAccessibility.operations.filter { $0 == .focus(w2.windowID) }.count == 2)
    }

    // MARK: - Feature #20: Grouping ⌘⌥G, Filters, Pre-Warm, Background Tint, Needs Attention, Panel & IME

    @Test("F20: ⌘⌥G cycles Stage / App / Display / All grouping modes")
    func cycleGroupingModesAcrossStageAppDisplayAll() async throws {
        let dir = try makeM3TempDir("f20_grouping")
        defer { try? FileManager.default.removeItem(at: dir) }

        let m1 = M3TestFixtures.makeMonitor(
            displayID: 101,
            index: 1,
            uuid: "UUID-MAIN",
            hardwareSerial: "SER001",
            appKitFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875),
            primaryDisplayHeight: 900,
            isMain: true
        )
        let m2 = M3TestFixtures.makeMonitor(
            displayID: 202,
            index: 2,
            uuid: "UUID-EXT",
            hardwareSerial: "SER002",
            appKitFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 900,
            isMain: false
        )

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "S1", frame: CGRect(x: 100, y: 100, width: 600, height: 400), displayStableKey: m1.stableKey, displayID: m1.displayID, isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2, pid: 10, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "S2", frame: CGRect(x: 1500, y: 100, width: 600, height: 400), displayStableKey: m2.stableKey, displayID: m2.displayID)
        let w3 = M2StageTestFixtures.makeTrackedWindow(id: 3, pid: 20, bundleIdentifier: "com.apple.Notes", appName: "Notes", title: "N1", frame: CGRect(x: 200, y: 100, width: 600, height: 400), displayStableKey: m1.stableKey, displayID: m1.displayID)

        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [m1, m2],
            initialWindows: [w1, w2, w3],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()
        let stage2 = try await harness.manager.createStage(name: "Work", switchToNewStage: false)
        try await harness.manager.moveWindow(w3.windowID, toStageID: stage2.id)

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(LiveSwitcherInputMonitor.translateKeyCode(UInt16(kVK_ANSI_G), modifiers: [.command, .option]) == .cycleGrouping)
        #expect(controller.show(scope: .allWindows, interactive: true) == true)
        #expect(controller.groupingMode == .byStage)
        #expect(controller.groups.count == 2)

        // Cycle -> .byApp (Safari: [w1, w2], Notes: [w3])
        #expect(controller.handleKeyEvent(.cycleGrouping, modifiers: [.command, .option]) == true)
        #expect(controller.groupingMode == .byApp)
        #expect(controller.groups.count == 2)
        #expect(controller.groups.first(where: { $0.stageName == "Safari" })?.items.count == 2)

        // Cycle -> .byDisplay (Display 1: [w1, w3], Display 2: [w2])
        #expect(controller.handleKeyEvent(.cycleGrouping, modifiers: [.command, .option]) == true)
        #expect(controller.groupingMode == .byDisplay)
        #expect(controller.groups.count == 2)
        let allHaveDisplayInfo = controller.flattenedItems.allSatisfy { $0.displayKey != nil && $0.displayName != nil }
        #expect(allHaveDisplayInfo)

        // Cycle -> .ungrouped (All: 1 group, 3 items)
        #expect(controller.handleKeyEvent(.cycleGrouping, modifiers: [.command, .option]) == true)
        #expect(controller.groupingMode == .ungrouped)
        #expect(controller.groups.count == 1)
        #expect(controller.flattenedItems.count == 3)

        // Cycle -> wraps back to .byStage
        #expect(controller.handleKeyEvent(.cycleGrouping, modifiers: [.command, .option]) == true)
        #expect(controller.groupingMode == .byStage)
    }

    @Test("F20: Visible Spaces Only, Include minimized, Current display only, Background tint & SettingsBackup roundtrip")
    func filtersBackgroundTintAndSettingsBackupRoundtrip() async throws {
        // 1. Legacy JSON backward-compatibility decode
        let legacyJSON = """
        {
          "layoutModeRawValue": "grid",
          "groupingModeRawValue": "byStage",
          "sortOrderRawValue": "mru",
          "gridColumns": 4,
          "scopeRawValue": "allWindows",
          "enableLiveThumbnails": true,
          "interceptSystemSwitcherHotKeys": true
        }
        """
        let decodedLegacy = try JSONDecoder().decode(SwitcherConfigRecord.self, from: Data(legacyJSON.utf8))
        #expect(decodedLegacy.includeMinimizedWindows == true)
        #expect(decodedLegacy.currentDisplayOnly == false)
        #expect(decodedLegacy.visibleSpacesOnly == false)
        #expect(decodedLegacy.backgroundTint == 0.45)
        #expect(decodedLegacy.keepOpenAfterRelease == false)

        // 2. WindowSpaceBridge.visibleSpaceWindowIDs filtering + fail-open when unavailable
        let skyLight = FakeSkyLightBridge(capabilities: .full)
        skyLight.configure {
            $0.managedDisplays = [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: "disp-1",
                    currentSpaceID: 10,
                    spaces: [
                        SkyLightSpaceDescriptor(spaceID: 10, type: .user),
                        SkyLightSpaceDescriptor(spaceID: 11, type: .user)
                    ]
                )
            ]
        }
        _ = skyLight.moveWindowsToManagedSpace(connectionID: 1, windowIDs: [WindowID(1)], spaceID: 10)
        _ = skyLight.moveWindowsToManagedSpace(connectionID: 1, windowIDs: [WindowID(2)], spaceID: 11)
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        #expect(spaceBridge.visibleSpaceWindowIDs(from: [WindowID(1), WindowID(2)]) == Set([WindowID(1)]))

        let unavailableBridge = WindowSpaceBridge(bridge: FakeSkyLightBridge(capabilities: .alphaOnly))
        #expect(unavailableBridge.visibleSpaceWindowIDs(from: [WindowID(1), WindowID(2)]) == nil)

        // 3. Filters & Background Tint in AppContainer + SettingsBackup round-trip
        // Default M8AppTestHarness monitors: display 101 at x:[0, 1920), display 202 at x:[1920, 4480)
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wVisible = WindowID(2001)
        let wMinimized = WindowID(2002)
        let wOtherDisplay = WindowID(2003)
        let wOtherSpace = WindowID(2004)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 930, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wVisible, pid: 930, title: "Visible", frame: CGRect(x: 50, y: 50, width: 500, height: 400), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wMinimized, pid: 930, title: "Min", frame: CGRect(x: 80, y: 80, width: 500, height: 400), isMinimized: true),
            AXWindowSnapshot(windowID: wOtherDisplay, pid: 930, title: "Side", frame: CGRect(x: 2050, y: 50, width: 500, height: 400)),
            AXWindowSnapshot(windowID: wOtherSpace, pid: 930, title: "OtherSpace", frame: CGRect(x: 100, y: 100, width: 500, height: 400))
        ], for: 930)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let switcher = harness.container.switcherController
        switcher.pointerLocationProvider = { CGPoint(x: 200, y: 200) } // inside m1
        switcher.visibleSpaceWindowIDsProvider = { _ in Set([wVisible, wMinimized, wOtherDisplay]) }

        let vm = harness.container.settingsViewModel
        vm.setSwitcherIncludeMinimized(false)
        vm.setSwitcherCurrentDisplayOnly(true)
        vm.setSwitcherVisibleSpacesOnly(true)
        vm.setSwitcherBackgroundTint(0.72)

        #expect(switcher.show(scope: .allWindows, interactive: true) == true)
        #expect(switcher.flattenedItems.map(\.windowID) == [wVisible])
        #expect(switcher.backgroundTint == 0.72)

        // Single SystemGlassView invariant preserved with adaptive background tint in light & dark mode
        #expect(countSystemGlassViewsInHierarchy(switcher.activePanel?.contentView) == 1)
        for scheme in [ColorScheme.light, .dark] {
            let hosting = NSHostingView(
                rootView: SwitcherView(viewModel: switcher.viewModel)
                    .environment(\.colorScheme, scheme)
                    .environment(\.openStageForceVisualEffectFallback, true)
            )
            hosting.frame = NSRect(x: 0, y: 0, width: 820, height: 540)
            hosting.layoutSubtreeIfNeeded()
        }

        // Export & re-import backup preserves all new fields
        let backupURL = harness.rootURL.appendingPathComponent("m3_switcher.openstagebackup", isDirectory: false)
        _ = try harness.container.settingsBackupCoordinator.exportBackup(to: backupURL)
        vm.setSwitcherIncludeMinimized(true)
        vm.setSwitcherCurrentDisplayOnly(false)
        vm.setSwitcherVisibleSpacesOnly(false)
        vm.setSwitcherBackgroundTint(0.1)

        _ = try harness.container.settingsBackupCoordinator.importBackup(from: backupURL)
        #expect(harness.container.preferencesStore.switcherIncludeMinimized == false)
        #expect(harness.container.preferencesStore.switcherCurrentDisplayOnly == true)
        #expect(harness.container.preferencesStore.switcherVisibleSpacesOnly == true)
        #expect(harness.container.preferencesStore.switcherBackgroundTint == 0.72)
        #expect(switcher.includeMinimizedWindows == false)
        #expect(switcher.currentDisplayOnly == true)
        #expect(switcher.visibleSpacesOnly == true)
        #expect(switcher.backgroundTint == 0.72)
    }

    @Test("F20: WindowThumbnailProvider bounds staleFallbackByWindowID, prewarms with TCC gate, and cancels cleanly on AppContainer shutdown")
    func thumbnailPrewarmAndBoundedStaleFallback() async throws {
        let capture = M3CountingCaptureProvider()
        let clock = MutableClock()
        let permitted = OSAllocatedUnfairLock<Bool>(initialState: false)
        let provider = WindowThumbnailProvider(
            captureProvider: capture,
            permissionCheck: { permitted.withLock { $0 } },
            configuration: WindowThumbnailConfiguration(maxCacheEntries: 2, cacheTTL: 5.0, staleTTL: 60.0),
            now: { clock.now }
        )
        let size = CGSize(width: 240, height: 150)

        // 1. Denied permission -> zero captures during prewarm
        await provider.prewarmThumbnails(windowIDs: [WindowID(1), WindowID(2), WindowID(3)], maxSize: size)
        #expect(capture.capturedWindowIDs.isEmpty)

        // 2. Granted -> caps to maxCacheEntries (2) and bounds staleFallbackByWindowID to 2
        permitted.withLock { $0 = true }
        await provider.prewarmThumbnails(windowIDs: [WindowID(1), WindowID(2), WindowID(3)], maxSize: size)
        #expect(capture.capturedWindowIDs == [WindowID(1), WindowID(2)])
        #expect(await provider.staleFallbackCount == 2)

        // Capturing Window 3 evicts Window 1 from staleFallbackByWindowID too (bounded at 2)
        _ = await provider.captureThumbnail(windowID: WindowID(3), maxSize: size)
        #expect(await provider.staleFallbackCount == 2)

        // invalidate(windowID:) & invalidateAll() clear staleFallbackByWindowID
        await provider.invalidate(windowID: WindowID(3))
        #expect(await provider.staleFallbackCount == 1)
        await provider.invalidateAll()
        #expect(await provider.staleFallbackCount == 0)

        // 3. AppContainer launch prewarm respects screen recording permission & live thumbnails toggle
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        harness.tccChecker.setScreenRecordingGranted(false)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 940, bundleIdentifier: "com.apple.Safari", localizedName: "Safari", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(9401), pid: 940, title: "Doc", frame: CGRect(x: 50, y: 50, width: 600, height: 400), isMain: true, isFocused: true)
        ], for: 940)
        await harness.container.start()
        await harness.container.windowTracker.refreshAll()
        harness.container.scheduleLaunchThumbnailPrewarmIfEligible()
        #expect(harness.container.resources.hasActiveThumbnailPrewarmTask == false)

        harness.tccChecker.setScreenRecordingGranted(true)
        _ = await harness.container.permissionsManager.refreshAll(includeAutomation: false)
        harness.container.preferencesStore.switcherEnableLiveThumbnails = true
        harness.container.scheduleLaunchThumbnailPrewarmIfEligible()
        #expect(harness.container.resources.hasActiveThumbnailPrewarmTask == true)
        harness.container.shutdown()
        #expect(harness.container.resources.hasActiveThumbnailPrewarmTask == false)
    }

    @Test("F20: Save-prompt surviving close brings window back marked Needs attention and clears on actual close")
    func needsAttentionOnSavePromptClose() async throws {
        let dir = try makeM3TempDir("f20_attention")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, appName: "Safari", title: "Clean", isFocused: true)
        let wUnsaved = M2StageTestFixtures.makeTrackedWindow(id: 2, pid: 20, appName: "TextEdit", title: "Unsaved Draft")
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [w1, wUnsaved], focusedWindowID: w1.windowID)
        try await harness.manager.bootstrap()

        let stillOpenFlag = OSAllocatedUnfairLock<Bool>(initialState: true)
        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        controller.closeVerificationDelay = .milliseconds(15)
        controller.windowCloseVerifier = { wid in
            wid == wUnsaved.windowID && stillOpenFlag.withLock { $0 }
        }
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: true) == true)
        controller.selectWindow(wUnsaved.windowID)

        await controller.closeWindow(wUnsaved.windowID)
        // Optimistically removed immediately
        #expect(!controller.flattenedItems.contains(where: { $0.windowID == wUnsaved.windowID }))

        await controller.waitForPendingCloseVerifications()
        // Returned with needsAttention == true!
        let restored = try #require(controller.flattenedItems.first(where: { $0.windowID == wUnsaved.windowID }))
        #expect(restored.needsAttention == true)

        // Snapshot refresh must keep needsAttention window visible
        harness.windowTracker.emit(.snapshotUpdated([w1, wUnsaved]))
        #expect(controller.flattenedItems.first(where: { $0.windowID == wUnsaved.windowID })?.needsAttention == true)

        // Once user resolves save prompt and window closes, needsAttention clears
        stillOpenFlag.withLock { $0 = false }
        harness.windowTracker.setWindows([w1], focusedWindowID: w1.windowID, emitSnapshot: false)
        harness.windowTracker.emit(.windowClosed(wUnsaved))
        for _ in 0..<4 { await Task.yield() }
        #expect(!controller.flattenedItems.contains(where: { $0.windowID == wUnsaved.windowID }))
    }

    @Test("F20: SwitcherPanel level >= .popUpMenu and CJK IME marked text never intercepted while ⌘-held search avoids keyEquivalent")
    func panelLevelAndCJKIMESafetyWithCommandSearch() async throws {
        let dir = try makeM3TempDir("f20_ime")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, appName: "Safari", title: "中文文档", isFocused: true)
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [w1], focusedWindowID: w1.windowID)
        try await harness.manager.bootstrap()

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: true) == true)
        let panel = try #require(controller.activePanel)
        #expect(panel.level.rawValue >= NSWindow.Level.popUpMenu.rawValue)

        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 28))
        panel.contentView?.addSubview(textView)
        #expect(panel.makeFirstResponder(textView) == true)

        // 1. Active CJK IME marked text -> processLocalEvent returns event untouched (zero interception)
        textView.setMarkedText("zhongwen", selectedRange: NSRange(location: 8, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(textView.hasMarkedText() == true)

        var dispatchedEvents: [SwitcherKeyEvent] = []
        let cmdBEvent = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: "b",
                charactersIgnoringModifiers: "b",
                isARepeat: false,
                keyCode: UInt16(kVK_ANSI_B)
            )
        )
        let imePass = LiveSwitcherInputMonitor.processLocalEvent(
            cmdBEvent,
            keyWindow: panel,
            onFlagsChanged: { _ in },
            onKeyDown: { evt, _ in
                dispatchedEvents.append(evt)
                return true
            }
        )
        #expect(imePass === cmdBEvent)
        #expect(dispatchedEvents.isEmpty)

        // 2. Unmarked text: normal typing passes through to NSTextView, while ⌘W is consumed and routed to search
        textView.unmarkText()
        #expect(textView.hasMarkedText() == false)

        let plainA = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: "a",
                charactersIgnoringModifiers: "a",
                isARepeat: false,
                keyCode: UInt16(kVK_ANSI_A)
            )
        )
        let plainPass = LiveSwitcherInputMonitor.processLocalEvent(
            plainA,
            keyWindow: panel,
            onFlagsChanged: { _ in },
            onKeyDown: { evt, _ in
                dispatchedEvents.append(evt)
                return true
            }
        )
        #expect(plainPass === plainA)
        #expect(dispatchedEvents.isEmpty)

        let cmdW = try #require(
            NSEvent.keyEvent(
                with: .keyDown,
                location: .zero,
                modifierFlags: [.command],
                timestamp: 0,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: "w",
                charactersIgnoringModifiers: "w",
                isARepeat: false,
                keyCode: UInt16(kVK_ANSI_W)
            )
        )
        let cmdWResult = LiveSwitcherInputMonitor.processLocalEvent(
            cmdW,
            keyWindow: panel,
            onFlagsChanged: { _ in },
            onKeyDown: { evt, _ in
                dispatchedEvents.append(evt)
                return true
            }
        )
        #expect(cmdWResult == nil)
        #expect(dispatchedEvents == [.character("w")])
    }

    // MARK: - Feature #21: Dynamic Switcher Hotkey Rebinding & Clean System ⌘Tab Restore

    @Test("F21: SymbolicHotKeyGuard persists original states atomically and recovers after simulated unclean crash")
    func symbolicHotKeyGuardCrashRecoveryPersistence() async throws {
        let dir = try makeM3TempDir("f21_crash")
        defer { try? FileManager.default.removeItem(at: dir) }
        let guardURL = dir.appendingPathComponent("symbolic-hotkey-guard.json", isDirectory: false)

        let driver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: false,
            .commandBacktick: true
        ])

        let session1 = SymbolicHotKeyGuard(
            driver: driver,
            observeAppTermination: false,
            persistenceURL: guardURL
        )
        _ = session1.suppress([.commandTabForward, .commandTabBackward, .commandBacktick])
        #expect(FileManager.default.fileExists(atPath: guardURL.path) == true)
        #expect(driver.currentState(.commandTabForward) == false)
        #expect(driver.currentState(.commandBacktick) == false)

        // Simulate SIGKILL by copying the persisted guard file before session1's deinit runs
        let crashSnapshot = try Data(contentsOf: guardURL)
        session1.restoreAll()
        try crashSnapshot.write(to: guardURL, options: .atomic)
        // Simulate WindowServer left with suppressed false states after crash
        _ = driver.setEnabled(.commandTabForward, enabled: false)
        _ = driver.setEnabled(.commandTabBackward, enabled: false)
        _ = driver.setEnabled(.commandBacktick, enabled: false)

        // Next launch recovers exact pre-crash states (true, false, true) and deletes journal
        let session2 = SymbolicHotKeyGuard(
            driver: driver,
            observeAppTermination: false,
            persistenceURL: guardURL
        )
        session2.recoverFromUncleanExitIfNeeded()
        #expect(driver.currentState(.commandTabForward) == true)
        #expect(driver.currentState(.commandTabBackward) == false)
        #expect(driver.currentState(.commandBacktick) == true)
        #expect(FileManager.default.fileExists(atPath: guardURL.path) == false)

        // AppContainer.start() invokes recoverFromUncleanExitIfNeeded() before HotkeyRouter starts
        let harness = M8AppTestHarness(axGranted: true, enableLiveInputHooks: true)
        defer { harness.cleanup() }
        let containerGuardURL = harness.container.paths.rootURL.appendingPathComponent("symbolic-hotkey-guard.json", isDirectory: false)
        try FileManager.default.createDirectory(at: containerGuardURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try crashSnapshot.write(to: containerGuardURL, options: .atomic)
        _ = harness.symbolicHotKeyDriver.setEnabled(.commandTabForward, enabled: false)
        harness.container.preferencesStore.switcherInterceptionEnabled = false
        await harness.container.start()
        #expect(harness.symbolicHotKeyDriver.currentState(.commandTabForward) == true)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
    }

    @Test("F21: Rebinding Switcher to ⌃Tab / ⌥Tab immediately restores system ⌘Tab, supports +Shift reverse, and prevents Carbon+EventTap double-fire")
    func dynamicRebindingRestoresSystemCmdTabAndPreventsDoubleFire() throws {
        #expect(ShortcutAction.allCases.count == 68)
        #expect(SettingsPanelID.allCases.count == 12)

        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let driver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true,
            .commandBacktick: true
        ])
        let guardObj = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false)

        let router = HotkeyRouter(
            preset: .builtIn(.openStageDefault),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: guardObj,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        defer { router.stop() }

        // Default ⌘Tab + ⌘`: all 3 symbolic IDs suppressed
        #expect(guardObj.suppressedIDs == [.commandTabForward, .commandTabBackward, .commandBacktick])
        #expect(router.holdModifiers(for: .showSwitcher) == [.command])

        // Rebind .showSwitcher -> ⌃Tab: immediately restores ⌘Tab forward/backward while keeping ⌘` guarded
        let ctrlTab = ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.control])
        router.bind(ctrlTab, to: .showSwitcher)
        #expect(guardObj.suppressedIDs == [.commandBacktick])
        #expect(driver.currentState(.commandTabForward) == true)
        #expect(driver.currentState(.commandTabBackward) == true)
        #expect(router.holdModifiers(for: .showSwitcher) == [.control])

        // ⌘Tab and ⌘⇧Tab pass through to macOS!
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command])) == .passThrough)
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command, .shift])) == .passThrough)
        #expect(dispatcher.dispatchedActions.isEmpty)

        // ⌃Tab & ⌃⇧Tab both consume and dispatch .showSwitcher (even when isSwitcherInterceptionEnabled == false!)
        router.setSwitcherInterceptionEnabled(false)
        #expect(guardObj.suppressedIDs.isEmpty)
        #expect(driver.currentState(.commandBacktick) == true)

        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.control], timestamp: 1.0)) == .consume)
        // Cross-channel Carbon callback within 80ms must be deduplicated (zero double-fire)
        #expect(carbon.trigger(combo: ctrlTab) == true)
        #expect(dispatcher.dispatchedActions == [.showSwitcher])

        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.control, .shift], timestamp: 1.2)) == .consume)
        #expect(dispatcher.dispatchedActions == [.showSwitcher, .showSwitcher])

        // Unbinding .showSwitcher leaves ⌘Tab restored
        router.unbind(.showSwitcher)
        #expect(router.holdModifiers(for: .showSwitcher) == [])
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.control], timestamp: 1.4)) == .passThrough)

        // Rebinding back to ⌘Tab with interception enabled re-suppresses ⌘Tab
        router.setSwitcherInterceptionEnabled(true)
        router.bind(ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.command]), to: .showSwitcher)
        #expect(guardObj.suppressedIDs == [.commandTabForward, .commandTabBackward, .commandBacktick])
    }

    @Test("F21: SwitcherController commits on custom hold-modifier release (⌃Tab / ⌥Tab) without false Keep-Open and handles Settings presets/reset")
    func switcherDynamicHoldModifiersAndSettingsPresets() async throws {
        let dir = try makeM3TempDir("f21_hold")
        defer { try? FileManager.default.removeItem(at: dir) }

        let w1 = M2StageTestFixtures.makeTrackedWindow(id: 1, pid: 10, appName: "Safari", title: "One", isFocused: true)
        let w2 = M2StageTestFixtures.makeTrackedWindow(id: 2, pid: 20, appName: "Notes", title: "Two")
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, initialWindows: [w1, w2], focusedWindowID: w1.windowID)
        try await harness.manager.bootstrap()

        let activeMods = OSAllocatedUnfairLock<ShortcutModifiers>(initialState: [.control])
        let boundHold = OSAllocatedUnfairLock<ShortcutModifiers>(initialState: [.control])
        let inputMonitor = FakeSwitcherInputMonitor()

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            inputMonitor: inputMonitor,
            currentModifiers: { activeMods.withLock { $0 } },
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        controller.triggerHoldModifiersProvider = { _ in boundHold.withLock { $0 } }
        defer { controller.teardown() }

        // 1. Bound to ⌃Tab: opens in quick-switch mode, releasing ⌃ commits!
        #expect(controller.handleShortcutAction(.showSwitcher) == true)
        #expect(controller.isInteractiveMode == false)
        #expect(controller.activeHoldModifiers == [.control])
        let targetAfterCtrlTab = controller.selectedWindowID
        // Repeated ⌃Tab stays quick-switch
        #expect(inputMonitor.emitKeyDown(.tab(shift: false), modifiers: [.control]) == true)
        #expect(controller.isInteractiveMode == false)
        // Releasing ⌃ commits & dismisses
        activeMods.withLock { $0 = [] }
        inputMonitor.emitFlagsChanged([])
        for _ in 0..<5 { await Task.yield() }
        #expect(controller.isShowing == false)
        #expect(targetAfterCtrlTab != nil)
        #expect(harness.windowAccessibility.operations.contains(.focus(controller.mruOrder.first!)))

        // 2. Bound to ⌥Tab: showsOptionKeepOpenHint == false, ⌥ tap-release commits without Keep-Open misfire!
        boundHold.withLock { $0 = [.option] }
        activeMods.withLock { $0 = [.option] }
        #expect(controller.handleShortcutAction(.showSwitcher) == true)
        #expect(controller.viewModel.showsOptionKeepOpenHint == false)
        #expect(controller.isKeepOpenPinned == false)
        activeMods.withLock { $0 = [] }
        inputMonitor.emitFlagsChanged([])
        for _ in 0..<5 { await Task.yield() }
        #expect(controller.isKeepOpenPinned == false)
        #expect(controller.isShowing == false)

        // 3. Bound to unmodified F12 (empty hold modifiers): opens directly in interactive mode
        boundHold.withLock { $0 = [] }
        activeMods.withLock { $0 = [] }
        #expect(controller.handleShortcutAction(.showSwitcher) == true)
        #expect(controller.isInteractiveMode == true)
        controller.dismiss()

        // 4. AppContainer + SettingsViewModel preset rebind & SettingsBackupCoordinator reset preservation
        let appHarness = M8AppTestHarness(axGranted: true, enableLiveInputHooks: true)
        defer { appHarness.cleanup() }
        appHarness.container.preferencesStore.switcherInterceptionEnabled = true
        await appHarness.container.start()

        let vm = appHarness.container.settingsViewModel
        vm.applySwitcherTriggerPreset(ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.control]))
        #expect(appHarness.container.hotkeyRouter.holdModifiers(for: .showSwitcher) == [.control])
        #expect(appHarness.symbolicHotKeyGuard.suppressedIDs == [.commandBacktick])

        // Recording .showSwitcher temporarily guards ⌘Tab, then restores on cancel
        vm.setRecordingSwitcherShortcut(true)
        #expect(appHarness.symbolicHotKeyGuard.suppressedIDs.contains(.commandTabForward))
        vm.setRecordingSwitcherShortcut(false)
        #expect(!appHarness.symbolicHotKeyGuard.suppressedIDs.contains(.commandTabForward))

        // Reset all settings restores default ⌘Tab AND preserves switcherInterceptionEnabled == true
        try appHarness.container.settingsBackupCoordinator.resetAllSettingsToDefaults()
        #expect(appHarness.container.preferencesStore.switcherInterceptionEnabled == true)
        #expect(appHarness.container.hotkeyRouter.isSwitcherInterceptionEnabled == true)
        #expect(appHarness.symbolicHotKeyGuard.suppressedIDs == [.commandTabForward, .commandTabBackward, .commandBacktick])

        // Render SwitcherSettingsPanel in both locales without errors
        for lang in [AppLanguage.english, .simplifiedChinese] {
            vm.setLanguageOverride(lang)
            let host = NSHostingView(rootView: SwitcherSettingsPanel(viewModel: vm))
            host.frame = NSRect(x: 0, y: 0, width: 640, height: 720)
            host.layoutSubtreeIfNeeded()
        }
    }

    @Test("F21: Recording .showSwitcher and .showAppWindowsSwitcher in Settings temporarily guards symbolic hotkeys and restores on stop")
    func recordingSwitcherAndAppWindowsActionsSuppressesAndRestoresGuard() async throws {
        let appHarness = M8AppTestHarness(axGranted: true, enableLiveInputHooks: true)
        defer { appHarness.cleanup() }
        appHarness.container.preferencesStore.switcherInterceptionEnabled = true
        await appHarness.container.start()

        let vm = appHarness.container.settingsViewModel

        // Rebind .showSwitcher -> ⌃Tab (restoring ⌘Tab) and unbind .showAppWindowsSwitcher (restoring ⌘`)
        vm.applySwitcherTriggerPreset(ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.control]))
        vm.setShortcutBinding(nil, for: .showAppWindowsSwitcher)
        #expect(appHarness.symbolicHotKeyGuard.suppressedIDs.isEmpty)

        // Recording .showSwitcher via action-aware API (used by ShortcutsSettingsPanel) temporarily suppresses ⌘Tab
        vm.setRecordingShortcut(true, for: .showSwitcher)
        #expect(appHarness.symbolicHotKeyGuard.suppressedIDs.contains(.commandTabForward))
        #expect(appHarness.symbolicHotKeyGuard.suppressedIDs.contains(.commandTabBackward))
        // Stop recording without binding ⌘Tab -> restores ⌘Tab
        vm.setRecordingShortcut(false, for: .showSwitcher)
        #expect(!appHarness.symbolicHotKeyGuard.suppressedIDs.contains(.commandTabForward))
        #expect(!appHarness.symbolicHotKeyGuard.suppressedIDs.contains(.commandTabBackward))

        // Recording .showAppWindowsSwitcher via action-aware API temporarily suppresses ⌘`
        vm.setRecordingShortcut(true, for: .showAppWindowsSwitcher)
        #expect(appHarness.symbolicHotKeyGuard.suppressedIDs.contains(.commandBacktick))
        vm.setRecordingShortcut(false, for: .showAppWindowsSwitcher)
        #expect(!appHarness.symbolicHotKeyGuard.suppressedIDs.contains(.commandBacktick))

        // Recording unrelated action leaves symbolic guard untouched
        vm.setRecordingShortcut(true, for: .showSnapWheel)
        #expect(appHarness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
        vm.setRecordingShortcut(false, for: .showSnapWheel)
        #expect(appHarness.symbolicHotKeyGuard.suppressedIDs.isEmpty)

        // Render ShortcutsSettingsPanel cleanly
        let host = NSHostingView(rootView: ShortcutsSettingsPanel(viewModel: vm))
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 720)
        host.layoutSubtreeIfNeeded()
    }

    @Test("F21: HotkeyRouter.unbind on sparse preset without Switcher entries disables ⌘Tab/⌘` interception and unsuppresses guard")
    func unbindOnSparsePresetDisablesSwitcherAndUnsuppressesGuard() throws {
        let dispatcher = RecordingActionDispatcher()
        let carbon = FakeCarbonHotKeyRegister()
        let tap = FakeEventTapManager()
        let driver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true,
            .commandBacktick: true
        ])
        let guardObj = SymbolicHotKeyGuard(driver: driver, observeAppTermination: false)
        let sparsePreset = ShortcutPreset(id: "sparse", name: "Sparse", bindings: [])

        let router = HotkeyRouter(
            preset: sparsePreset,
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: guardObj,
            actionDispatcher: dispatcher
        )
        try router.start(enableEventTap: true, interceptSwitcherHotKeys: true)
        defer { router.stop() }

        // Initially sparse preset falls back to ⌘Tab & ⌘`
        #expect(guardObj.suppressedIDs == [.commandTabForward, .commandTabBackward, .commandBacktick])

        // Explicit unbind on sparse preset records disabled binding so ⌘Tab passes through & guard restores
        router.unbind(.showSwitcher)
        #expect(router.holdModifiers(for: .showSwitcher) == [])
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_Tab), modifiers: [.command])) == .passThrough)
        #expect(guardObj.suppressedIDs == [.commandBacktick])
        #expect(driver.currentState(.commandTabForward) == true)
        #expect(driver.currentState(.commandTabBackward) == true)

        router.unbind(.showAppWindowsSwitcher)
        #expect(router.holdModifiers(for: .showAppWindowsSwitcher) == [])
        #expect(tap.emit(EventTapEventSnapshot(kind: .keyDown, keyCode: UInt16(kVK_ANSI_Grave), modifiers: [.command])) == .passThrough)
        #expect(guardObj.suppressedIDs.isEmpty)
        #expect(driver.currentState(.commandBacktick) == true)
        #expect(dispatcher.dispatchedActions.isEmpty)
    }
}
