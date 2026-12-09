import AppKit
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os
import SwiftUI
import Testing

private final class SuspendingAttachAXClient: AXClientProviding, @unchecked Sendable {
    private struct State: Sendable {
        var windowsByPID: [pid_t: [AXWindowSnapshot]] = [:]
        var attachedPIDs: Set<pid_t> = []
        var pausePID: pid_t?
        var enteredContinuation: CheckedContinuation<Void, Never>?
        var enteredFired: Bool = false
        var releaseContinuation: CheckedContinuation<Void, Never>?
        var releaseArmed: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setWindows(_ windows: [AXWindowSnapshot], for pid: pid_t) {
        lock.withLock { $0.windowsByPID[pid] = windows }
    }

    func armAttachPause(for pid: pid_t) {
        lock.withLock { state in
            state.pausePID = pid
            state.enteredFired = false
            state.releaseArmed = false
        }
    }

    func waitUntilAttachEntered() async {
        await withCheckedContinuation { cont in
            let already = lock.withLock { state -> Bool in
                if state.enteredFired { return true }
                state.enteredContinuation = cont
                return false
            }
            if already { cont.resume() }
        }
    }

    func releaseAttach() {
        let cont = lock.withLock { state -> CheckedContinuation<Void, Never>? in
            state.releaseArmed = true
            let c = state.releaseContinuation
            state.releaseContinuation = nil
            return c
        }
        cont?.resume()
    }

    func attachedPIDs() -> Set<pid_t> {
        lock.withLock { $0.attachedPIDs }
    }

    func isProcessTrusted() -> Bool { true }
    func enumerateWindows(pid: pid_t) throws -> [AXWindowSnapshot] {
        lock.withLock { $0.windowsByPID[pid] ?? [] }
    }
    func readWindowSnapshot(pid: pid_t, windowID: WindowID) throws -> AXWindowSnapshot? {
        lock.withLock { $0.windowsByPID[pid]?.first { $0.windowID == windowID } }
    }
    func readFocusedWindowID(pid: pid_t) throws -> WindowID? {
        lock.withLock { $0.windowsByPID[pid]?.first(where: \.isFocused)?.windowID }
    }
    func setWindowFrame(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect { frame }
    func raiseWindow(pid: pid_t, windowID: WindowID) throws {}
    func focusWindow(pid: pid_t, windowID: WindowID) throws {}
    func closeWindow(pid: pid_t, windowID: WindowID) throws {}
    func isEnhancedUserInterfaceEnabled(pid: pid_t) throws -> Bool { false }
    func setEnhancedUserInterfaceEnabled(_ enabled: Bool, pid: pid_t) throws {}

    func attachObserver(pid: pid_t, onEvent: @escaping @Sendable (AXObserverNotificationEvent) -> Void) throws {
        let shouldPause = lock.withLock { state -> Bool in
            if state.pausePID == pid {
                state.pausePID = nil
                state.enteredFired = true
                let entered = state.enteredContinuation
                state.enteredContinuation = nil
                entered?.resume()
                return !state.releaseArmed
            }
            return false
        }
        if shouldPause {
            let sem = DispatchSemaphore(value: 0)
            Task.detached {
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    let alreadyReleased = self.lock.withLock { state -> Bool in
                        if state.releaseArmed { return true }
                        state.releaseContinuation = cont
                        return false
                    }
                    if alreadyReleased { cont.resume() }
                }
                sem.signal()
            }
            sem.wait()
        }
        lock.withLock { _ = $0.attachedPIDs.insert(pid) }
    }

    func detachObserver(pid: pid_t) throws {
        lock.withLock { _ = $0.attachedPIDs.remove(pid) }
    }

    func resolveWindowIDFromRemoteToken(_ token: Data) -> WindowID? { nil }
}

private final class MutatingOnAutomationTCCChecker: TCCPermissionChecking, @unchecked Sendable {
    private struct State: Sendable {
        var ax: Bool = false
        var sr: Bool = false
        var automation: TCCPermissionStatus = .notDetermined
        var onAutomationPrompt: (@Sendable () -> Void)?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setOnAutomationPrompt(_ handler: @escaping @Sendable () -> Void) {
        lock.withLock { $0.onAutomationPrompt = handler }
    }

    func grantAXAndSR() {
        lock.withLock {
            $0.ax = true
            $0.sr = true
        }
    }

    func checkAccessibility(prompt: Bool) -> Bool { lock.withLock { $0.ax } }
    func checkScreenRecording() -> Bool { lock.withLock { $0.sr } }
    func requestScreenRecording() -> Bool { lock.withLock { $0.sr } }
    func checkAutomation(bundleIdentifier: String, prompt: Bool) async -> TCCPermissionStatus {
        let hook = lock.withLock { state -> (@Sendable () -> Void)? in
            state.automation = .granted
            return prompt ? state.onAutomationPrompt : nil
        }
        hook?()
        return .granted
    }
    func openSystemSettings(for kind: TCCPermissionKind) {}
}

@Suite("Tier 5 Adversarial Hardening & Regression Suite (GAP-01..GAP-13 & Obs #15)")
@MainActor
struct Tier5AdversarialHardeningTests {
    private func findHostingView<V: View>(ofType _: V.Type, in root: NSView?) -> NSHostingView<V>? {
        guard let root else { return nil }
        if let match = root as? NSHostingView<V> {
            return match
        }
        for subview in root.subviews {
            if let match = findHostingView(ofType: V.self, in: subview) {
                return match
            }
        }
        return nil
    }

