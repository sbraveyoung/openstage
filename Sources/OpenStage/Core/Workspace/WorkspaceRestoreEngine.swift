import AppKit
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import Observation
import os

/// Narrow `@MainActor` workspace stage coordination contract satisfied directly by `StageManager`.
@MainActor
public protocol WorkspaceStageCoordinating: ContinuityStageCoordinating {
    var stageStore: any StageStoring { get }

    @discardableResult
    func createStage(
        name: String,
        mode: DefaultWindowMode,
        primaryDisplayKey: String?,
        isPinned: Bool,
        switchToNewStage: Bool
    ) async throws -> Stage

    func deleteStage(id: StageID, moveWindowsTo destinationStageID: StageID?) async throws

    @discardableResult
    func assignWindow(
        _ windowID: WindowID,
        toStageID targetStageID: StageID,
        atZIndex zIndex: Int?
    ) async throws -> Stage
}

extension StageManager: WorkspaceStageCoordinating {}

/// Application launch request issued by `WorkspaceRestoreEngine` for missing workspace apps.
public struct WorkspaceAppLaunchRequest: Sendable, Equatable {
    public let bundleIdentifier: String
    public let launchPath: String?
    public let activates: Bool

    public init(bundleIdentifier: String, launchPath: String? = nil, activates: Bool = false) {
        self.bundleIdentifier = bundleIdentifier
        self.launchPath = launchPath
        self.activates = activates
    }
}

/// Abstracts `NSWorkspace` app running checks and launches for deterministic testing.
public protocol WorkspaceAppLaunching: Sendable {
    func isApplicationRunning(bundleIdentifier: String) -> Bool
    func launchApplication(_ request: WorkspaceAppLaunchRequest) async throws
}

/// Errors thrown by `LiveWorkspaceAppLauncher` or `WorkspaceRestoreEngine`.
public enum WorkspaceRestoreError: Error, Sendable, Equatable, LocalizedError {
    case alreadyRestoring

    public var errorDescription: String? {
        switch self {
        case .alreadyRestoring:
            return "A workspace restore operation is already in progress."
        }
    }
}

/// Errors thrown by `LiveWorkspaceAppLauncher` or `WorkspaceRestoreEngine`.
public enum WorkspaceRestoreEngineError: Error, Sendable, Equatable, LocalizedError {
    case applicationNotFound(bundleID: String)
    case launchFailed(bundleID: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case let .applicationNotFound(bundleID):
            return "Could not locate application bundle '\(bundleID)' to launch."
        case let .launchFailed(bundleID, reason):
            return "Failed to launch '\(bundleID)': \(reason)"
        }
    }
}

/// Live `NSWorkspace.shared` application launcher.
public final class LiveWorkspaceAppLauncher: WorkspaceAppLaunching, @unchecked Sendable {
    public init() {}

    public func isApplicationRunning(bundleIdentifier: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).isEmpty
    }

    public func launchApplication(_ request: WorkspaceAppLaunchRequest) async throws {
        let appURL: URL
        if let launchPath = request.launchPath, !launchPath.isEmpty {
            appURL = URL(fileURLWithPath: launchPath)
        } else if let discovered = NSWorkspace.shared.urlForApplication(withBundleIdentifier: request.bundleIdentifier) {
            appURL = discovered
        } else {
            throw WorkspaceRestoreEngineError.applicationNotFound(bundleID: request.bundleIdentifier)
        }

        let config = NSWorkspace.OpenConfiguration()
        config.activates = request.activates
        do {
            _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
        } catch {
            throw WorkspaceRestoreEngineError.launchFailed(
                bundleID: request.bundleIdentifier,
                reason: error.localizedDescription
            )
        }
    }
}

/// Configuration for `WorkspaceRestoreEngine`.
public struct WorkspaceRestoreConfiguration: Sendable, Equatable {
    public var appReadinessTimeoutSeconds: TimeInterval
    public var readinessPollInterval: Duration
    public var restoreBrowserTabs: Bool
    public var launchMissingApps: Bool
    public var respectRedLine4Gates: Bool

    public init(
        appReadinessTimeoutSeconds: TimeInterval = 8.0,
        readinessPollInterval: Duration = .milliseconds(150),
        restoreBrowserTabs: Bool = true,
        launchMissingApps: Bool = true,
        respectRedLine4Gates: Bool = true
    ) {
        self.appReadinessTimeoutSeconds = max(0, appReadinessTimeoutSeconds)
        self.readinessPollInterval = readinessPollInterval
        self.restoreBrowserTabs = restoreBrowserTabs
        self.launchMissingApps = launchMissingApps
        self.respectRedLine4Gates = respectRedLine4Gates
    }
}

