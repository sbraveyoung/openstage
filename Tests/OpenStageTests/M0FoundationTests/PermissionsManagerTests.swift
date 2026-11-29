@testable import OpenStage
@testable import OpenStageSystem
import Combine
import Foundation
import os
import Testing

@Suite("M0 PermissionsManager & TCC State Machine")
@MainActor
struct PermissionsManagerTests {
    @Test("Initial snapshot reflects underlying TCC state and prompts route through checker")
    func initialSnapshotAndPrompts() async {
        let checker = FakeTCCChecker(
            accessibilityTrusted: false,
            screenRecordingGranted: true,
            automationStatus: .notDetermined
        )
        let manager = PermissionsManager(
            checker: checker,
            observeSystemNotifications: false
        )

        #expect(manager.snapshot.accessibility == .notDetermined)
        #expect(manager.snapshot.screenRecording == .granted)
        #expect(manager.accessibilityRecoveryState == .awaitingInitialGrant)
        #expect(manager.currentPollingInterval == manager.fastPollingInterval)

        _ = manager.requestAccessibilityPrompt()
        #expect(checker.accessibilityPromptCount == 1)

        _ = manager.requestScreenRecording()
        #expect(checker.screenRecordingRequestCount == 1)

        checker.setAutomationStatus(.granted)
        let autoStatus = await manager.requestAutomation(bundleIdentifier: "com.apple.Safari")
        #expect(autoStatus == .granted)
        #expect(manager.snapshot.automation == .granted)
        #expect(checker.automationCalls.count == 1)
        #expect(checker.automationCalls.first?.bundleID == "com.apple.Safari")
        #expect(checker.automationCalls.first?.prompt == true)
        #expect(checker.automationCalls.first?.isMainThread == false)

        manager.openSystemSettings(for: .accessibility)
        #expect(checker.openedSettings == [.accessibility])
    }

    @Test("Accessibility loss triggers hot-recovery state, callbacks, Combine updates, and fast polling")
    func accessibilityHotRecoveryLifecycle() async {
        let checker = FakeTCCChecker(
            accessibilityTrusted: true,
            screenRecordingGranted: true,
            automationStatus: .granted
        )
        let clock = MutableClock()
        let manager = PermissionsManager(
            checker: checker,
            fastPollingInterval: .milliseconds(250),
            normalPollingInterval: .seconds(5),
            observeSystemNotifications: false,
            now: { clock.now }
        )

        var receivedSnapshots: [TCCPermissionSnapshot] = []
        let cancellable = manager.snapshotPublisher.sink { snapshot in
            receivedSnapshots.append(snapshot)
        }
        defer { cancellable.cancel() }

        var lostCount = 0
        var recoveredCount = 0
        manager.onAccessibilityLost = { lostCount += 1 }
        manager.onAccessibilityRecovered = { recoveredCount += 1 }

        #expect(manager.accessibilityRecoveryState == .healthy)
        #expect(manager.currentPollingInterval == .seconds(5))
        #expect(!manager.accessibilityLostDuringSession)

        // Revoke Accessibility mid-session
        clock.advance(by: 10)
        checker.setAccessibilityTrusted(false)
        await manager.refreshAll(includeAutomation: true)

        #expect(lostCount == 1)
        #expect(recoveredCount == 0)
        #expect(manager.accessibilityLostDuringSession)
        #expect(manager.accessibilityRecoveryState == .lostAwaitingRecovery(since: clock.now))
        #expect(manager.currentPollingInterval == .milliseconds(250))
        #expect(manager.snapshot.accessibility == .denied)

        // Re-grant Accessibility via notification hook
        clock.advance(by: 3)
        checker.setAccessibilityTrusted(true)
        await manager.handleAccessibilityNotification()

        #expect(lostCount == 1)
        #expect(recoveredCount == 1)
        #expect(!manager.accessibilityLostDuringSession)
        #expect(manager.accessibilityRecoveryState == .recovered(at: clock.now))
        #expect(manager.currentPollingInterval == .seconds(5))
        #expect(manager.snapshot.accessibility == .granted)
        #expect(receivedSnapshots.count >= 3)
    }

