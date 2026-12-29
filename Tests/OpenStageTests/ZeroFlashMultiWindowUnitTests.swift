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

private final class RecordingWindowFrameParker: WindowFrameParking, @unchecked Sendable {
    private struct State: Sendable {
        var restored: [(WindowID, PersistedRect)] = []
        var parked: [(WindowID, PersistedRect?)] = []
        var frames: [WindowID: PersistedRect] = [:]
        var shouldSucceedRestore: Bool = true
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func readFrame(of windowID: WindowID) -> PersistedRect? {
        lock.withLock { $0.frames[windowID] }
    }

    func parkOffscreen(windowID: WindowID, originalFrame: PersistedRect?) -> Bool {
        lock.withLock { $0.parked.append((windowID, originalFrame)) }
        return true
    }

    func restoreFrame(windowID: WindowID, originalFrame: PersistedRect) -> Bool {
        lock.withLock { state in
            state.restored.append((windowID, originalFrame))
            state.frames[windowID] = originalFrame
            return state.shouldSucceedRestore
        }
    }

    var restoredCalls: [(WindowID, PersistedRect)] {
        lock.withLock { $0.restored }
    }
}

@Suite("Feature 003 — Zero-Flash Multi-Window Unit Tests", .serialized)
struct ZeroFlashMultiWindowUnitTests {
    private func makeTempDir(_ label: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStage003-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("A1: Legacy v1 WindowStashJournalRecord decodes cleanly with empty parkedTabEntries")
    func legacyV1JournalDecodesWithEmptyParkedTabEntries() throws {
        let sessionID = UUID()
        let json = """
        {
          "schemaVersion": 1,
          "ownerPID": 1234,
          "sessionID": "\(sessionID.uuidString)",
          "updatedAt": "2026-12-19T00:00:00Z",
          "stashSpaceID": null,
          "stashMethod": "miniaturizeHide",
          "entries": []
        }
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(WindowStashJournalRecord.self, from: Data(json.utf8))
        #expect(decoded.schemaVersion == 1)
        #expect(decoded.ownerPID == 1234)
        #expect(decoded.entries.isEmpty)
        #expect(decoded.parkedTabEntries.isEmpty)
    }

    @Test("A2: WindowStashJournal parkedTabEntries round-trip isolated from entries and cachedStashedWindowIDs")
    func parkedTabEntriesIsolatedFromCachedStashedWindowIDs() throws {
        let dir = try makeTempDir("journal-isolation")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = AppSupportPaths(rootURL: dir)
        let journal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        defer { journal.releaseLease() }

        let stageID = StageID()
        let paneID = UUID()
        let stashedWID = WindowID(1001)
        let parkedWID = WindowID(2002)

        try journal.recordStashedWindows(
            [
                StashedWindowRecord(
                    windowID: stashedWID,
                    pid: 500,
                    bundleIdentifier: "com.example.stashed",
                    stageID: stageID,
                    stashMethod: .miniaturizeHide,
                    originalFrame: PersistedRect(x: 100, y: 120, width: 900, height: 600)
                )
            ],
            stashSpaceID: nil,
            method: .miniaturizeHide
        )

        let parked = ParkedTabWindowRecord(
            windowID: parkedWID,
            pid: 600,
            bundleIdentifier: "com.example.parked",
            stageID: stageID,
            displayKey: "disp-main-101",
            paneID: paneID,
            originalFrame: PersistedRect(x: 80, y: 60, width: 1100, height: 740),
            parkedAt: Date()
        )
        try journal.recordParkedTabWindows([parked])

        // Critical isolation invariant: active-Stage parked tabs NEVER pollute cachedStashedWindowIDs().
        #expect(journal.cachedStashedWindowIDs() == Set([stashedWID]))
        #expect(!journal.cachedStashedWindowIDs().contains(parkedWID))

        let pendingParked = try journal.pendingParkedTabEntries()
        #expect(pendingParked.count == 1)
        #expect(pendingParked.first?.windowID == parkedWID)
        #expect(pendingParked.first?.originalFrame == parked.originalFrame)

        // Removing a restored parked tab leaves inactive-Stage `entries` untouched.
        try journal.removeRestoredParkedTabWindows([parkedWID])
        #expect((try journal.pendingParkedTabEntries()).isEmpty)
        #expect(journal.cachedStashedWindowIDs() == Set([stashedWID]))

        // clearAll clears both arrays.
        try journal.recordParkedTabWindows([parked])
        try journal.clearAll()
        #expect((try journal.pendingParkedTabEntries()).isEmpty)
        #expect((try journal.pendingRescueEntries()).isEmpty)
    }

    @Test("A3: WatchdogEntryHandler rescues parkedTabEntries even when stashed entries is empty")
    func watchdogRescuesParkedTabEntriesWhenStashedEntriesEmpty() throws {
        let dir = try makeTempDir("watchdog-parked")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = AppSupportPaths(rootURL: dir)
        let writerJournal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        let originalFrame = PersistedRect(x: 200, y: 140, width: 960, height: 680)
        let parkedWID = WindowID(3003)

        try writerJournal.recordParkedTabWindows([
            ParkedTabWindowRecord(
                windowID: parkedWID,
                pid: 700,
                bundleIdentifier: "com.example.reader",
                stageID: StageID(),
                displayKey: "disp-main-101",
                paneID: UUID(),
                originalFrame: originalFrame,
                parkedAt: Date()
            )
        ])
        writerJournal.releaseLease()

        let parker = RecordingWindowFrameParker()
        let skyLight = FakeSkyLightBridge()
        let config = WatchdogCLIArguments(
            parentPID: 99999,
            journalURL: paths.windowStashJournalURL,
            lockURL: paths.windowStashLockURL
        )
        let report = try WatchdogEntryHandler.performRescue(
            config: config,
            skyLight: skyLight,
            fileLock: POSIXFileLock(lockURL: paths.windowStashLockURL),
            durableFile: DurableFile(useFullFsync: false),
            frameParker: parker,
            symbolicHotKeyDriver: nil,
            restoreSystemSwitcherHotKeys: false,
            waitForLock: false
        )

        #expect(!report.wasJournalMissingOrEmpty)
        #expect(report.rescuedWindowIDs.contains(parkedWID))
        #expect(report.failedWindowIDs.isEmpty)
        #expect(parker.restoredCalls.contains(where: { $0.0 == parkedWID && $0.1 == originalFrame }))

        let verifier = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        #expect((try verifier.pendingParkedTabEntries()).isEmpty)
        verifier.releaseLease()
    }

    // MARK: - Batch B: Layer 1 Same-Stage Zero-Flash Corner-Park (FR-001–FR-004, FR-012)

    private func configureSIPEnforcedSkyLight(_ bridge: FakeSkyLightBridge) {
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
            state.failSetWindowAlpha = true
        }
    }

    @MainActor
    private func waitUntil(
        timeoutMs: Int = 1200,
        _ condition: @MainActor () -> Bool
    ) async {
        let deadline = ContinuousClock.now + .milliseconds(timeoutMs)
        while !condition(), ContinuousClock.now < deadline {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(15))
        }
    }

    @Test("B1 (FR-001): Same-PID inactive sibling tab parks at outer corner with zero minimizeWindow calls")
    @MainActor
    func samePIDInactiveSiblingParksWithoutMinimize() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidPreview: pid_t = 8101
        let w1 = WindowID(81011)
        let w2 = WindowID(81012)
        let originalFrame2 = CGRect(x: 40, y: 60, width: 920, height: 700)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidPreview, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pidPreview, title: "Doc1.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 920, height: 700), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pidPreview, title: "Doc2.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: originalFrame2, isMain: false, isFocused: false)
        ], for: pidPreview)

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
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [w1, w2], activeTabIndex: 0, mruWindowIDs: [w1, w2])
        ]

        harness.axClient.resetOperationLog()
        let sync = container.syncTabStackInactiveVisibility(activeWindows: [w1], inactiveWindows: [w2])
        await sync.task?.value

        #expect(container.tabStackParkedWindowIDs.contains(w2))
        #expect(container.tabStackMinimizedWindowIDs.isEmpty)
        #expect(sync.minimizedByPID.isEmpty)
        #expect(container.protectedAlphaHiddenWindowIDs().contains(w2))
        #expect(container.isWindowConcealedByTabStack(w2))
        #expect(!harness.axClient.operationLog.contains("minimize:\(w2.rawValue)"))
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidPreview, windowID: w2))?.isMinimized == false)

        let parkedSnap = try #require(try harness.axClient.readWindowSnapshot(pid: pidPreview, windowID: w2))
        let displayBounds = container.monitorManager.connectedMonitors().map(\.frame)
        #expect(LiveWindowFrameParker.isFrameCornerParked(parkedSnap.frame, in: displayBounds))
        #expect(abs(parkedSnap.frame.width - originalFrame2.width) <= 1.0)
        #expect(abs(parkedSnap.frame.height - originalFrame2.height) <= 1.0)

        let persistedParked = try container.stashJournal.pendingParkedTabEntries()
        #expect(persistedParked.contains(where: { $0.windowID == w2 }))
        #expect(!container.stashJournal.cachedStashedWindowIDs().contains(w2))

        // Switch to .native restores parked tab to original frame and clears parkedTabEntries (FR-012)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .native)
        await container.handleDisplayModeOverrideChanged(displayKey: mon.stableKey)
        await waitUntil { !container.tabStackParkedWindowIDs.contains(w2) }
        await waitUntil { ((try? container.stashJournal.pendingParkedTabEntries()) ?? []).isEmpty }
        let restoredSnap = try #require(try harness.axClient.readWindowSnapshot(pid: pidPreview, windowID: w2))
        #expect(abs(restoredSnap.frame.origin.x - originalFrame2.origin.x) <= 1.0)
        #expect(abs(restoredSnap.frame.origin.y - originalFrame2.origin.y) <= 1.0)
        #expect((try container.stashJournal.pendingParkedTabEntries()).isEmpty)
    }

    @Test("B2 (FR-003a): Clamp-rejected sibling enclosed by active tab falls back to coveredBehind without minimize")
    @MainActor
    func clampRejectedCoveredSiblingUsesCoveredBehind() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidApp: pid_t = 8201
        let wActive = WindowID(82011)
        let wClamped = WindowID(82012)
        let activeFrame = CGRect(x: 40, y: 60, width: 1000, height: 760)
        let clampedFrame = CGRect(x: 80, y: 100, width: 600, height: 500)

        harness.axClient.setFrameOverride { requested, _, wid in
            if wid == wClamped {
                return clampedFrame
            }
            return requested
        }
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidApp, bundleIdentifier: "com.example.clamped", localizedName: "Clamped", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wActive, pid: pidApp, title: "Active", role: "AXWindow", subrole: "AXStandardWindow", frame: activeFrame, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wClamped, pid: pidApp, title: "Small", role: "AXWindow", subrole: "AXStandardWindow", frame: clampedFrame, isMain: false, isFocused: false)
        ], for: pidApp)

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
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [wActive, wClamped], activeTabIndex: 0, mruWindowIDs: [wActive, wClamped])
        ]

        let sync = container.syncTabStackInactiveVisibility(activeWindows: [wActive], inactiveWindows: [wClamped])
        await sync.task?.value
        await waitUntil {
            container.tabStackCoveredBehindWindowIDs.contains(wClamped)
        }

        #expect(container.tabStackCoveredBehindWindowIDs.contains(wClamped))
        #expect(!container.tabStackParkedWindowIDs.contains(wClamped))
        #expect(!container.tabStackMinimizedWindowIDs.contains(wClamped))
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidApp, windowID: wClamped))?.isMinimized == false)
    }

    @Test("B3 (FR-003b): Clamp-rejected uncovered sibling degrades only that window to AXMinimized")
    @MainActor
    func clampRejectedUncoveredSiblingDegradesSingleWindowToMinimize() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidApp: pid_t = 8301
        let wActive = WindowID(83011)
        let wClampedWide = WindowID(83012)
        let activeFrame = CGRect(x: 40, y: 60, width: 700, height: 600)
        let wideFrame = CGRect(x: 20, y: 60, width: 1400, height: 800)

        harness.axClient.setFrameOverride { requested, _, wid in
            if wid == wClampedWide {
                return wideFrame
            }
            return requested
        }
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidApp, bundleIdentifier: "com.example.wide", localizedName: "Wide", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wActive, pid: pidApp, title: "Active", role: "AXWindow", subrole: "AXStandardWindow", frame: activeFrame, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wClampedWide, pid: pidApp, title: "Wide", role: "AXWindow", subrole: "AXStandardWindow", frame: wideFrame, isMain: false, isFocused: false)
        ], for: pidApp)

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
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [wActive, wClampedWide], activeTabIndex: 0, mruWindowIDs: [wActive, wClampedWide])
        ]

        let sync = container.syncTabStackInactiveVisibility(activeWindows: [wActive], inactiveWindows: [wClampedWide])
        await sync.task?.value
        await waitUntil {
            container.tabStackMinimizedWindowIDs.contains(wClampedWide)
                && (try? harness.axClient.readWindowSnapshot(pid: pidApp, windowID: wClampedWide))?.isMinimized == true
        }

        #expect(container.tabStackMinimizedWindowIDs.contains(wClampedWide))
        #expect(!container.tabStackParkedWindowIDs.contains(wClampedWide))
        #expect((try? harness.axClient.readWindowSnapshot(pid: pidApp, windowID: wActive))?.isMinimized == false)
    }

    @Test("B4 (FR-004): Focusing a parked inactive sibling restores pane geometry and activates its tab")
    @MainActor
    func focusingParkedSiblingActivatesTabAndRestoresFrame() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidApp: pid_t = 8401
        let w1 = WindowID(84011)
        let w2 = WindowID(84012)
        let frame2 = CGRect(x: 40, y: 60, width: 920, height: 700)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidApp, bundleIdentifier: "com.example.menu", localizedName: "MenuApp", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pidApp, title: "Doc 1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 920, height: 700), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pidApp, title: "Doc 2", role: "AXWindow", subrole: "AXStandardWindow", frame: frame2, isMain: false, isFocused: false)
        ], for: pidApp)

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
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [w1, w2], activeTabIndex: 0, mruWindowIDs: [w1, w2])
        ]

        let sync = container.syncTabStackInactiveVisibility(activeWindows: [w1], inactiveWindows: [w2])
        await sync.task?.value
        #expect(container.tabStackParkedWindowIDs.contains(w2))

        // Simulate Window menu / Cmd+` selecting w2 past the bounce cooldown.
        let displayBounds = container.monitorManager.connectedMonitors().map(\.frame)
        container.lastTabStackHideActionUptime = ProcessInfo.processInfo.systemUptime - 5.0
        container.handleTrackerEventForAutoRetile(.focusedWindowChanged(w2))
        await waitUntil {
            guard container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == w2,
                  !container.tabStackParkedWindowIDs.contains(w2),
                  let snap = try? harness.axClient.readWindowSnapshot(pid: pidApp, windowID: w2) else {
                return false
            }
            return !LiveWindowFrameParker.isFrameCornerParked(snap.frame, in: displayBounds)
        }

        #expect(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.activeWindowID == w2)
        #expect(!container.tabStackParkedWindowIDs.contains(w2))
        let restored = try #require(try harness.axClient.readWindowSnapshot(pid: pidApp, windowID: w2))
        #expect(!LiveWindowFrameParker.isFrameCornerParked(restored.frame, in: displayBounds))
    }

    @Test("B5 (FR-002): commitTabStackSelection restores and raises incoming BEFORE parking outgoing")
    @MainActor
    func commitTabStackSelectionRestoresAndRaisesBeforeParkingOutgoing() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidApp: pid_t = 8501
        let w1 = WindowID(85011)
        let w2 = WindowID(85012)
        let frame1 = CGRect(x: 40, y: 60, width: 1200, height: 760)
        let frame2 = CGRect(x: 40, y: 60, width: 1200, height: 760)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidApp, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pidApp, title: "Doc1.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: frame1, isMain: false, isFocused: false),
            AXWindowSnapshot(windowID: w2, pid: pidApp, title: "Doc2.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: frame2, isMain: true, isFocused: true)
        ], for: pidApp)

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
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [w1, w2], activeTabIndex: 1, mruWindowIDs: [w2, w1])
        ]

        let initialSync = container.syncTabStackInactiveVisibility(activeWindows: [w2], inactiveWindows: [w1])
        await initialSync.task?.value
        #expect(container.tabStackParkedWindowIDs.contains(w1))

        harness.axClient.resetOperationLog()
        var nextStates = try #require(container.bentoPaneStatesByStageDisplay[sdKey])
        nextStates[paneID]?.activeTabIndex = 0
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: nextStates, activeWindowID: w1)

        let log = harness.axClient.operationLog
        let restoreW1 = try #require(log.firstIndex(of: "frame:\(w1.rawValue)"))
        let raiseW1 = try #require(log.firstIndex(of: "raise:\(w1.rawValue)"))
        let parkW2 = try #require(log.lastIndex(of: "frame:\(w2.rawValue)"))
        #expect(restoreW1 < parkW2)
        #expect(raiseW1 < parkW2)
        #expect(!log.contains("minimize:\(w2.rawValue)"))
        #expect(container.postSamePIDMinimizeFocusTask == nil)
    }

    // MARK: - Batch C: Layer 2 Stage-Departure Pre-Park & Cascade Spawn Rescue (FR-005, FR-006)

    @Test("C1 (FR-005): LiveWindowVisibilityController pre-parks outgoing window strictly BEFORE hideApplication and restores exact frame")
    @MainActor
    func visibilityControllerPreParksBeforeHideAndRestoresExactFrame() throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 7101
        let wid = WindowID(71011)
        let original = CGRect(x: 120, y: 90, width: 960, height: 680)
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Report.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: original, isMain: true, isFocused: true)
        ], for: pid)

        let events = OSAllocatedUnfairLock<[String]>(initialState: [])
        axClient.setFrameOverride { requested, _, _ in
            events.withLock { $0.append("park:\(Int(requested.origin.x)),\(Int(requested.origin.y))") }
            return requested
        }

        final class RecordingVisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
            private let events: OSAllocatedUnfairLock<[String]>
            private let hidden = OSAllocatedUnfairLock<Set<pid_t>>(initialState: [])
            init(events: OSAllocatedUnfairLock<[String]>) { self.events = events }
            @MainActor func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
                hidden.withLock { $0.contains(pid) ? .hidden : .visible }
            }
            @MainActor func hideApplication(pid: pid_t) -> Bool {
                events.withLock { $0.append("hide:\(pid)") }
                hidden.withLock { _ = $0.insert(pid) }
                return true
            }
            @MainActor func unhideApplication(pid: pid_t) -> Bool {
                events.withLock { $0.append("unhide:\(pid)") }
                hidden.withLock { _ = $0.remove(pid) }
                return true
            }
        }

        let driver = RecordingVisibilityDriver(events: events)
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { _ in (try? axClient.readWindowSnapshot(pid: pid, windowID: wid))?.frame },
            displaysProvider: { [display] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            frameParker: parker,
            preParkBeforeAppHide: true
        )
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wid: pid])

        #expect(controller.miniaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(original)))
        let log = events.withLock { $0 }
        let parkIdx = try #require(log.firstIndex(where: { $0.hasPrefix("park:1918,1078") }))
        let hideIdx = try #require(log.firstIndex(of: "hide:\(pid)"))
        #expect(parkIdx < hideIdx)

        #expect(controller.unminiaturize(windowID: wid, fallbackOriginalFrame: nil))
        let restored = try #require(try axClient.readWindowSnapshot(pid: pid, windowID: wid))
        #expect(abs(restored.frame.origin.x - original.origin.x) <= 1.0)
        #expect(abs(restored.frame.origin.y - original.origin.y) <= 1.0)
        #expect(abs(restored.frame.width - original.width) <= 1.0)
        #expect(abs(restored.frame.height - original.height) <= 1.0)
    }

    @Test("C2 (FR-005 clamp): Clamp-rejected pre-park rolls back without recording parked frame and still hides app")
    @MainActor
    func clampRejectedPreParkRollsBackAndStillHidesApp() throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 7201
        let wid = WindowID(72011)
        let original = CGRect(x: 100, y: 100, width: 800, height: 600)
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Clamped", role: "AXWindow", subrole: "AXStandardWindow", frame: original, isMain: true, isFocused: true)
        ], for: pid)
        axClient.setFrameOverride { _, _, _ in original }

        let driver = FakeTabStackVisibilityDriver()
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { _ in (try? axClient.readWindowSnapshot(pid: pid, windowID: wid))?.frame },
            displaysProvider: { [display] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            frameParker: parker,
            preParkBeforeAppHide: true
        )
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wid: pid])

        #expect(controller.miniaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(original)))
        #expect(driver.hiddenPIDs.contains(pid))
        #expect(controller.parkedFrameForTesting(wid) == nil)
    }

    @Test("C3 (FR-005 handoff): releaseAppHiddenWindowWithoutUnhidingWithFrame transfers pre-parked original frame without waking PID")
    @MainActor
    func releaseAppHiddenPreParkedTransfersOriginalFrameWithoutUnhiding() throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 7301
        let wid = WindowID(73011)
        let original = CGRect(x: 150, y: 110, width: 900, height: 650)
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "InactiveTab.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: original, isMain: false, isFocused: false)
        ], for: pid)

        let driver = FakeTabStackVisibilityDriver()
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { _ in (try? axClient.readWindowSnapshot(pid: pid, windowID: wid))?.frame },
            displaysProvider: { [display] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            frameParker: parker,
            preParkBeforeAppHide: true
        )
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wid: pid])

        #expect(controller.miniaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(original)))
        #expect(driver.hiddenPIDs.contains(pid))
        driver.resetEvents()

        let handoff = try #require(controller.releaseAppHiddenWindowWithoutUnhidingWithFrame(windowID: wid))
        #expect(handoff.pid == pid)
        #expect(handoff.parkedOriginalFrame == PersistedRect(original))
        #expect(driver.events.isEmpty)
        #expect(driver.hiddenPIDs.contains(pid))
    }

    // MARK: - Batch D: Layer 3 Live-PID Lineage Slot-Claim Block & Floating Z-Order Shield (FR-007–FR-009)

    @Test("D1 (FR-007): Live PID spawning empty-title secondary window is blocked from closed/historical/in-place tab slots while relaunch reclaims")
    @MainActor
    func livePIDEmptyTitleSecondaryWindowBlockedFromSlotClaims() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let container = harness.container
        container.tabStackAppVisibilityDriver = FakeTabStackVisibilityDriver()
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidWeChat: pid_t = 7401
        let wMain = WindowID(74011)
        let wClosed = WindowID(74012)
        let wPopupEmpty = WindowID(74013)
        let popupNatural = CGRect(x: 320, y: 180, width: 420, height: 640)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1100, height: 760), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wClosed, pid: pidWeChat, title: "ClosedDoc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1100, height: 760), isMain: false, isFocused: false)
        ], for: pidWeChat)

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
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [wMain, wClosed], activeTabIndex: 0, mruWindowIDs: [wMain, wClosed])
        ]

        // Record closed slot for wClosed on same bundle + stage, then remove wClosed from pane and AX.
        let closedTracked = try #require(container.windowTracker.window(for: wClosed))
        container.recordRecentClosedTabSlotIfNeeded(for: closedTracked)
        container.bentoPaneStatesByStageDisplay[sdKey]?[paneID]?.windowIDs.removeAll { $0 == wClosed }

        // Spawn empty-title secondary window from the STILL-LIVE pidWeChat.
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1100, height: 760), isMain: true, isFocused: false),
            AXWindowSnapshot(windowID: wPopupEmpty, pid: pidWeChat, title: "", role: "AXWindow", subrole: "AXStandardWindow", frame: popupNatural, isMain: false, isFocused: true)
        ], for: pidWeChat)
        await container.windowTracker.refreshAll()

        #expect(container.pidOwnsOtherLiveManagedWindow(pid: pidWeChat, excludingWindowID: wPopupEmpty, inStageID: stageID))
        let popupTracked = try #require(container.windowTracker.window(for: wPopupEmpty))
        let claimedByLivePID = container.claimRecentClosedTabSlotsIfNeeded(for: [popupTracked])
        #expect(!claimedByLivePID)

        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false)
        let paneAfter = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID])
        #expect(!paneAfter.windowIDs.contains(wPopupEmpty))
        let popupSnap = try #require(try harness.axClient.readWindowSnapshot(pid: pidWeChat, windowID: wPopupEmpty))
        #expect(abs(popupSnap.frame.width - popupNatural.width) <= 1.0)
        #expect(abs(popupSnap.frame.height - popupNatural.height) <= 1.0)

        // Genuine relaunch (new PID with 0 other live managed windows) still reclaims slot at exact index 1.
        let relaunchedPID: pid_t = 7499
        let wRelaunched = WindowID(74991)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: relaunchedPID, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([], for: pidWeChat)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wRelaunched, pid: relaunchedPID, title: "ClosedDoc", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1100, height: 760), isMain: true, isFocused: true)
        ], for: relaunchedPID)
        await container.windowTracker.refreshAll()
        await container.stageManager.waitForPendingTrackerEvents()
        await waitUntil { container.stageManager.stageContaining(windowID: wRelaunched) != nil }
        #expect(!container.pidOwnsOtherLiveManagedWindow(pid: relaunchedPID, excludingWindowID: wRelaunched, inStageID: nil))
        let relaunchedTracked = try #require(container.windowTracker.window(for: wRelaunched))
        _ = container.claimRecentClosedTabSlotsIfNeeded(for: [relaunchedTracked])
        let paneAfterRelaunch = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?[paneID])
        let reclaimedIdx = try #require(paneAfterRelaunch.windowIDs.firstIndex(of: wRelaunched))
        #expect(reclaimedIdx == 1, "pane windowIDs after relaunch: \(paneAfterRelaunch.windowIDs.map(\.rawValue))")
    }

    @Test("D2 (FR-008): 10 passive retiles never raise tiled main window above active same-PID floating sibling")
    @MainActor
    func passiveRetilesNeverRaiseMainWindowAboveFloatingSibling() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let container = harness.container
        container.tabStackAppVisibilityDriver = FakeTabStackVisibilityDriver()
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidApp: pid_t = 7501
        let wMain = WindowID(75011)
        let wFloat = WindowID(75012)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidApp, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "微信", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pidApp, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1100, height: 760), isMain: true, isFocused: false),
            AXWindowSnapshot(windowID: wFloat, pid: pidApp, title: "墨问文章", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 300, y: 150, width: 480, height: 640), isMain: false, isFocused: true)
        ], for: pidApp)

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
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [wMain], activeTabIndex: 0, mruWindowIDs: [wMain])
        ]

        harness.axClient.resetOperationLog()
        for _ in 0..<10 {
            await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, activateFocusedTab: false)
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(!harness.axClient.operationLog.contains("raise:\(wMain.rawValue)"))

        // P2-4 / P3-6 Phase 2: Even when focusedWID is NOT wFloat, WindowServer Z-order with overlapping
        // wFloat in front (and empty WindowServer snapshot fail-safe) must suppress passive raise of wMain.
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pidApp, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1100, height: 760), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wFloat, pid: pidApp, title: "墨问文章", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 300, y: 150, width: 480, height: 640), isMain: false, isFocused: false)
        ], for: pidApp)
        await container.windowTracker.refreshAll()
        container.windowServerSubwindowsProvider = {
            [
                WindowServerSubwindowEntry(windowID: wFloat, ownerPID: pidApp, frame: CGRect(x: 300, y: 150, width: 480, height: 640), layer: 0, isOnScreen: true),
                WindowServerSubwindowEntry(windowID: wMain, ownerPID: pidApp, frame: CGRect(x: 40, y: 60, width: 1100, height: 760), layer: 0, isOnScreen: true)
            ]
        }
        harness.axClient.resetOperationLog()
        await container.performOrSchedulePostAnimationRaise(
            specs: [(stageID: stageID, orderedActiveWindows: [wMain], focusedWindowID: wMain)],
            activateFocusedTab: false
        )
        try? await Task.sleep(for: .milliseconds(40))
        #expect(!harness.axClient.operationLog.contains("raise:\(wMain.rawValue)"))

        container.windowServerSubwindowsProvider = { [] }
        harness.axClient.resetOperationLog()
        await container.performOrSchedulePostAnimationRaise(
            specs: [(stageID: stageID, orderedActiveWindows: [wMain], focusedWindowID: wMain)],
            activateFocusedTab: false
        )
        try? await Task.sleep(for: .milliseconds(40))
        #expect(!harness.axClient.operationLog.contains("raise:\(wMain.rawValue)"))

        // Explicit tab activation DOES raise wMain.
        await container.retileActiveStage(forceInNativeMode: false, recordUndo: false, activateFocusedTab: true)
        await waitUntil { harness.axClient.operationLog.contains("raise:\(wMain.rawValue)") }
        #expect(harness.axClient.operationLog.contains("raise:\(wMain.rawValue)"))
    }

    // MARK: - Batch E: Layer 4 Zero-Whitelist Dual-Tab Compatibility (FR-010, FR-011)

    private final class FakeNativeWindowTabController: NativeWindowTabControlling, @unchecked Sendable {
        private struct State: Sendable {
            var tabCounts: [WindowID: Int?] = [:]
            var scriptedTabCounts: [WindowID: [Int?]] = [:]
            var inspectCounts: [WindowID: Int] = [:]
            var onInspect: (@Sendable (WindowID, Int, Int?, Int) -> Void)?
            var detachCalls: [(pid: pid_t, windowID: WindowID)] = []
            var detachHandler: (@Sendable (pid_t, WindowID) -> Bool)?
        }

        private let lock = OSAllocatedUnfairLock(initialState: State())

        func setTabCount(_ count: Int?, for windowID: WindowID) {
            lock.withLock {
                $0.scriptedTabCounts.removeValue(forKey: windowID)
                $0.tabCounts[windowID] = count
            }
        }

        func setScriptedTabCounts(_ sequence: [Int?], for windowID: WindowID) {
            lock.withLock {
                $0.scriptedTabCounts[windowID] = sequence
                $0.inspectCounts[windowID] = 0
            }
        }

        func setOnInspect(_ handler: @escaping @Sendable (WindowID, Int, Int?, Int) -> Void) {
            lock.withLock { $0.onInspect = handler }
        }

        func setDetachHandler(_ handler: @escaping @Sendable (pid_t, WindowID) -> Bool) {
            lock.withLock { $0.detachHandler = handler }
        }

        var detachCalls: [pid_t] {
            lock.withLock { $0.detachCalls.map(\.pid) }
        }

        var detachTargets: [(pid: pid_t, windowID: WindowID)] {
            lock.withLock { $0.detachCalls }
        }

        func inspectNativeTabCount(pid _: pid_t, windowID: WindowID) async -> Int? {
            let result = lock.withLock { state -> (Int, Int?, Int, (@Sendable (WindowID, Int, Int?, Int) -> Void)?) in
                let callNumber = (state.inspectCounts[windowID] ?? 0) + 1
                state.inspectCounts[windowID] = callNumber
                let value: Int?
                if var sequence = state.scriptedTabCounts[windowID], !sequence.isEmpty {
                    if sequence.count == 1 {
                        value = sequence[0]
                    } else {
                        value = sequence.removeFirst()
                        state.scriptedTabCounts[windowID] = sequence
                    }
                } else {
                    value = state.tabCounts[windowID] ?? nil
                }
                return (callNumber, value, state.detachCalls.count, state.onInspect)
            }
            result.3?(windowID, result.0, result.1, result.2)
            return result.1
        }

        func detachActiveNativeTabViaIdentifier(pid: pid_t, windowID: WindowID) async -> Bool {
            let handler = lock.withLock { state -> (@Sendable (pid_t, WindowID) -> Bool)? in
                state.detachCalls.append((pid, windowID))
                return state.detachHandler
            }
            return handler?(pid, windowID) ?? false
        }
    }

    @Test("E1 (FR-010): Active-Stage native tab stays intact with zero detach calls and updated workspace tab title")
    @MainActor
    func activeStageNativeTabStaysIntactWithoutDetach() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let fakeTabs = FakeNativeWindowTabController()
        let container = harness.container
        container.nativeWindowTabController = fakeTabs
        container.preferencesStore.springAnimationEnabled = false

        let pidReader: pid_t = 7601
        let wDoc = WindowID(76011)
        fakeTabs.setTabCount(1, for: wDoc)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidReader, bundleIdentifier: "com.acme.novelreader", localizedName: "NovelReader", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wDoc, pid: pidReader, title: "Chapter 1", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1000, height: 700), isMain: true, isFocused: true)
        ], for: pidReader)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        // Native tab attached inside active Stage (radio count 1 -> 2, title updated).
        fakeTabs.setTabCount(2, for: wDoc)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wDoc, pid: pidReader, title: "Chapter 2", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1000, height: 700), isMain: true, isFocused: true)
        ], for: pidReader)
        await container.windowTracker.refreshAll()
        await container.handleApplicationActivated(pid: pidReader)
        container.refreshActiveOverlaysFromStoredState(scheduleThumbnailPrewarm: false)

        #expect(fakeTabs.detachCalls.isEmpty)
        #expect(container.windowTracker.window(for: wDoc)?.title == "Chapter 2")
        let titles = container.presetPaneTabOverlayController.activeModels.values.flatMap { $0.tabs.map(\.title) }
        #expect(titles.contains("Chapter 2"))
    }

    @Test("E2 (FR-011 detach): Synthetic non-listed app detects off-screen nativeTabCount growth and detaches only new window to active Stage")
    @MainActor
    func crossStageSyntheticAppDetachesOffscreenNativeTab() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let fakeTabs = FakeNativeWindowTabController()
        let container = harness.container
        container.nativeWindowTabController = fakeTabs
        container.preferencesStore.springAnimationEnabled = false

        let pidNovel: pid_t = 7701
        let pidFinder: pid_t = 7702
        let wOld = WindowID(77011)
        let wDetached = WindowID(77012)
        let wFinder = WindowID(77021)

        fakeTabs.setScriptedTabCounts([1, 2], for: wOld)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidNovel, bundleIdentifier: "com.acme.novelreader", localizedName: "NovelReader", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "Finder", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wOld, pid: pidNovel, title: "OldBook", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 900, height: 700), isMain: true, isFocused: false)
        ], for: pidNovel)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFinder, pid: pidFinder, title: "Downloads", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 120, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pidFinder)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageB = try #require(container.stageManager.activeStageID)
        let stageA = try await container.stageManager.createStage(name: "Stage A", mode: .native)
        try await container.stageManager.moveWindow(wFinder, toStageID: stageA.id, atZIndex: nil)
        _ = try await container.stageManager.switchToStage(stageA.id, scope: .global, reason: .userAction)
        try? await Task.sleep(for: .milliseconds(360))
        container.lastObservedFrontmostBundleID = "com.apple.finder"
        container.lastObservedFrontmostPID = pidFinder
        container.lastFinderActiveUptime = ProcessInfo.processInfo.systemUptime
        container.stageManager.recordRecentUserInitiatedOpen(pid: pidNovel, duration: 3.5)

        fakeTabs.setDetachHandler { pid, wid in
            guard pid == pidNovel, wid == wOld else { return false }
            harness.axClient.setWindows([
                AXWindowSnapshot(windowID: wOld, pid: pidNovel, title: "OldBook", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 900, height: 700), isMain: false, isFocused: false),
                AXWindowSnapshot(windowID: wDetached, pid: pidNovel, title: "NewBook", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 200, y: 140, width: 900, height: 700), isMain: true, isFocused: true)
            ], for: pidNovel)
            return true
        }

        // Start open that absorbs a new tab into wOld (same title "OldBook" -> detected purely by nativeTabCount 1 -> 2!).
        await container.handleApplicationActivated(pid: pidNovel)

        #expect(fakeTabs.detachCalls.contains(pidNovel))
        #expect(container.stageManager.stageContaining(windowID: wDetached)?.id == stageA.id)
        #expect(container.stageManager.stageContaining(windowID: wOld)?.id == stageB)
    }

    @Test("E3 (FR-011 fallback): Synthetic non-listed app migrates mutated window to active Stage when moveTabToNewWindow: is unavailable")
    @MainActor
    func crossStageSyntheticAppMigratesWhenDetachUnsupported() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let fakeTabs = FakeNativeWindowTabController()
        let container = harness.container
        container.nativeWindowTabController = fakeTabs
        container.preferencesStore.springAnimationEnabled = false

        let pidNovel: pid_t = 7801
        let pidFinder: pid_t = 7802
        let wOld = WindowID(78011)
        let wFinder = WindowID(78021)

        fakeTabs.setScriptedTabCounts([1, 2], for: wOld)
        fakeTabs.setDetachHandler { _, _ in false }

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidNovel, bundleIdentifier: "com.acme.novelreader", localizedName: "NovelReader", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "Finder", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wOld, pid: pidNovel, title: "OldBook", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 900, height: 700), isMain: true, isFocused: false)
        ], for: pidNovel)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFinder, pid: pidFinder, title: "Downloads", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 120, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pidFinder)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageA = try await container.stageManager.createStage(name: "Stage A", mode: .native)
        try await container.stageManager.moveWindow(wFinder, toStageID: stageA.id, atZIndex: nil)
        _ = try await container.stageManager.switchToStage(stageA.id, scope: .global, reason: .userAction)
        try? await Task.sleep(for: .milliseconds(360))
        container.lastObservedFrontmostBundleID = "com.apple.finder"
        container.lastObservedFrontmostPID = pidFinder
        container.lastFinderActiveUptime = ProcessInfo.processInfo.systemUptime
        container.stageManager.recordRecentUserInitiatedOpen(pid: pidNovel, duration: 3.5)

        await container.handleApplicationActivated(pid: pidNovel)

        #expect(fakeTabs.detachCalls.contains(pidNovel))
        #expect(container.stageManager.stageContaining(windowID: wOld)?.id == stageA.id)
    }

    // MARK: - Review Remediation Regressions (R1–R8: P1-1..P3-5)

    @Test("R1 (P1-1): restoreAllTabStackHiddenWindows retains failed IDs in journal and memory while deleting confirmed IDs")
    @MainActor
    func restoreAllTabStackHiddenWindowsRetainsFailedJournalEntries() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let container = harness.container
        container.tabStackAppVisibilityDriver = FakeTabStackVisibilityDriver()
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidApp: pid_t = 7901
        let wOK = WindowID(79011)
        let wFail = WindowID(79012)
        let frameOK = CGRect(x: 40, y: 60, width: 900, height: 600)
        let frameFail = CGRect(x: 60, y: 80, width: 900, height: 600)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidApp, bundleIdentifier: "com.acme.test", localizedName: "TestApp", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wOK, pid: pidApp, title: "OK", role: "AXWindow", subrole: "AXStandardWindow", frame: frameOK, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wFail, pid: pidApp, title: "Fail", role: "AXWindow", subrole: "AXStandardWindow", frame: frameFail, isMain: false, isFocused: false)
        ], for: pidApp)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        try container.stashJournal.recordParkedTabWindows([
            ParkedTabWindowRecord(windowID: wOK, pid: pidApp, bundleIdentifier: "com.acme.test", stageID: stageID, displayKey: mon.stableKey, paneID: UUID(), originalFrame: PersistedRect(frameOK), parkedAt: Date()),
            ParkedTabWindowRecord(windowID: wFail, pid: pidApp, bundleIdentifier: "com.acme.test", stageID: stageID, displayKey: mon.stableKey, paneID: UUID(), originalFrame: PersistedRect(frameFail), parkedAt: Date())
        ])
        container.tabStackParkedWindowIDs = [wOK, wFail]
        container.tabStackParkedOriginalFramesByWindowID[wOK] = PersistedRect(frameOK)
        container.tabStackParkedOriginalFramesByWindowID[wFail] = PersistedRect(frameFail)
        container.tabStackHiddenWindowIDs = [wOK, wFail]

        harness.axClient.setFrameError(.cannotComplete(pidApp), for: wFail)
        container.restoreAllTabStackHiddenWindows(synchronous: true, includeRetainedParked: true)

        let remainingJournalIDs = Set(((try? container.stashJournal.pendingParkedTabEntries()) ?? []).map(\.windowID))
        #expect(!remainingJournalIDs.contains(wOK))
        #expect(remainingJournalIDs.contains(wFail))
        #expect(!container.tabStackParkedWindowIDs.contains(wOK))
        #expect(container.tabStackParkedWindowIDs.contains(wFail))
        #expect(container.tabStackParkedOriginalFramesByWindowID[wFail] == PersistedRect(frameFail))
        #expect(container.tabStackHiddenWindowIDs.contains(wFail))
        harness.axClient.setFrameError(nil, for: wFail)

        // Async completeTabStackUnpark failure also retains journal record and parked state.
        harness.axClient.setFrameError(.cannotComplete(pidApp), for: wFail)
        let epoch = container.nextTabStackVisibilityEpoch(for: wFail)
        let ok = await container.completeTabStackUnpark(wFail, pid: pidApp, originalFrame: PersistedRect(frameFail), expectedEpoch: epoch)
        #expect(!ok)
        let journalAfterAsync = Set(((try? container.stashJournal.pendingParkedTabEntries()) ?? []).map(\.windowID))
        #expect(journalAfterAsync.contains(wFail))
        #expect(container.tabStackParkedWindowIDs.contains(wFail))
        harness.axClient.setFrameError(nil, for: wFail)
    }

    @Test("R2 (P1-2): parkOffscreenBeforeHideOutcome timeout preserves parkedFramesByWindowID and batch pre-parks multiple PIDs")
    @MainActor
    func preHideTimeoutRetainsFrameAndBatchPreParksMultiplePIDs() {
        final class SlowFirstAXScheduler: AppAXThreadScheduling, @unchecked Sendable {
            private let slowPID: pid_t
            init(slowPID: pid_t) { self.slowPID = slowPID }
            func schedule<T: Sendable>(for pid: pid_t, operation: @escaping @Sendable () throws -> T) async throws -> T {
                if pid == slowPID {
                    try? await Task.sleep(for: .milliseconds(160))
                }
                return try operation()
            }
            func performUncancellableCleanup(for _: pid_t, operation: @escaping @Sendable () -> Void) async { operation() }
            func reapThread(for _: pid_t) {}
            func reapTerminatedProcesses(runningPIDs _: Set<pid_t>) {}
            func shutdownAll() {}
            func activeThreadPIDs() -> Set<pid_t> { [] }
            func cooldownRemaining(for _: pid_t) -> TimeInterval? { nil }
        }

        let axClient = FakeAXClient()
        let pidSlow: pid_t = 8001
        let pidFast: pid_t = 8002
        let wSlow = WindowID(80011)
        let wFast = WindowID(80021)
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        let orig = CGRect(x: 100, y: 100, width: 900, height: 600)
        axClient.setWindows([AXWindowSnapshot(windowID: wSlow, pid: pidSlow, title: "Slow", role: "AXWindow", subrole: "AXStandardWindow", frame: orig, isMain: true, isFocused: true)], for: pidSlow)
        axClient.setWindows([AXWindowSnapshot(windowID: wFast, pid: pidFast, title: "Fast", role: "AXWindow", subrole: "AXStandardWindow", frame: orig, isMain: true, isFocused: true)], for: pidFast)

        let driver = FakeTabStackVisibilityDriver()
        let scheduler = SlowFirstAXScheduler(slowPID: pidSlow)
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            axThreadRegistry: scheduler,
            pidLookup: { $0 == wSlow ? pidSlow : ($0 == wFast ? pidFast : nil) },
            frameLookup: { _ in orig },
            displaysProvider: { [display] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            axThreadRegistry: scheduler,
            frameParker: parker
        )
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wSlow: pidSlow, wFast: pidFast])
        controller.preParkOutgoingWindowsBatch([
            (wSlow, PersistedRect(orig)),
            (wFast, PersistedRect(orig))
        ], totalTimeout: .milliseconds(60))

        #expect(controller.parkedOriginalFrame(for: wSlow) == PersistedRect(orig))
        #expect(controller.parkedOriginalFrame(for: wFast) == PersistedRect(orig))
        #expect(parker.isWindowTrackedAsParkedOrRolledBack(wSlow))
    }

    @Test("R3 (P1-3): nil initial nativeTabCount establishes baseline without false detach, then detaches on 2->3 growth")
    @MainActor
    func nilBaselineNativeTabCountDoesNotFalseDetach() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }

        let fakeTabs = FakeNativeWindowTabController()
        let container = harness.container
        container.nativeWindowTabController = fakeTabs
        container.preferencesStore.springAnimationEnabled = false

        let pidNovel: pid_t = 8101
        let pidFinder: pid_t = 8102
        let wOld = WindowID(81011)
        let wDetached = WindowID(81012)
        let wFinder = WindowID(81021)

        fakeTabs.setScriptedTabCounts([nil, 2, 2, 3], for: wOld)
        let observedDetachCountBeforeGrowth = OSAllocatedUnfairLock<Int?>(initialState: nil)
        fakeTabs.setOnInspect { wid, callNumber, _, detachCountSoFar in
            if wid == wOld && callNumber == 4 {
                observedDetachCountBeforeGrowth.withLock { $0 = detachCountSoFar }
            }
        }

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidNovel, bundleIdentifier: "com.acme.novelreader", localizedName: "NovelReader", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "Finder", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wOld, pid: pidNovel, title: "OldBook", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 900, height: 700), isMain: true, isFocused: false)
        ], for: pidNovel)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFinder, pid: pidFinder, title: "Downloads", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 120, y: 120, width: 800, height: 600), isMain: true, isFocused: true)
        ], for: pidFinder)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageB = try #require(container.stageManager.activeStageID)
        let stageA = try await container.stageManager.createStage(name: "Stage A", mode: .native)
        try await container.stageManager.moveWindow(wFinder, toStageID: stageA.id, atZIndex: nil)
        _ = try await container.stageManager.switchToStage(stageA.id, scope: .global, reason: .userAction)
        try? await Task.sleep(for: .milliseconds(360))
        container.lastObservedFrontmostBundleID = "com.apple.finder"
        container.lastObservedFrontmostPID = pidFinder
        container.lastFinderActiveUptime = ProcessInfo.processInfo.systemUptime
        container.stageManager.recordRecentUserInitiatedOpen(pid: pidNovel, duration: 3.5)

        fakeTabs.setDetachHandler { pid, wid in
            guard pid == pidNovel, wid == wOld else { return false }
            // P2-5: Spawn detached window asynchronously (~100ms later) so multi-poll catches it!
            Task {
                try? await Task.sleep(for: .milliseconds(100))
                harness.axClient.setWindows([
                    AXWindowSnapshot(windowID: wOld, pid: pidNovel, title: "OldBook", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 900, height: 700), isMain: false, isFocused: false),
                    AXWindowSnapshot(windowID: wDetached, pid: pidNovel, title: "NewTab", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 200, y: 140, width: 900, height: 700), isMain: true, isFocused: true)
                ], for: pidNovel)
            }
            return true
        }

        // Scripted sequence [nil, 2, 2, 3]:
        // - call 1 (nil) -> leaves baseline nil
        // - call 2 (2) -> records baseline 2 without detaching
        // - call 3 (2) -> steady count, still zero detaches
        // - call 4 (3) -> growth 2 -> 3 triggers targeted detach on (pidNovel, wOld) and resolves wDetached
        await container.handleApplicationActivated(pid: pidNovel)
        #expect(observedDetachCountBeforeGrowth.withLock { $0 } == 0)

        #expect(fakeTabs.detachTargets.contains(where: { $0.pid == pidNovel && $0.windowID == wOld }))
        #expect(container.stageManager.stageContaining(windowID: wDetached)?.id == stageA.id)
        #expect(container.stageManager.stageContaining(windowID: wOld)?.id == stageB)
    }

    @Test("R4 (P1-5): unminiaturize restores parked frame strictly BEFORE unhideApplication and retains frame on failure")
    @MainActor
    func unminiaturizeRestoresBeforeUnhideAndRetainsOnFailure() throws {
        let axClient = FakeAXClient()
        let pid: pid_t = 8201
        let wid = WindowID(82011)
        let original = CGRect(x: 120, y: 90, width: 960, height: 680)
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "Doc", role: "AXWindow", subrole: "AXStandardWindow", frame: original, isMain: true, isFocused: true)
        ], for: pid)

        let events = OSAllocatedUnfairLock<[String]>(initialState: [])
        axClient.setFrameOverride { requested, _, _ in
            events.withLock { $0.append("frame:\(Int(requested.origin.x)),\(Int(requested.origin.y))") }
            return requested
        }

        final class OrderedDriver: AppVisibilityControlling, @unchecked Sendable {
            private let events: OSAllocatedUnfairLock<[String]>
            private let hidden = OSAllocatedUnfairLock<Set<pid_t>>(initialState: [])
            init(events: OSAllocatedUnfairLock<[String]>) { self.events = events }
            @MainActor func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
                hidden.withLock { $0.contains(pid) ? .hidden : .visible }
            }
            @MainActor func hideApplication(pid: pid_t) -> Bool {
                events.withLock { $0.append("hide:\(pid)") }
                hidden.withLock { _ = $0.insert(pid) }
                return true
            }
            @MainActor func unhideApplication(pid: pid_t) -> Bool {
                events.withLock { $0.append("unhide:\(pid)") }
                hidden.withLock { _ = $0.remove(pid) }
                return true
            }
        }

        let driver = OrderedDriver(events: events)
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { _ in (try? axClient.readWindowSnapshot(pid: pid, windowID: wid))?.frame },
            displaysProvider: { [display] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            frameParker: parker,
            preParkBeforeAppHide: true
        )
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wid: pid])
        #expect(controller.miniaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(original)))
        events.withLock { $0.removeAll() }

        #expect(controller.unminiaturize(windowID: wid))
        let log = events.withLock { $0 }
        let restoreIdx = try #require(log.firstIndex(of: "frame:\(Int(original.origin.x)),\(Int(original.origin.y))"))
        let unhideIdx = try #require(log.firstIndex(of: "unhide:\(pid)"))
        #expect(restoreIdx < unhideIdx)

        // Non-sync failure retention:
        #expect(controller.miniaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(original)))
        axClient.setFrameError(.cannotComplete(pid), for: wid)
        _ = controller.unminiaturize(windowID: wid)
        #expect(controller.parkedOriginalFrame(for: wid) == PersistedRect(original))
        axClient.setFrameError(nil, for: wid)
    }

    @Test("R5 (P2-1): shutdown under .keepCurrentLayout restores pre-parked Stage-departure frames without unhiding")
    @MainActor
    func shutdownKeepCurrentLayoutRestoresPreParkedFramesWithoutUnhiding() async throws {
        // Part A: Stage-departure pre-parked window via WindowSpaceStash.suspendWithoutRestoring(restorePreParkedFrames: true)
        let dir = try makeTempDir("keep-layout-quit")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = AppSupportPaths(rootURL: dir)
        let journal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        defer { journal.releaseLease() }
        let axClient = FakeAXClient()
        let pid: pid_t = 8301
        let wid = WindowID(83011)
        let original = CGRect(x: 150, y: 120, width: 920, height: 640)
        let display = CGRect(x: 0, y: 0, width: 1920, height: 1080)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "KeepDoc", role: "AXWindow", subrole: "AXStandardWindow", frame: original, isMain: true, isFocused: true)
        ], for: pid)
        let driver = FakeTabStackVisibilityDriver()
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { $0 == wid ? pid : nil },
            frameLookup: { _ in (try? axClient.readWindowSnapshot(pid: pid, windowID: wid))?.frame },
            displaysProvider: { [display] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            frameParker: parker,
            preParkBeforeAppHide: true
        )
        let bridge = WindowSpaceBridge(bridge: FakeSkyLightBridge())
        let stash = WindowSpaceStash(
            spaceBridge: bridge,
            journal: journal,
            watchdog: nil,
            miniaturizer: controller,
            frameParker: parker
        )
        controller.prepareTransition(incomingWindowIDs: [], windowPIDs: [wid: pid])
        #expect(controller.miniaturize(windowID: wid, fallbackOriginalFrame: PersistedRect(original)))
        #expect(driver.hiddenPIDs.contains(pid))
        let parkedSnap = try #require(try axClient.readWindowSnapshot(pid: pid, windowID: wid))
        #expect(LiveWindowFrameParker.isFrameCornerParked(parkedSnap.frame, in: [display]))

        stash.suspendWithoutRestoring(restorePreParkedFrames: true)
        let restoredSnap = try #require(try axClient.readWindowSnapshot(pid: pid, windowID: wid))
        #expect(abs(restoredSnap.frame.origin.x - original.origin.x) <= 1.0)
        #expect(abs(restoredSnap.frame.origin.y - original.origin.y) <= 1.0)
        #expect(driver.hiddenPIDs.contains(pid))
        #expect(controller.parkedOriginalFrame(for: wid) == nil)

        // Part B: AppContainer.shutdown() under .keepCurrentLayout restores parked TabStack tabs cleanly.
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.tabStackAppVisibilityDriver = FakeTabStackVisibilityDriver()
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.quitBehavior = .keepCurrentLayout
        container.preferencesStore.springAnimationEnabled = false
        let tabPID: pid_t = 8302
        let wTab = WindowID(83021)
        let tabOrig = CGRect(x: 80, y: 90, width: 900, height: 620)
        let tabDisplay = container.monitorManager.connectedMonitors().first?.frame ?? display
        let tabParked = CGRect(x: tabDisplay.maxX - 2, y: tabDisplay.maxY - 2, width: tabOrig.width, height: tabOrig.height)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: tabPID, bundleIdentifier: "com.acme.keeptab", localizedName: "KeepTab", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wTab, pid: tabPID, title: "TabDoc", role: "AXWindow", subrole: "AXStandardWindow", frame: tabParked, isMain: true, isFocused: true)
        ], for: tabPID)
        await container.start()
        await container.windowTracker.refreshAll()
        container.tabStackParkedWindowIDs = [wTab]
        container.tabStackParkedOriginalFramesByWindowID[wTab] = PersistedRect(tabOrig)
        container.shutdown()
        let tabRestored = try #require(try harness.axClient.readWindowSnapshot(pid: tabPID, windowID: wTab))
        #expect(abs(tabRestored.frame.origin.x - tabOrig.origin.x) <= 1.0)
        #expect(abs(tabRestored.frame.origin.y - tabOrig.origin.y) <= 1.0)
    }

    @Test("R6 (P2-2): Auto-floating popup does not block main-window slot reclaim, persistent manageInLayout overrides, and lineage is cross-Stage")
    @MainActor
    func managedLineageExcludesAutoFloatsHonorsPersistentRuleAndCrossStage() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false
        container.preferencesStore.tabStackNewWindowPlacement = .keepFloating

        let pidApp: pid_t = 8401
        let wMain = WindowID(84011)
        let wAutoFloat = WindowID(84012)
        let wNewInOtherStage = WindowID(84013)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidApp, bundleIdentifier: "com.acme.lineage", localizedName: "Lineage", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wAutoFloat, pid: pidApp, title: "Popup", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 220, y: 160, width: 420, height: 520), isMain: false, isFocused: true)
        ], for: pidApp)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageA = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageA, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKeyA = AppContainer.StageDisplayKey(stageID: stageA, displayKey: mon.stableKey)
        let paneA = try #require(container.bentoPaneStatesByStageDisplay[sdKeyA]?.keys.first)
        container.bentoPaneStatesByStageDisplay[sdKeyA] = [
            paneA: BentoPaneRuntimeState(id: paneA, title: "Main", windowIDs: [], activeTabIndex: 0, mruWindowIDs: [])
        ]

        // Only auto-floating popup (not in any pane/tile tree) is live -> must NOT count as live managed window.
        #expect(!container.pidOwnsOtherLiveManagedWindow(pid: pidApp, excludingWindowID: wMain, inStageID: nil))

        // Add wMain into paneA -> now cross-Stage lineage check blocks Stage B claims!
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wMain, pid: pidApp, title: "Main", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 900, height: 600), isMain: true, isFocused: false),
            AXWindowSnapshot(windowID: wAutoFloat, pid: pidApp, title: "Popup", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 220, y: 160, width: 420, height: 520), isMain: false, isFocused: true),
            AXWindowSnapshot(windowID: wNewInOtherStage, pid: pidApp, title: "Other", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 100, y: 100, width: 700, height: 500), isMain: false, isFocused: false)
        ], for: pidApp)
        await container.windowTracker.refreshAll()
        container.stageManager.reconcileTrackedWindowsNow()
        await container.stageManager.waitForPendingTrackerEvents()
        #expect(container.stageManager.stageContaining(windowID: wMain)?.id == stageA)
        container.bentoPaneStatesByStageDisplay[sdKeyA]?[paneA]?.windowIDs = [wMain]
        #expect(container.pidOwnsOtherLiveManagedWindow(pid: pidApp, excludingWindowID: wNewInOtherStage, inStageID: nil))

        // Persistent manageInLayout rule explicitly overrides keepFloating block.
        let rule = WindowBehaviorRuleRecord(
            appBundleID: "com.acme.lineage",
            titleMatchKind: .exact,
            titlePattern: "Other",
            behavior: .manageInLayout
        )
        try container.appRoutingRuleStore.upsertWindowBehaviorRule(rule, persist: true)
        container.appRoutingRuleStore.syncBehaviorRules(container.windowBehaviorRules)
        let otherTracked = try #require(container.windowTracker.window(for: wNewInOtherStage))
        #expect(container.isExplicitlyManagedByRuleOrOverride(otherTracked, stageMode: .tabbedLayout, displayKey: mon.stableKey))
    }

    @Test("R7 (P3-2): reevaluateCoveredBehindTabSiblingsIfNeeded promotes uncovered sibling to AXMinimized on pane shrink")
    @MainActor
    func coveredBehindReevaluatesAndMinimizesOnPaneShrink() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)
        let container = harness.container
        container.tabStackAppVisibilityDriver = FakeTabStackVisibilityDriver()
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pid: pid_t = 8501
        let wActive = WindowID(85011)
        let wCovered = WindowID(85012)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.acme.cov", localizedName: "Cov", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wActive, pid: pid, title: "Active", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 600, height: 600), isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wCovered, pid: pid, title: "Covered", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 1100, height: 700), isMain: false, isFocused: false)
        ], for: pid)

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
            paneID: BentoPaneRuntimeState(id: paneID, title: "Main", windowIDs: [wActive, wCovered], activeTabIndex: 0, mruWindowIDs: [wActive, wCovered])
        ]
        container.tabStackCoveredBehindWindowIDs.insert(wCovered)
        container.tabStackHiddenWindowIDs.insert(wCovered)

        await container.reevaluateCoveredBehindTabSiblingsIfNeeded()
        #expect(!container.tabStackCoveredBehindWindowIDs.contains(wCovered))
        #expect(container.tabStackMinimizedWindowIDs.contains(wCovered))
    }

    @Test("R8 (P3-3): recordParkedTabWindows failure skips corner-parking instead of parking without journal backing")
    @MainActor
    func writeAheadJournalFailureSkipsCornerParking() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let container = harness.container
        container.tabStackAppVisibilityDriver = FakeTabStackVisibilityDriver()
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pid: pid_t = 8601
        let w1 = WindowID(86011)
        let w2 = WindowID(86012)
        let orig = CGRect(x: 40, y: 60, width: 1000, height: 700)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.acme.jfail", localizedName: "JFail", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: w1, pid: pid, title: "A", role: "AXWindow", subrole: "AXStandardWindow", frame: orig, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: w2, pid: pid, title: "B", role: "AXWindow", subrole: "AXStandardWindow", frame: orig, isMain: false, isFocused: false)
        ], for: pid)
        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()
        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)

        // Replace the harness journal file with a directory to force deterministic write-ahead failure.
        let journalURL = harness.paths.windowStashJournalURL
        try? FileManager.default.removeItem(at: journalURL)
        try FileManager.default.createDirectory(at: journalURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: journalURL) }

        let sync = container.syncTabStackInactiveVisibility(activeWindows: [w1], inactiveWindows: [w2])
        await sync.task?.value
        #expect(!container.tabStackParkedWindowIDs.contains(w2))
        #expect(container.tabStackParkedOriginalFramesByWindowID[w2] == nil)
    }

    // MARK: - Live Acceptance Bugfix Regressions (Bugs 1, 2, 4)

    private final class OrderingVisibilityDriver: AppVisibilityControlling, @unchecked Sendable {
        private struct State: Sendable {
            var hiddenPIDs: Set<pid_t> = []
        }
        private let lock = OSAllocatedUnfairLock(initialState: State())
        private let trace: OSAllocatedUnfairLock<[String]>

        init(initialHiddenPIDs: Set<pid_t> = [], trace: OSAllocatedUnfairLock<[String]>) {
            self.trace = trace
            lock.withLock { $0.hiddenPIDs = initialHiddenPIDs }
        }

        @MainActor
        func visibilityStatus(for pid: pid_t) -> AppVisibilityStatus {
            lock.withLock { $0.hiddenPIDs.contains(pid) ? .hidden : .visible }
        }

        @MainActor
        func hideApplication(pid: pid_t) -> Bool {
            trace.withLock { $0.append("hideApp:\(pid)") }
            lock.withLock { _ = $0.hiddenPIDs.insert(pid) }
            return true
        }

        @MainActor
        func unhideApplication(pid: pid_t) -> Bool {
            trace.withLock { $0.append("unhideApp:\(pid)") }
            lock.withLock { _ = $0.hiddenPIDs.remove(pid) }
            return true
        }
    }

    @Test("BUG1/2: Switching from another app tab to hidden parked sibling unparks and pre-parks sibling BEFORE unhide and BEFORE hiding outgoing app")
    @MainActor
    func hiddenAppParkedTabUnparksAndPreParksSiblingBeforeUnhide() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let trace = OSAllocatedUnfairLock<[String]>(initialState: [])
        let pidOther: pid_t = 9101
        let pidSame: pid_t = 9102
        let wOther = WindowID(91011)
        let wSameA = WindowID(91021)
        let wSameB = WindowID(91022)

        let driver = OrderingVisibilityDriver(initialHiddenPIDs: [pidSame], trace: trace)
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let disp = try #require(container.monitorManager.connectedMonitors().first?.frame)
        let paneFrame = CGRect(x: 60, y: 80, width: 1000, height: 700)
        let parkedFrame = CGRect(x: disp.maxX - 2, y: disp.maxY - 2, width: paneFrame.width, height: paneFrame.height)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidOther, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: pidSame, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isHidden: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wOther, pid: pidOther, title: "备忘录", role: "AXWindow", subrole: "AXStandardWindow", frame: paneFrame, isMain: true, isFocused: true)
        ], for: pidOther)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wSameA, pid: pidSame, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: paneFrame, isMain: true, isFocused: false),
            AXWindowSnapshot(windowID: wSameB, pid: pidSame, title: "墨问", role: "AXWindow", subrole: "AXStandardWindow", frame: parkedFrame, isMain: false, isFocused: false)
        ], for: pidSame)

        harness.axClient.setFrameOverride { req, _, wid in
            let isParked = LiveWindowFrameParker.isFrameCornerParked(req, in: [disp])
            trace.withLock { $0.append("\(isParked ? "park" : "restore"):\(wid.rawValue)") }
            return req
        }

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        let paneStates: [UUID: BentoPaneRuntimeState] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Focus", windowIDs: [wOther, wSameA, wSameB], activeTabIndex: 2, mruWindowIDs: [wSameB, wOther, wSameA])
        ]
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Focus", windowIDs: [wOther, wSameA, wSameB], activeTabIndex: 0, mruWindowIDs: [wOther, wSameA, wSameB])
        ]
        container.tabStackHiddenWindowIDs.formUnion([wSameA, wSameB])
        container.tabStackAppHiddenWindowIDs.insert(wSameA)
        container.tabStackAppHiddenPIDs.insert(pidSame)
        container.retainedParkedTabWindowIDs.insert(wSameB)
        container.tabStackParkedOriginalFramesByWindowID[wSameB] = PersistedRect(paneFrame)

        trace.withLock { $0.removeAll() }
        harness.axClient.resetOperationLog()
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: paneStates, activeWindowID: wSameB)

        let events = trace.withLock { $0 }
        let restoreBIdx = try #require(events.firstIndex(of: "restore:\(wSameB.rawValue)"))
        let parkAIdx = try #require(events.firstIndex(of: "park:\(wSameA.rawValue)"))
        let unhideIdx = try #require(events.firstIndex(of: "unhideApp:\(pidSame)"))
        let hideOtherIdx = try #require(events.firstIndex(of: "hideApp:\(pidOther)"))
        #expect(restoreBIdx < unhideIdx)
        #expect(parkAIdx < unhideIdx)
        #expect(unhideIdx < hideOtherIdx)
        #expect(container.windowSpaceBridge.currentFreezeDepth == 0)
    }

    @Test("BUG2: Switching from another app tab to hidden non-parked tab unhides incoming app BEFORE hiding outgoing app")
    @MainActor
    func hiddenAppNonParkedTabShowsBeforeHidingOutgoingApp() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let trace = OSAllocatedUnfairLock<[String]>(initialState: [])
        let pidNotes: pid_t = 9201
        let pidWeChat: pid_t = 9202
        let wNotes = WindowID(92011)
        let wWeChat = WindowID(92021)

        let driver = OrderingVisibilityDriver(initialHiddenPIDs: [pidWeChat], trace: trace)
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let paneFrame = CGRect(x: 60, y: 80, width: 1000, height: 700)
        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidNotes, bundleIdentifier: "com.apple.Notes", localizedName: "Notes", isRegularActivationPolicy: true, isHidden: false, isActive: true),
            RunningApplicationDescriptor(pid: pidWeChat, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isHidden: true, isActive: false)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wNotes, pid: pidNotes, title: "备忘录", role: "AXWindow", subrole: "AXStandardWindow", frame: paneFrame, isMain: true, isFocused: true)
        ], for: pidNotes)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wWeChat, pid: pidWeChat, title: "微信", role: "AXWindow", subrole: "AXStandardWindow", frame: paneFrame, isMain: true, isFocused: false)
        ], for: pidWeChat)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        let paneStates: [UUID: BentoPaneRuntimeState] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Focus", windowIDs: [wNotes, wWeChat], activeTabIndex: 1, mruWindowIDs: [wWeChat, wNotes])
        ]
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Focus", windowIDs: [wNotes, wWeChat], activeTabIndex: 0, mruWindowIDs: [wNotes, wWeChat])
        ]
        container.tabStackHiddenWindowIDs.insert(wWeChat)
        container.tabStackAppHiddenWindowIDs.insert(wWeChat)
        container.tabStackAppHiddenPIDs.insert(pidWeChat)

        trace.withLock { $0.removeAll() }
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: paneStates, activeWindowID: wWeChat)

        let events = trace.withLock { $0 }
        let unhideIdx = try #require(events.firstIndex(of: "unhideApp:\(pidWeChat)"))
        let hideNotesIdx = try #require(events.firstIndex(of: "hideApp:\(pidNotes)"))
        #expect(unhideIdx < hideNotesIdx)
        #expect(container.windowSpaceBridge.currentFreezeDepth == 0)
    }

    @Test("BUG1/2: Same-PID parked switch restores incoming frame strictly before raise/focus without premature ensureWindowVisible")
    @MainActor
    func samePIDParkedSwitchNeverRaisesBeforeUnpark() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        configureSIPEnforcedSkyLight(harness.skyLightBridge)

        let driver = FakeTabStackVisibilityDriver()
        let container = harness.container
        container.tabStackAppVisibilityDriver = driver
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false

        let pidFinder: pid_t = 9301
        let wFinder1 = WindowID(93011)
        let wFinder2 = WindowID(93012)
        let disp = try #require(container.monitorManager.connectedMonitors().first?.frame)
        let paneFrame = CGRect(x: 80, y: 80, width: 920, height: 680)
        let parkedFrame = CGRect(x: disp.maxX - 2, y: disp.maxY - 2, width: paneFrame.width, height: paneFrame.height)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "Finder", isRegularActivationPolicy: true, isHidden: false, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFinder1, pid: pidFinder, title: "Downloads", role: "AXWindow", subrole: "AXStandardWindow", frame: paneFrame, isMain: true, isFocused: true),
            AXWindowSnapshot(windowID: wFinder2, pid: pidFinder, title: "Documents", role: "AXWindow", subrole: "AXStandardWindow", frame: parkedFrame, isMain: false, isFocused: false)
        ], for: pidFinder)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)

        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        let paneStates: [UUID: BentoPaneRuntimeState] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Files", windowIDs: [wFinder1, wFinder2], activeTabIndex: 1, mruWindowIDs: [wFinder2, wFinder1])
        ]
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Files", windowIDs: [wFinder1, wFinder2], activeTabIndex: 0, mruWindowIDs: [wFinder1, wFinder2])
        ]
        container.tabStackHiddenWindowIDs.insert(wFinder2)
        container.tabStackParkedWindowIDs.insert(wFinder2)
        container.tabStackParkedOriginalFramesByWindowID[wFinder2] = PersistedRect(paneFrame)

        harness.axClient.resetOperationLog()
        await container.commitTabStackSelection(sdKey: sdKey, paneStates: paneStates, activeWindowID: wFinder2)

        let opLog = harness.axClient.operationLog
        let frame2Idx = try #require(opLog.firstIndex(of: "frame:\(wFinder2.rawValue)"))
        let raise2Idx = try #require(opLog.firstIndex(of: "raise:\(wFinder2.rawValue)"))
        let focus2Idx = try #require(opLog.firstIndex(of: "focus:\(wFinder2.rawValue)"))
        #expect(frame2Idx < raise2Idx)
        #expect(frame2Idx < focus2Idx)
        #expect(container.tabStackParkedWindowIDs.contains(wFinder1))
        #expect(container.windowSpaceBridge.currentFreezeDepth == 0)
    }

    @Test("BUG1/2: applyTargetFrames never spring-animates a window starting from a parked corner")
    @MainActor
    func applyTargetFramesNeverSpringAnimatesCornerParkedWindow() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = true

        let pid: pid_t = 9401
        let wid = WindowID(94011)
        let disp = try #require(container.monitorManager.connectedMonitors().first?.frame)
        let clampedParked = CGRect(x: disp.maxX - 2, y: disp.maxY - 39, width: 1000, height: 700)
        let targetFrame = CGRect(x: 120, y: 80, width: 1000, height: 700)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: "com.tencent.xinWeChat", localizedName: "WeChat", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wid, pid: pid, title: "墨问", role: "AXWindow", subrole: "AXStandardWindow", frame: clampedParked, isMain: true, isFocused: true)
        ], for: pid)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        await container.applyTargetFrames([wid: targetFrame])
        #expect(!container.tileAnimator.activeWindowIDs.contains(wid))
        let snapped = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: wid)?.frame)
        #expect(abs(snapped.origin.x - targetFrame.origin.x) <= 2.0)
        #expect(abs(snapped.origin.y - targetFrame.origin.y) <= 2.0)
    }

    @Test("BUG4: preParkOutgoingWindowsBatch skips already corner-parked siblings and immediately parks onscreen sibling")
    func preParkBatchSkipsAlreadyCornerParkedSiblings() {
        let axClient = FakeAXClient(trusted: true)
        let pidPreview: pid_t = 9501
        let w103 = WindowID(95103)
        let w104 = WindowID(95104)
        let w105 = WindowID(95105)
        let display = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let parked = CGRect(x: 2558, y: 1438, width: 1280, height: 675)
        let onscreen = CGRect(x: 1280, y: 765, width: 1280, height: 675)

        axClient.setWindows([
            AXWindowSnapshot(windowID: w103, pid: pidPreview, title: "A.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: parked),
            AXWindowSnapshot(windowID: w104, pid: pidPreview, title: "B.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: parked),
            AXWindowSnapshot(windowID: w105, pid: pidPreview, title: "C.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: onscreen)
        ], for: pidPreview)

        let lookupFrames: [WindowID: CGRect] = [w103: parked, w104: parked, w105: onscreen]
        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { _ in pidPreview },
            frameLookup: { lookupFrames[$0] },
            displaysProvider: { [display] }
        )
        let controller = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: FakeTabStackVisibilityDriver(),
            frameParker: parker
        )
        controller.prepareTransition(
            incomingWindowIDs: [],
            windowPIDs: [w103: pidPreview, w104: pidPreview, w105: pidPreview]
        )

        axClient.resetOperationLog()
        controller.preParkOutgoingWindowsBatch([
            (w103, PersistedRect(onscreen)),
            (w104, PersistedRect(onscreen)),
            (w105, PersistedRect(onscreen))
        ])

        #expect(!axClient.operationLog.contains("frame:\(w103.rawValue)"))
        #expect(!axClient.operationLog.contains("frame:\(w104.rawValue)"))
        #expect(axClient.operationLog.contains("frame:\(w105.rawValue)"))
        #expect(controller.parkedOriginalFrame(for: w105) == PersistedRect(onscreen))
    }

    @Test("BUG4: Stage switch restores pre-parked incoming window strictly BEFORE unhiding app")
    @MainActor
    func stageSwitchRestoresPreParkedIncomingWindowBeforeUnhidingApp() async throws {
        let dir = try makeTempDir("bug4-restore-before-unhide")
        defer { try? FileManager.default.removeItem(at: dir) }
        let paths = AppSupportPaths(rootURL: dir)
        let journal = WindowStashJournal(paths: paths, durableFile: DurableFile(useFullFsync: false))
        defer { journal.releaseLease() }
        let stageStore = StageStore(paths: paths, durableFile: DurableFile(useFullFsync: false))

        let skyLight = FakeSkyLightBridge()
        configureSIPEnforcedSkyLight(skyLight)
        let bridge = WindowSpaceBridge(bridge: skyLight)
        let axClient = FakeAXClient(trusted: true)
        let trace = OSAllocatedUnfairLock<[String]>(initialState: [])
        let driver = OrderingVisibilityDriver(trace: trace)
        let monitor = M2StageTestFixtures.makeMonitor()
        let display = monitor.frame
        let frameA = CGRect(x: display.minX, y: display.minY + 60, width: display.width * 0.6, height: display.height * 0.7)
        let frameB = CGRect(x: display.minX + display.width * 0.25, y: display.minY + display.height * 0.25, width: display.width * 0.5, height: display.height * 0.5)
        let pidA: pid_t = 9601
        let pidB: pid_t = 9602
        let wA = WindowID(96011)
        let wB = WindowID(96021)

        axClient.setWindows([
            AXWindowSnapshot(windowID: wA, pid: pidA, title: "Work", role: "AXWindow", subrole: "AXStandardWindow", frame: frameA, isMain: true, isFocused: true)
        ], for: pidA)
        axClient.setWindows([
            AXWindowSnapshot(windowID: wB, pid: pidB, title: "Invest.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: frameB, isMain: true, isFocused: false)
        ], for: pidB)
        axClient.setFrameOverride { req, _, wid in
            let isParked = LiveWindowFrameParker.isFrameCornerParked(req, in: [display])
            trace.withLock { $0.append("\(isParked ? "park" : "restore"):\(wid.rawValue)") }
            return req
        }

        let parker = LiveWindowFrameParker(
            axClient: axClient,
            pidLookup: { $0 == wA ? pidA : ($0 == wB ? pidB : nil) },
            frameLookup: { wid in
                wid == wA
                    ? (try? axClient.readWindowSnapshot(pid: pidA, windowID: wA))?.frame
                    : (wid == wB ? (try? axClient.readWindowSnapshot(pid: pidB, windowID: wB))?.frame : nil)
            },
            displaysProvider: { [display] }
        )
        let visibility = LiveWindowVisibilityController(
            axClient: axClient,
            appVisibilityDriver: driver,
            frameParker: parker,
            preParkBeforeAppHide: true
        )
        let stash = WindowSpaceStash(
            spaceBridge: bridge,
            journal: journal,
            miniaturizer: visibility,
            frameParker: parker
        )
        let tracker = FakeWindowTracker(
            windows: [
                M2StageTestFixtures.makeTrackedWindow(id: wA.rawValue, pid: pidA, bundleIdentifier: "com.acme.work", appName: "Work", title: "Work", frame: frameA, displayStableKey: monitor.stableKey, displayID: monitor.displayID, isFocused: true),
                M2StageTestFixtures.makeTrackedWindow(id: wB.rawValue, pid: pidB, bundleIdentifier: "com.apple.Preview", appName: "Preview", title: "Invest.pdf", frame: frameB, displayStableKey: monitor.stableKey, displayID: monitor.displayID)
            ],
            focusedWindowID: wA
        )
        let topology = FakeDisplayTopologyProvider(monitors: [monitor])
        let manager = StageManager(
            stageStore: stageStore,
            windowStash: stash,
            spaceBridge: bridge,
            nativeSpaceCoordinator: FakeNativeSpaceCoordinator(),
            desktopExposure: FakeDesktopExposureProvider(),
            topologyProvider: topology,
            windowTracker: tracker,
            windowAccessibility: FakeWindowFrameApplier(),
            policy: DefaultStageWindowPolicy(),
            stashJournal: journal
        )
        try await manager.bootstrap()
        let stageA = manager.stages[0].id
        let stageB = try await manager.createStage(name: "Invest", mode: .native, switchToNewStage: false).id
        try await manager.moveWindow(wB, toStageID: stageB)

        _ = try await manager.switchToStage(stageB)
        trace.withLock { $0.removeAll() }
        _ = try await manager.switchToStage(stageA)

        let events = trace.withLock { $0 }
        let restoreAIdx = try #require(events.firstIndex(of: "restore:\(wA.rawValue)"))
        let unhideAIdx = try #require(events.firstIndex(of: "unhideApp:\(pidA)"))
        #expect(restoreAIdx < unhideAIdx)
        #expect(events.filter { $0 == "restore:\(wA.rawValue)" }.count == 1)
    }

    @Test("BUG4: Cross-stage brand-new onscreen PDF window skips redundant restoreFrame write")
    @MainActor
    func crossStageNewOnScreenPDFWindowSkipsRedundantRestoreFrame() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        container.preferencesStore.springAnimationEnabled = false

        let pidPreview: pid_t = 9701
        let pidFinder: pid_t = 9702
        let wOld = WindowID(97011)
        let wNewPDF = WindowID(97012)
        let wFinder = WindowID(97021)
        let disp = try #require(container.monitorManager.connectedMonitors().first?.frame)
        let parkedOld = CGRect(x: disp.maxX - 2, y: disp.maxY - 2, width: 900, height: 675)
        let newPDFFrame = CGRect(x: 200, y: 120, width: 820, height: 640)

        harness.runningAppProvider.setApplications([
            RunningApplicationDescriptor(pid: pidPreview, bundleIdentifier: "com.apple.Preview", localizedName: "Preview", isRegularActivationPolicy: true, isActive: false),
            RunningApplicationDescriptor(pid: pidFinder, bundleIdentifier: "com.apple.finder", localizedName: "Finder", isRegularActivationPolicy: true, isActive: true)
        ])
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wOld, pid: pidPreview, title: "Old.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: parkedOld, isMain: false, isFocused: false)
        ], for: pidPreview)
        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wFinder, pid: pidFinder, title: "Work", role: "AXWindow", subrole: "AXStandardWindow", frame: CGRect(x: 40, y: 60, width: 900, height: 600), isMain: true, isFocused: true)
        ], for: pidFinder)

        await container.start()
        defer { container.shutdown() }
        await container.windowTracker.refreshAll()

        let investStage = try #require(container.stageManager.activeStageID)
        let workStage = try await container.stageManager.createStage(name: "Work", mode: .native)
        try await container.stageManager.moveWindow(wFinder, toStageID: workStage.id, atZIndex: nil)
        _ = try await container.stageManager.switchToStage(workStage.id, scope: .global, reason: .userAction)
        try? await Task.sleep(for: .milliseconds(360))
        container.lastObservedFrontmostBundleID = "com.apple.finder"
        container.lastObservedFrontmostPID = pidFinder
        container.lastFinderActiveUptime = ProcessInfo.processInfo.systemUptime
        container.stageManager.recordRecentUserInitiatedOpen(pid: pidPreview, duration: 3.5)

        harness.axClient.setWindows([
            AXWindowSnapshot(windowID: wOld, pid: pidPreview, title: "Old.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: parkedOld, isMain: false, isFocused: false),
            AXWindowSnapshot(windowID: wNewPDF, pid: pidPreview, title: "New.pdf", role: "AXWindow", subrole: "AXStandardWindow", frame: newPDFFrame, isMain: true, isFocused: true)
        ], for: pidPreview)

        harness.axClient.resetOperationLog()
        await container.handleApplicationActivated(pid: pidPreview)

        #expect(container.stageManager.stageContaining(windowID: wNewPDF)?.id == workStage.id)
        #expect(container.stageManager.stageContaining(windowID: wOld)?.id == investStage)
        #expect(!harness.axClient.operationLog.contains("frame:\(wNewPDF.rawValue)"))
    }

    // MARK: - Independent Review Round 1 Regressions (P1-1, P1-2, P2-6, P3-12)

    @MainActor
    private func makeTabbedHarnessForReview(
        windows: [(pid: pid_t, bundle: String, wid: WindowID, title: String, frame: CGRect)],
        alphaCapable: Bool = false,
        displays: [RawDisplayInfo]? = nil
    ) async throws -> (harness: M8AppTestHarness, sdKey: AppContainer.StageDisplayKey, paneID: UUID, stageID: StageID) {
        let harness = M8AppTestHarness(displays: displays)
        if alphaCapable {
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
                state.failSetWindowAlpha = false
            }
        } else {
            configureSIPEnforcedSkyLight(harness.skyLightBridge)
        }
        let container = harness.container
        container.enableTabStackSIPFallbackOverride = true
        container.preferencesStore.springAnimationEnabled = false
        var pids: [pid_t: String] = [:]
        for w in windows { pids[w.pid] = w.bundle }
        harness.runningAppProvider.setApplications(pids.map { pid, bundle in
            RunningApplicationDescriptor(pid: pid, bundleIdentifier: bundle, localizedName: bundle, isRegularActivationPolicy: true, isActive: pid == windows.first?.pid)
        })
        for (pid, _) in pids {
            harness.axClient.setWindows(windows.filter { $0.pid == pid }.map {
                AXWindowSnapshot(windowID: $0.wid, pid: pid, title: $0.title, role: "AXWindow", subrole: "AXStandardWindow", frame: $0.frame, isMain: $0.wid == windows.first?.wid, isFocused: $0.wid == windows.first?.wid)
            }, for: pid)
        }
        await container.start()
        await container.windowTracker.refreshAll()
        let stageID = try #require(container.stageManager.activeStageID)
        _ = try container.stageManager.setStageMode(id: stageID, mode: .tabbedLayout)
        await container.handlePresetSelectPreset(TabbedLayoutPresetStore.singleFullTabbedPresetID)
        let mon = try #require(container.activeNonMirroredMonitors().first)
        let sdKey = AppContainer.StageDisplayKey(stageID: stageID, displayKey: mon.stableKey)
        let paneID = try #require(container.bentoPaneStatesByStageDisplay[sdKey]?.keys.first)
        let ids = windows.map(\.wid)
        container.bentoPaneStatesByStageDisplay[sdKey] = [
            paneID: BentoPaneRuntimeState(id: paneID, title: "Focus", windowIDs: ids, activeTabIndex: 0, mruWindowIDs: ids)
        ]
        return (harness, sdKey, paneID, stageID)
    }

    @Test("REVIEW P1-1: A stale swap resumed after a newer selection never hides/parks the newer active tab")
    @MainActor
    func staleSwapNeverClobbersNewerSelection() async throws {
        let paneFrame = CGRect(x: 60, y: 80, width: 1000, height: 700)
        let pidA: pid_t = 9811, pidB: pid_t = 9812, pidC: pid_t = 9813
        let wA = WindowID(98111), wB = WindowID(98121), wC = WindowID(98131)
        let setup = try await makeTabbedHarnessForReview(windows: [
            (pidA, "com.acme.a", wA, "A", paneFrame),
            (pidB, "com.acme.b", wB, "B", paneFrame),
            (pidC, "com.acme.c", wC, "C", paneFrame)
        ])
        let harness = setup.harness
        defer { harness.cleanup() }
        let container = harness.container
        defer { container.shutdown() }
        let driver = FakeTabStackVisibilityDriver()
        container.tabStackAppVisibilityDriver = driver
        _ = driver.hideApplication(pid: pidB)
        _ = driver.hideApplication(pid: pidC)
        container.tabStackHiddenWindowIDs.formUnion([wB, wC])
        container.tabStackAppHiddenWindowIDs.formUnion([wB, wC])
        container.tabStackAppHiddenPIDs.formUnion([pidB, pidC])
        // B never reports on-screen so its swap deterministically parks inside the bounded unhide wait (P3-4).
        let enteredBUnhideWait = OSAllocatedUnfairLock(initialState: false)
        container.stageManager.isWindowOnScreenInWindowServerOverride = { wid in
            if wid == wB {
                enteredBUnhideWait.withLock { $0 = true }
                return false
            }
            return true
        }

        func states(active: Int) -> [UUID: BentoPaneRuntimeState] {
            [setup.paneID: BentoPaneRuntimeState(id: setup.paneID, title: "Focus", windowIDs: [wA, wB, wC], activeTabIndex: active, mruWindowIDs: [wA, wB, wC])]
        }
        let first = Task { @MainActor in
            await container.commitTabStackSelection(sdKey: setup.sdKey, paneStates: states(active: 1), activeWindowID: wB)
        }
        await waitUntil { enteredBUnhideWait.withLock { $0 } }
        await container.commitTabStackSelection(sdKey: setup.sdKey, paneStates: states(active: 2), activeWindowID: wC)
        await first.value

        #expect(container.bentoPaneStatesByStageDisplay[setup.sdKey]?[setup.paneID]?.activeWindowID == wC)
        #expect(!driver.hiddenPIDs.contains(pidC))
        #expect(driver.hiddenPIDs.contains(pidB))
        #expect(!container.isWindowConcealedByTabStack(wC))
        #expect(harness.axClient.focusedWindows.last == wC)
        #expect(container.windowSpaceBridge.currentFreezeDepth == 0)
    }

    @Test("REVIEW P1-2: Implicit activation of a parked tab during desktop exposure never strands it untracked off-screen")
    @MainActor
    func implicitActivationDuringExposureNeverStrandsParkedTab() async throws {
        let paneFrame = CGRect(x: 80, y: 80, width: 920, height: 680)
        let pid: pid_t = 9821
        let w1 = WindowID(98211), w2 = WindowID(98212)
        let probe = M8AppTestHarness()
        let disp = try #require(probe.container.monitorManager.connectedMonitors().first?.frame)
        probe.cleanup()
        let parkedFrame = CGRect(x: disp.maxX - 2, y: disp.maxY - 2, width: paneFrame.width, height: paneFrame.height)
        let setup = try await makeTabbedHarnessForReview(windows: [
            (pid, "com.apple.finder", w1, "Downloads", paneFrame),
            (pid, "com.apple.finder", w2, "Documents", parkedFrame)
        ])
        let harness = setup.harness
        defer { harness.cleanup() }
        let container = harness.container
        defer { container.shutdown() }
        container.tabStackAppVisibilityDriver = FakeTabStackVisibilityDriver()
        container.tabStackHiddenWindowIDs.insert(w2)
        container.tabStackParkedWindowIDs.insert(w2)
        container.tabStackParkedOriginalFramesByWindowID[w2] = PersistedRect(paneFrame)

        container.desktopExposureMonitor.notifyActiveSpaceDidChange()
        #expect(container.desktopExposureMonitor.isExposureActive)
        container.activateTabbedPaneForWindowIfNeeded(windowID: w2, stageID: setup.stageID)
        await waitUntil {
            let f = (try? harness.axClient.readWindowSnapshot(pid: pid, windowID: w2))?.frame
            return f.map { abs($0.minX - paneFrame.minX) <= 1 } ?? false
        }

        let liveFrame = try #require(try harness.axClient.readWindowSnapshot(pid: pid, windowID: w2)?.frame)
        #expect(abs(liveFrame.minX - paneFrame.minX) <= 1 && abs(liveFrame.minY - paneFrame.minY) <= 1)
        #expect(!container.tabStackParkedWindowIDs.contains(w2))
        #expect(!container.retainedParkedTabWindowIDs.contains(w2))
        #expect(container.tabStackParkedOriginalFramesByWindowID[w2] == nil)
        #expect(container.windowSpaceBridge.currentFreezeDepth == 0)
    }

    @Test("REVIEW P2-6b: Implicit activation of a parked same-PID tab unparks before raise and parks the outgoing sibling")
    @MainActor
    func implicitActivationParkedTabUnparksBeforeRaise() async throws {
        let paneFrame = CGRect(x: 80, y: 80, width: 920, height: 680)
        let pid: pid_t = 9831
        let w1 = WindowID(98311), w2 = WindowID(98312)
        let probe = M8AppTestHarness()
        let disp = try #require(probe.container.monitorManager.connectedMonitors().first?.frame)
        probe.cleanup()
        let parkedFrame = CGRect(x: disp.maxX - 2, y: disp.maxY - 2, width: paneFrame.width, height: paneFrame.height)
        let setup = try await makeTabbedHarnessForReview(windows: [
            (pid, "com.apple.finder", w1, "Downloads", paneFrame),
            (pid, "com.apple.finder", w2, "Documents", parkedFrame)
        ])
        let harness = setup.harness
        defer { harness.cleanup() }
        let container = harness.container
        defer { container.shutdown() }
        container.tabStackAppVisibilityDriver = FakeTabStackVisibilityDriver()
        container.tabStackHiddenWindowIDs.insert(w2)
        container.tabStackParkedWindowIDs.insert(w2)
        container.tabStackParkedOriginalFramesByWindowID[w2] = PersistedRect(paneFrame)

        harness.axClient.resetOperationLog()
        container.activateTabbedPaneForWindowIfNeeded(windowID: w2, stageID: setup.stageID)
        await waitUntil { harness.axClient.operationLog.contains("focus:\(w2.rawValue)") }

        let opLog = harness.axClient.operationLog
        let frameIdx = try #require(opLog.firstIndex(of: "frame:\(w2.rawValue)"))
        let raiseIdx = try #require(opLog.firstIndex(of: "raise:\(w2.rawValue)"))
        #expect(frameIdx < raiseIdx)
        await waitUntil { container.tabStackParkedWindowIDs.contains(w1) }
        #expect(container.tabStackParkedWindowIDs.contains(w1))
        #expect(container.windowSpaceBridge.currentFreezeDepth == 0)
    }

    @Test("REVIEW P2-6d: Alpha-capable (non-SIP) hidden-app swap still shows incoming before hiding outgoing and balances freeze")
    @MainActor
    func alphaCapableHiddenAppSwapOrderAndFreezeBalance() async throws {
        let paneFrame = CGRect(x: 60, y: 80, width: 1000, height: 700)
        let pidA: pid_t = 9841, pidB: pid_t = 9842
        let wA = WindowID(98411), wB = WindowID(98421)
        let setup = try await makeTabbedHarnessForReview(windows: [
            (pidA, "com.apple.Notes", wA, "备忘录", paneFrame),
            (pidB, "com.tencent.xinWeChat", wB, "微信", paneFrame)
        ], alphaCapable: true)
        let harness = setup.harness
        defer { harness.cleanup() }
        let container = harness.container
        defer { container.shutdown() }
        let driver = FakeTabStackVisibilityDriver()
        container.tabStackAppVisibilityDriver = driver
        _ = driver.hideApplication(pid: pidB)
        container.tabStackHiddenWindowIDs.insert(wB)
        container.tabStackAppHiddenWindowIDs.insert(wB)
        container.tabStackAppHiddenPIDs.insert(pidB)
        driver.resetEvents()

        let states: [UUID: BentoPaneRuntimeState] = [
            setup.paneID: BentoPaneRuntimeState(id: setup.paneID, title: "Focus", windowIDs: [wA, wB], activeTabIndex: 1, mruWindowIDs: [wB, wA])
        ]
        await container.commitTabStackSelection(sdKey: setup.sdKey, paneStates: states, activeWindowID: wB)

        #expect(driver.events.contains(.unhide(pidB)))
        #expect(driver.events.firstIndex(of: .hide(pidA)) == nil)
        #expect(!driver.hiddenPIDs.contains(pidB))
        #expect(container.tabStackHiddenWindowIDs.contains(wA))
        let cid = try #require(harness.skyLightBridge.mainConnectionID())
        #expect(harness.skyLightBridge.getWindowAlpha(connectionID: cid, windowID: wA) == 0.0)
        #expect(harness.skyLightBridge.getWindowAlpha(connectionID: cid, windowID: wB) == 1.0)
        #expect(container.windowSpaceBridge.currentFreezeDepth == 0)
    }

    @Test("REVIEW P2-3: Token thaw after a watchdog forced thaw is a no-op and never unbalances a newer freeze")
    func tokenThawAfterWatchdogNeverUnbalancesNewerFreeze() async throws {
        let skyLight = FakeSkyLightBridge()
        configureSIPEnforcedSkyLight(skyLight)
        let bridge = WindowSpaceBridge(bridge: skyLight, maxFreezeDuration: 0.08)
        let staleToken = try #require(bridge.freezeCompositorToken(maxDuration: 0.02))
        try? await Task.sleep(for: .milliseconds(80))
        #expect(bridge.currentFreezeDepth == 0)
        #expect(bridge.freezeCompositor())
        #expect(bridge.currentFreezeDepth == 1)
        _ = bridge.thawCompositor(token: staleToken)
        #expect(bridge.currentFreezeDepth == 1)
        _ = bridge.thawCompositor()
        #expect(bridge.currentFreezeDepth == 0)
        let freshToken = try #require(bridge.freezeCompositorToken())
        _ = bridge.thawCompositor(token: freshToken)
        #expect(bridge.currentFreezeDepth == 0)
    }

    @Test("REVIEW P3-12: keepFloating same-PID empty-title window is rejected while a relaunched different-PID window inherits the slot")
    @MainActor
    func keepFloatingRelaunchedEmptyTitleWindowInheritsSlot() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        let container = harness.container
        let stageID = StageID()
        let paneID = UUID()
        let now = Date()
        let slot = AppContainer.RecentClosedTabSlot(
            closedWindowID: WindowID(99001),
            closedPID: 7401,
            stageID: stageID,
            displayKey: "disp",
            paneID: paneID,
            tabIndex: 1,
            wasActiveTab: false,
            bundleIdentifier: "com.tencent.xinwechat",
            normalizedTitle: "closeddoc",
            closedAtUptime: ProcessInfo.processInfo.systemUptime,
            closedAtDate: now
        )
        container.recentClosedTabSlotsByBundleID["com.tencent.xinwechat"] = [slot]
        let samePID = container.consumeRecentClosedTabSlot(
            forBundleID: "com.tencent.xinWeChat", title: "", pid: 7401,
            stageID: stageID, displayKey: "disp", validPaneIDs: [paneID],
            rejectSamePIDEmptyTitle: true, nowDate: now
        )
        #expect(samePID == nil)
        let relaunched = container.consumeRecentClosedTabSlot(
            forBundleID: "com.tencent.xinWeChat", title: "", pid: 7499,
            stageID: stageID, displayKey: "disp", validPaneIDs: [paneID],
            rejectSamePIDEmptyTitle: true, nowDate: now
        )
        #expect(relaunched?.tabIndex == 1)
    }

    @Test("REVIEW Round 3 F1: Stale same-PID swap never parks newer active sibling or re-unparks stale window")
    @MainActor
    func staleSwapSamePIDSiblingNeverParksOrReUnparksNewerSelection() async throws {
        let disp = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let singleDisplay = [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main 5K",
                appKitFrame: disp,
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
                primaryDisplayHeight: 1440,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            )
        ]
        let paneFrame = CGRect(x: 60, y: 80, width: 1000, height: 700)
        let parkedFrame = CGRect(x: disp.maxX - 2, y: disp.maxY - 2, width: paneFrame.width, height: paneFrame.height)

        let pidOther: pid_t = 9911, pidSame: pid_t = 9912
        let wOther = WindowID(99111), wB = WindowID(99121), wC = WindowID(99122)
        let setup = try await makeTabbedHarnessForReview(windows: [
            (pidOther, "com.apple.Notes", wOther, "Notes", paneFrame),
            (pidSame, "com.tencent.xinWeChat", wB, "WeChat", parkedFrame),
            (pidSame, "com.tencent.xinWeChat", wC, "Mowen", parkedFrame)
        ], displays: singleDisplay)
        let harness = setup.harness
        defer { harness.cleanup() }
        let container = harness.container
        defer { container.shutdown() }
        let driver = FakeTabStackVisibilityDriver()
        container.tabStackAppVisibilityDriver = driver
        _ = driver.hideApplication(pid: pidSame)
        container.tabStackHiddenWindowIDs.formUnion([wB, wC])
        container.tabStackAppHiddenWindowIDs.formUnion([wB, wC])
        container.tabStackAppHiddenPIDs.insert(pidSame)
        container.tabStackParkedWindowIDs.formUnion([wB, wC])
        container.tabStackParkedOriginalFramesByWindowID[wB] = PersistedRect(paneFrame)
        container.tabStackParkedOriginalFramesByWindowID[wC] = PersistedRect(paneFrame)

        let enteredBUnhideWait = OSAllocatedUnfairLock(initialState: false)
        container.stageManager.isWindowOnScreenInWindowServerOverride = { wid in
            if wid == wB {
                enteredBUnhideWait.withLock { $0 = true }
                return false
            }
            return true
        }
        let restoreCountB = OSAllocatedUnfairLock(initialState: 0)
        harness.axClient.setFrameOverride { req, _, wid in
            if wid == wB, !LiveWindowFrameParker.isFrameCornerParked(req, in: [disp]) {
                restoreCountB.withLock { $0 += 1 }
            }
            return req
        }

        func states(active: Int) -> [UUID: BentoPaneRuntimeState] {
            [setup.paneID: BentoPaneRuntimeState(id: setup.paneID, title: "Focus", windowIDs: [wOther, wB, wC], activeTabIndex: active, mruWindowIDs: [wOther, wB, wC])]
        }
        let first = Task { @MainActor in
            await container.commitTabStackSelection(sdKey: setup.sdKey, paneStates: states(active: 1), activeWindowID: wB)
        }
        await waitUntil { enteredBUnhideWait.withLock { $0 } }
        await container.commitTabStackSelection(sdKey: setup.sdKey, paneStates: states(active: 2), activeWindowID: wC)
        await first.value

        #expect(container.bentoPaneStatesByStageDisplay[setup.sdKey]?[setup.paneID]?.activeWindowID == wC)
        #expect(!container.tabStackParkedWindowIDs.contains(wC))
        let displayBounds = container.monitorManager.connectedMonitors().map(\.frame)
        let wCFrame = try #require(try harness.axClient.readWindowSnapshot(pid: pidSame, windowID: wC)?.frame)
        #expect(!LiveWindowFrameParker.isFrameCornerParked(wCFrame, in: displayBounds))
        #expect(container.tabStackParkedWindowIDs.contains(wB))
        #expect(restoreCountB.withLock { $0 } == 1)
        #expect(container.windowSpaceBridge.currentFreezeDepth == 0)
    }

    @Test("REVIEW Round 3 F2/F3: rollbackStaleTabStackSwap re-asserts focus only when newer tab is visible and self-parks unparked same-PID sibling")
    @MainActor
    func staleRollbackReassertsFocusAndSelfParksSibling() async throws {
        let paneFrame = CGRect(x: 60, y: 80, width: 1000, height: 700)
        let probe = M8AppTestHarness()
        let disp = try #require(probe.container.monitorManager.connectedMonitors().first?.frame)
        probe.cleanup()
        let pidSame: pid_t = 9921
        let wB = WindowID(99211), wC = WindowID(99212)
        let setup = try await makeTabbedHarnessForReview(windows: [
            (pidSame, "com.tencent.xinWeChat", wB, "WeChat", paneFrame),
            (pidSame, "com.tencent.xinWeChat", wC, "Mowen", paneFrame)
        ])
        let harness = setup.harness
        defer { harness.cleanup() }
        let container = harness.container
        defer { container.shutdown() }
        let driver = FakeTabStackVisibilityDriver()
        container.tabStackAppVisibilityDriver = driver

        // Active tab is wC; stale non-parked wB was unhidden by Swap 1 (didUnhide: true, didUnpark: false).
        container.bentoPaneStatesByStageDisplay[setup.sdKey] = [
            setup.paneID: BentoPaneRuntimeState(id: setup.paneID, title: "Focus", windowIDs: [wB, wC], activeTabIndex: 1, mruWindowIDs: [wC, wB])
        ]

        // Case A (F2): wC is still concealed/parked -> rollback self-parks wB but MUST NOT raise/focus wC yet.
        container.tabStackParkedWindowIDs.insert(wC)
        container.tabStackHiddenWindowIDs.insert(wC)
        harness.axClient.resetOperationLog()
        await container.rollbackStaleTabStackSwap(
            activeWindowID: wB,
            ownerPID: pidSame,
            didUnhide: true,
            didUnpark: false,
            didActivate: true
        )
        #expect(container.tabStackParkedWindowIDs.contains(wB))
        let wBAfterSelfPark = try #require(try harness.axClient.readWindowSnapshot(pid: pidSame, windowID: wB)?.frame)
        #expect(LiveWindowFrameParker.isFrameCornerParked(wBAfterSelfPark, in: [disp]))
        #expect(!harness.axClient.operationLog.contains("raise:\(wC.rawValue)"))
        #expect(!harness.axClient.operationLog.contains("focus:\(wC.rawValue)"))

        // Case B (P3-1): wC is visible/unparked -> rollback with didActivate: true re-asserts focus on wC.
        container.tabStackParkedWindowIDs.remove(wC)
        container.tabStackHiddenWindowIDs.remove(wC)
        harness.axClient.resetOperationLog()
        await container.rollbackStaleTabStackSwap(
            activeWindowID: wB,
            ownerPID: pidSame,
            didUnhide: false,
            didUnpark: false,
            didActivate: true
        )
        #expect(harness.axClient.operationLog.contains("focus:\(wC.rawValue)"))
    }
}