/// Detailed report produced by `WorkspaceRestoreEngine.restore(_:)`.
public struct WorkspaceRestoreResult: Sendable, Equatable {
    public let setupID: UUID
    public let setupName: String
    public let restoredStageIDs: [StageID]
    public let createdStageIDs: [StageID]
    public let heldStageIDs: [StageID]
    public let skippedStageIDs: [StageID]
    public let launchedBundleIDs: [String]
    public let failedLaunchBundleIDs: [String]
    public let timedOutLaunchBundleIDs: [String]
    public let matchedWindowCount: Int
    public let appliedFrameCount: Int
    public let unmatchedWindows: [SavedSetupWindowRecord]
    public let skippedExcludedWindowIDs: [WindowID]
    public let browserRestoreOutcomes: [BrowserRestoreOutcome]
    public let wasFrameApplyPaused: Bool
    public let undoTransactionID: UUID

    public init(
        setupID: UUID,
        setupName: String,
        restoredStageIDs: [StageID],
        createdStageIDs: [StageID],
        heldStageIDs: [StageID],
        skippedStageIDs: [StageID],
        launchedBundleIDs: [String],
        failedLaunchBundleIDs: [String],
        timedOutLaunchBundleIDs: [String],
        matchedWindowCount: Int,
        appliedFrameCount: Int,
        unmatchedWindows: [SavedSetupWindowRecord],
        skippedExcludedWindowIDs: [WindowID],
        browserRestoreOutcomes: [BrowserRestoreOutcome],
        wasFrameApplyPaused: Bool,
        undoTransactionID: UUID
    ) {
        self.setupID = setupID
        self.setupName = setupName
        self.restoredStageIDs = restoredStageIDs
        self.createdStageIDs = createdStageIDs
        self.heldStageIDs = heldStageIDs
        self.skippedStageIDs = skippedStageIDs
        self.launchedBundleIDs = launchedBundleIDs
        self.failedLaunchBundleIDs = failedLaunchBundleIDs
        self.timedOutLaunchBundleIDs = timedOutLaunchBundleIDs
        self.matchedWindowCount = matchedWindowCount
        self.appliedFrameCount = appliedFrameCount
        self.unmatchedWindows = unmatchedWindows
        self.skippedExcludedWindowIDs = skippedExcludedWindowIDs
        self.browserRestoreOutcomes = browserRestoreOutcomes
        self.wasFrameApplyPaused = wasFrameApplyPaused
        self.undoTransactionID = undoTransactionID
    }
}

public enum WorkspaceRestorePhase: String, Sendable, Equatable, Hashable {
    case preparing
    case launchingApps
    case restoringBrowserTabs
    case applyingWindowLayouts
    case completed
    case deferred
}

public struct WorkspaceRestoreProgress: Sendable, Equatable {
    public let setupID: UUID
    public let setupName: String
    public let phase: WorkspaceRestorePhase
    public let fractionCompleted: Double

    public init(
        setupID: UUID,
        setupName: String,
        phase: WorkspaceRestorePhase,
        fractionCompleted: Double
    ) {
        self.setupID = setupID
        self.setupName = setupName
        self.phase = phase
        self.fractionCompleted = min(max(0, fractionCompleted), 1.0)
    }
}

private struct RestoreExposureBox: @unchecked Sendable {
    let provider: any DesktopExposureProviding
}

private final class RestoreExposureResources: @unchecked Sendable {
    private struct State: Sendable {
        var exposureToken: UUID?
        var exposureProvider: RestoreExposureBox?
        var exposureResumeTask: Task<Void, Never>?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setExposureSubscription(token: UUID?, provider: (any DesktopExposureProviding)?) {
        let box = provider.map(RestoreExposureBox.init(provider:))
        let old = lock.withLock { state -> (UUID?, RestoreExposureBox?) in
            let prev = (state.exposureToken, state.exposureProvider)
            state.exposureToken = token
            state.exposureProvider = box
            return prev
        }
        if let token = old.0 {
            old.1?.provider.removeObserver(token)
        }
    }

    func setExposureResumeTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.exposureResumeTask
            state.exposureResumeTask = task
            return prev
        }
        old?.cancel()
    }

    func currentExposureResumeTask() -> Task<Void, Never>? {
        lock.withLock { $0.exposureResumeTask }
    }

    func cleanup() {
        let snapshot = lock.withLock { state -> State in
            let current = state
            state = State()
            return current
        }
        snapshot.exposureResumeTask?.cancel()
        if let token = snapshot.exposureToken {
            snapshot.exposureProvider?.provider.removeObserver(token)
        }
    }
}

/// Restores `SavedSetupRecord` layouts: resolves display topology & missing-display policies,
/// launches missing applications with bounded readiness polling, restores browser tabs via
/// `BrowserTabScripting`, performs 1-to-1 `WindowFingerprint` matching, applies safe-area frames
/// via `WindowFrameApplying` (Red Lines 1, 2, 4), and creates a `SavedSetupUndoTransaction`.
@MainActor
@Observable
public final class WorkspaceRestoreEngine {
    public private(set) var isRestoring: Bool = false
    public private(set) var lastRestoreResult: WorkspaceRestoreResult?
    public private(set) var restoreProgress: WorkspaceRestoreProgress?
    public private(set) var lastUndoTransaction: SavedSetupUndoTransaction?
    public private(set) var hasPendingDeferredFrameRestore: Bool = false
    @ObservationIgnored
    public var onProgress: ((WorkspaceRestoreProgress) -> Void)?

