import AppKit
import OpenStage
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import CoreGraphics
import Foundation
import IOKit.graphics
import os
import Testing

private final class E2EAsyncSleepGate: @unchecked Sendable {
    private struct State: Sendable {
        var waiters: [UUID: CheckedContinuation<Void, any Error>] = [:]
        var parkedNotifications: [CheckedContinuation<Void, Never>] = []
        var preOpenedCount: Int = 0
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func sleep(_ duration: Duration) async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let (resumeImmediately, cancelledImmediately, notifications) = lock.withLock {
                    state -> (Bool, Bool, [CheckedContinuation<Void, Never>]) in
                    if Task.isCancelled {
                        return (false, true, [])
                    }
                    if state.preOpenedCount > 0 {
                        state.preOpenedCount -= 1
                        return (true, false, [])
                    }
                    state.waiters[id] = continuation
                    let notes = state.parkedNotifications
                    state.parkedNotifications.removeAll()
                    return (false, false, notes)
                }
                if cancelledImmediately {
                    continuation.resume(throwing: CancellationError())
                } else if resumeImmediately {
                    continuation.resume()
                } else {
                    for note in notifications {
                        note.resume()
                    }
                }
            }
        } onCancel: {
            let cont = lock.withLock { state in
                state.waiters.removeValue(forKey: id)
            }
            cont?.resume(throwing: CancellationError())
        }
    }

    func waitUntilParked() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock { state -> Bool in
                if !state.waiters.isEmpty {
                    return true
                }
                state.parkedNotifications.append(continuation)
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    func releaseAll() {
        let waiters = lock.withLock { state -> [CheckedContinuation<Void, any Error>] in
            if state.waiters.isEmpty {
                state.preOpenedCount += 1
                return []
            }
            let list = Array(state.waiters.values)
            state.waiters.removeAll()
            return list
        }
        for cont in waiters {
            cont.resume()
        }
    }

    func cancelAll() {
        let (waiters, notes) = lock.withLock {
            state -> ([CheckedContinuation<Void, any Error>], [CheckedContinuation<Void, Never>]) in
            let w = Array(state.waiters.values)
            let n = state.parkedNotifications
            state.waiters.removeAll()
            state.parkedNotifications.removeAll()
            return (w, n)
        }
        for cont in waiters {
            cont.resume(throwing: CancellationError())
        }
        for note in notes {
            note.resume()
        }
    }
}

@Suite("Tier 1 Wave 1 M1 Tests (F05, F06, F07)")
struct Tier1Wave1M1Tests {

    // MARK: - F05: Multi-Display Modeling, IOKit Serial, Safe Area & Identify Overlay

    @Test("T1-F05-01: MonitorManager builds 2-monitor topology (2560x1440 primary + 1920x1080 secondary) via E2EFakeDisplayScreenReader")
    func monitorManagerDualDisplayTopology() async {
        let workspace = E2ETempWorkspace(prefix: "t1f0501")
        defer { workspace.cleanup() }

        let primaryID: CGDirectDisplayID = 101
        let secondaryID: CGDirectDisplayID = 102

        let fp1 = DisplayFingerprint(
            displayUUID: "UUID-PRIMARY-2560",
            hardwareSerial: "SER-PRI-01",
            vendorID: 0x0610,
            modelID: 0xA032
        )
        let fp2 = DisplayFingerprint(
            displayUUID: "UUID-SECONDARY-1920",
            hardwareSerial: "SER-SEC-02",
            vendorID: 0x10AC,
            modelID: 0xD0B4
        )

        let rawPrimary = RawDisplayInfo(
            displayID: primaryID,
            localizedName: "Studio Display",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 60, width: 2560, height: 1355),
            primaryDisplayHeight: 1440,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: false
        )
        let rawSecondary = RawDisplayInfo(
            displayID: secondaryID,
            localizedName: "External FHD",
            appKitFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 1440,
            backingScaleFactor: 1.0,
            isMain: false,
            isBuiltIn: false
        )

