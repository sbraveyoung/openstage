@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Combine
import CoreGraphics
import Foundation
import Testing

@Suite("M1 WindowFingerprint, WindowInventoryCoordinator, and WindowTracker")
struct WindowTrackerAndInventoryTests {
    private func makeMonitor(displayID: CGDirectDisplayID, frame: CGRect, serial: String, isMain: Bool) -> MonitorSnapshot {
        MonitorSnapshot(
            displayID: displayID,
            fingerprint: DisplayFingerprint(displayUUID: "UUID-\(displayID)", hardwareSerial: serial, vendorID: 0x10AC, modelID: 0x01),
            index: isMain ? 1 : 2,
            localizedName: "Display \(displayID)",
            nickname: nil,
            frame: frame,
            visibleFrame: frame,
            safeAreaFrame: frame,
            appKitFrame: frame,
            appKitVisibleFrame: frame,
            appKitSafeAreaFrame: frame,
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: isMain,
            isBuiltIn: false,
            mirroredMasterDisplayID: nil
        )
    }

    @Test("WindowFingerprint matches across title edits, prioritizes axIdentifier, and rejects bundle mismatches")
    func windowFingerprintSimilarity() {
        let baseSnap = AXWindowSnapshot(
            windowID: WindowID(1),
            pid: 10,
            title: "Architecture.md",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "editor-doc-1",
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800)
        )
        let editedSnap = AXWindowSnapshot(
            windowID: WindowID(2),
            pid: 10,
            title: "Architecture.md — Edited",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: nil,
            frame: CGRect(x: 10, y: 10, width: 1202, height: 801)
        )
        let sameIDSnap = AXWindowSnapshot(
            windowID: WindowID(3),
            pid: 10,
            title: "Completely Renamed Tab",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "editor-doc-1",
            frame: CGRect(x: 0, y: 0, width: 900, height: 700)
        )
        let otherAppSnap = AXWindowSnapshot(
            windowID: WindowID(4),
            pid: 20,
            title: "Architecture.md",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "editor-doc-1",
            frame: CGRect(x: 0, y: 0, width: 1200, height: 800)
        )

        let fpBase = WindowFingerprint(snapshot: baseSnap, bundleIdentifier: "com.apple.TextEdit", processName: "TextEdit")
        let fpEdited = WindowFingerprint(snapshot: editedSnap, bundleIdentifier: "com.apple.TextEdit", processName: "TextEdit")
        let fpSameID = WindowFingerprint(snapshot: sameIDSnap, bundleIdentifier: "com.apple.TextEdit", processName: "TextEdit")
        let fpOtherApp = WindowFingerprint(snapshot: otherAppSnap, bundleIdentifier: "com.other.App", processName: "Other")