    @ObservationIgnored
    public let stageCoordinator: any WorkspaceStageCoordinating
    @ObservationIgnored
    public let topologyProvider: any DisplayTopologyProviding
    @ObservationIgnored
    public let windowTracker: any WindowTrackingProviding
    @ObservationIgnored
    public let windowAccessibility: any WindowFrameApplying
    @ObservationIgnored
    public let desktopExposure: any DesktopExposureProviding
    @ObservationIgnored
    public let nativeSpaceCoordinator: any NativeSpaceCoordinating
    @ObservationIgnored
    public let eligibility: any WindowLayoutEligibility
    @ObservationIgnored
    public let sleepWakeGate: (any SleepWakeGating)?
    @ObservationIgnored
    public let appLauncher: any WorkspaceAppLaunching
    @ObservationIgnored
    public let displayHolder: (any WorkspaceDisplayHolding)?
    @ObservationIgnored
    public let browserScripting: BrowserTabScripting?
    @ObservationIgnored
    public let topologyResolver: ContinuityTopologyResolver
    @ObservationIgnored
    public var configuration: WorkspaceRestoreConfiguration
    @ObservationIgnored
    private let now: @Sendable () -> Date
    @ObservationIgnored
    private let sleep: @Sendable (Duration) async throws -> Void
    @ObservationIgnored
    private let exposureResources = RestoreExposureResources()
    @ObservationIgnored
    private var deferredWindowAssignments: [(windowID: WindowID, stageID: StageID)] = []
    @ObservationIgnored
    private var deferredFrameMutations: [WindowFrameMutation] = []
    @ObservationIgnored
    private var deferredTargetDisplayByWindow: [WindowID: String] = [:]
    @ObservationIgnored
    private var deferredFirstStageID: StageID?

    public init(
        stageCoordinator: any WorkspaceStageCoordinating,
        topologyProvider: any DisplayTopologyProviding,
        windowTracker: any WindowTrackingProviding,
        windowAccessibility: any WindowFrameApplying,
        desktopExposure: any DesktopExposureProviding,
        nativeSpaceCoordinator: any NativeSpaceCoordinating,
        eligibility: any WindowLayoutEligibility,
        sleepWakeGate: (any SleepWakeGating)? = nil,
        appLauncher: any WorkspaceAppLaunching = LiveWorkspaceAppLauncher(),
        displayHolder: (any WorkspaceDisplayHolding)? = nil,
        browserScripting: BrowserTabScripting? = BrowserTabScripting(),
        topologyResolver: ContinuityTopologyResolver = ContinuityTopologyResolver(),
        configuration: WorkspaceRestoreConfiguration = WorkspaceRestoreConfiguration(),
        now: @escaping @Sendable () -> Date = { Date() },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.stageCoordinator = stageCoordinator
        self.topologyProvider = topologyProvider
        self.windowTracker = windowTracker
        self.windowAccessibility = windowAccessibility
        self.desktopExposure = desktopExposure
        self.nativeSpaceCoordinator = nativeSpaceCoordinator
        self.eligibility = eligibility
        self.sleepWakeGate = sleepWakeGate
        self.appLauncher = appLauncher
        self.displayHolder = displayHolder
        self.browserScripting = browserScripting
        self.topologyResolver = topologyResolver
        self.configuration = configuration
        self.now = now
        self.sleep = sleep

        let exposureToken = Self.subscribeExposure(
            provider: desktopExposure,
            resources: exposureResources,
            engine: self
        )
        exposureResources.setExposureSubscription(token: exposureToken, provider: desktopExposure)
    }

    deinit {
        exposureResources.cleanup()
    }

    public func waitForPendingExposureResume() async {
        await exposureResources.currentExposureResumeTask()?.value
    }