    @Test("Deterministic polling loop switches cadence between healthy and recovery without real sleeps")
    func deterministicPollingLoop() async {
        let checker = FakeTCCChecker(accessibilityTrusted: true, screenRecordingGranted: true)
        let sleepController = DeterministicSleepController()
        let manager = PermissionsManager(
            checker: checker,
            fastPollingInterval: .milliseconds(300),
            normalPollingInterval: .seconds(4),
            observeSystemNotifications: false,
            sleep: { duration in try await sleepController.sleep(duration) }
        )

        manager.startMonitoring()
        await sleepController.waitUntilSleepCount(1)
        #expect(sleepController.recordedDurations == [.seconds(4)])

        checker.setAccessibilityTrusted(false)
        sleepController.resumeNext()
        await sleepController.waitUntilSleepCount(2)
        #expect(manager.accessibilityLostDuringSession)
        #expect(sleepController.recordedDurations == [.seconds(4), .milliseconds(300)])

        manager.stopMonitoring()
        sleepController.cancelAll()
        await Task.yield()
        #expect(!manager.isMonitoring)
    }

    @Test("Monitoring task does not retain PermissionsManager across sleep ticks so deinit stops polling")
    func monitoringTaskDoesNotRetainManagerAcrossSleepTicks() async {
        let checker = FakeTCCChecker(accessibilityTrusted: true, screenRecordingGranted: true)
        let sleepController = DeterministicSleepController()
        weak var weakManager: PermissionsManager?

        do {
            let manager = PermissionsManager(
                checker: checker,
                observeSystemNotifications: false,
                sleep: { duration in try await sleepController.sleep(duration) }
            )
            weakManager = manager
            manager.startMonitoring()
            await sleepController.waitUntilSleepCount(1)
        }

        // Last external strong reference was dropped without calling stopMonitoring().
        // Drive a sleep tick and yield to verify deinit executed and polling stopped.
        sleepController.resumeNext()
        await Task.yield()

        #expect(weakManager == nil)
        #expect(sleepController.recordedDurations.count == 1)
        sleepController.cancelAll()
    }