    private func makeMonitor(
        displayID: CGDirectDisplayID = 101,
        frame: CGRect = CGRect(x: 0, y: 0, width: 1920, height: 1080),
        visibleFrame: CGRect = CGRect(x: 0, y: 25, width: 1920, height: 1055),
        stableKey: String = "disp-main-101"
    ) -> MonitorSnapshot {
        MonitorSnapshot(
            displayID: displayID,
            fingerprint: DisplayFingerprint(displayUUID: stableKey, hardwareSerial: "101", vendorID: 1, modelID: 1),
            index: 1,
            localizedName: "Main Display",
            nickname: nil,
            frame: frame,
            visibleFrame: visibleFrame,
            safeAreaFrame: visibleFrame,
            appKitFrame: frame,
            appKitVisibleFrame: visibleFrame,
            appKitSafeAreaFrame: visibleFrame,
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: true,
            mirroredMasterDisplayID: nil
        )
    }

    @Test("GAP-01a: HotkeyRouter enforces eventTapManager.isRunning in start(enableEventTap: false) and setSwitcherInterceptionEnabled(_:)")
    func gap01HotkeyRouterEnforcesEventTapRunningGate() throws {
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
            preset: .builtIn(.minimal),
            carbonManager: carbon,
            eventTapManager: tap,
            symbolicHotKeyGuard: guardObj,
            actionDispatcher: dispatcher
        )

        // Carbon-fallback start with interceptSwitcherHotKeys=true must NEVER suppress when EventTap isn't running.
        try router.start(enableEventTap: false, interceptSwitcherHotKeys: true)
        #expect(tap.isRunning == false)
        #expect(guardObj.suppressedIDs.isEmpty)
        #expect(driver.setCalls.filter { !$0.enabled }.isEmpty)

        // Calling setSwitcherInterceptionEnabled(true) directly while EventTap is stopped must keep guard unsuppressed.
        router.setSwitcherInterceptionEnabled(true)
        #expect(guardObj.suppressedIDs.isEmpty)
        #expect(driver.setCalls.filter { !$0.enabled }.isEmpty)
        #expect(driver.currentState(.commandTabForward) == true)

        router.stop()
    }

    @Test("GAP-01b & GAP-12: Zero suppress pulse on SettingsViewModel/Backup apply and clean rollback pruning customShortcutPresets")
    func gap01AndGap12BackupRollbackAndZeroPulse() async throws {
        let harness = M8AppTestHarness(axGranted: false, enableLiveInputHooks: true)
        defer { harness.cleanup() }

        await harness.container.start()
        #expect(harness.container.hotkeyRouter.isStarted)
        #expect(!harness.eventTapManager.isRunning)
        #expect(harness.symbolicHotKeyDriver.setCalls.filter { !$0.enabled }.isEmpty)

        // 1. SettingsViewModel toggle while AX is denied produces ZERO suppress calls.
        harness.container.settingsViewModel.setSwitcherInterceptionEnabled(true)
        #expect(harness.symbolicHotKeyDriver.setCalls.filter { !$0.enabled }.isEmpty)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
        #expect(!harness.container.hotkeyRouter.isSwitcherInterceptionEnabled)

        // 2. Forward apply with interceptSystemSwitcherHotKeys == true produces ZERO suppress calls.
        var forwardDoc = harness.container.settingsBackupCoordinator.makeBackupDocument(appVersion: "1.0.0")
        forwardDoc.generalPreferences.switcherConfig.interceptSystemSwitcherHotKeys = true
        try harness.container.settingsBackupCoordinator.applyBackupDocument(forwardDoc)
        #expect(harness.symbolicHotKeyDriver.setCalls.filter { !$0.enabled }.isEmpty)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)

        // 3. Failed rollback (using a failing SavedSetupLibrary directory) prunes rogue customShortcutPresets & keeps guard unsuppressed.
        let roguePreset = ShortcutPresetBackupRecord(
            id: "rogue-custom",
            name: "Rogue Custom",
            bindings: [],
            gestureBindings: []
        )
        var badDoc = forwardDoc
        badDoc.customShortcutPresets = [roguePreset]
        badDoc.savedSetups = [SavedSetupRecord(id: UUID(), name: "Trigger Write", stages: [])]

        // Make savedSetups path a regular file so step 10 (`savedSetupLibrary.save`) throws after step 4 (`saveCustomPreset`).
        try FileManager.default.removeItem(at: harness.paths.savedSetupsDirectory)
        try Data("blocker".utf8).write(to: harness.paths.savedSetupsDirectory)
        defer {
            try? FileManager.default.removeItem(at: harness.paths.savedSetupsDirectory)
        }

        #expect(throws: Error.self) {
            try harness.container.settingsBackupCoordinator.applyBackupDocument(badDoc)
        }
        #expect(harness.symbolicHotKeyDriver.setCalls.filter { !$0.enabled }.isEmpty)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
        #expect(!harness.container.shortcutPresetStore.loadCustomPresets().contains { $0.id == "rogue-custom" })