        // Provide secondary first to verify MonitorManager orders primary as index 1.
        let screenReader = E2EFakeDisplayScreenReader(displays: [rawSecondary, rawPrimary])
        let serialReader = E2EFakeDisplayHardwareSerialReader(fingerprints: [
            primaryID: fp1,
            secondaryID: fp2,
        ])
        let nicknameStore = MonitorNicknameStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let spacingConfig = DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile)

        let manager = MonitorManager(
            screenReader: screenReader,
            serialReader: serialReader,
            nicknameStore: nicknameStore,
            spacingConfig: spacingConfig,
            observeSystemEvents: false
        )

        let change = await manager.refresh()
        #expect(change.monitors.count == 2)
        #expect(change.events.count == 2)

        let monitors = manager.connectedMonitors()
        #expect(monitors.count == 2)

        let first = monitors[0]
        #expect(first.displayID == primaryID)
        #expect(first.index == 1)
        #expect(first.isMain == true)
        #expect(first.backingScaleFactor == 2.0)
        #expect(first.frame == CGRect(x: 0, y: 0, width: 2560, height: 1440))
        #expect(first.appKitFrame == CGRect(x: 0, y: 0, width: 2560, height: 1440))

        let second = monitors[1]
        #expect(second.displayID == secondaryID)
        #expect(second.index == 2)
        #expect(second.isMain == false)
        #expect(second.backingScaleFactor == 1.0)
        #expect(second.frame == CGRect(x: 2560, y: 360, width: 1920, height: 1080))
        #expect(second.appKitFrame == CGRect(x: 2560, y: 0, width: 1920, height: 1080))

        #expect(manager.monitor(for: primaryID) == first)
        #expect(manager.monitor(for: fp2) == second)
        #expect(manager.monitor(containingCGPoint: CGPoint(x: 2700, y: 500))?.displayID == secondaryID)
        #expect(manager.safeArea(for: primaryID) == first.safeAreaFrame)
    }

    @Test("T1-F05-02: DisplayHardwareSerialReader and E2EFakeDisplayHardwareSerialReader produce deterministic DisplayFingerprint across reconnects")
    func displayHardwareFingerprintDeterministicAcrossReconnects() async {
        let workspace = E2ETempWorkspace(prefix: "t1f0502")
        defer { workspace.cleanup() }

        // 1. Verify LiveDisplayHardwareSerialReader pure IOKit & Apple Silicon serial extractors are deterministic.
        let ioInfo: [String: Any] = [
            kDisplayVendorID: UInt32(0x10AC),
            kDisplayProductID: UInt32(0xD0B4),
            kDisplaySerialNumber: UInt32(987654),
            kDisplaySerialString: "  DELL-HW-0042  ",
        ]
        let ioSerialA = LiveDisplayHardwareSerialReader.extractSerial(
            fromIODisplayInfo: ioInfo,
            targetVendor: 0x10AC,
            targetModel: 0xD0B4,
            targetNumericSerial: 987654
        )
        let ioSerialB = LiveDisplayHardwareSerialReader.extractSerial(
            fromIODisplayInfo: ioInfo,
            targetVendor: 0x10AC,
            targetModel: 0xD0B4,
            targetNumericSerial: 987654
        )
        #expect(ioSerialA == "DELL-HW-0042")
        #expect(ioSerialA == ioSerialB)

        let appleSiliconProps: [String: Any] = [
            "DisplayAttributes": [
                "ProductAttributes": [
                    "LegacyManufacturerID": UInt32(0x0610),
                    "ProductID": UInt32(0xA032),
                    "SerialNumber": UInt32(12345),
                    "AlphanumericSerialNumber": "AS-PANEL-7788",
                ]
            ]
        ]
        let asSerial = LiveDisplayHardwareSerialReader.extractSerial(
            fromAppleSiliconProperties: appleSiliconProps,
            targetVendor: 0x0610,
            targetModel: 0xA032
        )
        #expect(asSerial == "AS-PANEL-7788")

        // 2. Verify live reader call does not crash and returns a non-empty fingerprint.
        let liveFingerprint = LiveDisplayHardwareSerialReader().readFingerprint(for: CGMainDisplayID())
        #expect(!liveFingerprint.displayUUID.isEmpty)
        #expect(!liveFingerprint.stableKey.isEmpty)

        // 3. Verify stable fingerprint identity across disconnect -> reconnect on a new CGDirectDisplayID.
        let initialID: CGDirectDisplayID = 201
        let reconnectedID: CGDirectDisplayID = 309
        let initialFP = DisplayFingerprint(
            displayUUID: "PORT-A-UUID",
            hardwareSerial: ioSerialA,
            vendorID: 0x10AC,
            modelID: 0xD0B4
        )
        let reconnectedFP = DisplayFingerprint(
            displayUUID: "PORT-B-UUID",
            hardwareSerial: ioSerialB,
            vendorID: 0x10AC,
            modelID: 0xD0B4
        )
        #expect(initialFP.stableKey == "10ac:d0b4:DELL-HW-0042")
        #expect(initialFP.stableKey == reconnectedFP.stableKey)

        let rawInitial = RawDisplayInfo(
            displayID: initialID,
            localizedName: "Dell U2723QE",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 1440,
            isMain: true
        )
        let rawReconnected = RawDisplayInfo(
            displayID: reconnectedID,
            localizedName: "Dell U2723QE",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 1440,
            isMain: true
        )

        let screenReader = E2EFakeDisplayScreenReader(displays: [rawInitial])
        let serialReader = E2EFakeDisplayHardwareSerialReader(fingerprints: [
            initialID: initialFP,
            reconnectedID: reconnectedFP,
        ])
        let manager = MonitorManager(
            screenReader: screenReader,
            serialReader: serialReader,
            nicknameStore: MonitorNicknameStore(paths: workspace.paths, durableFile: workspace.durableFile),
            spacingConfig: DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile),
            observeSystemEvents: false
        )

        _ = await manager.refresh()
        #expect(manager.monitor(for: initialFP)?.displayID == initialID)

        // Disconnect.
        screenReader.setDisplays([])
        _ = await manager.refresh()
        #expect(manager.connectedMonitors().isEmpty)

        // Reconnect under new CGDirectDisplayID & port UUID, same hardware serial.
        screenReader.setDisplays([rawReconnected])
        _ = await manager.refresh()
        let matched = manager.monitor(for: initialFP)
        #expect(matched?.displayID == reconnectedID)
        #expect(matched?.stableKey == initialFP.stableKey)
    }

    @Test("T1-F05-03: MonitorNicknameStore persists monitor-nicknames.json via DurableFile and survives reload")
    func monitorNicknameStorePersistenceAndReload() throws {
        let workspace = E2ETempWorkspace(prefix: "t1f0503")
        defer { workspace.cleanup() }

        let fixedNow = Date(timeIntervalSince1970: 1_700_001_000)
        let fingerprint = DisplayFingerprint(
            displayUUID: "DISP-LEFT-UUID",
            hardwareSerial: "SN-LEFT-99",
            vendorID: 0x0610,
            modelID: 0xA032
        )

        let store1 = MonitorNicknameStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { fixedNow }
        )
        try store1.load()
        #expect(store1.nickname(for: fingerprint) == nil)

        try store1.setNickname("Studio Left", for: fingerprint)
        #expect(store1.nickname(for: fingerprint) == "Studio Left")

        let fileURL = workspace.paths.monitorNicknamesURL
        #expect(fileURL.lastPathComponent == "monitor-nicknames.json")
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        #expect(try workspace.tempFiles(in: fileURL.deletingLastPathComponent()).isEmpty)

        let rawData = try workspace.readRawData(at: fileURL)
        let envelope = try JSONDecoder().decode(SchemaEnvelope.self, from: rawData)
        #expect(envelope.schemaVersion == MonitorNicknamesDocument.currentSchemaVersion)

        let store2 = MonitorNicknameStore(
            paths: workspace.paths,
            durableFile: workspace.durableFile
        )
        try store2.load()
        #expect(store2.nickname(for: fingerprint) == "Studio Left")
        #expect(store2.nickname(forStableKey: fingerprint.stableKey) == "Studio Left")
        #expect(store2.allNicknames() == [fingerprint.stableKey: "Studio Left"])
    }

    @Test("T1-F05-04: SafeAreaCalculator and DisplaySpacingConfiguration compute menu bar, dock, and outer gap geometry")
    func safeAreaAndSpacingGeometry() throws {
        let workspace = E2ETempWorkspace(prefix: "t1f0504")
        defer { workspace.cleanup() }

        let spacingConfig = DisplaySpacingConfiguration(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            now: { Date(timeIntervalSince1970: 1_700_001_200) }
        )
        let rule = DisplaySpacingRule(
            outerInsets: DisplayEdgeInsets.uniform(12),
            innerGap: 8
        )
        try spacingConfig.setDefaultRule(rule)
        #expect(FileManager.default.fileExists(atPath: workspace.paths.displaySpacingURL.path))

        let reloadedConfig = DisplaySpacingConfiguration(
            paths: workspace.paths,
            durableFile: workspace.durableFile
        )
        try reloadedConfig.load()
        #expect(reloadedConfig.defaultRule() == rule)

        // 2560x1440 screen: 25pt menu bar at top (AppKit maxY=1415), 60pt dock at bottom (AppKit minY=60).
        let appKitFrame = CGRect(x: 0, y: 0, width: 2560, height: 1440)
        let appKitVisible = CGRect(x: 0, y: 60, width: 2560, height: 1355)
        let safeArea = SafeAreaCalculator.compute(
            appKitFrame: appKitFrame,
            appKitVisibleFrame: appKitVisible,
            primaryDisplayHeight: 1440,
            spacing: reloadedConfig.defaultRule()
        )

        #expect(safeArea.menuBarHeight == 25)
        #expect(safeArea.dockInsets == DisplayEdgeInsets(top: 0, left: 0, bottom: 60, right: 0))
        #expect(safeArea.cgFrame == CGRect(x: 0, y: 0, width: 2560, height: 1440))
        #expect(safeArea.cgVisibleFrame == CGRect(x: 0, y: 25, width: 2560, height: 1355))
        #expect(safeArea.cgSafeArea == CGRect(x: 12, y: 37, width: 2536, height: 1331))
        #expect(safeArea.appKitSafeArea == CGRect(x: 12, y: 72, width: 2536, height: 1331))
    }

    @Test("T1-F05-05: DisplayIdentifyOverlayController creates 2 positioned overlay models and panels without ordering on screen")
    @MainActor
    func displayIdentifyOverlayCreationAndBounds() async throws {
        let workspace = E2ETempWorkspace(prefix: "t1f0505")
        defer { workspace.cleanup() }

        let fp1 = DisplayFingerprint(displayUUID: "IDENT-1", hardwareSerial: "S1", vendorID: 1, modelID: 1)
        let fp2 = DisplayFingerprint(displayUUID: "IDENT-2", hardwareSerial: "S2", vendorID: 2, modelID: 2)

        let nicknameStore = MonitorNicknameStore(paths: workspace.paths, durableFile: workspace.durableFile)
        try nicknameStore.setNickname("Left Studio", for: fp1)

        let raw1 = RawDisplayInfo(
            displayID: 51,
            localizedName: "Primary Display",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 60, width: 2560, height: 1355),
            primaryDisplayHeight: 1440,
            isMain: true
        )
        let raw2 = RawDisplayInfo(
            displayID: 52,
            localizedName: "Secondary Display",
            appKitFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 1440,
            isMain: false
        )

        let manager = MonitorManager(
            screenReader: E2EFakeDisplayScreenReader(displays: [raw1, raw2]),
            serialReader: E2EFakeDisplayHardwareSerialReader(fingerprints: [51: fp1, 52: fp2]),
            nicknameStore: nicknameStore,
            spacingConfig: DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile),
            observeSystemEvents: false
        )
        _ = await manager.refresh()

        let sleepGate = E2EAsyncSleepGate()
        defer { sleepGate.cancelAll() }

        let controller = DisplayIdentifyOverlayController(
            topologyProvider: manager,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            sleep: { try await sleepGate.sleep($0) }
        )
        defer { controller.dismiss() }

        controller.show()

        #expect(controller.isShowing == true)
        #expect(controller.activeModels.count == 2)
        #expect(controller.activePanels.count == 2)

        let model1 = try #require(controller.activeModels[51])
        let model2 = try #require(controller.activeModels[52])
        #expect(model1.index == 1)
        #expect(model1.title == "Left Studio")
        #expect(model1.isMain == true)
        #expect(model2.index == 2)
        #expect(model2.title == "Secondary Display")
        #expect(model2.isMain == false)

        let panel1 = try #require(controller.activePanels[51])
        let panel2 = try #require(controller.activePanels[52])
        let monitor1 = try #require(manager.monitor(for: CGDirectDisplayID(51)))
        let monitor2 = try #require(manager.monitor(for: CGDirectDisplayID(52)))

        #expect(monitor1.appKitVisibleFrame.contains(panel1.frame))
        #expect(monitor2.appKitVisibleFrame.contains(panel2.frame))

        controller.dismiss()
        #expect(controller.isShowing == false)
        #expect(controller.activeModels.isEmpty)
        #expect(controller.activePanels.isEmpty)
    }

    // MARK: - F06: Isolated Per-PID AX Threads, Cooldown, Read Budget & EnhancedUI Lease (RL1, RL2)

    @Test("T1-F06-01: AppAXThreadRegistry (RL1) executes PID 101 and 102 on distinct non-main per-PID threads")
    @MainActor
    func appAXThreadRegistryPerPIDIsolation() async throws {
        struct ThreadObservation: Sendable, Equatable {
            let isMain: Bool
            let name: String
            let threadPID: pid_t?
            let threadIdentity: ObjectIdentifier
        }

        #expect((pthread_main_np() != 0) == true)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let obs101 = try await registry.schedule(for: 101) {
            ThreadObservation(
                isMain: Thread.isMainThread,
                name: Thread.current.name ?? "",
                threadPID: AppAXThread.currentThreadPID,
                threadIdentity: ObjectIdentifier(Thread.current)
            )
        }
        let obs102 = try await registry.schedule(for: 102) {
            ThreadObservation(
                isMain: Thread.isMainThread,
                name: Thread.current.name ?? "",
                threadPID: AppAXThread.currentThreadPID,
                threadIdentity: ObjectIdentifier(Thread.current)
            )
        }
        let obs101Repeat = try await registry.schedule(for: 101) {
            ThreadObservation(
                isMain: Thread.isMainThread,
                name: Thread.current.name ?? "",
                threadPID: AppAXThread.currentThreadPID,
                threadIdentity: ObjectIdentifier(Thread.current)
            )
        }

        #expect(obs101.isMain == false)
        #expect(obs101.name == "com.openstage.ax.pid-101")
        #expect(obs101.threadPID == 101)

        #expect(obs102.isMain == false)
        #expect(obs102.name == "com.openstage.ax.pid-102")
        #expect(obs102.threadPID == 102)

        #expect(obs101.threadIdentity != obs102.threadIdentity)
        #expect(obs101Repeat.threadIdentity == obs101.threadIdentity)
        #expect(registry.activeThreadPIDs() == Set([101, 102]))
    }

    @Test("T1-F06-02: AXReadBudget allows 3 reads out of budget 5 with remaining budget 2")
    func axReadBudgetAllowsReadsAndTracksRemaining() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_700_002_000)
        let budget = AXReadBudget(
            tickDuration: 1.0,
            maxReadsPerPIDPerTick: 5,
            maxGlobalReadsPerTick: 20,
            now: { fixedNow }
        )

        #expect(budget.tryConsume(pid: 101) == .allowed(remainingForPID: 4, remainingGlobal: 19))
        #expect(budget.tryConsume(pid: 101) == .allowed(remainingForPID: 3, remainingGlobal: 18))
        #expect(budget.tryConsume(pid: 101) == .allowed(remainingForPID: 2, remainingGlobal: 17))
        #expect(budget.remaining(for: 101) == 2)
        #expect(budget.remainingGlobal() == 17)

        // Also verify integration with WindowAccessibility.enumerateWindows.
        let axClient = E2EFakeAXClient()
        axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(1), pid: 202, title: "Doc", frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        ], for: 202)
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let integratedBudget = AXReadBudget(
            tickDuration: 1.0,
            maxReadsPerPIDPerTick: 5,
            maxGlobalReadsPerTick: 20,
            now: { fixedNow }
        )
        let coordinator = EnhancedUITransactionCoordinator(axClient: axClient, scheduler: registry)
        let accessibility = WindowAccessibility(
            axClient: axClient,
            scheduler: registry,
            enhancedUICoordinator: coordinator,
            readBudget: integratedBudget,
            pidLookup: { _ in nil }
        )

        for _ in 0..<3 {
            let snapshots = try await accessibility.enumerateWindows(pid: 202)
            #expect(snapshots.count == 1)
        }
        #expect(integratedBudget.remaining(for: 202) == 2)
    }

    @Test("T1-F06-03: AXUnresponsiveProcessCooldown stays inactive when healthy PID responds within timeout")
    func axUnresponsiveCooldownRemainsInactiveOnHealthyPID() async throws {
        let fixedNow = Date(timeIntervalSince1970: 1_700_003_000)
        let cooldown = AXUnresponsiveProcessCooldown(
            failureThreshold: 2,
            baseCooldown: 0.5,
            maxCooldown: 30.0,
            now: { fixedNow }
        )

        let axClient = E2EFakeAXClient()
        axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(11), pid: 101, title: "Healthy", frame: CGRect(x: 0, y: 0, width: 640, height: 480))
        ], for: 101)

        let registry = AppAXThreadRegistry(
            cooldown: cooldown,
            observeWorkspaceNotifications: false
        )
        defer { registry.shutdownAll() }

        for _ in 0..<3 {
            let windows = try await registry.schedule(for: 101) {
                try axClient.enumerateWindows(pid: 101)
            }
            #expect(windows.count == 1)
            #expect(cooldown.isInCooldown(pid: 101) == false)
            #expect(cooldown.cooldownRemaining(for: 101) == nil)
            #expect(cooldown.consecutiveFailures(for: 101) == 0)
        }

        // Single transient failure below threshold does not activate cooldown, and next healthy read resets it.
        cooldown.recordFailure(for: 101)
        #expect(cooldown.consecutiveFailures(for: 101) == 1)
        #expect(cooldown.isInCooldown(pid: 101) == false)

        let recoveredWindows = try await registry.schedule(for: 101) {
            try axClient.enumerateWindows(pid: 101)
        }
        #expect(recoveredWindows.count == 1)
        #expect(cooldown.consecutiveFailures(for: 101) == 0)
        #expect(cooldown.isInCooldown(pid: 101) == false)
    }

    @Test("T1-F06-04: WindowAccessibility resolves ID/token and applyBatchFrames balances compositor freeze via E2EFakeCompositorUpdateFreezer")
    func windowAccessibilityTokenResolutionAndBatchFreezeBalance() async throws {
        // Probe live SPI availability flags safely without calling private C symbols on dummy elements.
        _ = LiveAXClient.isGetWindowSymbolAvailable
        _ = LiveAXClient.isRemoteTokenSymbolAvailable

        let axClient = E2EFakeAXClient()
        let token = Data([0xDE, 0xAD, 0xBE, 0xEF])
        axClient.setRemoteToken(token, resolvesTo: WindowID(42))
        #expect(axClient.resolveWindowIDFromRemoteToken(token) == WindowID(42))

        axClient.setEnhancedUI(true, for: 101)
        axClient.setEnhancedUI(false, for: 102)
        axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(42), pid: 101, title: "Alpha", frame: CGRect(x: 0, y: 0, width: 600, height: 400))
        ], for: 101)
        axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(84), pid: 102, title: "Beta", frame: CGRect(x: 600, y: 0, width: 600, height: 400))
        ], for: 102)

        let freezer = E2EFakeCompositorUpdateFreezer()
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let coordinator = EnhancedUITransactionCoordinator(
            axClient: axClient,
            scheduler: registry,
            compositorFreezer: freezer
        )
        let accessibility = WindowAccessibility(
            axClient: axClient,
            scheduler: registry,
            enhancedUICoordinator: coordinator,
            pidLookup: { _ in nil }
        )

        let enumerated = try await accessibility.enumerateWindows(pid: 101)
        #expect(enumerated.map(\.windowID) == [WindowID(42)])

        let targetFrame1 = CGRect(x: 20, y: 30, width: 700, height: 500)
        let targetFrame2 = CGRect(x: 740, y: 30, width: 700, height: 500)

        let results = try await accessibility.applyBatchFrames([
            WindowFrameMutation(windowID: WindowID(42), frame: targetFrame1),
            WindowFrameMutation(windowID: WindowID(84), pid: 102, frame: targetFrame2),
        ])

        #expect(results.count == 2)
        #expect(results[0].succeeded == true)
        #expect(results[0].appliedFrame == targetFrame1)
        #expect(results[1].succeeded == true)
        #expect(results[1].appliedFrame == targetFrame2)

        #expect(freezer.disableCount == 1)
        #expect(freezer.reenableCount == 1)
        #expect(freezer.activeTokenCount == 0)
        #expect(freezer.history == ["disable", "reenable"])
        #expect(axClient.currentEnhancedUI(for: 101) == true)
        #expect(axClient.currentEnhancedUI(for: 102) == false)
        #expect(axClient.mainThreadCallCount == 0)
    }

    @Test("T1-F06-05: EnhancedUITransactionCoordinator (RL2) traces [EnhancedUI=false, setFrame, EnhancedUI=true]")
    func enhancedUILeaseOrderedTrace() async throws {
        let axClient = E2EFakeAXClient()
        axClient.setEnhancedUI(true, for: 101)
        axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(10), pid: 101, title: "Editor", frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        ], for: 101)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let coordinator = EnhancedUITransactionCoordinator(axClient: axClient, scheduler: registry)
        let accessibility = WindowAccessibility(
            axClient: axClient,
            scheduler: registry,
            enhancedUICoordinator: coordinator,
            pidLookup: { _ in nil }
        )

        let targetFrame = CGRect(x: 100, y: 120, width: 1000, height: 700)
        let result = try await accessibility.applyFrame(targetFrame, to: WindowID(10), pid: 101)

        #expect(result.succeeded == true)
        #expect(result.appliedFrame == targetFrame)
        #expect(axClient.writeTrace == [
            .setEnhancedUI(pid: 101, enabled: false),
            .setFrame(pid: 101, windowID: WindowID(10), frame: targetFrame),
            .setEnhancedUI(pid: 101, enabled: true),
        ])
        #expect(axClient.currentEnhancedUI(for: 101) == true)
        #expect(coordinator.activeLeaseDepth(for: 101) == 0)
        #expect(axClient.mainThreadCallCount == 0)
    }

    @Test("T1-F06-06: EnhancedUITransactionCoordinator nested same-PID lease disables once and restores once on outer exit")
    func enhancedUINestedSamePIDLeaseRefCounting() async throws {
        let axClient = E2EFakeAXClient()
        axClient.setEnhancedUI(true, for: 101)
        axClient.setWindows([
            AXWindowSnapshot(windowID: WindowID(11), pid: 101, title: "Doc", frame: CGRect(x: 0, y: 0, width: 800, height: 600))
        ], for: 101)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let coordinator = EnhancedUITransactionCoordinator(axClient: axClient, scheduler: registry)
        let frame1 = CGRect(x: 50, y: 50, width: 900, height: 650)
        let frame2 = CGRect(x: 80, y: 80, width: 920, height: 680)

        try await coordinator.withLease(for: 101) {
            #expect(coordinator.activeLeaseDepth(for: 101) == 1)
            #expect(axClient.currentEnhancedUI(for: 101) == false)

            try await coordinator.withLease(for: 101) {
                #expect(coordinator.activeLeaseDepth(for: 101) == 2)
                _ = try await registry.schedule(for: 101) {
                    try axClient.setWindowFrame(frame1, pid: 101, windowID: WindowID(11))
                }
            }

            #expect(coordinator.activeLeaseDepth(for: 101) == 1)
            #expect(axClient.currentEnhancedUI(for: 101) == false)
            _ = try await registry.schedule(for: 101) {
                try axClient.setWindowFrame(frame2, pid: 101, windowID: WindowID(11))
            }
        }

        #expect(coordinator.activeLeaseDepth(for: 101) == 0)
        #expect(axClient.currentEnhancedUI(for: 101) == true)
        #expect(axClient.writeTrace == [
            .setEnhancedUI(pid: 101, enabled: false),
            .setFrame(pid: 101, windowID: WindowID(11), frame: frame1),
            .setFrame(pid: 101, windowID: WindowID(11), frame: frame2),
            .setEnhancedUI(pid: 101, enabled: true),
        ])
    }

    // MARK: - F07: Window Tracking, Inventory Coordinator, AXObserver & Fingerprinting

    @Test("T1-F07-01: WindowTracker discovers 3 windows across 2 running apps")
    @MainActor
    func windowTrackerMultiAppDiscovery() async {
        let monitor = MonitorSnapshot(
            displayID: 1,
            fingerprint: DisplayFingerprint(displayUUID: "MAIN-UUID", hardwareSerial: "MAIN-1", vendorID: 1, modelID: 1),
            index: 1,
            localizedName: "Main Display",
            nickname: nil,
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 25, width: 2560, height: 1355),
            safeAreaFrame: CGRect(x: 0, y: 25, width: 2560, height: 1355),
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 60, width: 2560, height: 1355),
            appKitSafeAreaFrame: CGRect(x: 0, y: 60, width: 2560, height: 1355),
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: true,
            mirroredMasterDisplayID: nil
        )
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [monitor])

        let appProvider = E2EFakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(
                pid: 201,
                bundleIdentifier: "com.apple.TextEdit",
                localizedName: "TextEdit",
                isRegularActivationPolicy: true,
                isActive: true
            ),
            RunningApplicationDescriptor(
                pid: 202,
                bundleIdentifier: "com.apple.Safari",
                localizedName: "Safari",
                isRegularActivationPolicy: true,
                isActive: false
            ),
        ])

        let axClient = E2EFakeAXClient()
        axClient.setWindows([
            AXWindowSnapshot(
                windowID: WindowID(1001),
                pid: 201,
                title: "Notes.txt",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 100, y: 100, width: 600, height: 400),
                isMain: true,
                isFocused: true
            ),
            AXWindowSnapshot(
                windowID: WindowID(1002),
                pid: 201,
                title: "Draft.txt",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 750, y: 100, width: 600, height: 400)
            ),
        ], for: 201)
        axClient.setWindows([
            AXWindowSnapshot(
                windowID: WindowID(2001),
                pid: 202,
                title: "Documentation",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 200, y: 200, width: 1000, height: 700)
            ),
        ], for: 202)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            closeVerifier: E2EFakeWindowCloseVerifier(presentWindows: [
                (WindowID(1001), 201),
                (WindowID(1002), 201),
                (WindowID(2001), 202),
            ])
        )
        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)
        let tracker = WindowTracker(
            coordinator: coordinator,
            observerAuthority: authority,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            observeWorkspaceNotifications: false
        )

        await tracker.start()
        #expect(tracker.isTracking == true)
        #expect(tracker.windows.count == 3)
        #expect(tracker.focusedWindowID == WindowID(1001))
        #expect(tracker.windows(for: 201).count == 2)
        #expect(tracker.windows(for: 202).count == 1)

        let w1 = tracker.window(for: WindowID(1001))
        #expect(w1?.pid == 201)
        #expect(w1?.bundleIdentifier == "com.apple.TextEdit")
        #expect(w1?.title == "Notes.txt")
        #expect(w1?.frame == CGRect(x: 100, y: 100, width: 600, height: 400))
        #expect(w1?.displayID == 1)

        let w3 = tracker.window(for: WindowID(2001))
        #expect(w3?.pid == 202)
        #expect(w3?.bundleIdentifier == "com.apple.Safari")
        #expect(w3?.title == "Documentation")

        await tracker.stop()
        #expect(tracker.isTracking == false)
        #expect(authority.attachedPIDs().isEmpty)
        #expect(axClient.mainThreadCallCount == 0)
    }

    @Test("T1-F07-02: AXObserverLifecycleAuthority attaches on launch and detaches on terminate")
    func axObserverAttachOnLaunchDetachOnTerminate() async throws {
        let axClient = E2EFakeAXClient()
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)
        let eventStream = authority.subscribeEvents()

        try await authority.attach(pid: 201)
        try await authority.attach(pid: 202)
        #expect(authority.attachedPIDs() == Set([201, 202]))
        #expect(axClient.attachCount(for: 201) == 1)
        #expect(axClient.attachCount(for: 202) == 1)

        axClient.simulateEvent(AXObserverNotificationEvent(pid: 201, windowID: WindowID(50), kind: .windowCreated))
        var receivedEvent: AXObserverNotificationEvent?
        for await event in eventStream {
            receivedEvent = event
            break
        }
        #expect(receivedEvent?.pid == 201)
        #expect(receivedEvent?.windowID == WindowID(50))
        #expect(receivedEvent?.kind == .windowCreated)

        await authority.detach(pid: 201)
        #expect(authority.attachedPIDs() == Set([202]))
        #expect(axClient.detachCount(for: 201) == 1)

        // Terminate remaining PID 202 via reapTerminatedPIDs.
        await authority.reapTerminatedPIDs(runningPIDs: [])
        #expect(authority.attachedPIDs().isEmpty)
        #expect(axClient.detachCount(for: 202) == 1)
        #expect(registry.activeThreadPIDs().isEmpty)
        #expect(axClient.mainThreadCallCount == 0)
    }

    @Test("T1-F07-03: WindowInventoryCoordinator coalesces 10 rapid moved/resized events into single refresh capturing final frame")
    func eventCoalescingCapturesFinalFrame() async {
        let topologyProvider = E2EFakeDisplayTopologyProvider()
        let appProvider = E2EFakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 201, bundleIdentifier: "com.example.App", localizedName: "App")
        ])
        let axClient = E2EFakeAXClient()
        axClient.setWindows([
            AXWindowSnapshot(
                windowID: WindowID(1001),
                pid: 201,
                title: "Editor",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                frame: CGRect(x: 100, y: 100, width: 800, height: 500)
            )
        ], for: 201)

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let sleepGate = E2EAsyncSleepGate()
        defer { sleepGate.cancelAll() }

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            closeVerifier: E2EFakeWindowCloseVerifier(presentWindows: [(WindowID(1001), 201)]),
            coalesceInterval: .milliseconds(40),
            closeConfirmationDelay: .milliseconds(120),
            sleep: { try await sleepGate.sleep($0) }
        )

        _ = await coordinator.refreshAll()
        #expect(axClient.enumerateCount(for: 201) == 1)

        let eventStream = await coordinator.subscribeEvents()
        let finalFrame = CGRect(x: 520, y: 260, width: 960, height: 640)

        for step in 1...10 {
            let stepFrame = CGRect(
                x: 100 + step * 42,
                y: 100 + step * 16,
                width: 800 + step * 16,
                height: 500 + step * 14
            )
            axClient.setWindows([
                AXWindowSnapshot(
                    windowID: WindowID(1001),
                    pid: 201,
                    title: "Editor",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    frame: stepFrame
                )
            ], for: 201)
            let kind: AXObserverEventKind = (step % 2 == 0) ? .windowResized : .windowMoved
            await coordinator.handleAXEvent(
                AXObserverNotificationEvent(pid: 201, windowID: WindowID(1001), kind: kind)
            )
        }

        await sleepGate.waitUntilParked()
        sleepGate.releaseAll()

        var snapshotUpdateCount = 0
        var observedFinalFrame: CGRect?
        for await event in eventStream {
            if case let .snapshotUpdated(windows) = event {
                snapshotUpdateCount += 1
                observedFinalFrame = windows.first(where: { $0.windowID == WindowID(1001) })?.frame
                if observedFinalFrame == finalFrame {
                    break
                }
            }
        }

        #expect(snapshotUpdateCount == 1)
        #expect(observedFinalFrame == finalFrame)
        #expect(axClient.enumerateCount(for: 201) == 2)
        #expect(await coordinator.currentWindows().first?.frame == finalFrame)
    }

    @Test("T1-F07-04: WindowInventoryCoordinator removes closed window only after secondary verification confirms absent")
    func closeSecondaryConfirmationRemovesAbsentWindow() async {
        let topologyProvider = E2EFakeDisplayTopologyProvider()
        let appProvider = E2EFakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 201, bundleIdentifier: "com.example.App", localizedName: "App")
        ])
        let w1 = AXWindowSnapshot(
            windowID: WindowID(1001),
            pid: 201,
            title: "Main",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 0, y: 0, width: 800, height: 600)
        )
        let w2 = AXWindowSnapshot(
            windowID: WindowID(1002),
            pid: 201,
            title: "Inspector",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 820, y: 0, width: 400, height: 600)
        )

        let axClient = E2EFakeAXClient()
        axClient.setWindows([w1, w2], for: 201)
        let closeVerifier = E2EFakeWindowCloseVerifier(presentWindows: [
            (WindowID(1001), 201),
            (WindowID(1002), 201),
        ])

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let sleepGate = E2EAsyncSleepGate()
        defer { sleepGate.cancelAll() }

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            coalesceInterval: .milliseconds(40),
            closeConfirmationDelay: .milliseconds(120),
            sleep: { try await sleepGate.sleep($0) }
        )

        _ = await coordinator.refreshAll()
        #expect(await coordinator.currentWindows().map(\.windowID) == [WindowID(1001), WindowID(1002)])

        let eventStream = await coordinator.subscribeEvents()

        // Remove w2 from AX & WindowServer, then fire transient destroy notification.
        axClient.setWindows([w1], for: 201)
        closeVerifier.setPresent(false, windowID: WindowID(1002), pid: 201)
        await coordinator.handleAXEvent(
            AXObserverNotificationEvent(pid: 201, windowID: WindowID(1002), kind: .windowDestroyed)
        )

        await sleepGate.waitUntilParked()

        // Before secondary confirmation completes, w2 remains tracked and marked pending close.
        #expect(await coordinator.pendingCloseWindowIDs() == Set([WindowID(1002)]))
        #expect(await coordinator.currentWindows().map(\.windowID) == [WindowID(1001), WindowID(1002)])

        // Allow secondary confirmation loop to execute AX + WindowServer verification.
        sleepGate.releaseAll()

        var closedIDs: [WindowID] = []
        for await event in eventStream {
            if case let .windowClosed(closed) = event {
                closedIDs.append(closed.windowID)
            } else if case .snapshotUpdated = event, !closedIDs.isEmpty {
                break
            }
        }

        #expect(closedIDs == [WindowID(1002)])
        #expect(await coordinator.pendingCloseWindowIDs().isEmpty)
        #expect(await coordinator.currentWindows().map(\.windowID) == [WindowID(1001)])
    }

    @Test("T1-F07-05: WindowFingerprint retains stable match across mutable title and frame updates")
    func windowFingerprintStabilityAcrossTitleAndFrameUpdates() {
        let baseSnap = AXWindowSnapshot(
            windowID: WindowID(300),
            pid: 201,
            title: "Design.swift",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "editor-main",
            frame: CGRect(x: 100, y: 100, width: 1000, height: 700)
        )
        let editedSnap = AXWindowSnapshot(
            windowID: WindowID(300),
            pid: 201,
            title: "Design.swift — Edited",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: "editor-main",
            frame: CGRect(x: 420, y: 240, width: 1004, height: 702)
        )

        let fpBase = WindowFingerprint(snapshot: baseSnap, bundleIdentifier: "com.apple.dt.Xcode", processName: "Xcode")
        let fpEdited = WindowFingerprint(snapshot: editedSnap, bundleIdentifier: "com.apple.dt.Xcode", processName: "Xcode")
        #expect(fpBase.matchScore(against: fpEdited) == 1.0)

        // Without axIdentifier: edited title suffix + moved position + slight resize still match strongly.
        let docSnap1 = AXWindowSnapshot(
            windowID: WindowID(301),
            pid: 201,
            title: "Document",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: nil,
            frame: CGRect(x: 50, y: 50, width: 800, height: 600)
        )
        let docSnap2 = AXWindowSnapshot(
            windowID: WindowID(301),
            pid: 201,
            title: "Document — Edited *",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: nil,
            frame: CGRect(x: 350, y: 180, width: 816, height: 608)
        )
        let docSnapRenamed = AXWindowSnapshot(
            windowID: WindowID(301),
            pid: 201,
            title: "Chapter 2",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: nil,
            frame: CGRect(x: 600, y: 300, width: 800, height: 600)
        )

        let fpDoc1 = WindowFingerprint(snapshot: docSnap1, bundleIdentifier: "com.apple.TextEdit", processName: "TextEdit")
        let fpDoc2 = WindowFingerprint(snapshot: docSnap2, bundleIdentifier: "com.apple.TextEdit", processName: "TextEdit")
        let fpDocRenamed = WindowFingerprint(snapshot: docSnapRenamed, bundleIdentifier: "com.apple.TextEdit", processName: "TextEdit")
        let fpDifferentApp = WindowFingerprint(snapshot: docSnap1, bundleIdentifier: "com.apple.Safari", processName: "Safari")

        #expect(WindowFingerprint.baseTitle("Document — Edited *") == "Document")
        #expect(fpDoc1.matchScore(against: fpDoc2) == 0.80)
        #expect(fpDoc1.matchScore(against: fpDocRenamed) == 0.60)
        #expect(fpDoc1.matchScore(against: fpDifferentApp) == 0.0)
    }
}