        #expect(fpBase.matchScore(against: fpSameID) == 1.0)
        #expect(fpBase.matchScore(against: fpEdited) >= 0.75)
        #expect(fpBase.matchScore(against: fpOtherApp) == 0.0)
    }

    @Test("WindowInventoryCoordinator coalesces bursts of AX move/resize events into a single read")
    func eventCoalescingAndBudgetAwareness() async {
        let axClient = FakeAXClient()
        let appProvider = FakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 10, bundleIdentifier: "com.test.App", localizedName: "TestApp", isActive: true)
        ])
        let w1 = AXWindowSnapshot(windowID: WindowID(101), pid: 10, title: "Main", frame: CGRect(x: 50, y: 50, width: 800, height: 600), isFocused: true)
        axClient.setWindows([w1], for: 10)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let clock = MutableClock()
        let budget = AXReadBudget(tickDuration: 0.1, maxReadsPerPIDPerTick: 10, maxGlobalReadsPerTick: 20, now: { clock.now })
        let sleepController = DeterministicSleepController()
        let topology = FakeDisplayTopologyProvider(monitors: [
            makeMonitor(displayID: 1, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), serial: "MON-1", isMain: true)
        ])
        let closeVerifier = FakeWindowCloseVerifier(presentWindows: [(WindowID(101), 10)])

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            readBudget: budget,
            topologyProvider: topology,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            coalesceInterval: .milliseconds(40),
            now: { clock.now },
            sleep: { try await sleepController.sleep($0) }
        )

        _ = await coordinator.refreshAll()
        let countAfterInitial = axClient.enumerateCount(for: 10)
        #expect(countAfterInitial == 1)

        // Burst 20 move/resize/title events before the coalesced flush fires.
        let movedFrame = CGRect(x: 100, y: 100, width: 900, height: 700)
        axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(101), pid: 10, title: "Main - Updated", frame: movedFrame, isFocused: true)
        ], for: 10)

        let stream = await coordinator.subscribeEvents()
        var iterator = stream.makeAsyncIterator()

        for _ in 0..<20 {
            await coordinator.handleAXEvent(
                AXObserverNotificationEvent(pid: 10, windowID: WindowID(101), kind: .windowMoved)
            )
        }

        await sleepController.waitUntilSleepCount(1)
        #expect(axClient.enumerateCount(for: 10) == 1)

        sleepController.resumeNext()
        var sawUpdatedSnapshot = false
        while let event = await iterator.next() {
            if case let .snapshotUpdated(windows) = event {
                #expect(windows.first?.frame == movedFrame)
                #expect(windows.first?.title == "Main - Updated")
                sawUpdatedSnapshot = true
                break
            }
        }
        #expect(sawUpdatedSnapshot)
        #expect(axClient.enumerateCount(for: 10) == 2)
    }

    @Test("WindowInventoryCoordinator confirms genuine closes and suppresses transient disappearances via WindowServer check")
    func closeConfirmationWorkflow() async {
        let axClient = FakeAXClient()
        let appProvider = FakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 10, bundleIdentifier: "com.test.App", localizedName: "TestApp", isActive: true)
        ])
        let w1 = AXWindowSnapshot(windowID: WindowID(101), pid: 10, title: "KeepAlive", frame: CGRect(x: 0, y: 0, width: 500, height: 500))
        let w2 = AXWindowSnapshot(windowID: WindowID(102), pid: 10, title: "WillClose", frame: CGRect(x: 500, y: 0, width: 500, height: 500))
        axClient.setWindows([w1, w2], for: 10)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let sleepController = DeterministicSleepController()
        let topology = FakeDisplayTopologyProvider(monitors: [
            makeMonitor(displayID: 1, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), serial: "MON-1", isMain: true)
        ])
        let closeVerifier = FakeWindowCloseVerifier(presentWindows: [(WindowID(101), 10), (WindowID(102), 10)])

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topology,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            closeConfirmationDelay: .milliseconds(120),
            sleep: { try await sleepController.sleep($0) }
        )

        _ = await coordinator.refreshAll()
        #expect(await coordinator.currentWindows().count == 2)

        // Case 1: w1 disappears transiently in AX, but WindowServer still reports it present -> NOT closed.
        axClient.setWindows([w2], for: 10)
        await coordinator.handleAXEvent(AXObserverNotificationEvent(pid: 10, windowID: WindowID(101), kind: .windowDestroyed))
        await sleepController.waitUntilSleepCount(1)
        sleepController.resumeNext()
        await coordinator.processPendingCloseConfirmationsNow()
        #expect(await coordinator.currentWindows().map(\.windowID).contains(WindowID(101)))

        // Case 2: w2 disappears in both AX and WindowServer -> confirmed close emits .windowClosed!
        let stream = await coordinator.subscribeEvents()
        var iterator = stream.makeAsyncIterator()

        axClient.setWindows([], for: 10)
        closeVerifier.setPresent(false, windowID: WindowID(102), pid: 10)
        await coordinator.handleAXEvent(AXObserverNotificationEvent(pid: 10, windowID: WindowID(102), kind: .windowDestroyed))

        await sleepController.waitUntilSleepCount(2)
        sleepController.resumeNext()

        var closedIDs: [WindowID] = []
        while let event = await iterator.next() {
            if case let .windowClosed(win) = event {
                closedIDs.append(win.windowID)
            } else if case .snapshotUpdated = event {
                break
            }
        }
        #expect(closedIDs == [WindowID(102)])
        #expect(await coordinator.currentWindows().map(\.windowID) == [WindowID(101)])
    }

    @Test("WindowTracker publishes windows, tracks display reassignments, and pauses/recovers across PermissionsManager AX loss")
    @MainActor
    func windowTrackerPublishersAndPermissionRecovery() async {
        let axClient = FakeAXClient()
        let appProvider = FakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 10, bundleIdentifier: "com.test.App", localizedName: "TestApp", isActive: true)
        ])
        let w1 = AXWindowSnapshot(windowID: WindowID(501), pid: 10, title: "Doc", frame: CGRect(x: 100, y: 100, width: 600, height: 500), isFocused: true)
        axClient.setWindows([w1], for: 10)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let m1 = makeMonitor(displayID: 1, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), serial: "MON-1", isMain: true)
        let m2 = makeMonitor(displayID: 2, frame: CGRect(x: 2560, y: 0, width: 1920, height: 1080), serial: "MON-2", isMain: false)
        let topology = FakeDisplayTopologyProvider(monitors: [m1, m2])

        let tccChecker = FakeTCCChecker(accessibilityTrusted: true, screenRecordingGranted: true, automationStatus: .granted)
        let permissions = PermissionsManager(checker: tccChecker, observeSystemNotifications: false)
        defer { permissions.stopMonitoring() }

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topology,
            appProvider: appProvider,
            closeVerifier: FakeWindowCloseVerifier(presentWindows: [(WindowID(501), 10)])
        )
        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)
        let tracker = WindowTracker(
            coordinator: coordinator,
            observerAuthority: authority,
            topologyProvider: topology,
            appProvider: appProvider,
            permissionsManager: permissions,
            observeWorkspaceNotifications: false
        )

        var publishedSnapshots: [[TrackedWindow]] = []
        let cancellable = tracker.windowsPublisher.dropFirst().sink { publishedSnapshots.append($0) }
        defer { cancellable.cancel() }

        await tracker.start()
        #expect(tracker.isTracking == true)
        #expect(tracker.isPausedForPermissionLoss == false)
        #expect(tracker.windows.count == 1)
        #expect(tracker.focusedWindowID == WindowID(501))
        #expect(tracker.windows(onDisplayStableKey: m1.stableKey).count == 1)
        #expect(!publishedSnapshots.isEmpty)

        // Simulate Accessibility loss -> tracker pauses and detaches observers.
        tccChecker.setAccessibilityTrusted(false)
        axClient.setTrusted(false)
        _ = permissions.refreshSyncAccessibilityAndScreenRecording()
        await tracker.waitForPendingRecovery()
        #expect(tracker.isPausedForPermissionLoss == true)

        // Simulate Accessibility recovery -> tracker reattaches observers and refreshes windows.
        let w2 = AXWindowSnapshot(windowID: WindowID(502), pid: 10, title: "New After Recovery", frame: CGRect(x: 2700, y: 100, width: 600, height: 500), isFocused: true)
        axClient.setWindows([w1, w2], for: 10)
        tccChecker.setAccessibilityTrusted(true)
        axClient.setTrusted(true)
        _ = permissions.refreshSyncAccessibilityAndScreenRecording()
        await tracker.waitForPendingRecovery()

        #expect(tracker.isPausedForPermissionLoss == false)
        #expect(tracker.windows.count == 2)
        #expect(tracker.windows(onDisplayStableKey: m2.stableKey).map(\.windowID) == [WindowID(502)])

        await tracker.stop()
        #expect(tracker.isTracking == false)
    }

    @Test("Multi-app focus resolution deterministically selects active app window and clears inactive focus")
    @MainActor
    func multiAppFocusedWindowSelection() async {
        let axClient = FakeAXClient()
        let appProvider = FakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 10, bundleIdentifier: "com.bg.AppA", localizedName: "AppA", isActive: false),
            RunningApplicationDescriptor(pid: 20, bundleIdentifier: "com.fg.AppB", localizedName: "AppB", isActive: true),
            RunningApplicationDescriptor(pid: 30, bundleIdentifier: "com.bg.AppC", localizedName: "AppC", isActive: false)
        ])

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let monitor = makeMonitor(displayID: 1, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), serial: "MON-1", isMain: true)
        let topology = FakeDisplayTopologyProvider(monitors: [monitor])

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topology,
            appProvider: appProvider,
            closeVerifier: FakeWindowCloseVerifier()
        )
        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)
        let tracker = WindowTracker(
            coordinator: coordinator,
            observerAuthority: authority,
            topologyProvider: topology,
            appProvider: appProvider,
            observeWorkspaceNotifications: false
        )
        await tracker.start()

        // Test across multiple WindowID orders so dictionary hashing cannot accidentally mask a bug.
        let idPairs: [(bgLow: UInt32, active: UInt32, bgHigh: UInt32)] = [
            (100, 200, 300),
            (9001, 500, 12),
            (42, 9999, 7)
        ]

        for pair in idPairs {
            axClient.setWindows([
                AXWindowSnapshot(windowID: WindowID(pair.bgLow), pid: 10, title: "BG A", frame: CGRect(x: 0, y: 0, width: 500, height: 500), isFocused: true)
            ], for: 10)
            axClient.setWindows([
                AXWindowSnapshot(windowID: WindowID(pair.active), pid: 20, title: "FG B", frame: CGRect(x: 500, y: 0, width: 500, height: 500), isFocused: true)
            ], for: 20)
            axClient.setWindows([
                AXWindowSnapshot(windowID: WindowID(pair.bgHigh), pid: 30, title: "BG C", frame: CGRect(x: 1000, y: 0, width: 500, height: 500), isFocused: true)
            ], for: 30)

            let snapshot = await tracker.refreshAll()
            #expect(await coordinator.focusedWindowID() == WindowID(pair.active))
            #expect(tracker.focusedWindowID == WindowID(pair.active))
            #expect(snapshot.first(where: { $0.windowID == WindowID(pair.bgLow) })?.isFocused == false)
            #expect(snapshot.first(where: { $0.windowID == WindowID(pair.active) })?.isFocused == true)
            #expect(snapshot.first(where: { $0.windowID == WindowID(pair.bgHigh) })?.isFocused == false)
        }

        // Switching active app to PID 10 and refreshing only PID 10 clears stale focus on PID 20.
        appProvider.setApplications([
            RunningApplicationDescriptor(pid: 10, bundleIdentifier: "com.bg.AppA", localizedName: "AppA", isActive: true),
            RunningApplicationDescriptor(pid: 20, bundleIdentifier: "com.fg.AppB", localizedName: "AppB", isActive: false),
            RunningApplicationDescriptor(pid: 30, bundleIdentifier: "com.bg.AppC", localizedName: "AppC", isActive: false)
        ])
        await tracker.refresh(pid: 10)
        #expect(await coordinator.focusedWindowID() == WindowID(idPairs.last!.bgLow))
        #expect(tracker.focusedWindowID == WindowID(idPairs.last!.bgLow))
        #expect(tracker.window(for: WindowID(idPairs.last!.active))?.isFocused == false)
        #expect(tracker.window(for: WindowID(idPairs.last!.bgLow))?.isFocused == true)

        // An inactive app firing focusedWindowChanged must not steal focus.
        await coordinator.handleAXEvent(
            AXObserverNotificationEvent(pid: 20, windowID: WindowID(idPairs.last!.active), kind: .focusedWindowChanged)
        )
        #expect(await coordinator.focusedWindowID() == WindowID(idPairs.last!.bgLow))

        await tracker.stop()
    }

    @Test("Pending-close window and active non-regular app cannot enter inventory or steal focusedWindowID (Probe 3B)")
    func pendingClosesAndNonRegularPolicyFocusGuards() async {
        let axClient = FakeAXClient()
        let appProvider = FakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 10, bundleIdentifier: "com.regular.App", localizedName: "RegularApp", isRegularActivationPolicy: true, isActive: true),
            RunningApplicationDescriptor(pid: 99, bundleIdentifier: "com.helper.MenuBar", localizedName: "HelperApp", isRegularActivationPolicy: false, isActive: true)
        ])

        let w1 = AXWindowSnapshot(windowID: WindowID(200), pid: 10, title: "ClosingWin", frame: CGRect(x: 0, y: 0, width: 500, height: 500), isFocused: true)
        let w2 = AXWindowSnapshot(windowID: WindowID(201), pid: 10, title: "StayingWin", frame: CGRect(x: 500, y: 0, width: 500, height: 500), isFocused: false)
        let helperWin = AXWindowSnapshot(windowID: WindowID(990), pid: 99, title: "Popover", frame: CGRect(x: 100, y: 100, width: 300, height: 200), isFocused: true)

        axClient.setWindows([w1, w2], for: 10)
        axClient.setWindows([helperWin], for: 99)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let sleepController = DeterministicSleepController()
        let topology = FakeDisplayTopologyProvider(monitors: [
            makeMonitor(displayID: 1, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), serial: "MON-1", isMain: true)
        ])
        let closeVerifier = FakeWindowCloseVerifier(presentWindows: [(WindowID(201), 10)])

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topology,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            sleep: { try await sleepController.sleep($0) }
        )

        _ = await coordinator.refreshAll()
        #expect(await coordinator.currentWindows().map(\.windowID) == [WindowID(200), WindowID(201)])
        #expect(await coordinator.focusedWindowID() == WindowID(200))

        // Probe 3B.1: Put window 200 into pendingCloses via .windowDestroyed, then deliver late .focusedWindowChanged(200).
        axClient.setWindows([w2], for: 10)
        await coordinator.handleAXEvent(
            AXObserverNotificationEvent(pid: 10, windowID: WindowID(200), kind: .windowDestroyed)
        )
        #expect(await coordinator.pendingCloseWindowIDs() == Set([WindowID(200)]))
        #expect(await coordinator.focusedWindowID() != WindowID(200))

        await coordinator.handleAXEvent(
            AXObserverNotificationEvent(pid: 10, windowID: WindowID(200), kind: .focusedWindowChanged)
        )
        #expect(await coordinator.focusedWindowID() != WindowID(200))

        // If window 201 becomes focused, a late .focusedWindowChanged for pending-close 200 must not steal focus from 201.
        let w2Focused = AXWindowSnapshot(windowID: WindowID(201), pid: 10, title: "StayingWin", frame: CGRect(x: 500, y: 0, width: 500, height: 500), isFocused: true)
        axClient.setWindows([w2Focused], for: 10)
        await coordinator.handleAXEvent(
            AXObserverNotificationEvent(pid: 10, windowID: WindowID(201), kind: .focusedWindowChanged)
        )
        #expect(await coordinator.focusedWindowID() == WindowID(201))
        await coordinator.handleAXEvent(
            AXObserverNotificationEvent(pid: 10, windowID: WindowID(200), kind: .focusedWindowChanged)
        )
        #expect(await coordinator.focusedWindowID() == WindowID(201))

        // Probe 3B.2 & 3B.3: refresh(pid:) and .focusedWindowChanged on an active non-regular app must not track its windows or steal focus.
        await coordinator.refresh(pid: 99)
        #expect(await coordinator.currentWindows().map(\.windowID) == [WindowID(200), WindowID(201)])

        await coordinator.handleAXEvent(
            AXObserverNotificationEvent(pid: 99, windowID: WindowID(990), kind: .focusedWindowChanged)
        )
        #expect(await coordinator.focusedWindowID() == WindowID(201))

        // Also flush coalesced events for PID 99 and verify non-regular windows still do not enter inventory.
        await coordinator.flushCoalescedEventsNow()
        #expect(await coordinator.currentWindows().map(\.windowID) == [WindowID(200), WindowID(201)])
        #expect(await coordinator.focusedWindowID() == WindowID(201))

        // If a previously regular app transitions to non-regular policy, refresh(pid:) prunes its stale windows.
        appProvider.setApplications([
            RunningApplicationDescriptor(pid: 10, bundleIdentifier: "com.regular.App", localizedName: "RegularApp", isRegularActivationPolicy: false, isActive: true),
            RunningApplicationDescriptor(pid: 99, bundleIdentifier: "com.helper.MenuBar", localizedName: "HelperApp", isRegularActivationPolicy: false, isActive: true)
        ])
        await coordinator.refresh(pid: 10)
        #expect(await coordinator.currentWindows().isEmpty)
        #expect(await coordinator.focusedWindowID() == nil)
    }

    @Test("WindowTracker handles off-main-thread real MonitorManager.refresh() without SIGTRAP and updates display assignments")
    @MainActor
    func offMainThreadRealMonitorManagerRefreshUpdatesDisplayAssignments() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageM1TrackerMgr-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let mainRaw = RawDisplayInfo(
            displayID: 1,
            localizedName: "Main",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
            primaryDisplayHeight: 1440,
            isMain: true
        )
        let extRaw = RawDisplayInfo(
            displayID: 2,
            localizedName: "External",
            appKitFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 1440,
            isMain: false
        )
        let fp1 = DisplayFingerprint(displayUUID: "UUID-1", hardwareSerial: "SER-1", vendorID: 0x05AC, modelID: 0x01)
        let fp2 = DisplayFingerprint(displayUUID: "UUID-2", hardwareSerial: "SER-2", vendorID: 0x10AC, modelID: 0x02)

        let screenReader = FakeDisplayScreenReader(displays: [mainRaw])
        let serialReader = FakeDisplayHardwareSerialReader(fingerprints: [1: fp1, 2: fp2])
        let monitorManager = MonitorManager(
            screenReader: screenReader,
            serialReader: serialReader,
            nicknameStore: MonitorNicknameStore(paths: paths),
            spacingConfig: DisplaySpacingConfiguration(paths: paths),
            observeSystemEvents: false
        )
        _ = await Task.detached(priority: .userInitiated) {
            await monitorManager.refresh()
        }.value

        let axClient = FakeAXClient()
        let appProvider = FakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 10, bundleIdentifier: "com.test.App", localizedName: "TestApp", isActive: true)
        ])
        // Positioned in secondary display's CG coordinates (x=2700, y=450); falls back to main display while disconnected.
        let win = AXWindowSnapshot(
            windowID: WindowID(701),
            pid: 10,
            title: "Side Window",
            frame: CGRect(x: 2700, y: 450, width: 600, height: 500),
            isFocused: true
        )
        axClient.setWindows([win], for: 10)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: monitorManager,
            appProvider: appProvider,
            closeVerifier: FakeWindowCloseVerifier(presentWindows: [(WindowID(701), 10)])
        )
        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)
        let tracker = WindowTracker(
            coordinator: coordinator,
            observerAuthority: authority,
            topologyProvider: monitorManager,
            appProvider: appProvider,
            observeWorkspaceNotifications: false
        )

        await tracker.start()
        #expect(tracker.windows.count == 1)
        #expect(tracker.windows.first?.displayID == 1)
        #expect(tracker.windows(onDisplayStableKey: fp1.stableKey).map(\.windowID) == [WindowID(701)])

        // Connect external display off the main thread via MonitorManager.refresh().
        screenReader.setDisplays([mainRaw, extRaw])
        _ = await Task.detached(priority: .userInitiated) {
            await monitorManager.refresh()
        }.value

        await tracker.waitForPendingTopologyRefresh()
        #expect(tracker.windows.first?.displayID == 2)
        #expect(tracker.windows(onDisplayStableKey: fp2.stableKey).map(\.windowID) == [WindowID(701)])
        #expect(tracker.windows(onDisplayStableKey: fp1.stableKey).isEmpty)

        // Disconnect external display off the main thread -> window falls back to main display.
        screenReader.setDisplays([mainRaw])
        _ = await Task.detached(priority: .userInitiated) {
            await monitorManager.refresh()
        }.value

        await tracker.waitForPendingTopologyRefresh()
        #expect(tracker.windows.first?.displayID == 1)
        #expect(tracker.windows(onDisplayStableKey: fp1.stableKey).map(\.windowID) == [WindowID(701)])

        await tracker.stop()
    }

    @Test("WindowTracker starting with AX denied unpauses and attaches on initial AX grant and stays inactive after stop")
    @MainActor
    func windowTrackerInitialAXGrantUnpausesAndRespectsStop() async {
        let monitor = makeMonitor(displayID: 1, frame: CGRect(x: 0, y: 0, width: 2560, height: 1440), serial: "MON-1", isMain: true)
        let win = AXWindowSnapshot(windowID: WindowID(801), pid: 10, title: "Initial Grant Doc", frame: CGRect(x: 100, y: 100, width: 700, height: 500), isFocused: true)

        // Scenario 1: Start denied -> initial AX grant activates tracking, attaches observer, and loads windows.
        do {
            let axClient = FakeAXClient(trusted: false)
            let appProvider = FakeRunningApplicationProvider(apps: [
                RunningApplicationDescriptor(pid: 10, bundleIdentifier: "com.test.App", localizedName: "TestApp", isActive: true)
            ])
            axClient.setWindows([win], for: 10)

            let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
            defer { registry.shutdownAll() }

            let topology = FakeDisplayTopologyProvider(monitors: [monitor])
            let tccChecker = FakeTCCChecker(accessibilityTrusted: false, screenRecordingGranted: true, automationStatus: .granted)
            let permissions = PermissionsManager(checker: tccChecker, observeSystemNotifications: false)
            defer { permissions.stopMonitoring() }

            let coordinator = WindowInventoryCoordinator(
                axClient: axClient,
                scheduler: registry,
                topologyProvider: topology,
                appProvider: appProvider,
                closeVerifier: FakeWindowCloseVerifier(presentWindows: [(WindowID(801), 10)])
            )
            let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)
            let tracker = WindowTracker(
                coordinator: coordinator,
                observerAuthority: authority,
                topologyProvider: topology,
                appProvider: appProvider,
                permissionsManager: permissions,
                observeWorkspaceNotifications: false
            )

            await tracker.start()
            #expect(tracker.isTracking == true)
            #expect(tracker.isPausedForPermissionLoss == true)
            #expect(tracker.windows.isEmpty)
            #expect(authority.attachedPIDs().isEmpty)
            #expect(axClient.attachCount(for: 10) == 0)

            tccChecker.setAccessibilityTrusted(true)
            axClient.setTrusted(true)
            _ = permissions.refreshSyncAccessibilityAndScreenRecording()
            await tracker.waitForPendingRecovery()

            #expect(permissions.accessibilityRecoveryState == .healthy)
            #expect(tracker.isPausedForPermissionLoss == false)
            #expect(authority.attachedPIDs() == Set([10]))
            #expect(axClient.attachCount(for: 10) == 1)
            #expect(tracker.windows.map(\.windowID) == [WindowID(801)])
            #expect(tracker.focusedWindowID == WindowID(801))

            await tracker.stop()
        }

        // Scenario 2: Initial AX grant occurring after tracker.stop() keeps tracker inactive and observers detached.
        do {
            let axClient = FakeAXClient(trusted: false)
            let appProvider = FakeRunningApplicationProvider(apps: [
                RunningApplicationDescriptor(pid: 10, bundleIdentifier: "com.test.App", localizedName: "TestApp", isActive: true)
            ])
            axClient.setWindows([win], for: 10)

            let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
            defer { registry.shutdownAll() }

            let topology = FakeDisplayTopologyProvider(monitors: [monitor])
            let tccChecker = FakeTCCChecker(accessibilityTrusted: false, screenRecordingGranted: true, automationStatus: .granted)
            let permissions = PermissionsManager(checker: tccChecker, observeSystemNotifications: false)
            defer { permissions.stopMonitoring() }

            let coordinator = WindowInventoryCoordinator(
                axClient: axClient,
                scheduler: registry,
                topologyProvider: topology,
                appProvider: appProvider,
                closeVerifier: FakeWindowCloseVerifier(presentWindows: [(WindowID(801), 10)])
            )
            let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)
            let tracker = WindowTracker(
                coordinator: coordinator,
                observerAuthority: authority,
                topologyProvider: topology,
                appProvider: appProvider,
                permissionsManager: permissions,
                observeWorkspaceNotifications: false
            )

            await tracker.start()
            #expect(tracker.isPausedForPermissionLoss == true)
            await tracker.stop()
            #expect(tracker.isTracking == false)

            tccChecker.setAccessibilityTrusted(true)
            axClient.setTrusted(true)
            _ = permissions.refreshSyncAccessibilityAndScreenRecording()
            await tracker.waitForPendingRecovery()

            #expect(tracker.isTracking == false)
            #expect(tracker.windows.isEmpty)
            #expect(authority.attachedPIDs().isEmpty)
            #expect(axClient.attachCount(for: 10) == 0)
        }
    }
}
