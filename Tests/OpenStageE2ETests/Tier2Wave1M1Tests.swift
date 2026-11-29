import ApplicationServices
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import os
import Testing

private struct SimulatedLeaseMutationError: Error, Equatable, Sendable {}

private struct HealthyScheduleResult: Sendable {
    let windows: [AXWindowSnapshot]
    let isMain: Bool
    let threadName: String?
}

@Suite("Tier 2 Wave 1 M1 Boundary & Red-Line Tests (F05–F07)")
struct Tier2Wave1M1Tests {

    // MARK: - F05: Multi-Display Modeling, IOKit Serial, Safe Area & Nicknames

    @Test("T2-F05-01: MonitorManager handles zero connected monitors (headless) without crashing")
    func zeroConnectedMonitorsHeadless() async {
        let workspace = E2ETempWorkspace(prefix: "t2f0501")
        defer { workspace.cleanup() }

        let nicknameStore = MonitorNicknameStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let spacingConfig = DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile)
        let screenReader = E2EFakeDisplayScreenReader(displays: [])
        let serialReader = E2EFakeDisplayHardwareSerialReader()

        let manager = MonitorManager(
            screenReader: screenReader,
            serialReader: serialReader,
            nicknameStore: nicknameStore,
            spacingConfig: spacingConfig,
            observeSystemEvents: false
        )