    @discardableResult
    public func restore(
        _ setup: SavedSetupRecord,
        missingDisplayPolicyOverride: MissingDisplayPolicy? = nil
    ) async throws -> WorkspaceRestoreResult {
        guard !isRestoring else {
            throw WorkspaceRestoreError.alreadyRestoring
        }
        isRestoring = true
        defer { isRestoring = false }

        let signpost = Signpost.begin(.continuity, name: "RestoreSavedSetup")
        defer { Signpost.end(signpost) }

        emitProgress(setupID: setup.id, setupName: setup.name, phase: .preparing, fraction: 0.1)

        deferredWindowAssignments = []
        deferredFrameMutations = []
        deferredTargetDisplayByWindow = [:]
        deferredFirstStageID = nil
        hasPendingDeferredFrameRestore = false

        // 1. Capture pre-restore snapshot for Undo.
        let connectedMonitors = topologyProvider.connectedMonitors()
        let displayBounds = connectedMonitors.map(\.frame)
        let preStoreSnapshot = stageCoordinator.stageStore.currentSnapshot()
        var persistedFrameByID: [WindowID: PersistedRect] = [:]
        for stage in preStoreSnapshot.stages where stage.id != preStoreSnapshot.activeStageID {
            for rec in stage.windows {
                if let frame = rec.lastKnownFrame {
                    persistedFrameByID[rec.windowID] = frame
                }
            }
        }
        if let activeID = preStoreSnapshot.activeStageID,
           let activeRecord = preStoreSnapshot.stages.first(where: { $0.id == activeID }) {
            for rec in activeRecord.windows {
                if let frame = rec.lastKnownFrame {
                    persistedFrameByID[rec.windowID] = frame
                }
            }
        }
        let liveBefore = windowTracker.windows
        var preFrames: [WindowID: CGRect] = [:]
        var preDisplays: [WindowID: String] = [:]
        var prePIDs: [WindowID: pid_t] = [:]
        for win in liveBefore {
            let isStashedOrParked = stageCoordinator.isWindowStashedOrHidden(win.windowID)
                || (!displayBounds.isEmpty && LiveWindowFrameParker.isFrameCornerParked(win.frame, in: displayBounds))
            if isStashedOrParked, let persisted = persistedFrameByID[win.windowID] {
                preFrames[win.windowID] = persisted.cgRect
            } else {
                preFrames[win.windowID] = win.frame
            }
            if let key = win.displayStableKey {
                preDisplays[win.windowID] = key
            }
            prePIDs[win.windowID] = win.pid
        }
        let preShowInAllIDs = liveBefore.map(\.windowID).filter {
            stageCoordinator.isWindowShownInAllStages($0)
        }
        let undoSnapshot = SavedSetupUndoSnapshot(
            setupID: setup.id,
            setupName: setup.name,
            capturedAt: now(),
            preRestoreStoreSnapshot: preStoreSnapshot,
            preRestoreShowInAllStagesWindowIDs: preShowInAllIDs,
            preRestoreWindowFrames: preFrames,
            preRestoreWindowDisplays: preDisplays,
            preRestoreWindowPIDs: prePIDs,
            createdStageIDs: []
        )
        let undoTransaction = SavedSetupUndoTransaction(snapshot: undoSnapshot)

        // 2. Resolve display topology & MissingDisplayPolicy for each SavedSetupStageRecord.
        let effectivePolicy = missingDisplayPolicyOverride ?? setup.missingDisplayPolicy

        struct ResolvedStagePlan {
            let stageRecord: SavedSetupStageRecord
            let targetMonitor: MonitorSnapshot
            let sourceTopology: DisplayTopologyRecord?
            let confidence: DisplayMatchConfidence
        }

        var resolvedPlans: [ResolvedStagePlan] = []
        var heldStageIDs: [StageID] = []
        var skippedStageIDs: [StageID] = []

        for stageRecord in setup.stages {
            let resolution = topologyResolver.resolveDisplay(
                forKey: stageRecord.displayKey,
                knownTopologies: setup.displayTopology,
                in: connectedMonitors,
                allowFallbackToPrimary: false
            )

            if let matched = resolution.matchedMonitor {
                resolvedPlans.append(
                    ResolvedStagePlan(
                        stageRecord: stageRecord,
                        targetMonitor: matched,
                        sourceTopology: resolution.sourceTopology,
                        confidence: resolution.confidence
                    )
                )
                continue
            }

            // Original display is missing; apply effective MissingDisplayPolicy.
            switch effectivePolicy {
            case .moveToPrimary:
                let primaryResolution = topologyResolver.resolveDisplay(
                    forKey: stageRecord.displayKey,
                    knownTopologies: setup.displayTopology,
                    in: connectedMonitors,
                    allowFallbackToPrimary: true
                )
                if let primaryMonitor = primaryResolution.matchedMonitor {
                    resolvedPlans.append(
                        ResolvedStagePlan(
                            stageRecord: stageRecord,
                            targetMonitor: primaryMonitor,
                            sourceTopology: primaryResolution.sourceTopology,
                            confidence: .fallbackPrimary
                        )
                    )
                } else {
                    skippedStageIDs.append(stageRecord.stageID)
                }

            case .holdInDisplayHoldingStage:
                let sourceTopology = resolution.sourceTopology
                    ?? ContinuityTopologyResolver.findTopologyRecord(
                        forKey: stageRecord.displayKey,
                        in: setup.displayTopology
                    )
                let missingKey = stageRecord.displayKey
                    ?? sourceTopology?.fingerprint.stableKey
                    ?? "MISSING-DISPLAY-\(stageRecord.stageID.rawValue.uuidString)"
                await displayHolder?.holdSavedStage(
                    stageRecord,
                    missingDisplayKey: missingKey,
                    displayFingerprint: sourceTopology?.fingerprint,
                    sourceTopology: sourceTopology
                )
                heldStageIDs.append(stageRecord.stageID)

            case .skip:
                skippedStageIDs.append(stageRecord.stageID)
            }
        }

        // 3. App launch queue & bounded readiness wait.
        var orderedLaunchRequests: [WorkspaceAppLaunchRequest] = []
        var queuedBundles = Set<String>()
        for plan in resolvedPlans {
            for win in plan.stageRecord.windows {
                let bundle = win.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !bundle.isEmpty else { continue }
                let key = bundle.lowercased()
                if queuedBundles.insert(key).inserted {
                    orderedLaunchRequests.append(
                        WorkspaceAppLaunchRequest(
                            bundleIdentifier: bundle,
                            launchPath: win.launchPath,
                            activates: false
                        )
                    )
                }
            }
        }

        var launchedBundleIDs: [String] = []
        var failedLaunchBundleIDs: [String] = []
        if configuration.launchMissingApps {
            emitProgress(setupID: setup.id, setupName: setup.name, phase: .launchingApps, fraction: 0.3)
            for request in orderedLaunchRequests {
                if appLauncher.isApplicationRunning(bundleIdentifier: request.bundleIdentifier) {
                    continue
                }
                do {
                    try await appLauncher.launchApplication(request)
                    launchedBundleIDs.append(request.bundleIdentifier)
                } catch {
                    failedLaunchBundleIDs.append(request.bundleIdentifier)
                }
            }
        }

        var timedOutLaunchBundleIDs: [String] = []
        if !launchedBundleIDs.isEmpty {
            let deadline = now().addingTimeInterval(configuration.appReadinessTimeoutSeconds)
            while true {
                let currentLiveBundles = Set(
                    windowTracker.windows
                        .compactMap(\.bundleIdentifier)
                        .map { $0.lowercased() }
                )
                let stillWaiting = launchedBundleIDs.filter { !currentLiveBundles.contains($0.lowercased()) }
                if stillWaiting.isEmpty || now() >= deadline {
                    timedOutLaunchBundleIDs = stillWaiting
                    break
                }
                try? await sleep(configuration.readinessPollInterval)
                if Task.isCancelled {
                    break
                }
            }
            try Task.checkCancellation()
        }

        // 4. Browser tab restoration across resolved stages.
        var browserOutcomes: [BrowserRestoreOutcome] = []
        if configuration.restoreBrowserTabs, let browserScripting {
            let tabGroups = resolvedPlans.flatMap { $0.stageRecord.windows.flatMap(\.browserTabs) }
            if !tabGroups.isEmpty {
                emitProgress(setupID: setup.id, setupName: setup.name, phase: .restoringBrowserTabs, fraction: 0.55)
                browserOutcomes = await browserScripting.restoreTabs(tabGroups, activate: false)
                try Task.checkCancellation()
                let openedBundles = Set(
                    browserOutcomes.compactMap { outcome -> String? in
                        guard case let .restored(bundleID, _, tabCount) = outcome, tabCount > 0 else {
                            return nil
                        }
                        return bundleID.lowercased()
                    }
                )
                if !openedBundles.isEmpty && configuration.appReadinessTimeoutSeconds > 0 {
                    let pollDelay = min(configuration.readinessPollInterval, .milliseconds(80))
                    for _ in 0..<3 {
                        let liveBundles = Set(
                            windowTracker.windows
                                .compactMap(\.bundleIdentifier)
                                .map { $0.lowercased() }
                        )
                        if openedBundles.isSubset(of: liveBundles) {
                            break
                        }
                        try? await sleep(pollDelay)
                        try Task.checkCancellation()
                    }
                }
            }
        }

        // 5. 1-to-1 WindowFingerprint matching & stage plan preparation.
        emitProgress(setupID: setup.id, setupName: setup.name, phase: .applyingWindowLayouts, fraction: 0.8)
        let currentLiveWindows = windowTracker.windows
        var claimedWindowIDs = Set<WindowID>()
        var unmatchedWindows: [SavedSetupWindowRecord] = []
        var skippedExcludedWindowIDs: [WindowID] = []
        var restoredStageIDs: [StageID] = []
        var createdStageIDs: [StageID] = []
        var windowAssignments: [(windowID: WindowID, stageID: StageID)] = []
        var frameMutations: [WindowFrameMutation] = []
        var targetDisplayByWindow: [WindowID: String] = [:]
        var matchedWindowCount = 0

        for plan in resolvedPlans {
            let targetStage = try await findOrCreateStage(
                for: plan.stageRecord,
                displayKey: plan.targetMonitor.stableKey,
                createdStageIDs: &createdStageIDs,
                undoTransaction: undoTransaction
            )
            restoredStageIDs.append(targetStage.id)

            for savedWin in plan.stageRecord.windows {
                guard let liveWin = topologyResolver.matchSavedWindow(
                    bundleIdentifier: savedWin.bundleIdentifier,
                    appName: savedWin.appName,
                    titlePattern: savedWin.titlePattern,
                    expectedFrame: savedWin.frame.cgRect,
                    among: currentLiveWindows,
                    alreadyMatched: claimedWindowIDs
                ) else {
                    unmatchedWindows.append(savedWin)
                    continue
                }

                claimedWindowIDs.insert(liveWin.windowID)
                matchedWindowCount += 1

                windowAssignments.append((windowID: liveWin.windowID, stageID: targetStage.id))

                guard isWindowEligibleForRelayout(
                    liveWin,
                    stageMode: plan.stageRecord.mode,
                    displayKey: plan.targetMonitor.stableKey
                ) else {
                    skippedExcludedWindowIDs.append(liveWin.windowID)
                    continue
                }

                let resolvedGeometry = topologyResolver.resolveWindowFrame(
                    originalFrame: savedWin.frame.cgRect,
                    sourceSafeArea: plan.sourceTopology?.safeArea.cgRect,
                    targetMonitor: plan.targetMonitor,
                    confidence: plan.confidence
                )
                frameMutations.append(
                    WindowFrameMutation(
                        windowID: liveWin.windowID,
                        pid: liveWin.pid,
                        frame: resolvedGeometry.frame,
                        animated: false
                    )
                )
                targetDisplayByWindow[liveWin.windowID] = plan.targetMonitor.stableKey
            }
        }

        // 6. Red Line 4 gate check BEFORE stage window assignment (SkyLight stash/AX), batch frame application, and stage switch.
        let isRedLine4Gated = configuration.respectRedLine4Gates && isRelayoutGated()
        var appliedFrameCount = 0

        if isRedLine4Gated {
            deferredWindowAssignments = windowAssignments
            deferredFrameMutations = frameMutations
            deferredTargetDisplayByWindow = targetDisplayByWindow
            deferredFirstStageID = restoredStageIDs.first
            hasPendingDeferredFrameRestore = !windowAssignments.isEmpty || !frameMutations.isEmpty || restoredStageIDs.first != nil
        } else {
            appliedFrameCount = try await applyAssignmentsFramesAndSwitch(
                assignments: windowAssignments,
                mutations: frameMutations,
                targetDisplayByWindow: targetDisplayByWindow,
                firstStageID: restoredStageIDs.first
            )
        }

        lastUndoTransaction = undoTransaction

        let result = WorkspaceRestoreResult(
            setupID: setup.id,
            setupName: setup.name,
            restoredStageIDs: restoredStageIDs,
            createdStageIDs: createdStageIDs,
            heldStageIDs: heldStageIDs,
            skippedStageIDs: skippedStageIDs,
            launchedBundleIDs: launchedBundleIDs,
            failedLaunchBundleIDs: failedLaunchBundleIDs,
            timedOutLaunchBundleIDs: timedOutLaunchBundleIDs,
            matchedWindowCount: matchedWindowCount,
            appliedFrameCount: appliedFrameCount,
            unmatchedWindows: unmatchedWindows,
            skippedExcludedWindowIDs: skippedExcludedWindowIDs,
            browserRestoreOutcomes: browserOutcomes,
            wasFrameApplyPaused: isRedLine4Gated,
            undoTransactionID: undoTransaction.id
        )
        lastRestoreResult = result
        emitProgress(
            setupID: setup.id,
            setupName: setup.name,
            phase: isRedLine4Gated ? .deferred : .completed,
            fraction: 1.0
        )
        return result
    }