    @Test("LiveTCCPermissionChecker maps AppleEvent OSStatus codes and System Settings URLs accurately")
    func liveTCCStatusMappingAndURLs() {
        #expect(LiveTCCPermissionChecker.mapAutomationStatus(noErr) == .granted)
        #expect(LiveTCCPermissionChecker.mapAutomationStatus(OSStatus(errAEEventNotPermitted)) == .denied)
        #expect(LiveTCCPermissionChecker.mapAutomationStatus(OSStatus(errAEEventWouldRequireUserConsent)) == .notDetermined)
        #expect(LiveTCCPermissionChecker.mapAutomationStatus(OSStatus(procNotFound)) == .targetNotRunning)

        #expect(
            LiveTCCPermissionChecker.systemSettingsURL(for: .accessibility)?.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
        )
        #expect(
            LiveTCCPermissionChecker.systemSettingsURL(for: .screenRecording)?.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"
        )
        #expect(
            LiveTCCPermissionChecker.systemSettingsURL(for: .automation)?.absoluteString
                == "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation"
        )
    }

    @Test("snapshot and snapshotPublisher reflect committed state inside onAccessibilityLost and onAccessibilityRecovered across multiple cycles and trigger paths")
    func inCallbackSnapshotAndPublisherOrderingAcrossCyclesAndPaths() async {
        let checker = FakeTCCChecker(
            accessibilityTrusted: true,
            screenRecordingGranted: true,
            automationStatus: .granted
        )
        let clock = MutableClock()
        let sleepController = DeterministicSleepController()
        let manager = PermissionsManager(
            checker: checker,
            fastPollingInterval: .milliseconds(200),
            normalPollingInterval: .seconds(5),
            observeSystemNotifications: false,
            now: { clock.now },
            sleep: { duration in try await sleepController.sleep(duration) }
        )

        var trace: [String] = []
        let cancellable = manager.snapshotPublisher.dropFirst().sink { emitted in
            #expect(manager.snapshot == emitted)
            trace.append("pub:\(emitted.accessibility.rawValue)")
            if emitted.accessibility == .denied {
                #expect(manager.accessibilityLostDuringSession)
                #expect(manager.currentPollingInterval == manager.fastPollingInterval)
            } else if emitted.accessibility == .granted {
                #expect(!manager.accessibilityLostDuringSession)
                #expect(manager.currentPollingInterval == manager.normalPollingInterval)
            }
        }
        defer { cancellable.cancel() }

        var lostSnapshots: [TCCPermissionSnapshot] = []
        var recoveredSnapshots: [TCCPermissionSnapshot] = []

        manager.onAccessibilityLost = {
            lostSnapshots.append(manager.snapshot)
            #expect(manager.snapshot.accessibility == .denied)
            #expect(manager.accessibilityLostDuringSession)
            #expect(manager.currentPollingInterval == manager.fastPollingInterval)
            #expect(manager.lastCheckDate == clock.now)
            if case .lostAwaitingRecovery(let since) = manager.accessibilityRecoveryState {
                #expect(since == clock.now)
            } else {
                Issue.record("Expected .lostAwaitingRecovery inside onAccessibilityLost, got \(manager.accessibilityRecoveryState)")
            }
            trace.append("lost:\(manager.snapshot.accessibility.rawValue)")
        }

        manager.onAccessibilityRecovered = {
            recoveredSnapshots.append(manager.snapshot)
            #expect(manager.snapshot.accessibility == .granted)
            #expect(!manager.accessibilityLostDuringSession)
            #expect(manager.currentPollingInterval == manager.normalPollingInterval)
            #expect(manager.lastCheckDate == clock.now)
            if case .recovered(let at) = manager.accessibilityRecoveryState {
                #expect(at == clock.now)
            } else {
                Issue.record("Expected .recovered inside onAccessibilityRecovered, got \(manager.accessibilityRecoveryState)")
            }
            trace.append("recovered:\(manager.snapshot.accessibility.rawValue)")
        }

        // Cycle 1: loss via refreshAll -> recovery via notification hook
        clock.advance(by: 5)
        checker.setAccessibilityTrusted(false)
        _ = await manager.refreshAll(includeAutomation: false)

        clock.advance(by: 5)
        checker.setAccessibilityTrusted(true)
        await manager.handleAccessibilityNotification()

        // Cycle 2: loss via synchronous refresh -> recovery via deterministic polling loop
        clock.advance(by: 5)
        checker.setAccessibilityTrusted(false)
        _ = manager.refreshSyncAccessibilityAndScreenRecording()

        manager.startMonitoring()
        await sleepController.waitUntilSleepCount(1)
        clock.advance(by: 5)
        checker.setAccessibilityTrusted(true)
        sleepController.resumeNext()
        await sleepController.waitUntilSleepCount(2)
        manager.stopMonitoring()
        sleepController.cancelAll()
        await Task.yield()

        #expect(lostSnapshots.count == 2)
        #expect(recoveredSnapshots.count == 2)
        #expect(lostSnapshots.allSatisfy { $0.accessibility == .denied })
        #expect(recoveredSnapshots.allSatisfy { $0.accessibility == .granted })
        #expect(
            trace == [
                "pub:denied", "lost:denied",
                "pub:granted", "recovered:granted",
                "pub:denied", "lost:denied",
                "pub:granted", "recovered:granted"
            ]
        )
    }

    @Test("Re-entrant no-op refresh and callback mutation inside loss/recovery callbacks do not deadlock or duplicate transitions")
    func reentrantNoOpRefreshAndCallbackMutationInsideCallbacks() {
        let checker = FakeTCCChecker(accessibilityTrusted: true, screenRecordingGranted: true)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)

        var lostCalls = 0
        var initialRecoveredCalls = 0
        var replacedRecoveredCalls = 0

        manager.onAccessibilityRecovered = {
            initialRecoveredCalls += 1
        }

        manager.onAccessibilityLost = {
            lostCalls += 1
            #expect(manager.snapshot.accessibility == .denied)
            let reentrant = manager.refreshSyncAccessibilityAndScreenRecording()
            #expect(reentrant.accessibility == .denied)

            manager.onAccessibilityRecovered = {
                replacedRecoveredCalls += 1
                #expect(manager.snapshot.accessibility == .granted)
                let inner = manager.refreshSyncAccessibilityAndScreenRecording()
                #expect(inner.accessibility == .granted)
                manager.stopMonitoring()
            }
        }

        checker.setAccessibilityTrusted(false)
        _ = manager.refreshSyncAccessibilityAndScreenRecording()
        #expect(lostCalls == 1)
        #expect(manager.snapshot.accessibility == .denied)

        checker.setAccessibilityTrusted(true)
        _ = manager.refreshSyncAccessibilityAndScreenRecording()
        #expect(lostCalls == 1)
        #expect(initialRecoveredCalls == 0)
        #expect(replacedRecoveredCalls == 1)
        #expect(manager.snapshot.accessibility == .granted)
        if case .recovered = manager.accessibilityRecoveryState {
        } else {
            Issue.record("Expected .recovered final state, got \(manager.accessibilityRecoveryState)")
        }
    }

    @Test("State-flipping re-entrant refresh inside onAccessibilityLost preserves FIFO callback order and avoids stale snapshot overwrite")
    func reentrantStateFlippingRefreshInsideOnAccessibilityLost() {
        let checker = FakeTCCChecker(accessibilityTrusted: true, screenRecordingGranted: true)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)

        var trace: [String] = []
        let cancellable = manager.snapshotPublisher.dropFirst().sink { emitted in
            trace.append("pub:\(emitted.accessibility.rawValue)")
        }
        defer { cancellable.cancel() }

        var recoveredCount = 0
        manager.onAccessibilityLost = {
            #expect(manager.snapshot.accessibility == .denied)
            trace.append("lost:begin:\(manager.snapshot.accessibility.rawValue)")
            checker.setAccessibilityTrusted(true)
            let inner = manager.refreshSyncAccessibilityAndScreenRecording()
            #expect(inner.accessibility == .granted)
            // Strict FIFO: onAccessibilityRecovered must wait until onAccessibilityLost finishes.
            #expect(recoveredCount == 0)
            trace.append("lost:end")
        }

        manager.onAccessibilityRecovered = {
            recoveredCount += 1
            #expect(manager.snapshot.accessibility == .granted)
            #expect(!manager.accessibilityLostDuringSession)
            trace.append("recovered:\(manager.snapshot.accessibility.rawValue)")
        }

        checker.setAccessibilityTrusted(false)
        _ = manager.refreshSyncAccessibilityAndScreenRecording()

        #expect(recoveredCount == 1)
        #expect(manager.snapshot.accessibility == .granted)
        #expect(!manager.accessibilityLostDuringSession)
        #expect(manager.currentPollingInterval == manager.normalPollingInterval)
        if case .recovered = manager.accessibilityRecoveryState {
        } else {
            Issue.record("Expected .recovered final state, got \(manager.accessibilityRecoveryState)")
        }
        #expect(
            trace == [
                "pub:denied",
                "lost:begin:denied",
                "lost:end",
                "pub:granted",
                "recovered:granted"
            ]
        )
    }

    @Test("State-flipping re-entrant refresh inside snapshotPublisher sink preserves FIFO callback order and final granted state")
    func reentrantStateFlippingRefreshInsideSnapshotPublisherSink() {
        let checker = FakeTCCChecker(accessibilityTrusted: true, screenRecordingGranted: true)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)

        var trace: [String] = []
        var didFlipInSink = false
        var lostCount = 0
        var recoveredCount = 0

        let cancellable = manager.snapshotPublisher.dropFirst().sink { emitted in
            trace.append("pub:\(emitted.accessibility.rawValue)")
            if emitted.accessibility == .denied && !didFlipInSink {
                didFlipInSink = true
                #expect(lostCount == 0)
                #expect(recoveredCount == 0)
                checker.setAccessibilityTrusted(true)
                let inner = manager.refreshSyncAccessibilityAndScreenRecording()
                #expect(inner.accessibility == .granted)
                #expect(lostCount == 0)
                #expect(recoveredCount == 0)
            }
        }
        defer { cancellable.cancel() }

        manager.onAccessibilityLost = {
            lostCount += 1
            trace.append("lost")
        }

        manager.onAccessibilityRecovered = {
            recoveredCount += 1
            #expect(manager.snapshot.accessibility == .granted)
            trace.append("recovered:\(manager.snapshot.accessibility.rawValue)")
        }

        checker.setAccessibilityTrusted(false)
        _ = manager.refreshSyncAccessibilityAndScreenRecording()

        #expect(didFlipInSink)
        #expect(lostCount == 1)
        #expect(recoveredCount == 1)
        #expect(manager.snapshot.accessibility == .granted)
        #expect(!manager.accessibilityLostDuringSession)
        if case .recovered = manager.accessibilityRecoveryState {
        } else {
            Issue.record("Expected .recovered final state, got \(manager.accessibilityRecoveryState)")
        }
        #expect(
            trace == [
                "pub:denied",
                "lost",
                "pub:granted",
                "recovered:granted"
            ]
        )
    }

    @Test("refreshAll(includeAutomation: true) reads AX status after awaiting automation check to avoid stale pre-await snapshot")
    func refreshAllReadsAccessibilityAfterAutomationAwait() async {
        let checker = DelayedAutomationTCCChecker(axGranted: true, screenRecordingGranted: true)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)
        #expect(manager.accessibilityRecoveryState == .healthy)

        let refreshTask = Task {
            await manager.refreshAll(includeAutomation: true)
        }
        await checker.waitUntilAutomationStarted()

        // Revoke AX while checkAutomation is suspended.
        checker.setAXGranted(false)
        let syncSnapshot = manager.refreshSyncAccessibilityAndScreenRecording()
        #expect(syncSnapshot.accessibility == .denied)
        #expect(manager.accessibilityLostDuringSession)

        checker.resumeAutomation(with: .granted)
        let finalSnapshot = await refreshTask.value

        #expect(finalSnapshot.accessibility == .denied)
        #expect(finalSnapshot.automation == .granted)
        #expect(manager.snapshot.accessibility == .denied)
        #expect(manager.snapshot.automation == .granted)
        #expect(manager.accessibilityLostDuringSession)
    }

    @Test("AppContainer hot-recovery restarts hotkeyRouter, EventTap, switcher interception, and trackpad monitor after denied start, onboarding grant, and revocation")
    func appContainerHotRecoveryRestartsLiveInputHooks() async {
        let harness = M8AppTestHarness(axGranted: false, enableLiveInputHooks: true)
        defer { harness.cleanup() }

        harness.container.preferencesStore.switcherInterceptionEnabled = true
        await harness.container.start()

        // Initial denied startup: Carbon hotkeys and trackpad run, EventTap and switcher interception stay off.
        #expect(harness.permissionsManager.accessibilityRecoveryState == .awaitingInitialGrant)
        #expect(harness.container.hotkeyRouter.isStarted)
        #expect(!harness.eventTapManager.isRunning)
        #expect(!harness.container.eventTapManager.isRunning)
        #expect(!harness.container.hotkeyRouter.isSwitcherInterceptionEnabled)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
        #expect(harness.container.rawTrackpadGestureMonitor.isRunning)
        #expect(harness.container.windowTracker.isPausedForPermissionLoss)

        // Onboarding initial AX grant -> .healthy (activates EventTap, switcher interception/guard, and WindowTracker)
        harness.tccChecker.setAccessibilityTrusted(true)
        _ = await harness.permissionsManager.refreshAll(includeAutomation: false)
        await harness.container.windowTracker.waitForPendingRecovery()
        #expect(harness.permissionsManager.accessibilityRecoveryState == .healthy)
        #expect(harness.permissionsManager.snapshot.accessibility == .granted)
        #expect(harness.eventTapManager.isRunning)
        #expect(harness.container.eventTapManager.isRunning)
        #expect(harness.container.hotkeyRouter.isSwitcherInterceptionEnabled)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.contains(.commandTabForward))
        #expect(!harness.container.windowTracker.isPausedForPermissionLoss)

        // Mid-session AX revocation -> stops HotkeyRouter, EventTap, and RawTrackpadGestureMonitor
        harness.tccChecker.setAccessibilityTrusted(false)
        _ = await harness.permissionsManager.refreshAll(includeAutomation: false)
        await harness.container.windowTracker.waitForPendingRecovery()
        #expect(harness.permissionsManager.accessibilityLostDuringSession)
        #expect(harness.permissionsManager.snapshot.accessibility == .denied)
        #expect(!harness.container.hotkeyRouter.isStarted)
        #expect(!harness.eventTapManager.isRunning)
        #expect(!harness.container.rawTrackpadGestureMonitor.isRunning)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.isEmpty)
        #expect(harness.container.windowTracker.isPausedForPermissionLoss)

        // AX recovery -> restarts HotkeyRouter, EventTap, switcher interception, and RawTrackpadGestureMonitor
        harness.tccChecker.setAccessibilityTrusted(true)
        _ = await harness.permissionsManager.refreshAll(includeAutomation: false)
        await harness.container.windowTracker.waitForPendingRecovery()
        #expect(!harness.permissionsManager.accessibilityLostDuringSession)
        #expect(harness.permissionsManager.snapshot.accessibility == .granted)
        if case .recovered = harness.permissionsManager.accessibilityRecoveryState {
        } else {
            Issue.record("Expected .recovered after AX re-grant, got \(harness.permissionsManager.accessibilityRecoveryState)")
        }
        #expect(harness.container.hotkeyRouter.isStarted)
        #expect(harness.eventTapManager.isRunning)
        #expect(harness.container.eventTapManager.isRunning)
        #expect(harness.container.hotkeyRouter.isSwitcherInterceptionEnabled)
        #expect(harness.symbolicHotKeyGuard.suppressedIDs.contains(.commandTabForward))
        #expect(harness.container.rawTrackpadGestureMonitor.isRunning)
        #expect(!harness.container.windowTracker.isPausedForPermissionLoss)
    }

    @Test("Concurrent overlapping refreshAll(includeAutomation: true) completing out of order preserves newer automation status")
    func concurrentRefreshAllOutOfOrderPreservesNewerAutomationStatus() async {
        let checker = DelayedAutomationTCCChecker(axGranted: true, screenRecordingGranted: true)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)

        let slowTask = Task {
            await manager.refreshAll(includeAutomation: true)
        }
        await checker.waitUntilAutomationCallCount(1)

        let fastTask = Task {
            await manager.refreshAll(includeAutomation: true)
        }
        await checker.waitUntilAutomationCallCount(2)

        // Newer fast call finishes first with .granted.
        checker.resumeAutomationCall(at: 1, with: .granted)
        let fastSnapshot = await fastTask.value
        #expect(fastSnapshot.automation == .granted)
        #expect(manager.snapshot.automation == .granted)

        // Older slow call finishes second with .denied; must NOT overwrite .granted.
        checker.resumeAutomationCall(at: 0, with: .denied)
        let slowSnapshot = await slowTask.value
        #expect(slowSnapshot.automation == .granted)
        #expect(manager.snapshot.automation == .granted)
    }

    @Test("Overlapping requestAutomation and refreshAll(includeAutomation: true) out-of-order completion preserves newer status in both directions")
    func overlappingRequestAutomationAndRefreshAllOutOfOrderPreservesNewerStatus() async {
        // Direction 1: slow requestAutomation(.denied) started first, fast refreshAll(.granted) finishes first.
        do {
            let checker = DelayedAutomationTCCChecker(axGranted: true, screenRecordingGranted: true)
            let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)

            let slowRequestTask = Task {
                await manager.requestAutomation(bundleIdentifier: "com.apple.Safari")
            }
            await checker.waitUntilAutomationCallCount(1)

            let fastRefreshTask = Task {
                await manager.refreshAll(includeAutomation: true)
            }
            await checker.waitUntilAutomationCallCount(2)

            checker.resumeAutomationCall(at: 1, with: .granted)
            let fastRefreshSnapshot = await fastRefreshTask.value
            #expect(fastRefreshSnapshot.automation == .granted)
            #expect(manager.snapshot.automation == .granted)

            checker.resumeAutomationCall(at: 0, with: .denied)
            let slowRequestStatus = await slowRequestTask.value
            #expect(slowRequestStatus == .granted)
            #expect(manager.snapshot.automation == .granted)
        }

        // Direction 2: slow refreshAll(.denied) started first, fast requestAutomation(.granted) finishes first.
        do {
            let checker = DelayedAutomationTCCChecker(axGranted: true, screenRecordingGranted: true)
            let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)

            let slowRefreshTask = Task {
                await manager.refreshAll(includeAutomation: true)
            }
            await checker.waitUntilAutomationCallCount(1)

            let fastRequestTask = Task {
                await manager.requestAutomation(bundleIdentifier: "com.apple.Safari")
            }
            await checker.waitUntilAutomationCallCount(2)

            checker.resumeAutomationCall(at: 1, with: .granted)
            let fastRequestStatus = await fastRequestTask.value
            #expect(fastRequestStatus == .granted)
            #expect(manager.snapshot.automation == .granted)

            checker.resumeAutomationCall(at: 0, with: .denied)
            let slowRefreshSnapshot = await slowRefreshTask.value
            #expect(slowRefreshSnapshot.automation == .granted)
            #expect(manager.snapshot.automation == .granted)
        }
    }

    @Test("Non-automation refreshAll(includeAutomation: false) does not invalidate an in-flight automation check")
    func nonAutomationRefreshDoesNotInvalidateInFlightAutomationCheck() async {
        let checker = DelayedAutomationTCCChecker(axGranted: true, screenRecordingGranted: true)
        let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)

        let automationRefreshTask = Task {
            await manager.refreshAll(includeAutomation: true)
        }
        await checker.waitUntilAutomationCallCount(1)

        // Mid-flight non-automation refresh (like polling tick or AX notification)
        let nonAutoSnapshot = await manager.refreshAll(includeAutomation: false)
        #expect(nonAutoSnapshot.automation == .notDetermined)

        checker.resumeAutomationCall(at: 0, with: .granted)
        let finalSnapshot = await automationRefreshTask.value
        #expect(finalSnapshot.automation == .granted)
        #expect(manager.snapshot.automation == .granted)
    }

    @Test("onAccessibilityInitiallyGranted fires once on initial grant after snapshot commit, preserves Probe 8, and maintains FIFO order on re-entrant revocation")
    func initialAccessibilityGrantCallbackFiresOncePreservingProbe8AndFIFOOrder() async {
        // Part 1: Initial grant fires onAccessibilityInitiallyGranted once (not onAccessibilityRecovered),
        // and subsequent loss -> re-grant fires onAccessibilityRecovered without re-firing initial callback.
        do {
            let checker = FakeTCCChecker(accessibilityTrusted: false, screenRecordingGranted: true)
            let manager = PermissionsManager(
                checker: checker,
                fastPollingInterval: .milliseconds(250),
                normalPollingInterval: .seconds(5),
                observeSystemNotifications: false
            )
            #expect(manager.accessibilityRecoveryState == .awaitingInitialGrant)

            var trace: [String] = []
            var initialCount = 0
            var lostCount = 0
            var recoveredCount = 0

            let cancellable = manager.snapshotPublisher.dropFirst().sink { emitted in
                #expect(manager.snapshot == emitted)
                trace.append("pub:\(emitted.accessibility.rawValue)")
            }
            defer { cancellable.cancel() }

            manager.onAccessibilityInitiallyGranted = {
                initialCount += 1
                #expect(manager.snapshot.accessibility == .granted)
                #expect(manager.accessibilityRecoveryState == .healthy)
                #expect(manager.currentPollingInterval == manager.normalPollingInterval)
                trace.append("initial:\(manager.snapshot.accessibility.rawValue)")
            }
            manager.onAccessibilityLost = {
                lostCount += 1
                trace.append("lost:\(manager.snapshot.accessibility.rawValue)")
            }
            manager.onAccessibilityRecovered = {
                recoveredCount += 1
                trace.append("recovered:\(manager.snapshot.accessibility.rawValue)")
            }

            // Initial AX grant (.awaitingInitialGrant -> .healthy)
            checker.setAccessibilityTrusted(true)
            _ = await manager.refreshAll(includeAutomation: false)
            #expect(initialCount == 1)
            #expect(lostCount == 0)
            #expect(recoveredCount == 0)
            #expect(manager.accessibilityRecoveryState == .healthy)

            // Subsequent revocation -> re-grant (.healthy -> .lostAwaitingRecovery -> .recovered)
            checker.setAccessibilityTrusted(false)
            _ = await manager.refreshAll(includeAutomation: false)
            checker.setAccessibilityTrusted(true)
            _ = await manager.refreshAll(includeAutomation: false)

            #expect(initialCount == 1)
            #expect(lostCount == 1)
            #expect(recoveredCount == 1)
            #expect(
                trace == [
                    "pub:granted", "initial:granted",
                    "pub:denied", "lost:denied",
                    "pub:granted", "recovered:granted"
                ]
            )
        }

        // Part 2: Re-entrant AX revocation inside onAccessibilityInitiallyGranted executes strictly FIFO.
        do {
            let checker = FakeTCCChecker(accessibilityTrusted: false, screenRecordingGranted: true)
            let manager = PermissionsManager(checker: checker, observeSystemNotifications: false)

            var trace: [String] = []
            var lostCount = 0
            var recoveredCount = 0

            let cancellable = manager.snapshotPublisher.dropFirst().sink { emitted in
                trace.append("pub:\(emitted.accessibility.rawValue)")
            }
            defer { cancellable.cancel() }

            manager.onAccessibilityInitiallyGranted = {
                #expect(manager.snapshot.accessibility == .granted)
                trace.append("initial:begin:\(manager.snapshot.accessibility.rawValue)")
                checker.setAccessibilityTrusted(false)
                let inner = manager.refreshSyncAccessibilityAndScreenRecording()
                #expect(inner.accessibility == .denied)
                #expect(lostCount == 0)
                trace.append("initial:end")
            }
            manager.onAccessibilityLost = {
                lostCount += 1
                #expect(manager.snapshot.accessibility == .denied)
                #expect(manager.accessibilityLostDuringSession)
                trace.append("lost:\(manager.snapshot.accessibility.rawValue)")
            }
            manager.onAccessibilityRecovered = {
                recoveredCount += 1
            }

            checker.setAccessibilityTrusted(true)
            _ = manager.refreshSyncAccessibilityAndScreenRecording()

            #expect(lostCount == 1)
            #expect(recoveredCount == 0)
            #expect(manager.snapshot.accessibility == .denied)
            #expect(manager.accessibilityLostDuringSession)
            #expect(
                trace == [
                    "pub:granted",
                    "initial:begin:granted",
                    "initial:end",
                    "pub:denied",
                    "lost:denied"
                ]
            )
        }
    }
}