        let change = await manager.refresh()
        #expect(change.monitors.isEmpty)
        #expect(change.events.isEmpty)
        #expect(manager.connectedMonitors().isEmpty)
        #expect(manager.monitor(for: CGDirectDisplayID(1)) == nil)
        #expect(manager.monitor(for: DisplayFingerprint(displayUUID: "missing-uuid")) == nil)
        #expect(manager.monitor(containingCGPoint: .zero) == nil)
        #expect(manager.monitor(containingCGRect: CGRect(x: 0, y: 0, width: 1280, height: 800)) == nil)
        #expect(manager.safeArea(for: CGDirectDisplayID(1)) == nil)
        #expect(screenReader.readCount == 1)
    }

    @Test("T2-F05-02: Missing IOKit hardware serial falls back cleanly to UUID/port-based fingerprint")
    func missingHardwareSerialFallsBackToUUID() async {
        // Pure IOKit / Apple Silicon dictionary parsers return nil when serial keys are absent or whitespace.
        let emptyIOInfo: [String: Any] = [:]
        #expect(
            LiveDisplayHardwareSerialReader.extractSerial(
                fromIODisplayInfo: emptyIOInfo,
                targetVendor: 0x10AC,
                targetModel: 0x4156,
                targetNumericSerial: nil
            ) == nil
        )
        #expect(
            LiveDisplayHardwareSerialReader.extractSerial(
                fromAppleSiliconProperties: ["DisplayAttributes": ["ProductAttributes": ["AlphanumericSerialNumber": "   \n"]]],
                targetVendor: nil,
                targetModel: nil
            ) == nil
        )

        // DisplayFingerprint normalizes nil and whitespace-only serials and falls back to displayUUID for stableKey.
        let virtualFingerprint = DisplayFingerprint(
            displayUUID: "VIRTUAL-PORT-UUID-42",
            hardwareSerial: nil,
            vendorID: 0x10AC,
            modelID: 0x4156
        )
        let whitespaceFingerprint = DisplayFingerprint(
            displayUUID: "VIRTUAL-PORT-UUID-43",
            hardwareSerial: "   \t\n ",
            vendorID: 0x10AC,
            modelID: 0x4156
        )
        #expect(virtualFingerprint.hardwareSerial == nil)
        #expect(virtualFingerprint.stableKey == "VIRTUAL-PORT-UUID-42")
        #expect(!virtualFingerprint.stableKey.isEmpty)
        #expect(whitespaceFingerprint.hardwareSerial == nil)
        #expect(whitespaceFingerprint.stableKey == "VIRTUAL-PORT-UUID-43")

        // MonitorManager preserves fallback fingerprint and lookups without crashing.
        let workspace = E2ETempWorkspace(prefix: "t2f0502")
        defer { workspace.cleanup() }

        let nicknameStore = MonitorNicknameStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let spacingConfig = DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile)
        let rawDisplay = RawDisplayInfo(
            displayID: 42,
            localizedName: "Virtual Sidecar",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 1080,
            isMain: true
        )
        let screenReader = E2EFakeDisplayScreenReader(displays: [rawDisplay])
        let serialReader = E2EFakeDisplayHardwareSerialReader(fingerprints: [42: virtualFingerprint])
        let manager = MonitorManager(
            screenReader: screenReader,
            serialReader: serialReader,
            nicknameStore: nicknameStore,
            spacingConfig: spacingConfig,
            observeSystemEvents: false
        )

        _ = await manager.refresh()
        let monitors = manager.connectedMonitors()
        #expect(monitors.count == 1)
        #expect(monitors[0].fingerprint == virtualFingerprint)
        #expect(monitors[0].stableKey == "VIRTUAL-PORT-UUID-42")
        #expect(manager.monitor(for: virtualFingerprint)?.displayID == 42)
    }

    @Test("T2-F05-03: Negative (-20) and excessive (99999) DisplaySpacingConfiguration clamp safeArea safely")
    func negativeAndExcessiveSpacingConfigurationClamping() throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0503")
        defer { workspace.cleanup() }

        let spacingConfig = DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile)
        let appKitFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let appKitVisibleFrame = CGRect(x: 0, y: 0, width: 1440, height: 875) // 25pt menu bar

        // Negative outer insets (-20) & innerGap clamp to 0; safeArea remains positive (> 0).
        let negativeRule = DisplaySpacingRule(
            outerInsets: DisplayEdgeInsets.uniform(-20),
            innerGap: -20
        )
        #expect(negativeRule.outerInsets == .zero)
        #expect(negativeRule.innerGap == 0)

        try spacingConfig.setDefaultRule(negativeRule)
        let reloadedNegative = DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile)
        try reloadedNegative.load()
        #expect(reloadedNegative.defaultRule() == .zero)

        let negativeSafeArea = SafeAreaCalculator.compute(
            appKitFrame: appKitFrame,
            appKitVisibleFrame: appKitVisibleFrame,
            primaryDisplayHeight: 900,
            spacing: reloadedNegative.defaultRule()
        )
        #expect(negativeSafeArea.cgSafeArea.width > 0)
        #expect(negativeSafeArea.cgSafeArea.height > 0)
        #expect(negativeSafeArea.cgSafeArea == CGRect(x: 0, y: 25, width: 1440, height: 875))

        // Excessive outer insets (99999) clamp safeArea dimensions to non-negative (>= 0, never inverted).
        let excessiveRule = DisplaySpacingRule(
            outerInsets: DisplayEdgeInsets.uniform(99999),
            innerGap: 99999
        )
        try spacingConfig.setDefaultRule(excessiveRule)
        let reloadedExcessive = DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile)
        try reloadedExcessive.load()

        let excessiveSafeArea = SafeAreaCalculator.compute(
            appKitFrame: appKitFrame,
            appKitVisibleFrame: appKitVisibleFrame,
            primaryDisplayHeight: 900,
            spacing: reloadedExcessive.defaultRule()
        )
        #expect(excessiveSafeArea.cgSafeArea.width >= 0)
        #expect(excessiveSafeArea.cgSafeArea.height >= 0)
        #expect(excessiveSafeArea.cgSafeArea.width == 0)
        #expect(excessiveSafeArea.cgSafeArea.height == 0)
        #expect(excessiveSafeArea.appKitSafeArea.width >= 0)
        #expect(excessiveSafeArea.appKitSafeArea.height >= 0)
    }

    @Test("T2-F05-04: Mirrored displays model mirror relationship cleanly without conflicting safe-area hits")
    func mirroredDisplaysDeduplicationAndRelationship() async {
        let workspace = E2ETempWorkspace(prefix: "t2f0504")
        defer { workspace.cleanup() }

        let nicknameStore = MonitorNicknameStore(paths: workspace.paths, durableFile: workspace.durableFile)
        let spacingConfig = DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile)

        let masterDisplay = RawDisplayInfo(
            displayID: 1,
            localizedName: "Built-in Retina",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 60, width: 2560, height: 1355),
            primaryDisplayHeight: 1440,
            isMain: true,
            isBuiltIn: true,
            mirroredMasterDisplayID: nil
        )
        let unmirroredSecondary = RawDisplayInfo(
            displayID: 2,
            localizedName: "External Mirror",
            appKitFrame: CGRect(x: 2560, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 2560, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 1440,
            isMain: false,
            isBuiltIn: false,
            mirroredMasterDisplayID: nil
        )
        let mirroredSlave = RawDisplayInfo(
            displayID: 2,
            localizedName: "External Mirror",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 60, width: 2560, height: 1355),
            primaryDisplayHeight: 1440,
            isMain: false,
            isBuiltIn: false,
            mirroredMasterDisplayID: 1
        )

        let screenReader = E2EFakeDisplayScreenReader(displays: [masterDisplay, unmirroredSecondary])
        let serialReader = E2EFakeDisplayHardwareSerialReader(fingerprints: [
            1: DisplayFingerprint(displayUUID: "MASTER-UUID", hardwareSerial: "SER-1"),
            2: DisplayFingerprint(displayUUID: "MIRROR-UUID", hardwareSerial: "SER-2")
        ])
        let manager = MonitorManager(
            screenReader: screenReader,
            serialReader: serialReader,
            nicknameStore: nicknameStore,
            spacingConfig: spacingConfig,
            observeSystemEvents: false
        )

        _ = await manager.refresh()

        // Transition display 2 into mirroring display 1.
        screenReader.setDisplays([mirroredSlave, masterDisplay])
        let mirrorChange = await manager.refresh()

        #expect(mirrorChange.events.contains(.mirrored(displayID: 2, masterDisplayID: 1)))

        let monitors = manager.connectedMonitors()
        #expect(monitors.count == 2)
        let masterSnapshot = monitors.first(where: { $0.displayID == 1 })
        let slaveSnapshot = monitors.first(where: { $0.displayID == 2 })
        #expect(masterSnapshot?.isMirrored == false)
        #expect(masterSnapshot?.mirroredMasterDisplayID == nil)
        #expect(slaveSnapshot?.isMirrored == true)
        #expect(slaveSnapshot?.mirroredMasterDisplayID == 1)

        // Spatial lookups must resolve to the non-mirrored master rather than the mirrored slave.
        #expect(manager.monitor(containingCGPoint: CGPoint(x: 400, y: 400))?.displayID == 1)
        #expect(manager.monitor(containingCGRect: CGRect(x: 200, y: 200, width: 800, height: 600))?.displayID == 1)

        // Transition display 2 back out of mirroring.
        screenReader.setDisplays([masterDisplay, unmirroredSecondary])
        let unmirrorChange = await manager.refresh()
        #expect(unmirrorChange.events.contains(where: {
            if case let .unmirrored(snapshot) = $0 {
                return snapshot.displayID == 2 && !snapshot.isMirrored
            }
            return false
        }))
    }

    @Test("T2-F05-05: Empty/whitespace nickname clears custom entry & corrupt monitor-nicknames.json quarantines to .corrupt")
    func nicknameClearAndCorruptQuarantine() async throws {
        let workspace = E2ETempWorkspace(prefix: "t2f0505")
        defer { workspace.cleanup() }

        let fp = DisplayFingerprint(displayUUID: "DISP-UUID-55", hardwareSerial: "SN-55", vendorID: 0x10AC, modelID: 0x4156)
        let store = MonitorNicknameStore(paths: workspace.paths, durableFile: workspace.durableFile)

        try store.setNickname("Studio Left", for: fp)
        #expect(store.nickname(for: fp) == "Studio Left")

        // Whitespace-only nickname clears the entry and persists.
        try store.setNickname("   \t\n ", for: fp)
        #expect(store.nickname(for: fp) == nil)
        #expect(store.allNicknames().isEmpty)

        // Empty string also clears the entry across store reloads.
        try store.setNickname("Temp Name", for: fp)
        #expect(store.nickname(for: fp) == "Temp Name")
        try store.setNickname("", for: fp)

        let reloaded = MonitorNicknameStore(paths: workspace.paths, durableFile: workspace.durableFile)
        try reloaded.load()
        #expect(reloaded.nickname(for: fp) == nil)
        #expect(reloaded.allNicknames().isEmpty)

        // Corrupt JSON quarantines to .corrupt and resets cleanly to localizedName fallback.
        let corruptPayload = Data("{corrupt-monitor-nicknames".utf8)
        try workspace.writeRawData(corruptPayload, to: workspace.paths.monitorNicknamesURL)

        let corruptStore = MonitorNicknameStore(paths: workspace.paths, durableFile: workspace.durableFile)
        try corruptStore.load()
        #expect(corruptStore.allNicknames().isEmpty)
        #expect(FileManager.default.fileExists(atPath: workspace.paths.monitorNicknamesURL.path) == false)

        let quarantined = try workspace.corruptFiles(
            in: workspace.paths.rootURL,
            matchingFileNamePrefix: workspace.paths.monitorNicknamesURL.lastPathComponent
        )
        #expect(quarantined.count == 1)
        #expect(try workspace.readRawData(at: quarantined[0]) == corruptPayload)

        let spacingConfig = DisplaySpacingConfiguration(paths: workspace.paths, durableFile: workspace.durableFile)
        let screenReader = E2EFakeDisplayScreenReader(displays: [
            RawDisplayInfo(
                displayID: 55,
                localizedName: "Dell U2723QE",
                appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
                primaryDisplayHeight: 1440,
                isMain: true
            )
        ])
        let serialReader = E2EFakeDisplayHardwareSerialReader(fingerprints: [55: fp])
        let manager = MonitorManager(
            screenReader: screenReader,
            serialReader: serialReader,
            nicknameStore: corruptStore,
            spacingConfig: spacingConfig,
            observeSystemEvents: false
        )
        _ = await manager.refresh()
        #expect(manager.monitor(for: 55)?.displayName == "Dell U2723QE")
    }

    // MARK: - F06: Isolated Per-PID AX Threads, Cooldown, Read Budget & EnhancedUI Lease

    @Test("T2-F06-01: (RL1) Unresponsive PID 101 enters AXUnresponsiveProcessCooldown while healthy PID 102 runs unaffected")
    func unresponsivePIDCooldownIsolatesHealthyPID() async throws {
        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setEnumerateError(.cannotComplete(101), for: 101)
        axClient.setWindows(
            [
                AXWindowSnapshot(
                    windowID: WindowID(1020),
                    pid: 102,
                    title: "Healthy Editor",
                    role: "AXWindow",
                    subrole: "AXStandardWindow",
                    frame: CGRect(x: 100, y: 100, width: 900, height: 700)
                )
            ],
            for: 102
        )

        let cooldown = AXUnresponsiveProcessCooldown(failureThreshold: 2, baseCooldown: 10.0, maxCooldown: 30.0)
        let registry = AppAXThreadRegistry(cooldown: cooldown, observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        // First cannotComplete failure does not trigger cooldown yet (threshold = 2).
        do {
            _ = try await registry.schedule(for: 101) {
                try axClient.enumerateWindows(pid: 101)
            }
            Issue.record("Expected AXClientError.cannotComplete on 1st call for PID 101")
        } catch let error as AXClientError {
            #expect(error == .cannotComplete(101))
        }
        #expect(cooldown.consecutiveFailures(for: 101) == 1)
        #expect(cooldown.isInCooldown(pid: 101) == false)

        // Second cannotComplete reaches threshold and activates cooldown.
        do {
            _ = try await registry.schedule(for: 101) {
                try axClient.enumerateWindows(pid: 101)
            }
            Issue.record("Expected AXClientError.cannotComplete on 2nd call for PID 101")
        } catch let error as AXClientError {
            #expect(error == .cannotComplete(101))
        }
        #expect(cooldown.consecutiveFailures(for: 101) == 2)
        #expect(cooldown.isInCooldown(pid: 101) == true)

        // Third call on PID 101 is short-circuited by cooldown without hitting AXClient.
        do {
            _ = try await registry.schedule(for: 101) {
                try axClient.enumerateWindows(pid: 101)
            }
            Issue.record("Expected AXClientError.processInCooldown on 3rd call for PID 101")
        } catch let error as AXClientError {
            if case let .processInCooldown(pid, retryAfter) = error {
                #expect(pid == 101)
                #expect(retryAfter > 0)
            } else {
                Issue.record("Expected .processInCooldown, got \(error)")
            }
        }
        #expect(axClient.enumerateCount(for: 101) == 2)

        // Healthy PID 102 continues executing unaffected on its own dedicated AX thread.
        let healthyResult = try await registry.schedule(for: 102) {
            let wins = try axClient.enumerateWindows(pid: 102)
            return HealthyScheduleResult(windows: wins, isMain: Thread.isMainThread, threadName: Thread.current.name)
        }
        #expect(healthyResult.windows.map(\.windowID) == [WindowID(1020)])
        #expect(healthyResult.isMain == false)
        #expect(healthyResult.threadName == "com.openstage.ax.pid-102")
        #expect(cooldown.isInCooldown(pid: 102) == false)
        #expect(axClient.mainThreadCallCount == 0)
    }

    @Test("T2-F06-02: AXReadBudget enforces exact boundary (5 allowed, 6th throttled/deferred) and resets on next tick")
    func readBudgetExactBoundaryAndExhaustion() async throws {
        let clockLock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_000_000))
        let budget = AXReadBudget(
            tickDuration: 1.0,
            maxReadsPerPIDPerTick: 5,
            maxGlobalReadsPerTick: 100,
            now: { clockLock.withLock { $0 } }
        )

        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setWindows(
            [AXWindowSnapshot(windowID: WindowID(11), pid: 101, title: "Doc", frame: CGRect(x: 0, y: 0, width: 600, height: 400))],
            for: 101
        )
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let enhancedUI = EnhancedUITransactionCoordinator(axClient: axClient, scheduler: registry)
        let windowAX = WindowAccessibility(
            axClient: axClient,
            scheduler: registry,
            enhancedUICoordinator: enhancedUI,
            readBudget: budget,
            pidLookup: { _ in 101 }
        )

        for expectedRemaining in stride(from: 4, through: 0, by: -1) {
            let windows = try await windowAX.enumerateWindows(pid: 101)
            #expect(windows.count == 1)
            #expect(budget.remaining(for: 101) == expectedRemaining)
        }
        #expect(axClient.enumerateCount(for: 101) == 5)

        // 6th read in the same tick is rejected with readBudgetExhausted without calling AXClient.
        do {
            _ = try await windowAX.enumerateWindows(pid: 101)
            Issue.record("Expected AXClientError.readBudgetExhausted on 6th read")
        } catch let error as AXClientError {
            if case let .readBudgetExhausted(pid, retryAfter) = error {
                #expect(pid == 101)
                #expect(retryAfter > 0)
            } else {
                Issue.record("Expected .readBudgetExhausted, got \(error)")
            }
        }
        #expect(axClient.enumerateCount(for: 101) == 5)

        // Advancing clock past tickDuration replenishes budget cleanly.
        clockLock.withLock { $0 = $0.addingTimeInterval(1.1) }
        let postRollWindows = try await windowAX.enumerateWindows(pid: 101)
        #expect(postRollWindows.count == 1)
        #expect(axClient.enumerateCount(for: 101) == 6)
    }

    @Test("T2-F06-03: Zero and negative AXReadBudget configuration values clamp safely (>= 1)")
    func zeroAndNegativeReadBudgetClamping() {
        let clockLock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_700_000_000))
        let zeroBudget = AXReadBudget(
            tickDuration: 0,
            maxReadsPerPIDPerTick: 0,
            maxGlobalReadsPerTick: 0,
            now: { clockLock.withLock { $0 } }
        )
        #expect(zeroBudget.tickDuration >= 0.001)
        #expect(zeroBudget.maxReadsPerPIDPerTick >= 1)
        #expect(zeroBudget.maxGlobalReadsPerTick >= 1)

        let negativeBudget = AXReadBudget(
            tickDuration: -5.0,
            maxReadsPerPIDPerTick: -10,
            maxGlobalReadsPerTick: -3,
            now: { clockLock.withLock { $0 } }
        )
        #expect(negativeBudget.tickDuration >= 0.001)
        #expect(negativeBudget.maxReadsPerPIDPerTick >= 1)
        #expect(negativeBudget.maxGlobalReadsPerTick >= 1)

        let first = negativeBudget.tryConsume(pid: 101)
        #expect(first == .allowed(remainingForPID: 0, remainingGlobal: 0))

        let second = negativeBudget.tryConsume(pid: 101)
        if case let .exhausted(retryAfter) = second {
            #expect(retryAfter > 0)
        } else {
            Issue.record("Expected .exhausted after clamped quota of 1, got \(second)")
        }
    }

    @Test("T2-F06-04: PID exit reapThread / reapTerminatedProcesses stops thread and removes from registry cleanly")
    func pidExitReapCleansUpThreadWithoutLeak() async throws {
        let createdThreads = OSAllocatedUnfairLock<[pid_t: AppAXThread]>(initialState: [:])
        let registry = AppAXThreadRegistry(
            observeWorkspaceNotifications: false,
            threadFactory: { pid in
                let thread = AppAXThread(pid: pid)
                createdThreads.withLock { $0[pid] = thread }
                return thread
            }
        )
        defer { registry.shutdownAll() }

        let scheduledPID101 = try await registry.schedule(for: 101) { AppAXThread.currentThreadPID }
        let scheduledPID102 = try await registry.schedule(for: 102) { AppAXThread.currentThreadPID }
        #expect(scheduledPID101 == 101)
        #expect(scheduledPID102 == 102)
        #expect(registry.activeThreadPIDs() == Set([101, 102]))

        let thread101 = try #require(createdThreads.withLock { $0[101] })
        let thread102 = try #require(createdThreads.withLock { $0[102] })
        #expect(thread101.isRunning == true)
        #expect(thread102.isRunning == true)

        // Explicit unregister/reap for PID 101 stops its thread without affecting PID 102.
        registry.reapThread(for: 101)
        #expect(registry.activeThreadPIDs() == Set([102]))
        #expect(thread101.isRunning == false)
        #expect(thread102.isRunning == true)

        // Reaping terminated processes with empty running set stops remaining PID 102.
        registry.reapTerminatedProcesses(runningPIDs: [])
        #expect(registry.activeThreadPIDs().isEmpty)
        #expect(thread102.isRunning == false)
    }

    @Test("T2-F06-05: (RL2) Throwing inside EnhancedUITransactionCoordinator lease still restores AXEnhancedUserInterface to true")
    func throwingMutationInsideLeaseStillRestoresEnhancedUI() async throws {
        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setEnhancedUI(true, for: 101)
        axClient.setWindows(
            [AXWindowSnapshot(windowID: WindowID(501), pid: 101, title: "Editor", frame: CGRect(x: 0, y: 0, width: 800, height: 600))],
            for: 101
        )

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let coordinator = EnhancedUITransactionCoordinator(axClient: axClient, scheduler: registry)

        do {
            let _: Void = try await coordinator.withLease(for: 101) {
                #expect(axClient.currentEnhancedUI(for: 101) == false)
                throw SimulatedLeaseMutationError()
            }
            Issue.record("Expected SimulatedLeaseMutationError inside lease")
        } catch is SimulatedLeaseMutationError {
            // Expected propagation after cleanup.
        }

        #expect(axClient.currentEnhancedUI(for: 101) == true)
        #expect(coordinator.activeLeaseDepth(for: 101) == 0)
        #expect(
            axClient.writeTrace == [
                .setEnhancedUI(pid: 101, enabled: false),
                .setEnhancedUI(pid: 101, enabled: true)
            ]
        )

        // Also verify real WindowAccessibility.applyFrame failure restores EnhancedUI to true.
        axClient.setFrameError(.cannotComplete(101), for: WindowID(501))
        let windowAX = WindowAccessibility(
            axClient: axClient,
            scheduler: registry,
            enhancedUICoordinator: coordinator,
            pidLookup: { _ in 101 }
        )
        do {
            _ = try await windowAX.applyFrame(CGRect(x: 50, y: 50, width: 500, height: 400), to: WindowID(501), pid: 101)
            Issue.record("Expected AXClientError.cannotComplete from applyFrame")
        } catch let error as AXClientError {
            #expect(error == .cannotComplete(101))
        }
        #expect(axClient.currentEnhancedUI(for: 101) == true)
        #expect(axClient.mainThreadCallCount == 0)
    }

    @Test("T2-F06-06: EnhancedUITransactionCoordinator does not flip AXEnhancedUserInterface to true when originally false or unsupported")
    func enhancedUINotFlippedWhenOriginallyFalseOrUnsupported() async throws {
        let axClient = E2EFakeAXClient(trusted: true)
        axClient.setEnhancedUI(false, for: 101)
        axClient.setEnhancedUIUnsupported(true, for: 102)
        axClient.setWindows(
            [AXWindowSnapshot(windowID: WindowID(601), pid: 101, title: "FalseUI", frame: CGRect(x: 0, y: 0, width: 600, height: 500))],
            for: 101
        )
        axClient.setWindows(
            [AXWindowSnapshot(windowID: WindowID(602), pid: 102, title: "UnsupportedUI", frame: CGRect(x: 0, y: 0, width: 600, height: 500))],
            for: 102
        )

        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }
        let coordinator = EnhancedUITransactionCoordinator(axClient: axClient, scheduler: registry)
        let windowAX = WindowAccessibility(axClient: axClient, scheduler: registry, enhancedUICoordinator: coordinator)

        let result101 = try await windowAX.applyFrame(CGRect(x: 10, y: 20, width: 700, height: 500), to: WindowID(601), pid: 101)
        #expect(result101.succeeded == true)
        #expect(axClient.currentEnhancedUI(for: 101) == false)

        let result102 = try await windowAX.applyFrame(CGRect(x: 30, y: 40, width: 700, height: 500), to: WindowID(602), pid: 102)
        #expect(result102.succeeded == true)
        #expect(axClient.currentEnhancedUI(for: 102) == false)

        #expect(axClient.enhancedUITransitions.isEmpty)
        #expect(coordinator.activeLeaseDepth(for: 101) == 0)
        #expect(coordinator.activeLeaseDepth(for: 102) == 0)
        #expect(axClient.mainThreadCallCount == 0)
    }

    // MARK: - F07: Window Tracking, Inventory Coordinator, AXObserver & Fingerprinting

    @Test("T2-F07-01: Transient AX blip (cannotComplete on 1st check, window present on 2nd confirmation) retains window")
    func transientAXBlipRetainsWindow() async {
        let axClient = E2EFakeAXClient(trusted: true)
        let snapshot = AXWindowSnapshot(
            windowID: WindowID(1001),
            pid: 201,
            title: "Main Workspace",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            frame: CGRect(x: 100, y: 100, width: 1000, height: 700)
        )
        axClient.setWindows([snapshot], for: 201)

        let appProvider = E2EFakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 201, bundleIdentifier: "com.example.editor", localizedName: "Editor", isRegularActivationPolicy: true, isActive: true)
        ])
        let closeVerifier = E2EFakeWindowCloseVerifier(presentWindows: [(WindowID(1001), 201)])
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [makePrimaryMonitor()])
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            closeVerifier: closeVerifier,
            closeConfirmationDelay: .seconds(30)
        )

        let initial = await coordinator.refreshAll()
        #expect(initial.map(\.windowID) == [WindowID(1001)])

        // Inject transient AX cannotComplete on 1st close confirmation check while WindowServer still reports window present.
        axClient.enqueueTransientEnumerateError(.cannotComplete(201), for: 201)
        await coordinator.handleAXEvent(AXObserverNotificationEvent(pid: 201, windowID: WindowID(1001), kind: .windowDestroyed))
        #expect(await coordinator.pendingCloseWindowIDs() == Set([WindowID(1001)]))

        await coordinator.processPendingCloseConfirmationsNow()
        #expect(await coordinator.pendingCloseWindowIDs().isEmpty)
        #expect(await coordinator.currentWindows().map(\.windowID) == [WindowID(1001)])

        // Subsequent 2nd AX check recovers cleanly and retains the window.
        await coordinator.refresh(pid: 201)
        #expect(await coordinator.currentWindows().map(\.windowID) == [WindowID(1001)])

        await coordinator.resetForPermissionLoss()
    }

    @Test("T2-F07-02: AXUnknown subrole and .zero frame are ingested gracefully without crashing")
    func unknownSubroleAndZeroFrameHandledGracefully() async {
        let axClient = E2EFakeAXClient(trusted: true)
        let unknownSubroleWindow = AXWindowSnapshot(
            windowID: WindowID(2001),
            pid: 202,
            title: "Floating Helper",
            role: "AXWindow",
            subrole: "AXUnknown",
            identifier: nil,
            frame: CGRect(x: 120, y: 120, width: 300, height: 200)
        )
        let zeroFrameWindow = AXWindowSnapshot(
            windowID: WindowID(2002),
            pid: 202,
            title: "Zero Bounds",
            role: "AXWindow",
            subrole: "AXStandardWindow",
            identifier: nil,
            frame: .zero
        )
        axClient.setWindows([unknownSubroleWindow, zeroFrameWindow], for: 202)

        let appProvider = E2EFakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 202, bundleIdentifier: "com.example.helper", localizedName: "Helper")
        ])
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [makePrimaryMonitor()])
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topologyProvider,
            appProvider: appProvider
        )

        let windows = await coordinator.refreshAll()
        #expect(windows.count == 2)
        #expect(windows.map(\.windowID) == [WindowID(2001), WindowID(2002)])
        #expect(windows[0].fingerprint.subrole == "AXUnknown")
        #expect(windows[1].frame == .zero)
        #expect(windows[1].fingerprint.approximateSize == .zero)
        #expect(windows[1].fingerprint.matchScore(against: windows[1].fingerprint) >= 0.85)
    }

    @Test("T2-F07-03: Duplicate AXObserver attach for same PID is idempotent (attachCount == 1)")
    func duplicateAXObserverAttachIsIdempotent() async throws {
        let axClient = E2EFakeAXClient(trusted: true)
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)

        // Sequential duplicate attach on PID 201.
        try await authority.attach(pid: 201)
        try await authority.attach(pid: 201)
        #expect(axClient.attachCount(for: 201) == 1)
        #expect(authority.attachedPIDs().contains(201))

        // Concurrent duplicate attach on PID 202.
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                group.addTask {
                    try await authority.attach(pid: 202)
                }
            }
            try await group.waitForAll()
        }
        #expect(axClient.attachCount(for: 202) == 1)
        #expect(authority.attachedPIDs() == Set([201, 202]))

        // Duplicate detach is also idempotent.
        await authority.detach(pid: 201)
        await authority.detach(pid: 201)
        #expect(axClient.detachCount(for: 201) == 1)
        #expect(authority.attachedPIDs() == Set([202]))
        #expect(axClient.mainThreadCallCount == 0)
    }

    @Test("T2-F07-04: Missing title / nil attributes and AX notImplemented error are handled gracefully")
    func missingTitleAndNotImplementedHandledGracefully() async {
        // Verify LiveAXClient error mapping for .notImplemented and .attributeUnsupported.
        #expect(
            LiveAXClient.mapAXError(.notImplemented, context: "AXTitle", pid: 204)
                == .symbolUnavailable("AXTitle")
        )
        #expect(
            LiveAXClient.mapAXError(.attributeUnsupported, context: "AXRole", pid: 204)
                == .attributeUnsupported("AXRole")
        )

        #expect(WindowFingerprint.normalizeTitle(nil) == nil)
        #expect(WindowFingerprint.normalizeTitle("   \n\t ") == nil)
        #expect(WindowFingerprint.baseTitle(nil) == nil)

        let axClient = E2EFakeAXClient(trusted: true)
        let untitledWindow = AXWindowSnapshot(
            windowID: WindowID(4001),
            pid: 203,
            title: nil,
            role: nil,
            subrole: nil,
            identifier: nil,
            frame: CGRect(x: 50, y: 50, width: 640, height: 480)
        )
        axClient.setWindows([untitledWindow], for: 203)
        axClient.setEnumerateError(.symbolUnavailable("kAXErrorNotImplemented"), for: 204)

        let appProvider = E2EFakeRunningApplicationProvider(apps: [
            RunningApplicationDescriptor(pid: 203, bundleIdentifier: "com.example.untitled", localizedName: "UntitledApp"),
            RunningApplicationDescriptor(pid: 204, bundleIdentifier: "com.example.notimpl", localizedName: "NotImplApp")
        ])
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [makePrimaryMonitor()])
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            topologyProvider: topologyProvider,
            appProvider: appProvider
        )

        let windows = await coordinator.refreshAll()
        #expect(windows.count == 1)
        #expect(windows[0].windowID == WindowID(4001))
        #expect(windows[0].title == "")
        #expect(windows[0].fingerprint.normalizedTitle == nil)
        #expect(windows[0].fingerprint.role == nil)
        #expect(windows[0].fingerprint.subrole == nil)
        #expect(windows[0].fingerprint.axIdentifier == nil)
    }

    @Test("T2-F07-05: High-volume burst (100 windows across 10 PIDs) tracked deterministically with zero dropped PIDs")
    @MainActor
    func highVolumeBurst100WindowsAcross10PIDs() async {
        let axClient = E2EFakeAXClient(trusted: true)
        var apps: [RunningApplicationDescriptor] = []
        var expectedPIDs = Set<pid_t>()

        for pidOffset in 0..<10 {
            let pid = pid_t(301 + pidOffset)
            expectedPIDs.insert(pid)
            apps.append(
                RunningApplicationDescriptor(
                    pid: pid,
                    bundleIdentifier: "com.example.burst\(pidOffset)",
                    localizedName: "BurstApp\(pidOffset)",
                    isRegularActivationPolicy: true,
                    isActive: pidOffset == 0
                )
            )
            var pidWindows: [AXWindowSnapshot] = []
            for winIndex in 0..<10 {
                let rawID = UInt32(3000 + pidOffset * 10 + winIndex)
                pidWindows.append(
                    AXWindowSnapshot(
                        windowID: WindowID(rawID),
                        pid: pid,
                        title: "App\(pidOffset)-Win\(winIndex)",
                        role: "AXWindow",
                        subrole: "AXStandardWindow",
                        frame: CGRect(x: CGFloat(winIndex * 40), y: CGFloat(pidOffset * 40), width: 600, height: 400),
                        isFocused: pidOffset == 0 && winIndex == 0
                    )
                )
            }
            axClient.setWindows(pidWindows, for: pid)
        }

        let appProvider = E2EFakeRunningApplicationProvider(apps: apps)
        let topologyProvider = E2EFakeDisplayTopologyProvider(monitors: [makePrimaryMonitor()])
        let registry = AppAXThreadRegistry(observeWorkspaceNotifications: false)
        defer { registry.shutdownAll() }

        let authority = AXObserverLifecycleAuthority(axClient: axClient, scheduler: registry)
        let coordinator = WindowInventoryCoordinator(
            axClient: axClient,
            scheduler: registry,
            readBudget: AXReadBudget(tickDuration: 1.0, maxReadsPerPIDPerTick: 32, maxGlobalReadsPerTick: 128),
            topologyProvider: topologyProvider,
            appProvider: appProvider
        )
        let tracker = WindowTracker(
            coordinator: coordinator,
            observerAuthority: authority,
            topologyProvider: topologyProvider,
            appProvider: appProvider,
            observeWorkspaceNotifications: false
        )

        await tracker.start()

        #expect(tracker.windows.count == 100)
        #expect(Set(tracker.windows.map(\.pid)) == expectedPIDs)
        #expect(Set(tracker.windows.map(\.windowID)).count == 100)
        #expect(authority.attachedPIDs() == expectedPIDs)
        #expect(tracker.focusedWindowID == WindowID(3000))

        // Verify deterministic ordering by (pid, windowID).
        let sortedIDs = tracker.windows.map { ($0.pid, $0.windowID.rawValue) }
        for idx in 1..<sortedIDs.count {
            let prev = sortedIDs[idx - 1]
            let curr = sortedIDs[idx]
            #expect(prev.0 < curr.0 || (prev.0 == curr.0 && prev.1 < curr.1))
        }

        // Burst 100 move events across all 10 PIDs and flush coalesced batch.
        for pidOffset in 0..<10 {
            let pid = pid_t(301 + pidOffset)
            for winIndex in 0..<10 {
                let rawID = UInt32(3000 + pidOffset * 10 + winIndex)
                axClient.simulateEvent(AXObserverNotificationEvent(pid: pid, windowID: WindowID(rawID), kind: .windowMoved))
            }
        }
        await coordinator.flushCoalescedEventsNow()
        let refreshed = await tracker.refreshAll()
        #expect(refreshed.count == 100)
        #expect(Set(refreshed.map(\.pid)) == expectedPIDs)
        #expect(axClient.mainThreadCallCount == 0)

        await tracker.stop()
    }

    // MARK: - Helpers

    private func makePrimaryMonitor() -> MonitorSnapshot {
        MonitorSnapshot(
            displayID: 1,
            fingerprint: DisplayFingerprint(displayUUID: "PRIMARY-DISPLAY-UUID", hardwareSerial: "PRIMARY-SN"),
            index: 1,
            localizedName: "Primary Display",
            nickname: nil,
            frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            visibleFrame: CGRect(x: 0, y: 25, width: 2560, height: 1415),
            safeAreaFrame: CGRect(x: 0, y: 25, width: 2560, height: 1415),
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
            appKitSafeAreaFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
            spacingRule: .zero,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: true,
            mirroredMasterDisplayID: nil
        )
    }
}