    /// Retries browser tab restoration only for `bundleIDs` (or all saved tab groups when `bundleIDs` is empty) (#24).
    @discardableResult
    public func retryBrowserTabs(
        for setup: SavedSetupRecord,
        bundleIDs: [String]
    ) async -> [BrowserRestoreOutcome] {
        guard let browserScripting else { return [] }
        let filterSet = Set(bundleIDs.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty })
        let targetTabGroups = setup.stages
            .flatMap(\.windows)
            .flatMap(\.browserTabs)
            .filter { filterSet.isEmpty || filterSet.contains($0.browserBundleID.lowercased()) }

        guard !targetTabGroups.isEmpty else { return [] }
        let retriedOutcomes = await browserScripting.restoreTabs(targetTabGroups, activate: false)

        if let previous = lastRestoreResult, previous.setupID == setup.id {
            let retriedBundleSet: Set<String> = Set(retriedOutcomes.map {
                switch $0 {
                case let .restored(bid, _, _),
                     let .skippedEmpty(bid),
                     let .permissionDenied(bid),
                     let .failed(bid, _):
                    return bid.lowercased()
                }
            })
            var merged = previous.browserRestoreOutcomes.filter { outcome in
                let bid: String
                switch outcome {
                case let .restored(id, _, _),
                     let .skippedEmpty(id),
                     let .permissionDenied(id),
                     let .failed(id, _):
                    bid = id.lowercased()
                }
                return !retriedBundleSet.contains(bid)
            }
            merged.append(contentsOf: retriedOutcomes)
            lastRestoreResult = WorkspaceRestoreResult(
                setupID: previous.setupID,
                setupName: previous.setupName,
                restoredStageIDs: previous.restoredStageIDs,
                createdStageIDs: previous.createdStageIDs,
                heldStageIDs: previous.heldStageIDs,
                skippedStageIDs: previous.skippedStageIDs,
                launchedBundleIDs: previous.launchedBundleIDs,
                failedLaunchBundleIDs: previous.failedLaunchBundleIDs,
                timedOutLaunchBundleIDs: previous.timedOutLaunchBundleIDs,
                matchedWindowCount: previous.matchedWindowCount,
                appliedFrameCount: previous.appliedFrameCount,
                unmatchedWindows: previous.unmatchedWindows,
                skippedExcludedWindowIDs: previous.skippedExcludedWindowIDs,
                browserRestoreOutcomes: merged,
                wasFrameApplyPaused: previous.wasFrameApplyPaused,
                undoTransactionID: previous.undoTransactionID
            )
        }
        return retriedOutcomes
    }

    public static func deniedAutomationBundleIDs(from outcomes: [BrowserRestoreOutcome]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for outcome in outcomes {
            if case let .permissionDenied(bundleID) = outcome {
                let normalized = bundleID.lowercased()
                if seen.insert(normalized).inserted {
                    result.append(bundleID)
                }
            }
        }
        return result
    }

    public static func deniedAutomationBundleIDs(from outcomes: [BrowserCaptureOutcome]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for outcome in outcomes {
            if case let .permissionDenied(bundleID) = outcome {
                let normalized = bundleID.lowercased()
                if seen.insert(normalized).inserted {
                    result.append(bundleID)
                }
            }
        }
        return result
    }

    private func emitProgress(
        setupID: UUID,
        setupName: String,
        phase: WorkspaceRestorePhase,
        fraction: Double
    ) {
        let progress = WorkspaceRestoreProgress(
            setupID: setupID,
            setupName: setupName,
            phase: phase,
            fractionCompleted: fraction
        )
        restoreProgress = progress
        onProgress?(progress)
    }

    /// Resumes any window assignments, frame writes & stage switch that were deferred by Red Line 4 during `restore(_:)`.
    @discardableResult
    public func resumeDeferredRestoreIfReady() async throws -> Int {
        guard hasPendingDeferredFrameRestore else { return 0 }
        if configuration.respectRedLine4Gates && isRelayoutGated() {
            return 0
        }

        let assignments = deferredWindowAssignments
        let mutations = deferredFrameMutations
        let displayMap = deferredTargetDisplayByWindow
        let firstStage = deferredFirstStageID

        deferredWindowAssignments = []
        deferredFrameMutations = []
        deferredTargetDisplayByWindow = [:]
        deferredFirstStageID = nil
        hasPendingDeferredFrameRestore = false

        return try await applyAssignmentsFramesAndSwitch(
            assignments: assignments,
            mutations: mutations,
            targetDisplayByWindow: displayMap,
            firstStageID: firstStage
        )
    }

    @discardableResult
    public func undoLastRestore() async throws -> SavedSetupUndoResult? {
        guard let transaction = lastUndoTransaction else { return nil }
        return try await transaction.rollback(
            stageCoordinator: stageCoordinator,
            windowAccessibility: windowAccessibility,
            desktopExposure: desktopExposure,
            nativeSpaceCoordinator: nativeSpaceCoordinator,
            sleepWakeGate: sleepWakeGate
        )
    }

    // MARK: - Private Helpers

    private func findOrCreateStage(
        for record: SavedSetupStageRecord,
        displayKey: String,
        createdStageIDs: inout [StageID],
        undoTransaction: SavedSetupUndoTransaction
    ) async throws -> Stage {
        if let byID = stageCoordinator.stage(for: record.stageID) {
            return byID
        }
        let trimmed = record.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           let byName = stageCoordinator.stages.first(where: {
               $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                   .caseInsensitiveCompare(trimmed) == .orderedSame
           }) {
            return byName
        }

        let safeName = trimmed.isEmpty ? "Restored Stage" : trimmed
        let created = try await stageCoordinator.createStage(
            name: safeName,
            mode: record.mode,
            primaryDisplayKey: displayKey,
            isPinned: false,
            switchToNewStage: false
        )
        createdStageIDs.append(created.id)
        undoTransaction.appendCreatedStageID(created.id)
        return created
    }

    private func applyAssignmentsFramesAndSwitch(
        assignments: [(windowID: WindowID, stageID: StageID)],
        mutations: [WindowFrameMutation],
        targetDisplayByWindow: [WindowID: String],
        firstStageID: StageID?
    ) async throws -> Int {
        var stageIDsByWindow: [WindowID: [StageID]] = [:]
        var orderedWindowIDs: [WindowID] = []
        for assignment in assignments {
            if stageIDsByWindow[assignment.windowID] == nil {
                orderedWindowIDs.append(assignment.windowID)
            }
            if !(stageIDsByWindow[assignment.windowID]?.contains(assignment.stageID) ?? false) {
                stageIDsByWindow[assignment.windowID, default: []].append(assignment.stageID)
            }
        }
        for windowID in orderedWindowIDs {
            let targetStageIDs = stageIDsByWindow[windowID] ?? []
            if targetStageIDs.count > 1 {
                let keepShowInAll = stageCoordinator.isWindowShownInAllStages(windowID)
                _ = try? await stageCoordinator.setWindowStages(
                    windowID,
                    stageIDs: targetStageIDs,
                    showInAllStages: keepShowInAll
                )
            } else if let targetStageID = targetStageIDs.first {
                _ = try? await stageCoordinator.assignWindow(
                    windowID,
                    toStageID: targetStageID,
                    atZIndex: nil
                )
            }
        }

        if let firstStageID,
           stageCoordinator.stage(for: firstStageID) != nil,
           stageCoordinator.activeStageID != firstStageID {
            _ = try? await stageCoordinator.switchToStage(firstStageID, reason: .continuity)
        }

        var activeMutations: [WindowFrameMutation] = []
        var inactiveMutations: [WindowFrameMutation] = []
        let prioritizedMutations = mutations.sorted { lhs, rhs in
            let lhsActive = stageCoordinator.stages.contains {
                stageCoordinator.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(lhs.windowID)
            }
            let rhsActive = stageCoordinator.stages.contains {
                stageCoordinator.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(rhs.windowID)
            }
            return lhsActive && !rhsActive
        }
        var claimedLiveWindowIDs: Set<WindowID> = []
        for mutation in prioritizedMutations {
            let isVisibleInActiveStage = stageCoordinator.stages.contains {
                stageCoordinator.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(mutation.windowID)
            }
            let isStashedOrHidden = stageCoordinator.isWindowStashedOrHidden(mutation.windowID)
            if !claimedLiveWindowIDs.contains(mutation.windowID) && (isVisibleInActiveStage || !isStashedOrHidden) {
                claimedLiveWindowIDs.insert(mutation.windowID)
                activeMutations.append(mutation)
            } else {
                inactiveMutations.append(mutation)
            }
        }

        var appliedCount = 0
        if !activeMutations.isEmpty {
            let results = try await windowAccessibility.applyBatchFrames(activeMutations)
            for result in results where result.succeeded {
                appliedCount += 1
                let persistedFrame = PersistedRect(result.requestedFrame)
                let displayKey = targetDisplayByWindow[result.windowID]
                let targetStageIDs: [StageID] = {
                    let activeMatches = stageCoordinator.stages.filter {
                        stageCoordinator.isStageVisibleOnAnyDisplay($0.id) && $0.windows.contains(result.windowID)
                    }.map(\.id)
                    if !activeMatches.isEmpty {
                        return activeMatches
                    }
                    return stageIDsByWindow[result.windowID] ?? []
                }()
                for sid in targetStageIDs {
                    stageCoordinator.updateWindowFrameRecord(
                        result.windowID,
                        inStageID: sid,
                        frame: persistedFrame,
                        displayKey: displayKey
                    )
                    try? stageCoordinator.stageStore.updateWindowFrame(
                        windowID: result.windowID,
                        inStageID: sid,
                        frame: persistedFrame,
                        displayKey: displayKey
                    )
                }
            }
        }
        for mutation in inactiveMutations {
            let persistedFrame = PersistedRect(mutation.frame)
            let displayKey = targetDisplayByWindow[mutation.windowID]
            let candidateStageIDs = stageIDsByWindow[mutation.windowID]
                ?? stageCoordinator.stagesContaining(windowID: mutation.windowID).map(\.id)
            let targetStageIDs = candidateStageIDs.filter {
                !stageCoordinator.isStageVisibleOnAnyDisplay($0) || !claimedLiveWindowIDs.contains(mutation.windowID)
            }
            for sid in targetStageIDs {
                stageCoordinator.updateWindowFrameRecord(
                    mutation.windowID,
                    inStageID: sid,
                    frame: persistedFrame,
                    displayKey: displayKey
                )
                try? stageCoordinator.stageStore.updateWindowFrame(
                    windowID: mutation.windowID,
                    inStageID: sid,
                    frame: persistedFrame,
                    displayKey: displayKey
                )
            }
        }
        return appliedCount
    }

    private nonisolated static func subscribeExposure(
        provider: any DesktopExposureProviding,
        resources: RestoreExposureResources,
        engine: WorkspaceRestoreEngine
    ) -> UUID {
        provider.addObserver { [weak engine, resources] isActive in
            guard !isActive else { return }
            let task = Task { @MainActor [weak engine] in
                guard !Task.isCancelled else { return }
                _ = try? await engine?.resumeDeferredRestoreIfReady()
            }
            resources.setExposureResumeTask(task)
        }
    }

    private func isRelayoutGated() -> Bool {
        desktopExposure.isExposureActive
            || nativeSpaceCoordinator.shouldPauseRelayout(forDisplayIdentifier: nil)
            || (sleepWakeGate?.isRelayoutGated == true)
    }

    private func isWindowEligibleForRelayout(
        _ tracked: TrackedWindow,
        stageMode: DefaultWindowMode,
        displayKey: String?
    ) -> Bool {
        if tracked.isFullscreen || tracked.isMinimized || tracked.isHiddenByApp {
            return false
        }
        if nativeSpaceCoordinator.isWindowInNativeFullScreen(windowID: tracked.windowID) {
            return false
        }
        let decision = eligibility.evaluate(
            WindowLayoutCandidate(trackedWindow: tracked),
            stageMode: stageMode,
            displayStableKey: displayKey
        )
        return decision.disposition != .exclude
    }
}