private final class DelayedAutomationTCCChecker: TCCPermissionChecking, @unchecked Sendable {
    private struct State {
        var axGranted: Bool
        var screenRecordingGranted: Bool
        var automationCalls: [(bundleIdentifier: String, prompt: Bool)] = []
        var pendingContinuations: [Int: CheckedContinuation<TCCPermissionStatus, Never>] = [:]
        var callCountWaiters: [(targetCount: Int, continuation: CheckedContinuation<Void, Never>)] = []
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(axGranted: Bool, screenRecordingGranted: Bool) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(axGranted: axGranted, screenRecordingGranted: screenRecordingGranted)
        )
    }

    func setAXGranted(_ granted: Bool) {
        lock.withLock { $0.axGranted = granted }
    }

    func checkAccessibility(prompt: Bool) -> Bool {
        lock.withLock { $0.axGranted }
    }

    func checkScreenRecording() -> Bool {
        lock.withLock { $0.screenRecordingGranted }
    }

    func requestScreenRecording() -> Bool {
        lock.withLock { $0.screenRecordingGranted }
    }

    func checkAutomation(bundleIdentifier: String, prompt: Bool) async -> TCCPermissionStatus {
        await withCheckedContinuation { continuation in
            let readyWaiters = lock.withLock { state -> [CheckedContinuation<Void, Never>] in
                let callIndex = state.automationCalls.count
                state.automationCalls.append((bundleIdentifier: bundleIdentifier, prompt: prompt))
                state.pendingContinuations[callIndex] = continuation

                var ready: [CheckedContinuation<Void, Never>] = []
                var remaining: [(targetCount: Int, continuation: CheckedContinuation<Void, Never>)] = []
                for waiter in state.callCountWaiters {
                    if state.automationCalls.count >= waiter.targetCount {
                        ready.append(waiter.continuation)
                    } else {
                        remaining.append(waiter)
                    }
                }
                state.callCountWaiters = remaining
                return ready
            }
            for waiter in readyWaiters {
                waiter.resume()
            }
        }
    }

    func waitUntilAutomationCallCount(_ targetCount: Int) async {
        await withCheckedContinuation { continuation in
            let alreadyReached = lock.withLock { state -> Bool in
                if state.automationCalls.count >= targetCount {
                    return true
                }
                state.callCountWaiters.append((targetCount: targetCount, continuation: continuation))
                return false
            }
            if alreadyReached {
                continuation.resume()
            }
        }
    }

    func waitUntilAutomationStarted() async {
        await waitUntilAutomationCallCount(1)
    }

    func resumeAutomationCall(at index: Int, with status: TCCPermissionStatus) {
        let continuation = lock.withLock { state -> CheckedContinuation<TCCPermissionStatus, Never>? in
            state.pendingContinuations.removeValue(forKey: index)
        }
        continuation?.resume(returning: status)
    }

    func resumeAutomation(with status: TCCPermissionStatus) {
        let continuation = lock.withLock { state -> CheckedContinuation<TCCPermissionStatus, Never>? in
            guard let firstIndex = state.pendingContinuations.keys.min() else {
                return nil
            }
            return state.pendingContinuations.removeValue(forKey: firstIndex)
        }
        continuation?.resume(returning: status)
    }

    func openSystemSettings(for kind: TCCPermissionKind) {}
}