        // 4. resetAllSettingsToDefaults clears displayModeOverrides and fires onWorkspaceRestoreConfigurationChanged.
        harness.container.windowBehaviorRules.setDisplayModeOverride(.bentoBox, forDisplayStableKey: "disp-main-101")
        #expect(harness.container.windowBehaviorRules.allDisplayModeOverrides().isEmpty == false)
        harness.container.preferencesStore.workspaceLaunchMissingApps = false
        try harness.container.settingsBackupCoordinator.resetAllSettingsToDefaults()
        #expect(harness.container.windowBehaviorRules.allDisplayModeOverrides().isEmpty)
        #expect(harness.container.workspaceRestoreEngine.configuration.launchMissingApps == true)
    }

    @Test("GAP-02: Hung PID in AXUnresponsiveProcessCooldown throws processInCooldown without draining AXReadBudget for healthy PIDs")
    func gap02CooldownShortCircuitsBeforeReadBudget() async throws {
        let clock = MutableClock()
        let cooldown = AXUnresponsiveProcessCooldown(
            failureThreshold: 1,
            baseCooldown: 30.0,
            maxCooldown: 60.0,
            now: { clock.now }
        )
        let registry = AppAXThreadRegistry(cooldown: cooldown, observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let budget = AXReadBudget(
            tickDuration: 60.0,
            maxReadsPerPIDPerTick: 10,
            maxGlobalReadsPerTick: 2,
            now: { clock.now }
        )
        let axClient = FakeAXClient()
        axClient.setEnumerateError(.cannotComplete(999), for: 999)
        axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(10001), pid: 1000, title: "Healthy", frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        ], for: 1000)

        let coordinator = EnhancedUITransactionCoordinator(axClient: axClient, scheduler: registry)
        let accessibility = WindowAccessibility(
            axClient: axClient,
            scheduler: registry,
            enhancedUICoordinator: coordinator,
            readBudget: budget
        )

        // First call consumes 1 global read and fails with cannotComplete -> triggers cooldown.
        await #expect(throws: AXClientError.cannotComplete(999)) {
            _ = try await accessibility.enumerateWindows(pid: 999)
        }

        // Subsequent 10 calls on hung PID 999 must throw processInCooldown WITHOUT consuming the remaining global read.
        for _ in 0..<10 {
            do {
                _ = try await accessibility.enumerateWindows(pid: 999)
                Issue.record("Expected processInCooldown for hung PID 999")
            } catch let error as AXClientError {
                guard case .processInCooldown(pid: 999, retryAfter: _) = error else {
                    Issue.record("Expected processInCooldown, got \(error)")
                    return
                }
            }
        }

        // Healthy PID 1000 must still have budget available and succeed.
        let healthy = try await accessibility.enumerateWindows(pid: 1000)
        #expect(healthy.map(\.windowID) == [WindowID(10001)])
    }

    @Test("GAP-03: withCompositorFrozen and withCompositorFrozenAsync do not call thawCompositor when freeze acquisition fails")
    nonisolated func gap03WithCompositorFrozenGuardsUnbalancedThaw() async {
        let skyLight = FakeSkyLightBridge()
        skyLight.configure { $0.failMainConnection = true }
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)

        // Sync wrapper: initial freeze fails -> concurrent freeze acquired inside body must remain frozen after body exits.
        spaceBridge.withCompositorFrozen {
            skyLight.configure { $0.failMainConnection = false }
            #expect(spaceBridge.freezeCompositor() == true)
            #expect(spaceBridge.isCompositorFrozen == true)
        }
        #expect(spaceBridge.isCompositorFrozen == true)
        #expect(skyLight.snapshot().reenableUpdateCount == 0)
        #expect(spaceBridge.thawCompositor() == true)
        #expect(spaceBridge.isCompositorFrozen == false)
        #expect(skyLight.snapshot().reenableUpdateCount == 1)

        // Async wrapper: same invariant.
        skyLight.configure { $0.failMainConnection = true }
        await spaceBridge.withCompositorFrozenAsync {
            skyLight.configure { $0.failMainConnection = false }
            #expect(spaceBridge.freezeCompositor() == true)
            #expect(spaceBridge.isCompositorFrozen == true)
        }
        #expect(spaceBridge.isCompositorFrozen == true)
        #expect(skyLight.snapshot().reenableUpdateCount == 1)
        #expect(spaceBridge.thawCompositor() == true)
        #expect(spaceBridge.isCompositorFrozen == false)
    }

    @Test("GAP-04: NativeSpaceCoordinator.isFrameConverged enforces symmetric actual.size vs expected.size bound on cache hits")
    func gap04NativeSpaceCoordinatorCachedSizeDriftRejected() {
        let skyLight = FakeSkyLightBridge()
        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        let policy = TerminalGridQuantizationPolicy(
            standardOriginTolerance: 6.0,
            standardSizeTolerance: 6.0,
            gridOriginTolerance: 4.0,
            defaultGridCellSize: CGSize(width: 10.0, height: 20.0)
        )
        let coordinator = NativeSpaceCoordinator(spaceBridge: spaceBridge, quantizationPolicy: policy)
        let wid = WindowID(777)

        // Step 1: standard window within 6pt tolerance -> converges & caches.
        let expected1 = CGRect(x: 100, y: 100, width: 800, height: 600)
        let actual1 = CGRect(x: 100, y: 100, width: 806, height: 600)
        #expect(coordinator.isFrameConverged(actual: actual1, expected: expected1, bundleIdentifier: "com.apple.Safari", windowID: wid) == true)

        // Step 2: target shifts -5pt, observed shifts +5pt -> delta between actual2(811) and expected2(795) is 16pt > 6pt!
        let expected2 = CGRect(x: 100, y: 100, width: 795, height: 600)
        let actual2 = CGRect(x: 100, y: 100, width: 811, height: 600)
        #expect(coordinator.isFrameConverged(actual: actual2, expected: expected2, bundleIdentifier: "com.apple.Safari", windowID: wid) == false)

        // Step 3: character-grid app exceeding cellSize (10pt) via two-step drift must also return false.
        let termID = WindowID(778)
        let tExpected1 = CGRect(x: 100, y: 100, width: 800, height: 600)
        let tActual1 = CGRect(x: 100, y: 100, width: 808, height: 600)
        #expect(coordinator.isFrameConverged(actual: tActual1, expected: tExpected1, bundleIdentifier: "com.apple.Terminal", windowID: termID, cellSize: CGSize(width: 10, height: 20)) == true)

        let tExpected2 = CGRect(x: 100, y: 100, width: 796, height: 600)
        let tActual2 = CGRect(x: 100, y: 100, width: 810, height: 600) // delta = 14 > 10
        #expect(coordinator.isFrameConverged(actual: tActual2, expected: tExpected2, bundleIdentifier: "com.apple.Terminal", windowID: termID, cellSize: CGSize(width: 10, height: 20)) == false)
    }

    @Test("GAP-06: WindowTracker.stop() racing mid-start() detaches in-flight observers and never overwrites windows")
    func gap06WindowTrackerStopRaceMidStart() async {
        let suspendingAX = SuspendingAttachAXClient()
        suspendingAX.setWindows([
            AXWindowSnapshot(windowID: WindowID(1021), pid: 102, title: "Raced", frame: CGRect(x: 0, y: 0, width: 500, height: 400), isFocused: true)
        ], for: 102)
        suspendingAX.armAttachPause(for: 102)

        let appProvider = FakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 102, bundleIdentifier: "com.race.app", localizedName: "RaceApp", isRegularActivationPolicy: true, isActive: true)
        ])
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let topology = FakeDisplayTopologyProvider(monitors: [makeMonitor()])
        let coordinator = WindowInventoryCoordinator(
            axClient: suspendingAX,
            scheduler: registry,
            topologyProvider: topology,
            appProvider: appProvider,
            closeVerifier: FakeWindowCloseVerifier()
        )
        let authority = AXObserverLifecycleAuthority(axClient: suspendingAX, scheduler: registry)
        let tracker = WindowTracker(
            coordinator: coordinator,
            observerAuthority: authority,
            topologyProvider: topology,
            appProvider: appProvider,
            observeWorkspaceNotifications: false
        )

        let startTask = Task { @MainActor in
            await tracker.start()
        }

        await suspendingAX.waitUntilAttachEntered()
        await tracker.stop()
        suspendingAX.releaseAttach()
        await startTask.value

        #expect(tracker.isTracking == false)
        #expect(authority.attachedPIDs().isEmpty)
        #expect(suspendingAX.attachedPIDs().isEmpty)
        #expect(tracker.windows.isEmpty)
    }

    @Test("GAP-07: LiquidGlassPanel sets isReleasedWhenClosed=false and all 6 overlays reuse existing NSHostingView across updates")
    func gap07OverlaysSetReleasedWhenClosedFalseAndReuseHostingView() {
        let primaryHeight: CGFloat = 1080
        let monitor = makeMonitor(frame: CGRect(x: 0, y: 0, width: 1920, height: 1080), visibleFrame: CGRect(x: 0, y: 25, width: 1920, height: 1055))

        // 1. SnapOverlayController
        let snap = SnapOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        snap.showPreview(zone: .leftHalf, on: monitor, primaryDisplayHeight: primaryHeight)
        let snapPanel = snap.activePanel!
        #expect(snapPanel.isReleasedWhenClosed == false)
        let snapHost1 = findHostingView(ofType: SnapOverlayView.self, in: snapPanel.contentView)!
        snap.showPreview(zone: .rightHalf, on: monitor, primaryDisplayHeight: primaryHeight)
        let snapHost2 = findHostingView(ofType: SnapOverlayView.self, in: snap.activePanel!.contentView)!
        #expect(ObjectIdentifier(snapHost1) == ObjectIdentifier(snapHost2))
        #expect(snapHost2.rootView.model.zone == .rightHalf)
        snap.dismiss()

        // 2. BSPInsertionOverlayController
        let insertion = BSPInsertionOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        insertion.showInsertion(targetLeafCGFrame: CGRect(x: 0, y: 25, width: 1000, height: 800), axis: .horizontal, slot: .first, primaryDisplayHeight: primaryHeight)
        let insPanel = insertion.activePanel!
        #expect(insPanel.isReleasedWhenClosed == false)
        let insHost1 = findHostingView(ofType: BSPInsertionOverlayView.self, in: insPanel.contentView)!
        insertion.showInsertion(targetLeafCGFrame: CGRect(x: 0, y: 25, width: 1000, height: 800), axis: .vertical, slot: .second, primaryDisplayHeight: primaryHeight)
        let insHost2 = findHostingView(ofType: BSPInsertionOverlayView.self, in: insertion.activePanel!.contentView)!
        #expect(ObjectIdentifier(insHost1) == ObjectIdentifier(insHost2))
        #expect(insHost2.rootView.model.axis == .vertical)
        insertion.dismiss()

        // 3. BSPResizeGhostOverlayController
        let ghost = BSPResizeGhostOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        ghost.showGhostRects([CGRect(x: 0, y: 25, width: 800, height: 800)], primaryDisplayHeight: primaryHeight, labels: ["A"])
        let ghostPanel = ghost.activePanels[0]
        #expect(ghostPanel.isReleasedWhenClosed == false)
        let ghostHost1 = findHostingView(ofType: BSPResizeGhostView.self, in: ghostPanel.contentView)!
        ghost.showGhostRects([CGRect(x: 0, y: 25, width: 900, height: 800)], primaryDisplayHeight: primaryHeight, labels: ["B"])
        let ghostHost2 = findHostingView(ofType: BSPResizeGhostView.self, in: ghost.activePanels[0].contentView)!
        #expect(ObjectIdentifier(ghostHost1) == ObjectIdentifier(ghostHost2))
        #expect(ghostHost2.rootView.model.label == "B")
        ghost.dismiss()

        // 4. BSPResizeOverlayController
        let resize = BSPResizeOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        let splitID = UUID()
        let handle = TileSplitHandle(
            splitID: splitID,
            axis: .horizontal,
            ratio: 0.5,
            containerFrame: CGRect(x: 0, y: 25, width: 1000, height: 800),
            dividerFrame: CGRect(x: 495, y: 25, width: 10, height: 800),
            firstFrame: CGRect(x: 0, y: 25, width: 495, height: 800),
            secondFrame: CGRect(x: 505, y: 25, width: 495, height: 800)
        )
        resize.showHandles([handle], primaryDisplayHeight: primaryHeight)
        let resizePanel = resize.activePanels[splitID]!
        #expect(resizePanel.isReleasedWhenClosed == false)
        let resizeHost1 = findHostingView(ofType: BSPResizeHandleView.self, in: resizePanel.contentView)!
        _ = resize.updateDrag(splitID: splitID, cgDelta: CGSize(width: 100, height: 0))
        let resizeHost2 = findHostingView(ofType: BSPResizeHandleView.self, in: resize.activePanels[splitID]!.contentView)!
        #expect(ObjectIdentifier(resizeHost1) == ObjectIdentifier(resizeHost2))
        #expect(resizeHost2.rootView.model.isDragging == true)
        resize.dismiss()

        // 5. DisplayIdentifyOverlayController
        let topology = FakeDisplayTopologyProvider(monitors: [monitor])
        let identify = DisplayIdentifyOverlayController(topologyProvider: topology, forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        identify.show(duration: .seconds(5))
        let idPanel = identify.activePanels[101]!
        #expect(idPanel.isReleasedWhenClosed == false)
        let idHost1 = findHostingView(ofType: DisplayIdentifyBadgeView.self, in: idPanel.contentView)!
        identify.refreshIfShowing()
        let idHost2 = findHostingView(ofType: DisplayIdentifyBadgeView.self, in: identify.activePanels[101]!.contentView)!
        #expect(ObjectIdentifier(idHost1) == ObjectIdentifier(idHost2))
        identify.dismiss()

        // 6. PresetPaneTabOverlayController
        let paneID = UUID()
        let preset = BentoPreset(
            name: "Single",
            rootNode: .pane(id: paneID, title: "Main", pinnedBundleIDs: [], activeTabIndex: 0)
        )
        let solver = BentoLayoutSolver(defaultTabBarHeight: 28)
        let solved = solver.solve(preset: preset, in: CGRect(x: 0, y: 25, width: 1000, height: 800), gap: 0, paneStates: solver.initialPaneStates(for: preset))
        let tabOverlay = PresetPaneTabOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
        tabOverlay.show(layout: solved, primaryDisplayHeight: primaryHeight)
        let tabPanel = tabOverlay.activePanels[paneID]!
        #expect(tabPanel.isReleasedWhenClosed == false)
        let tabHost1 = findHostingView(ofType: PresetPaneTabOverlayView.self, in: tabPanel.contentView)!
        tabOverlay.setDropHighlight(.mergeTab, forPane: paneID)
        let tabHost2 = findHostingView(ofType: PresetPaneTabOverlayView.self, in: tabOverlay.activePanels[paneID]!.contentView)!
        #expect(ObjectIdentifier(tabHost1) == ObjectIdentifier(tabHost2))
        #expect(tabHost2.rootView.model.dropHighlight == .mergeTab)
        tabOverlay.dismiss()
    }

    @Test("GAP-08: PermissionsManager.requestAutomation refreshes AX and Screen Recording post-await")
    func gap08RequestAutomationRefreshesAXAndScreenRecording() async {
        let checker = MutatingOnAutomationTCCChecker()
        checker.setOnAutomationPrompt {
            checker.grantAXAndSR()
        }
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)
        #expect(manager.snapshot.accessibility == .notDetermined)
        #expect(manager.snapshot.screenRecording == .notDetermined)

        let status = await manager.requestAutomation()
        #expect(status == .granted)
        #expect(manager.snapshot.automation == .granted)
        #expect(manager.snapshot.accessibility == .granted)
        #expect(manager.snapshot.screenRecording == .granted)
    }

    @Test("GAP-09 & GAP-10: Switcher activeApp preview, gridColumns sync, live thumbnail gating, trackpad toggle & workspace restore config")
    func gap09AndGap10SwitcherTrackpadAndWorkspaceWiring() async throws {
        let harness = M8AppTestHarness(axGranted: true, enableLiveInputHooks: true)
        defer { harness.cleanup() }

        let wid1 = WindowID(8801)
        let wid2 = WindowID(8802)
        let wid3 = WindowID(8803)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 801, bundleIdentifier: "com.example.focused", localizedName: "FocusedApp", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 802, bundleIdentifier: "com.example.other", localizedName: "OtherApp", isRegularActivationPolicy: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid1, pid: 801, title: "Focused 1", frame: CGRect(x: 0, y: 25, width: 600, height: 400), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wid2, pid: 801, title: "Focused 2", frame: CGRect(x: 100, y: 25, width: 600, height: 400), isMain: false, isFocused: false)
        ], for: 801)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid3, pid: 802, title: "Other", frame: CGRect(x: 200, y: 25, width: 600, height: 400), isMain: true, isFocused: true)
        ], for: 802)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        // GAP-09a: Switcher preview with .activeApp populates active app's windows (not empty nil/nil).
        harness.container.preferencesStore.switcherDefaultScope = .activeApp
        harness.container.settingsViewModel.callbacks.onShowSwitcherPreview?()
        #expect(harness.container.switcherController.isShowing == true)
        #expect(Set(harness.container.switcherController.flattenedItems.map(\.windowID)) == Set([wid1, wid2]))
        await harness.container.switcherController.waitForPendingThumbnails()
        harness.container.switcherController.dismiss()

        // GAP-09b: setSwitcherGridColumns(2) syncs SwitcherController.gridColumns & vertical nav step.
        harness.container.settingsViewModel.setSwitcherGridColumns(2)
        #expect(harness.container.switcherController.gridColumns == 2)
        #expect(harness.container.switcherController.viewModel.gridColumns == 2)
        harness.container.preferencesStore.switcherDefaultScope = .allWindows
        harness.container.settingsViewModel.setSwitcherGroupingMode(.ungrouped)
        harness.container.settingsViewModel.setSwitcherLayoutMode(.grid)
        _ = harness.container.switcherController.show(scope: .allWindows, interactive: true)
        let items = harness.container.switcherController.flattenedItems
        #expect(items.count == 3)
        harness.container.switcherController.selectWindow(items[0].windowID, interactive: true)
        harness.container.switcherController.moveSelectionVertically(deltaRows: 1)
        // With 2 columns, row 0 = [0, 1], row 1 = [2], so moving down 1 row from index 0 lands on index 2!
        #expect(harness.container.switcherController.selectedWindowID == items[2].windowID)
        await harness.container.switcherController.waitForPendingThumbnails()
        harness.container.switcherController.dismiss()
        for _ in 0..<5 {
            await Task.yield()
        }
        await harness.container.switcherController.waitForPendingThumbnails()

        // GAP-10a: Cancelled-task race guard (immediate show -> dismiss never invokes captureThumbnail)
        // and disabling switcherEnableLiveThumbnails skips captureThumbnail calls.
        let switcherThumbSize = harness.container.switcherController.thumbnailMaxSize
        let callsBeforeCancelledShow = harness.thumbnailProvider.requestedCaptures.filter { $0.maxSize == switcherThumbSize }.count
        _ = harness.container.switcherController.show(scope: .allWindows, interactive: true)
        harness.container.switcherController.dismiss()
        for _ in 0..<5 {
            await Task.yield()
        }
        await harness.container.switcherController.waitForPendingThumbnails()
        let callsAfterCancelledShow = harness.thumbnailProvider.requestedCaptures.filter { $0.maxSize == switcherThumbSize }.count
        #expect(callsAfterCancelledShow == callsBeforeCancelledShow)

        let callsBefore = callsAfterCancelledShow
        harness.container.preferencesStore.switcherEnableLiveThumbnails = false
        harness.container.settingsViewModel.callbacks.onSwitcherPreferencesChanged?()
        #expect(harness.container.switcherController.enableLiveThumbnails == false)
        _ = harness.container.switcherController.show(scope: .allWindows, interactive: true)
        await harness.container.switcherController.waitForPendingThumbnails()
        let callsAfter = harness.thumbnailProvider.requestedCaptures.filter { $0.maxSize == switcherThumbSize }.count
        #expect(callsAfter == callsBefore)
        #expect(harness.container.switcherController.thumbnails.isEmpty)
        harness.container.switcherController.dismiss()

        // GAP-10b: trackpadGesturesEnabled toggle starts/stops rawTrackpadGestureMonitor when live hooks + AX are active.
        #expect(harness.container.rawTrackpadGestureMonitor.isRunning == true)
        harness.container.settingsViewModel.setTrackpadGesturesEnabled(false)
        #expect(harness.container.rawTrackpadGestureMonitor.isRunning == false)
        harness.container.settingsViewModel.setTrackpadGesturesEnabled(true)
        #expect(harness.container.rawTrackpadGestureMonitor.isRunning == true)

        // GAP-10c: workspaceLaunchMissingApps updates WorkspaceRestoreEngine.configuration and skips launching when false.
        harness.container.preferencesStore.workspaceLaunchMissingApps = false
        harness.container.settingsViewModel.callbacks.onWorkspaceRestoreConfigurationChanged?(
            harness.container.preferencesStore.currentWorkspaceRestoreConfiguration
        )
        #expect(harness.container.workspaceRestoreEngine.configuration.launchMissingApps == false)
    }

    @Test("GAP-11: AppContainer.swapTile and adjustFocusedTile do not push undo snapshots on no-op")
    func gap11NoOpTileActionsDoNotPushUndo() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wid = WindowID(7101)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 710, bundleIdentifier: "com.one.win", localizedName: "OneWin", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: 710, title: "Solo", frame: CGRect(x: 0, y: 25, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: 710)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()
        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(wid, toStageID: stageID)

        #expect(harness.container.layoutUndoStack.undoCount == 0)
        await harness.container.dispatchShortcutAction(.swapTileLeft)
        await harness.container.dispatchShortcutAction(.growFocusedTile)
        await harness.container.dispatchShortcutAction(.shrinkFocusedTile)
        #expect(harness.container.layoutUndoStack.undoCount == 0)
    }

    @Test("GAP-13: StagesBarController.moveWindow and handleDrop reject nonexistent windows and missing target stages")
    func gap13StagesBarHandleDropPropagatesFailure() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let realWID = WindowID(99001)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 990, bundleIdentifier: "com.stagebar.app", localizedName: "StageBarApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: realWID, pid: 990, title: "Tracked", frame: CGRect(x: 0, y: 25, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: 990)

        await harness.container.start()
        await harness.container.windowTracker.refreshAll()

        let sourceStage = try #require(harness.container.stageManager.activeStage)
        _ = try await harness.container.stageManager.assignWindow(realWID, toStageID: sourceStage.id)
        let targetStage = try await harness.container.stageManager.createStage(name: "Target", mode: .native, switchToNewStage: false)

        let nonexistentWID = WindowID(99999)

        // 1. Missing target stage returns false.
        let missingStageID = StageID()
        let directMoveMissingStage = await harness.container.stagesBarController.moveWindow(realWID, toStage: missingStageID)
        #expect(directMoveMissingStage == false)

        let missingStagePayload = StagesBarDragPayload(windowID: realWID, sourceStageID: sourceStage.id)
        let missingStageDropResult = await harness.container.stagesBarController.handleDrop(missingStagePayload, ontoStage: missingStageID)
        #expect(missingStageDropResult == false)

        // 2. Nonexistent WindowID(99999) onto a VALID target stage returns false and does NOT insert a phantom pid=0 window.
        let nonexistentMoveResult = await harness.container.stagesBarController.moveWindow(nonexistentWID, toStage: targetStage.id)
        #expect(nonexistentMoveResult == false)

        let nonexistentPayload = StagesBarDragPayload(windowID: nonexistentWID, sourceStageID: sourceStage.id)
        _ = harness.container.stagesBarController.beginWindowDrag(nonexistentPayload)
        let nonexistentDropResult = await harness.container.stagesBarController.handleDrop(nonexistentPayload, ontoStage: targetStage.id)
        #expect(nonexistentDropResult == false)
        #expect(harness.container.stagesBarController.isDraggingWindow == false)
        #expect(harness.container.stageManager.stage(for: targetStage.id)?.windows.contains(nonexistentWID) == false)
        #expect(harness.container.stageManager.stage(for: targetStage.id)?.windowRecords[nonexistentWID] == nil)

        // 3. Existing tracked/staged window dropped onto a valid target stage succeeds and moves cleanly.
        let validPayload = StagesBarDragPayload(windowID: realWID, sourceStageID: sourceStage.id)
        _ = harness.container.stagesBarController.beginWindowDrag(validPayload)
        let validDropResult = await harness.container.stagesBarController.handleDrop(validPayload, ontoStage: targetStage.id)
        #expect(validDropResult == true)
        #expect(harness.container.stagesBarController.isDraggingWindow == false)
        #expect(harness.container.stageManager.stage(for: targetStage.id)?.windows.contains(realWID) == true)
        #expect(harness.container.stageManager.stage(for: sourceStage.id)?.windows.contains(realWID) == false)
    }

    @Test("Observation #15: AppContainer wires BSPInsertion, BSPResize, BSPResizeGhost, and PresetPaneTab overlays")
    func obs15OverlayWiringLifecycle() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let wid1 = WindowID(9501)
        let wid2 = WindowID(9502)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: 950, bundleIdentifier: "com.overlay.app", localizedName: "OverlayApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid1, pid: 950, title: "Left", frame: CGRect(x: 0, y: 25, width: 960, height: 1030), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wid2, pid: 950, title: "Right", frame: CGRect(x: 960, y: 25, width: 960, height: 1030), isMain: false, isFocused: false)
        ], for: 950)

        await harness.container.start()
        harness.container.preferencesStore.springAnimationEnabled = false
        harness.container.preferencesStore.dragToSnapEnabled = false
        harness.container.preferencesStore.dragToTileEnabled = true
        // Auto BSP tiling is opt-in (native keeps macOS window layout by default).
        harness.container.preferencesStore.tilingAutoBSPEnabled = true
        await harness.container.windowTracker.refreshAll()

        let stageID = try #require(harness.container.stageManager.activeStageID)
        _ = try await harness.container.stageManager.assignWindow(wid1, toStageID: stageID)
        _ = try await harness.container.stageManager.assignWindow(wid2, toStageID: stageID)

        // 1. Retile in .native shows BSPResizeOverlay handles; dragging divider shows BSPResizeGhostOverlay and commits ratio.
        await harness.container.dispatchShortcutAction(.retileStage)
        #expect(harness.container.bspResizeOverlayController.isShowing == true)
        let splitID = try #require(harness.container.bspResizeOverlayController.activeModels.keys.first)

        harness.container.bspResizeOverlayController.beginDrag(splitID: splitID)
        _ = harness.container.bspResizeOverlayController.updateDrag(splitID: splitID, cgDelta: CGSize(width: 150, height: 0))
        #expect(harness.container.bspResizeGhostOverlayController.isShowing == true)
        _ = harness.container.bspResizeOverlayController.endDrag(splitID: splitID)
        #expect(harness.container.bspResizeGhostOverlayController.isShowing == false)
        try await Task.sleep(for: .milliseconds(30))

        // 2. Dragging over leaf with dragToTileEnabled shows BSPInsertionOverlay; cancelling dismisses it.
        harness.container.windowHitTester.update(
            windows: harness.container.windowTracker.windows,
            activeStageZOrder: [wid1, wid2]
        )
        _ = harness.container.dragCoordinator.processPointerEvent(kind: .leftMouseDown, location: CGPoint(x: 200, y: 40))
        _ = harness.container.dragCoordinator.processPointerEvent(kind: .leftMouseDragged, location: CGPoint(x: 1400, y: 400))
        try await Task.sleep(for: .milliseconds(40))
        #expect(harness.container.bspInsertionOverlayController.isShowing == true)
        _ = harness.container.dragCoordinator.cancelActiveDragIfNeeded()
        try await Task.sleep(for: .milliseconds(40))
        #expect(harness.container.bspInsertionOverlayController.isShowing == false)

        // 3. P0-6: .bentoBox uses AutoBSP (no PresetPaneTabOverlay); .tabbedLayout presents PresetPaneTabOverlay; .native dismisses it.
        await harness.container.dispatchShortcutAction(.setModeBentoBox)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == false)
        #expect(harness.container.bspResizeOverlayController.isShowing == true)
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == true)
        await harness.container.dispatchShortcutAction(.setModeNative)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == false)
        #expect(harness.container.bspResizeOverlayController.isShowing == false)

        // 4. Red Line 4: Genuine Dock exposure (.missionControl) dismisses PresetPaneTabOverlay,
        // while Space transition (.nativeFullscreenTransition) keeps Desktop-Space tab bars warm
        // and still dismisses cross-Space BSPResizeOverlay handles.
        _ = harness.container.desktopExposureMonitor.evaluateNow()
        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == true)
        _ = harness.container.desktopExposureMonitor.evaluateNow(overrideDockState: .missionControl)
        for _ in 0..<20 where harness.container.presetPaneTabOverlayController.isShowing {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(harness.container.presetPaneTabOverlayController.isShowing == false)
        _ = harness.container.desktopExposureMonitor.evaluateNow(overrideDockState: DesktopExposureState.none)
        #expect(harness.container.desktopExposureMonitor.isExposureActive == false)

        await harness.container.dispatchShortcutAction(.setModeTabbedLayout)
        #expect(harness.container.presetPaneTabOverlayController.isShowing == true)
        harness.container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        try await Task.sleep(for: .milliseconds(40))
        #expect(harness.container.presetPaneTabOverlayController.isShowing == true)
        try await Task.sleep(for: .milliseconds(550))
        #expect(harness.container.desktopExposureMonitor.evaluateNow() == false)
        #expect(harness.container.desktopExposureMonitor.isExposureActive == false)

        await harness.container.dispatchShortcutAction(.setModeNative)
        await harness.container.dispatchShortcutAction(.retileStage)
        #expect(harness.container.bspResizeOverlayController.isShowing == true)
        harness.container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        for _ in 0..<20 where harness.container.bspResizeOverlayController.isShowing {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(harness.container.bspResizeOverlayController.isShowing == false)
    }
}
