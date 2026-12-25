import Foundation
import Observation
import OpenStagePersistence
import OpenStageSystem
import os

/// `@MainActor @Observable` coordinator for Feature 006 single-window live phone remote control.
/// Strictly default-off, generation-guarded against concurrent start/stop races, enforces privacy/locked-Stage
/// window filtering, missing TCC permission degradation, idle teardown, hard Sleep Strict Curfew interlock,
/// Wave B bounded input injection, and `.auto` adaptive quality backoff.
@MainActor
@Observable
public final class SingleWindowRemoteManager {
    public static let adaptiveBackoffMinDrops: Int = 3
    public static let adaptiveBackoffCooldownSeconds: TimeInterval = 3.0
    public static let adaptiveRecoveryCleanSeconds: TimeInterval = 10.0

    @ObservationIgnored public let store: any RemoteWindowControlStoring
    @ObservationIgnored public let authManager: RemotePairingAuthManager
    @ObservationIgnored public let captureProvider: any SingleWindowCaptureProviding
    @ObservationIgnored public let webServer: any RemoteWindowWebServing
    @ObservationIgnored public let inputInjector: any RemoteInputInjecting

    @ObservationIgnored private let eligibleWindowsProvider: @MainActor () -> [EligibleWindowDescriptor]
    @ObservationIgnored private let windowStageIDsProvider: @MainActor (UInt32) -> Set<UUID>
    @ObservationIgnored private let windowBundleIDProvider: @MainActor (UInt32) -> String?
    @ObservationIgnored private let windowContextProvider: @MainActor (UInt32) -> RemoteTargetWindowContext?
    @ObservationIgnored private let screenRecordingPermissionProvider: @MainActor () -> Bool
    @ObservationIgnored private let accessibilityPermissionProvider: @MainActor () -> Bool
    @ObservationIgnored private let idleTimeoutOverrideSeconds: TimeInterval?
    @ObservationIgnored private let now: @MainActor () -> Date

    public private(set) var configuration: RemoteWindowControlConfigRecord
    public private(set) var status: RemoteSessionStatus = .disabled
    public private(set) var activePairingPIN: String?
    public private(set) var lastLoadWarning: String?
    public private(set) var curfewState: RemoteCurfewLockState = .unlocked
    public private(set) var rhythmSnapshot: PhoneStatusSnapshot = .idle
    public private(set) var currentQualityTier: RemoteAdaptiveQualityTier = .high
    public private(set) var revision: UInt64 = 0

    @ObservationIgnored public var onStatusChanged: (@MainActor (RemoteSessionStatus) -> Void)?
    @ObservationIgnored public var onApplyWindowFrame: (@MainActor (_ windowID: UInt32, _ frame: CGRect) async -> Bool)?

    @ObservationIgnored private var prePhoneFitContextByWindowID: [UInt32: RemoteTargetWindowContext] = [:]

    public var prePhoneFitFrames: [UInt32: CGRect] {
        prePhoneFitContextByWindowID.mapValues(\.frame)
    }

    public func updateRhythmSnapshot(_ snapshot: PhoneStatusSnapshot) {
        rhythmSnapshot = snapshot
        callbackBridge.setRhythmSnapshot(snapshot)
        bumpRevision()
    }

    /// One-way Phone -> Mac clipboard image push: validates image headers, checks live interactive guards,
    /// snapshots the Mac clipboard, pastes `Cmd+V` into the active window, and restores the prior clipboard.
    public func pushClipboardImage(_ rawOrPNGData: Data) async -> RemoteClipboardImagePushOutcome {
        guard configuration.enabled else { return .forbidden(reason: "disabled") }
        if curfewState.isLocked { return .curfewLocked(curfewState) }
        guard !isSystemPaused else { return .forbidden(reason: "system_paused") }
        guard currentIsInteractive() else { return .forbidden(reason: "not_interactive") }
        guard authorizedTargetContext() != nil else { return .forbidden(reason: "no_active_window") }
        guard rawOrPNGData.count <= RemoteClipboardImageValidator.maxInputBytes else { return .payloadTooLarge }
        guard let normalizedPNG = RemoteClipboardImageValidator.normalizeToPNGData(rawOrPNGData) else {
            return .invalidImage
        }
        return await enqueueClipboardImagePaste(validatedPNG: normalizedPNG, waitForCompletion: true)
    }

    internal func enqueueClipboardImageFromHTTP(_ validatedPNG: Data) -> RemoteClipboardImagePushOutcome {
        guard configuration.enabled else { return .forbidden(reason: "disabled") }
        if curfewState.isLocked { return .curfewLocked(curfewState) }
        guard !isSystemPaused else { return .forbidden(reason: "system_paused") }
        guard currentIsInteractive() else { return .forbidden(reason: "not_interactive") }
        guard authorizedTargetContext() != nil else { return .forbidden(reason: "no_active_window") }
        guard !validatedPNG.isEmpty else { return .invalidImage }
        guard validatedPNG.count <= RemoteClipboardImageValidator.maxNormalizedPNGBytes else { return .payloadTooLarge }
        Task { @MainActor [weak self] in
            _ = await self?.enqueueClipboardImagePaste(validatedPNG: validatedPNG, waitForCompletion: false)
        }
        return .accepted
    }

    private func enqueueClipboardImagePaste(
        validatedPNG: Data,
        waitForCompletion: Bool
    ) async -> RemoteClipboardImagePushOutcome {
        guard configuration.enabled else { return .forbidden(reason: "disabled") }
        if curfewState.isLocked { return .curfewLocked(curfewState) }
        guard !isSystemPaused else { return .forbidden(reason: "system_paused") }
        guard currentIsInteractive() else { return .forbidden(reason: "not_interactive") }
        guard let target = authorizedTargetContext() else { return .forbidden(reason: "no_active_window") }
        guard !validatedPNG.isEmpty else { return .invalidImage }
        guard validatedPNG.count <= RemoteClipboardImageValidator.maxNormalizedPNGBytes else { return .payloadTooLarge }

        touchHeartbeat()
        let expectedEpoch = clientEventEpoch.withLock { $0 }
        let expectedWindowID = target.windowID
        let priorTask = textInjectionTask
        let injector = inputInjector
        let resultBox = OSAllocatedUnfairLock<Bool>(initialState: false)
        let task = Task { @MainActor [weak self] in
            await priorTask?.value
            guard let self else { return }
            let queue = self.inputDispatchQueue
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                queue.async { cont.resume() }
            }
            guard !Task.isCancelled,
                  self.clientEventEpoch.withLock({ $0 }) == expectedEpoch,
                  self.configuration.enabled,
                  !self.curfewState.isLocked,
                  !self.isSystemPaused,
                  self.currentIsInteractive(),
                  self.status.activeWindowID == expectedWindowID,
                  let liveTarget = self.authorizedTargetContext() else {
                return
            }
            let ok = await injector.injectClipboardImage(validatedPNG, target: liveTarget)
            resultBox.withLock { $0 = ok }
        }
        textInjectionTask = task
        if waitForCompletion {
            await task.value
            return resultBox.withLock { $0 } ? .accepted : .forbidden(reason: "paste_failed")
        }
        return .accepted
    }

    @ObservationIgnored private var lifecycleGeneration: UInt64 = 0
    @ObservationIgnored private var stoppedGeneration: UInt64 = 0
    @ObservationIgnored private var clientConnected: Bool = false
    @ObservationIgnored private var isSystemPaused: Bool = false
    @ObservationIgnored private var preferJPEG: Bool = false
    @ObservationIgnored private var activeDragButton: RemoteMouseButton?
    @ObservationIgnored private var activeDragTarget: RemoteTargetWindowContext?
    @ObservationIgnored private var lastInjectedPoint: CGPoint?
    @ObservationIgnored private var latestRequestedCaptureWindowID: UInt32?
    @ObservationIgnored private var lastKeyframeRequestAt: Date = .distantPast
    @ObservationIgnored private var lastQualityStepDownAt: Date = .distantPast
    @ObservationIgnored private var lastBackpressureAt: Date = .distantPast
    @ObservationIgnored private var pendingDropsSinceStep: Int = 0
    @ObservationIgnored private var textInjectionTask: Task<Void, Never>?
    @ObservationIgnored private var idleTask: Task<Void, Never>?
    @ObservationIgnored private var captureStartTask: Task<Void, Never>?
    @ObservationIgnored private let inputDispatchQueue = DispatchQueue(
        label: "com.openstage.remote-window.input-dispatch",
        qos: .userInteractive
    )
    @ObservationIgnored private let callbackBridge = RemoteCallbackBridge()
    @ObservationIgnored private let clientEventEpoch = OSAllocatedUnfairLock<UInt64>(initialState: 0)
    @ObservationIgnored private let captureEventEpoch = OSAllocatedUnfairLock<UInt64>(initialState: 0)

    public init(
        store: any RemoteWindowControlStoring,
        authManager: RemotePairingAuthManager,
        captureProvider: any SingleWindowCaptureProviding,
        webServer: any RemoteWindowWebServing,
        inputInjector: any RemoteInputInjecting = NoOpRemoteInputInjector(),
        eligibleWindowsProvider: @escaping @MainActor () -> [EligibleWindowDescriptor] = { [] },
        windowStageIDsProvider: @escaping @MainActor (UInt32) -> Set<UUID> = { _ in [] },
        windowBundleIDProvider: @escaping @MainActor (UInt32) -> String? = { _ in nil },
        windowContextProvider: @escaping @MainActor (UInt32) -> RemoteTargetWindowContext? = { _ in nil },
        screenRecordingPermissionProvider: @escaping @MainActor () -> Bool = { true },
        accessibilityPermissionProvider: @escaping @MainActor () -> Bool = { true },
        idleTimeoutOverrideSeconds: TimeInterval? = nil,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.store = store
        self.authManager = authManager
        self.captureProvider = captureProvider
        self.webServer = webServer
        self.inputInjector = inputInjector
        self.eligibleWindowsProvider = eligibleWindowsProvider
        self.windowStageIDsProvider = windowStageIDsProvider
        self.windowBundleIDProvider = windowBundleIDProvider
        self.windowContextProvider = windowContextProvider
        self.screenRecordingPermissionProvider = screenRecordingPermissionProvider
        self.accessibilityPermissionProvider = accessibilityPermissionProvider
        self.idleTimeoutOverrideSeconds = idleTimeoutOverrideSeconds
        self.now = now

        let load = store.loadConfiguration()
        self.configuration = load.value
        self.lastLoadWarning = load.warning
    }

    // MARK: - Lifecycle

    public func start() async {
        guard configuration.enabled else {
            updateStatus(.disabled)
            return
        }
        await startServerForCurrentConfig()
    }

    public func setEnabled(_ enabled: Bool) async throws {
        var next = configuration
        next.enabled = enabled
        configuration = next
        try store.saveConfiguration(next)
        bumpRevision()
        if enabled {
            await startServerForCurrentConfig()
        } else {
            await stopServerAndCapture(nextPhase: .disabled)
        }
    }

    public func updateConfiguration(_ mutate: (inout RemoteWindowControlConfigRecord) -> Void) async throws {
        var next = configuration
        mutate(&next)
        next = RemoteWindowControlConfigRecord(
            schemaVersion: next.schemaVersion,
            enabled: next.enabled,
            preferredPort: next.preferredPort,
            registerWithDevgate: next.registerWithDevgate,
            serviceName: next.serviceName,
            idleTimeoutMinutes: next.idleTimeoutMinutes,
            qualityPreset: next.qualityPreset,
            allowInputControl: next.allowInputControl,
            excludedBundleIDs: next.excludedBundleIDs
        )
        let needsRestart = (next.preferredPort != configuration.preferredPort)
            || (next.registerWithDevgate != configuration.registerWithDevgate)
            || (next.serviceName != configuration.serviceName)
            || (next.enabled != configuration.enabled)

        configuration = next
        try store.saveConfiguration(next)
        bumpRevision()

        if !next.enabled {
            await stopServerAndCapture(nextPhase: .disabled)
        } else if needsRestart {
            await startServerForCurrentConfig()
        } else {
            refreshInteractiveFlag()
        }
    }

    /// Synchronously validates, persists, and updates non-secret configuration (used by SettingsBackup import/rollback/reset).
    /// Strictly preserves Keychain pairing PIN hash/salt and HMAC signing secrets untouched.
    /// When `reconcileServer` is `false` (mid-transaction write or rollback), live `status` and server tasks are untouched.
    public func applyConfigurationSynchronously(
        _ rawConfig: RemoteWindowControlConfigRecord,
        reconcileServer: Bool = false
    ) throws {
        let previous = configuration
        let next = RemoteWindowControlConfigRecord(
            schemaVersion: rawConfig.schemaVersion,
            enabled: rawConfig.enabled,
            preferredPort: rawConfig.preferredPort,
            registerWithDevgate: rawConfig.registerWithDevgate,
            serviceName: rawConfig.serviceName,
            idleTimeoutMinutes: rawConfig.idleTimeoutMinutes,
            qualityPreset: rawConfig.qualityPreset,
            allowInputControl: rawConfig.allowInputControl,
            excludedBundleIDs: rawConfig.excludedBundleIDs
        )

        try store.saveConfiguration(next)
        configuration = next
        bumpRevision()

        if reconcileServer {
            reconcileLiveServerAfterConfigurationChange(previousConfig: previous)
        }
    }

    /// Reconciles live server lifecycle and `status` AFTER a backup/reset transaction commits cleanly.
    public func reconcileLiveServerAfterConfigurationChange(
        previousConfig: RemoteWindowControlConfigRecord
    ) {
        let next = configuration
        let needsRestart = (next.preferredPort != previousConfig.preferredPort)
            || (next.registerWithDevgate != previousConfig.registerWithDevgate)
            || (next.serviceName != previousConfig.serviceName)
            || (next.enabled != previousConfig.enabled)

        if !next.enabled {
            updateStatus(.disabled)
            Task { @MainActor [weak self] in
                guard let self, !self.configuration.enabled else { return }
                await self.stopServerAndCapture(nextPhase: .disabled)
            }
        } else if needsRestart {
            refreshInteractiveFlag()
            Task { @MainActor [weak self] in
                guard let self, self.configuration.enabled else { return }
                await self.startServerForCurrentConfig()
            }
        } else {
            refreshInteractiveFlag()
        }
    }

    @discardableResult
    public func rotatePairingPIN() throws -> String {
        clientEventEpoch.withLock { $0 &+= 1 }
        captureEventEpoch.withLock { $0 &+= 1 }
        clientConnected = false
        preferJPEG = false
        resetWaveBTransientState()
        cancelIdleTask()
        cancelCaptureStartTask()
        let capture = captureProvider
        Task { await capture.stopCapture() }
        let pin = try authManager.rotatePIN()
        activePairingPIN = pin
        webServer.closeActiveClient(
            code: RemoteWebSocketCloseCode.unauthorized.rawValue,
            reason: "pin_rotated"
        )
        if configuration.enabled {
            var updated = status
            updated.phase = curfewState.isLocked ? .curfewLocked : .ready
            updated.activeWindowID = nil
            updated.activeAppName = nil
            updated.connectedSince = nil
            updated.transportMode = .none
            updateStatus(updated)
        } else {
            bumpRevision()
        }
        return pin
    }

    public func disconnectAndRevoke() async {
        clientEventEpoch.withLock { $0 &+= 1 }
        captureEventEpoch.withLock { $0 &+= 1 }
        clientConnected = false
        preferJPEG = false
        resetWaveBTransientState()
        cancelIdleTask()
        cancelCaptureStartTask()
        await captureProvider.stopCapture()
        if configuration.enabled {
            activePairingPIN = try? authManager.rotatePIN()
        } else {
            try? authManager.revokeAllSessions()
            activePairingPIN = nil
        }
        webServer.closeActiveClient(
            code: RemoteWebSocketCloseCode.unauthorized.rawValue,
            reason: "revoked_by_user"
        )
        if configuration.enabled {
            var updated = status
            updated.phase = curfewState.isLocked ? .curfewLocked : .ready
            updated.activeWindowID = nil
            updated.activeAppName = nil
            updated.connectedSince = nil
            updated.transportMode = .none
            updateStatus(updated)
        } else {
            updateStatus(.disabled)
        }
    }

    public func performSafeRecovery() async {
        lifecycleGeneration &+= 1
        stoppedGeneration = lifecycleGeneration
        clientEventEpoch.withLock { $0 &+= 1 }
        captureEventEpoch.withLock { $0 &+= 1 }
        var next = configuration
        next.enabled = false
        configuration = next
        try? store.saveConfiguration(next)
        try? authManager.clearForSafeRecovery()
        activePairingPIN = nil
        clientConnected = false
        isSystemPaused = false
        preferJPEG = false
        resetWaveBTransientState()
        cancelIdleTask()
        cancelCaptureStartTask()
        await captureProvider.stopCapture()
        await webServer.stop()
        updateStatus(.disabled)
    }

    public func shutdown() {
        lifecycleGeneration &+= 1
        stoppedGeneration = lifecycleGeneration
        clientEventEpoch.withLock { $0 &+= 1 }
        captureEventEpoch.withLock { $0 &+= 1 }
        clientConnected = false
        preferJPEG = false
        resetWaveBTransientState()
        cancelIdleTask()
        cancelCaptureStartTask()
        if let liveServer = webServer as? LiveRemoteWindowWebServer {
            liveServer.cancelHandlesImmediately()
        }
        let capture = captureProvider
        let server = webServer
        Task {
            await capture.stopCapture()
            await server.stop()
        }
    }

    /// Cancels handles synchronously and awaits best-effort cleanup (including `devgate rm`) up to `timeoutSeconds`.
    public func shutdownWithBoundedCleanup(timeoutSeconds: TimeInterval = 1.2) {
        lifecycleGeneration &+= 1
        stoppedGeneration = lifecycleGeneration
        clientEventEpoch.withLock { $0 &+= 1 }
        captureEventEpoch.withLock { $0 &+= 1 }
        clientConnected = false
        preferJPEG = false
        resetWaveBTransientState()
        cancelIdleTask()
        cancelCaptureStartTask()
        if let liveServer = webServer as? LiveRemoteWindowWebServer {
            liveServer.cancelHandlesImmediately()
        }
        let sem = DispatchSemaphore(value: 0)
        let capture = captureProvider
        let server = webServer
        let dispatchQueue = inputDispatchQueue
        Task.detached(priority: .userInitiated) {
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                dispatchQueue.async { cont.resume() }
            }
            await capture.stopCapture()
            await server.stop()
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + timeoutSeconds)
    }

    public func shutdownAndAwaitCleanup() async {
        lifecycleGeneration &+= 1
        stoppedGeneration = lifecycleGeneration
        clientEventEpoch.withLock { $0 &+= 1 }
        captureEventEpoch.withLock { $0 &+= 1 }
        clientConnected = false
        preferJPEG = false
        resetWaveBTransientState()
        cancelIdleTask()
        cancelCaptureStartTask()
        let dispatchQueue = inputDispatchQueue
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            dispatchQueue.async { cont.resume() }
        }
        await captureProvider.stopCapture()
        await webServer.stop()
    }

    // MARK: - Window Eligibility & Curfew Policy

    public func eligibleWindows() -> [EligibleWindowDescriptor] {
        guard !curfewState.isLocked, !isSystemPaused else { return [] }
        let excluded = Set(configuration.excludedBundleIDs.map { $0.lowercased() })
        return eligibleWindowsProvider().filter { descriptor in
            guard descriptor.width >= 80, descriptor.height >= 60 else { return false }
            let bundle = windowBundleIDProvider(descriptor.windowID)?.lowercased()
            if let bundle {
                if bundle == "com.openstage.macos" || bundle.hasPrefix("com.openstage.") {
                    return false
                }
                if excluded.contains(bundle) {
                    return false
                }
            }
            if !curfewState.lockedStageIDs.isEmpty {
                let stageIDs = windowStageIDsProvider(descriptor.windowID)
                if !stageIDs.isDisjoint(with: curfewState.lockedStageIDs) {
                    return false
                }
            }
            return true
        }
    }

    public func syncCurfewPolicy(_ newState: RemoteCurfewLockState) {
        let wasLocked = curfewState.isLocked
        curfewState = newState
        callbackBridge.setCurfewState(newState)
        bumpRevision()

        guard configuration.enabled else { return }

        if newState.isLocked {
            clientEventEpoch.withLock { $0 &+= 1 }
            captureEventEpoch.withLock { $0 &+= 1 }
            clientConnected = false
            preferJPEG = false
            resetWaveBTransientState()
            cancelIdleTask()
            cancelCaptureStartTask()
            let capture = captureProvider
            Task { await capture.stopCapture() }
            webServer.closeActiveClient(
                code: RemoteWebSocketCloseCode.curfewLocked.rawValue,
                reason: "sleep_strict_curfew"
            )
            var updated = status
            updated.phase = .curfewLocked
            updated.activeWindowID = nil
            updated.activeAppName = nil
            updated.connectedSince = nil
            updated.transportMode = .none
            updateStatus(updated)
        } else if wasLocked {
            var updated = status
            updated.phase = isSystemPaused ? .paused(reason: "systemLocked") : .ready
            updateStatus(updated)
        } else if !newState.lockedStageIDs.isEmpty,
                  let activeID = status.activeWindowID,
                  !windowStageIDsProvider(activeID).isDisjoint(with: newState.lockedStageIDs) {
            // Active window just entered a locked Stage during an Exercise break -> stop capture cleanly.
            captureEventEpoch.withLock { $0 &+= 1 }
            resetWaveBTransientState()
            cancelCaptureStartTask()
            let capture = captureProvider
            Task { await capture.stopCapture() }
            sendStatusJSON(state: "windowClosed", reason: "stage_locked")
            var updated = status
            updated.phase = .ready
            updated.activeWindowID = nil
            updated.activeAppName = nil
            updated.transportMode = .none
            updateStatus(updated)
        }
    }

    public func handleSystemLifecycleEvent(_ event: SleepWakeLifecycleEvent) async {
        switch event {
        case .willSleep, .screenLocked, .screensDidSleep:
            isSystemPaused = true
            captureEventEpoch.withLock { $0 &+= 1 }
            resetWaveBTransientState()
            cancelCaptureStartTask()
            await captureProvider.stopCapture()
            guard configuration.enabled, !curfewState.isLocked else { return }
            let reason = event == .screenLocked ? "screenLocked" : (event == .screensDidSleep ? "screensDidSleep" : "systemSleep")
            if clientConnected || status.activeWindowID != nil {
                sendStatusJSON(state: "paused", reason: reason)
                var updated = status
                updated.phase = .paused(reason: reason)
                updated.activeWindowID = nil
                updated.activeAppName = nil
                updated.transportMode = .none
                updateStatus(updated)
            }
        case .didWake, .screenUnlocked, .screensDidWake:
            isSystemPaused = false
            if configuration.enabled, !curfewState.isLocked, case .paused = status.phase {
                var updated = status
                updated.phase = .ready
                updated.activeWindowID = nil
                updated.activeAppName = nil
                updated.transportMode = .none
                updateStatus(updated)
                sendStatusJSON(state: "ready", reason: "system_resumed")
            }
        }
    }

    // MARK: - Client WebSocket Messages (Wave A + Wave B)

    public func handleClientMessage(_ rawJSON: String) {
        guard configuration.enabled, !curfewState.isLocked else { return }
        guard rawJSON.utf8.count <= RemoteWebSocketCodec.maxClientMessageBytes,
              let data = rawJSON.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = object["type"] as? String else {
            return
        }

        touchHeartbeat()

        switch type {
        case "ping":
            evaluateAdaptiveQualityRecovery()
            let ts = (object["ts"] as? Double) ?? now().timeIntervalSince1970 * 1000
            let reply: [String: Any] = ["type": "pong", "ts": ts]
            if let encoded = try? JSONSerialization.data(withJSONObject: reply),
               let str = String(data: encoded, encoding: .utf8) {
                webServer.sendTextMessage(str)
            }

        case "setMode":
            guard !isSystemPaused else {
                sendStatusJSON(state: "paused", reason: "system_paused")
                return
            }
            guard let mode = object["mode"] as? String, mode == "jpeg" || mode == "h264" else { return }
            preferJPEG = (mode == "jpeg")
            resetAdaptiveQualityState()
            if let activeID = status.activeWindowID {
                startStreaming(windowID: activeID)
            }

        case "requestKeyframe":
            guard !isSystemPaused else { return }
            let current = now()
            guard current.timeIntervalSince(lastKeyframeRequestAt) >= 0.5 else { return }
            lastKeyframeRequestAt = current
            captureProvider.requestKeyframe()

        case "selectWindow":
            guard !isSystemPaused else {
                sendStatusJSON(state: "paused", reason: "system_paused")
                return
            }
            guard let rawID = Self.strictNumber(object["windowID"]) else { return }
            let windowID = rawID.uint32Value
            guard eligibleWindows().contains(where: { $0.windowID == windowID }) else {
                sendStatusJSON(state: "windowClosed", reason: "ineligible_window")
                return
            }
            resetWaveBTransientState()
            startStreaming(windowID: windowID)

        case "pointerDown":
            guard let target = authorizedTargetContext(),
                  let nx = Self.strictNumber(object["nx"])?.doubleValue,
                  let ny = Self.strictNumber(object["ny"])?.doubleValue,
                  let rawButton = object["button"] as? String,
                  let button = RemoteMouseButton(rawValue: rawButton),
                  let point = RemoteCoordinateMapper.mapToQuartzPoint(nx: nx, ny: ny, windowFrame: target.frame) else {
                return
            }
            let rawClicks = Self.strictNumber(object["clickCount"])?.intValue ?? 1
            let clickCount = min(3, max(1, rawClicks))
            activeDragButton = button
            activeDragTarget = target
            lastInjectedPoint = point
            let injector = inputInjector
            inputDispatchQueue.async {
                _ = injector.injectPointerDown(at: point, button: button, clickCount: clickCount, target: target)
            }

        case "pointerMove":
            guard let target = authorizedTargetContext(),
                  let nx = Self.strictNumber(object["nx"])?.doubleValue,
                  let ny = Self.strictNumber(object["ny"])?.doubleValue,
                  let point = RemoteCoordinateMapper.mapToQuartzPoint(nx: nx, ny: ny, windowFrame: target.frame) else {
                return
            }
            lastInjectedPoint = point
            let dragged = activeDragButton
            let injector = inputInjector
            inputDispatchQueue.async {
                _ = injector.injectPointerMove(to: point, draggedButton: dragged, target: target)
            }

        case "pointerUp":
            let trackedButton = activeDragButton
            let trackedTarget = activeDragTarget
            let trackedPoint = lastInjectedPoint
            activeDragButton = nil
            activeDragTarget = nil
            lastInjectedPoint = nil

            let injector = inputInjector
            if let target = authorizedTargetContext(),
               let nx = Self.strictNumber(object["nx"])?.doubleValue,
               let ny = Self.strictNumber(object["ny"])?.doubleValue,
               let point = RemoteCoordinateMapper.mapToQuartzPoint(nx: nx, ny: ny, windowFrame: target.frame) {
                let button = trackedButton
                    ?? (object["button"] as? String).flatMap(RemoteMouseButton.init(rawValue:))
                guard let button else { return }
                let rawClicks = Self.strictNumber(object["clickCount"])?.intValue ?? 1
                let clickCount = min(3, max(1, rawClicks))
                inputDispatchQueue.async {
                    _ = injector.injectPointerUp(at: point, button: button, clickCount: clickCount, target: target)
                }
            } else if let trackedButton, let trackedTarget, let trackedPoint {
                // Always release an active drag even if permissions or allowInputControl flipped mid-drag.
                inputDispatchQueue.async {
                    _ = injector.injectPointerUp(at: trackedPoint, button: trackedButton, clickCount: 1, target: trackedTarget)
                }
            }

        case "scroll":
            guard let target = authorizedTargetContext(),
                  let nx = Self.strictNumber(object["nx"])?.doubleValue,
                  let ny = Self.strictNumber(object["ny"])?.doubleValue,
                  let rawDX = Self.strictNumber(object["dx"])?.doubleValue,
                  let rawDY = Self.strictNumber(object["dy"])?.doubleValue,
                  let dx = RemoteCoordinateMapper.clampScrollDelta(rawDX),
                  let dy = RemoteCoordinateMapper.clampScrollDelta(rawDY),
                  let point = RemoteCoordinateMapper.mapToQuartzPoint(nx: nx, ny: ny, windowFrame: target.frame) else {
                return
            }
            let injector = inputInjector
            inputDispatchQueue.async {
                _ = injector.injectScroll(at: point, dx: dx, dy: dy, target: target)
            }

        case "key":
            guard let target = authorizedTargetContext(),
                  let name = object["name"] as? String,
                  let key = RemoteAllowedKey(rawValue: name) else {
                return
            }
            let injector = inputInjector
            inputDispatchQueue.async {
                _ = injector.injectKey(key, target: target)
            }

        case "text":
            // Strictly bounded UTF-8 text injection; NEVER log `value`.
            guard let target = authorizedTargetContext(),
                  let value = object["value"] as? String,
                  !value.isEmpty,
                  value.utf8.count <= LiveRemoteInputInjector.maxTextUTF8Bytes else {
                return
            }
            let expectedEpoch = clientEventEpoch.withLock { $0 }
            let expectedWindowID = target.windowID
            let priorTask = textInjectionTask
            let injector = inputInjector
            textInjectionTask = Task { @MainActor [weak self] in
                await priorTask?.value
                guard let self else { return }
                // Drain already-queued pointer/key events so tap-then-type stays strictly ordered.
                let queue = self.inputDispatchQueue
                await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                    queue.async { cont.resume() }
                }
                guard !Task.isCancelled,
                      self.clientEventEpoch.withLock({ $0 }) == expectedEpoch,
                      self.configuration.enabled,
                      !self.curfewState.isLocked,
                      !self.isSystemPaused,
                      self.currentIsInteractive(),
                      self.status.activeWindowID == expectedWindowID,
                      let liveTarget = self.authorizedTargetContext() else {
                    return
                }
                _ = await injector.injectText(value, target: liveTarget)
            }

        case "togglePhoneFit":
            guard let target = authorizedTargetContext(),
                  let enabled = Self.strictBool(object["enabled"]) else {
                return
            }
            if enabled {
                let baseContext = prePhoneFitContextByWindowID[target.windowID] ?? target
                guard let portraitFrame = RemoteCoordinateMapper.ergonomicPhoneFitFrame(for: baseContext.frame) else {
                    return
                }
                if prePhoneFitContextByWindowID[target.windowID] == nil {
                    prePhoneFitContextByWindowID[target.windowID] = target
                }
                dispatchWindowFrameChange(portraitFrame, target: baseContext)
                captureProvider.requestKeyframe()
                var updated = status
                updated.isPhoneFitActive = true
                updateStatus(updated)
                sendPhoneFitJSON(
                    enabled: true,
                    width: Int(portraitFrame.width.rounded()),
                    height: Int(portraitFrame.height.rounded())
                )
            } else {
                if let saved = prePhoneFitContextByWindowID.removeValue(forKey: target.windowID) {
                    dispatchWindowFrameChange(saved.frame, target: saved)
                    captureProvider.requestKeyframe()
                }
                var updated = status
                updated.isPhoneFitActive = !prePhoneFitContextByWindowID.isEmpty
                updateStatus(updated)
                sendPhoneFitJSON(enabled: false)
            }

        default:
            break
        }
    }

    // MARK: - Adaptive Quality Backoff (`.auto` only)

    public func reportVideoBackpressure(droppedFrames: Int) {
        guard droppedFrames > 0,
              configuration.enabled,
              configuration.qualityPreset == .auto,
              !curfewState.isLocked,
              !isSystemPaused,
              !preferJPEG,
              status.transportMode == .h264WebCodecs,
              status.activeWindowID != nil else {
            return
        }
        let current = now()
        if current.timeIntervalSince(lastBackpressureAt) >= Self.adaptiveRecoveryCleanSeconds {
            pendingDropsSinceStep = 0
        }
        lastBackpressureAt = current
        pendingDropsSinceStep += droppedFrames
        guard currentQualityTier != .low,
              pendingDropsSinceStep >= Self.adaptiveBackoffMinDrops,
              current.timeIntervalSince(lastQualityStepDownAt) >= Self.adaptiveBackoffCooldownSeconds else {
            return
        }
        let nextTier = currentQualityTier.steppedDown
        guard nextTier != currentQualityTier else { return }
        currentQualityTier = nextTier
        lastQualityStepDownAt = current
        pendingDropsSinceStep = 0
        captureProvider.applyAdaptiveQualityTier(nextTier)
        bumpRevision()
        sendStatusJSON(
            state: "streaming",
            reason: status.isInteractive ? "interactive" : "viewOnly",
            qualityTier: nextTier.rawValue
        )
    }

    public func evaluateAdaptiveQualityRecovery() {
        guard configuration.enabled,
              configuration.qualityPreset == .auto,
              !curfewState.isLocked,
              !isSystemPaused,
              !preferJPEG,
              status.transportMode == .h264WebCodecs,
              status.activeWindowID != nil,
              currentQualityTier != .high else {
            return
        }
        let current = now()
        guard current.timeIntervalSince(lastBackpressureAt) >= Self.adaptiveRecoveryCleanSeconds else {
            return
        }
        let nextTier = currentQualityTier.steppedUp
        guard nextTier != currentQualityTier else { return }
        currentQualityTier = nextTier
        lastBackpressureAt = current
        pendingDropsSinceStep = 0
        captureProvider.applyAdaptiveQualityTier(nextTier)
        bumpRevision()
        sendStatusJSON(
            state: "streaming",
            reason: status.isInteractive ? "interactive" : "viewOnly",
            qualityTier: nextTier.rawValue
        )
    }

    // MARK: - Private Helpers

    private func startServerForCurrentConfig() async {
        lifecycleGeneration &+= 1
        let gen = lifecycleGeneration
        stoppedGeneration = gen &- 1

        do {
            activePairingPIN = try authManager.ensureInitialized()
        } catch {
            var fail = RemoteSessionStatus.disabled
            fail.phase = .failed(reason: error.localizedDescription)
            updateStatus(fail)
            return
        }

        let callbacks = makeServerCallbacks()
        let result = await webServer.start(
            preferredPort: configuration.preferredPort,
            registerWithDevgate: configuration.registerWithDevgate,
            serviceName: configuration.serviceName,
            callbacks: callbacks
        )

        // Guard against stop() / performSafeRecovery() winning during async start().
        guard lifecycleGeneration == gen, stoppedGeneration != gen else {
            await webServer.stop()
            return
        }

        switch result {
        case let .running(port, localURL, privateURL, warning):
            let phase: RemoteSessionPhase = curfewState.isLocked ? .curfewLocked : .ready
            updateStatus(
                RemoteSessionStatus(
                    phase: phase,
                    listeningPort: port,
                    localURL: localURL,
                    privateURL: privateURL,
                    warning: warning,
                    isInteractive: configuration.allowInputControl && accessibilityPermissionProvider()
                )
            )
        case let .failed(reason):
            updateStatus(RemoteSessionStatus(phase: .failed(reason: reason)))
        case .stopped:
            updateStatus(.disabled)
        }
    }

    private func stopServerAndCapture(nextPhase: RemoteSessionPhase) async {
        lifecycleGeneration &+= 1
        stoppedGeneration = lifecycleGeneration
        clientEventEpoch.withLock { $0 &+= 1 }
        captureEventEpoch.withLock { $0 &+= 1 }
        if nextPhase == .disabled {
            activePairingPIN = nil
        }
        clientConnected = false
        preferJPEG = false
        resetWaveBTransientState()
        cancelIdleTask()
        cancelCaptureStartTask()
        await captureProvider.stopCapture()
        await webServer.stop()
        updateStatus(RemoteSessionStatus(phase: nextPhase))
    }

    private func startStreaming(windowID: UInt32) {
        guard !isSystemPaused, !curfewState.isLocked else { return }
        guard screenRecordingPermissionProvider() else {
            sendStatusJSON(state: "permissionMissing", reason: "screen_recording_missing")
            var updated = status
            updated.warning = "Screen Recording permission is required."
            updated.phase = .ready
            updated.activeWindowID = nil
            updated.activeAppName = nil
            updated.transportMode = .none
            updateStatus(updated)
            return
        }

        guard let target = eligibleWindows().first(where: { $0.windowID == windowID }) else {
            sendStatusJSON(state: "windowClosed", reason: "not_found")
            return
        }

        cancelCaptureStartTask()
        latestRequestedCaptureWindowID = windowID
        let captureEpoch = captureEventEpoch.withLock { val -> UInt64 in
            val &+= 1
            return val
        }
        let interactive = configuration.allowInputControl && accessibilityPermissionProvider()
        let preset = configuration.qualityPreset
        let jpeg = preferJPEG
        let server = webServer
        let epochLock = captureEventEpoch

        captureStartTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            let result = await self.captureProvider.startCapture(
                windowID: windowID,
                preset: preset,
                preferJPEG: jpeg
            ) { [weak self, epochLock] event in
                guard epochLock.withLock({ $0 == captureEpoch }) else { return }
                switch event {
                case let .codecConfig(codec, avcC, width, height, wid):
                    let obj: [String: Any] = [
                        "type": "codecConfig",
                        "codec": codec,
                        "avcCBase64": avcC.base64EncodedString(),
                        "width": width,
                        "height": height,
                        "windowID": wid
                    ]
                    if let data = try? JSONSerialization.data(withJSONObject: obj),
                       let text = String(data: data, encoding: .utf8) {
                        server.sendTextMessage(text)
                    }
                case let .h264Keyframe(avcc, ts):
                    server.sendBinaryFrame(RemoteBinaryFrame(type: .h264Keyframe, timestampUs: ts, payload: avcc))
                case let .h264Delta(avcc, ts):
                    server.sendBinaryFrame(RemoteBinaryFrame(type: .h264Delta, timestampUs: ts, payload: avcc))
                case let .jpegFrame(bytes, ts):
                    server.sendBinaryFrame(RemoteBinaryFrame(type: .jpegFrame, timestampUs: ts, payload: bytes))
                case .windowClosed:
                    Task { @MainActor [weak self] in
                        self?.handleCaptureWindowClosed(epoch: captureEpoch)
                    }
                case .permissionMissing:
                    Task { @MainActor [weak self] in
                        self?.handleCapturePermissionMissing(epoch: captureEpoch)
                    }
                case let .failed(reason):
                    Task { @MainActor [weak self] in
                        self?.handleCaptureFailure(reason, epoch: captureEpoch)
                    }
                }
            }

            guard !Task.isCancelled, epochLock.withLock({ $0 == captureEpoch }) else {
                if self.latestRequestedCaptureWindowID == nil {
                    await self.captureProvider.stopCapture()
                }
                return
            }

            switch result {
            case .success:
                let currentNow = self.now()
                var updated = self.status
                updated.phase = interactive ? .streaming : .viewOnly
                updated.warning = nil
                updated.activeWindowID = target.windowID
                updated.activeAppName = target.appName
                updated.isInteractive = interactive
                updated.transportMode = jpeg ? .jpegFallback : .h264WebCodecs
                updated.connectedSince = updated.connectedSince ?? currentNow
                updated.lastHeartbeatAt = currentNow
                self.updateStatus(updated)
                self.sendWindowMetaJSON(target: target, interactive: interactive)
                self.sendStatusJSON(
                    state: "streaming",
                    reason: interactive ? "interactive" : "viewOnly",
                    qualityTier: self.currentQualityTier.rawValue
                )
                self.resetIdleWatchdog()
            case let .failure(error):
                switch error {
                case .permissionDenied:
                    self.handleCapturePermissionMissing(epoch: captureEpoch)
                case .windowNotFound:
                    self.handleCaptureWindowClosed(epoch: captureEpoch)
                case let .failed(reason):
                    self.handleCaptureFailure(reason, epoch: captureEpoch)
                }
            }
        }
    }

    private func handleCaptureWindowClosed(epoch: UInt64) {
        guard epoch == captureEventEpoch.withLock({ $0 }) else { return }
        captureEventEpoch.withLock { $0 &+= 1 }
        resetWaveBTransientState()
        cancelCaptureStartTask()
        sendStatusJSON(state: "windowClosed", reason: "window_closed")
        var updated = status
        updated.phase = curfewState.isLocked ? .curfewLocked : (isSystemPaused ? .paused(reason: "system_paused") : .ready)
        updated.activeWindowID = nil
        updated.activeAppName = nil
        updated.isPhoneFitActive = false
        updated.transportMode = .none
        updateStatus(updated)
    }

    private func handleCapturePermissionMissing(epoch: UInt64) {
        guard epoch == captureEventEpoch.withLock({ $0 }) else { return }
        captureEventEpoch.withLock { $0 &+= 1 }
        resetWaveBTransientState()
        cancelCaptureStartTask()
        sendStatusJSON(state: "permissionMissing", reason: "screen_recording_missing")
        var updated = status
        updated.warning = "Screen Recording permission is required."
        updated.phase = curfewState.isLocked ? .curfewLocked : (isSystemPaused ? .paused(reason: "system_paused") : .ready)
        updated.activeWindowID = nil
        updated.activeAppName = nil
        updated.isPhoneFitActive = false
        updated.transportMode = .none
        updateStatus(updated)
    }

    private func handleCaptureFailure(_ reason: String, epoch: UInt64) {
        guard epoch == captureEventEpoch.withLock({ $0 }) else { return }
        captureEventEpoch.withLock { $0 &+= 1 }
        resetWaveBTransientState()
        cancelCaptureStartTask()
        var updated = status
        updated.warning = reason
        updated.phase = curfewState.isLocked ? .curfewLocked : (isSystemPaused ? .paused(reason: "system_paused") : .ready)
        updated.activeWindowID = nil
        updated.activeAppName = nil
        updated.isPhoneFitActive = false
        updated.transportMode = .none
        updateStatus(updated)
    }

    private func handleClientConnected(epoch: UInt64) {
        guard epoch == clientEventEpoch.withLock({ $0 }) else { return }
        clientConnected = true
        preferJPEG = false
        resetWaveBTransientState()
        touchHeartbeat()
        resetIdleWatchdog()
    }

    private func handleClientDisconnected(epoch: UInt64) {
        guard epoch == clientEventEpoch.withLock({ $0 }) else { return }
        captureEventEpoch.withLock { $0 &+= 1 }
        clientConnected = false
        preferJPEG = false
        resetWaveBTransientState()
        cancelIdleTask()
        cancelCaptureStartTask()
        let capture = captureProvider
        Task { await capture.stopCapture() }
        if configuration.enabled {
            var updated = status
            updated.phase = curfewState.isLocked ? .curfewLocked : (isSystemPaused ? .paused(reason: "system_paused") : .ready)
            updated.activeWindowID = nil
            updated.activeAppName = nil
            updated.connectedSince = nil
            updated.transportMode = .none
            updateStatus(updated)
        }
    }

    private func touchHeartbeat() {
        var updated = status
        updated.lastHeartbeatAt = now()
        status = updated
        resetIdleWatchdog()
    }

    private func resetIdleWatchdog() {
        cancelIdleTask()
        let timeoutSeconds = idleTimeoutOverrideSeconds ?? TimeInterval(configuration.idleTimeoutMinutes * 60)
        guard timeoutSeconds > 0 else { return }
        idleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            guard let self, !Task.isCancelled else { return }
            self.clientConnected = false
            self.resetWaveBTransientState()
            self.cancelCaptureStartTask()
            await self.captureProvider.stopCapture()
            self.webServer.closeActiveClient(
                code: RemoteWebSocketCloseCode.normal.rawValue,
                reason: "idle_timeout"
            )
            if self.configuration.enabled {
                var updated = self.status
                updated.phase = self.curfewState.isLocked ? .curfewLocked : .ready
                updated.activeWindowID = nil
                updated.activeAppName = nil
                updated.isPhoneFitActive = false
                updated.connectedSince = nil
                updated.transportMode = .none
                self.updateStatus(updated)
            }
        }
    }

    private func cancelIdleTask() {
        idleTask?.cancel()
        idleTask = nil
    }

    private func cancelCaptureStartTask() {
        captureStartTask?.cancel()
        captureStartTask = nil
    }

    internal func currentIsInteractive() -> Bool {
        configuration.allowInputControl && accessibilityPermissionProvider()
    }

    private func refreshInteractiveFlag() {
        let interactive = currentIsInteractive()
        if !interactive {
            restoreAllPhoneFitWindows()
        }
        var updated = status
        updated.isInteractive = interactive
        if !interactive {
            updated.isPhoneFitActive = false
        }
        updateStatus(updated)
    }

    private func sendWindowMetaJSON(target: EligibleWindowDescriptor, interactive: Bool) {
        let obj: [String: Any] = [
            "type": "windowMeta",
            "windowID": target.windowID,
            "appName": target.appName,
            "width": target.width,
            "height": target.height,
            "interactive": interactive
        ]
        if let data = try? JSONSerialization.data(withJSONObject: obj),
           let text = String(data: data, encoding: .utf8) {
            webServer.sendTextMessage(text)
        }
    }

    private func authorizedTargetContext() -> RemoteTargetWindowContext? {
        guard configuration.enabled,
              !curfewState.isLocked,
              !isSystemPaused,
              currentIsInteractive(),
              let activeID = status.activeWindowID,
              eligibleWindows().contains(where: { $0.windowID == activeID }),
              let target = windowContextProvider(activeID),
              target.windowID == activeID,
              target.pid > 0,
              target.frame.width >= 1,
              target.frame.height >= 1 else {
            return nil
        }
        return target
    }

    private func resetWaveBTransientState() {
        releaseActiveDragIfNeeded()
        restoreAllPhoneFitWindows()
        latestRequestedCaptureWindowID = nil
        resetAdaptiveQualityState()
    }

    private func dispatchWindowFrameChange(_ frame: CGRect, target: RemoteTargetWindowContext) {
        if let customHook = onApplyWindowFrame {
            Task { @MainActor in
                _ = await customHook(target.windowID, frame)
            }
        } else {
            let injector = inputInjector
            inputDispatchQueue.async {
                _ = injector.setTargetWindowFrame(frame, target: target)
            }
        }
    }

    private func restoreAllPhoneFitWindows() {
        if !prePhoneFitContextByWindowID.isEmpty {
            let entries = prePhoneFitContextByWindowID
            prePhoneFitContextByWindowID.removeAll()
            for (_, saved) in entries {
                dispatchWindowFrameChange(saved.frame, target: saved)
            }
        }
        if status.isPhoneFitActive {
            var updated = status
            updated.isPhoneFitActive = false
            status = updated
        }
    }

    private func sendPhoneFitJSON(enabled: Bool, width: Int? = nil, height: Int? = nil) {
        var obj: [String: Any] = ["type": "phoneFit", "enabled": enabled]
        if let width { obj["width"] = width }
        if let height { obj["height"] = height }
        if let data = try? JSONSerialization.data(withJSONObject: obj),
           let text = String(data: data, encoding: .utf8) {
            webServer.sendTextMessage(text)
        }
    }

    private func releaseActiveDragIfNeeded() {
        guard let button = activeDragButton,
              let target = activeDragTarget,
              let point = lastInjectedPoint else {
            activeDragButton = nil
            activeDragTarget = nil
            lastInjectedPoint = nil
            return
        }
        activeDragButton = nil
        activeDragTarget = nil
        lastInjectedPoint = nil
        let injector = inputInjector
        inputDispatchQueue.async {
            _ = injector.injectPointerUp(at: point, button: button, clickCount: 1, target: target)
        }
    }

    private static func strictNumber(_ raw: Any?) -> NSNumber? {
        guard let num = raw as? NSNumber,
              CFGetTypeID(num) != CFBooleanGetTypeID() else {
            return nil
        }
        return num
    }

    private static func strictBool(_ raw: Any?) -> Bool? {
        guard let num = raw as? NSNumber,
              CFGetTypeID(num) == CFBooleanGetTypeID() else {
            return nil
        }
        return num.boolValue
    }

    private func resetAdaptiveQualityState() {
        currentQualityTier = .high
        lastQualityStepDownAt = .distantPast
        lastBackpressureAt = .distantPast
        pendingDropsSinceStep = 0
    }

    private func sendStatusJSON(state: String, reason: String, qualityTier: String? = nil) {
        var obj: [String: Any] = ["type": "status", "state": state, "reason": reason]
        if let qualityTier {
            obj["qualityTier"] = qualityTier
        }
        if state == "curfewLocked", let endsAt = curfewState.endsAtISO8601 {
            obj["endsAtISO8601"] = endsAt
        }
        if let data = try? JSONSerialization.data(withJSONObject: obj),
           let text = String(data: data, encoding: .utf8) {
            webServer.sendTextMessage(text)
        }
    }

    private func updateStatus(_ newStatus: RemoteSessionStatus) {
        status = newStatus
        bumpRevision()
        onStatusChanged?(newStatus)
    }

    private func bumpRevision() {
        revision &+= 1
    }

    private func makeServerCallbacks() -> RemoteWindowWebServerCallbacks {
        let auth = authManager
        let bridge = callbackBridge
        bridge.attach(manager: self)
        bridge.setCurfewState(curfewState)
        bridge.setRhythmSnapshot(rhythmSnapshot)
        return RemoteWindowWebServerCallbacks(
            curfewState: { bridge.latestCurfewState() },
            cooldownSeconds: { auth.currentCooldownSeconds() },
            verifySessionCookie: { auth.verifySessionToken($0) },
            pairWithPIN: { pin in
                let latestCurfew = bridge.latestCurfewState()
                if latestCurfew.isLocked {
                    return .curfewLocked(latestCurfew)
                }
                switch auth.verifyPINAndIssueSession(pin) {
                case let .matched(token):
                    return .paired(sessionToken: token)
                case .invalidPIN:
                    return .invalidPIN(cooldownSeconds: auth.currentCooldownSeconds())
                case let .rateLimited(secs):
                    return .rateLimited(retryAfterSeconds: secs)
                }
            },
            logout: { [weak self] in
                try? auth.revokeAllSessions()
                self?.webServer.closeActiveClient(
                    code: RemoteWebSocketCloseCode.unauthorized.rawValue,
                    reason: "logged_out"
                )
            },
            listEligibleWindows: { bridge.fetchEligibleWindows() },
            onClientConnected: { [weak self, clientEventEpoch] in
                let epoch = clientEventEpoch.withLock { val -> UInt64 in
                    val &+= 1
                    return val
                }
                Task { @MainActor [weak self] in
                    self?.handleClientConnected(epoch: epoch)
                }
            },
            onClientDisconnected: { [weak self, clientEventEpoch] in
                let epoch = clientEventEpoch.withLock { $0 }
                Task { @MainActor [weak self] in
                    self?.handleClientDisconnected(epoch: epoch)
                }
            },
            onClientTextMessage: { [weak self] msg in
                Task { @MainActor [weak self] in
                    self?.handleClientMessage(msg)
                }
            },
            onVideoBackpressure: { [weak self] droppedCount in
                Task { @MainActor [weak self] in
                    self?.reportVideoBackpressure(droppedFrames: droppedCount)
                }
            },
            rhythmSnapshot: { bridge.latestRhythmSnapshot() },
            onPushClipboardImage: { validatedPNG in
                bridge.pushClipboardImage(validatedPNG)
            }
        )
    }
}

/// Thread-safe bridge exposing lock-free curfew/rhythm state and bounded-timeout MainActor queries
/// to `NWListener`'s background queue without ever blocking the main thread.
private final class RemoteCallbackBridge: @unchecked Sendable {
    private struct BoxState: @unchecked Sendable {
        var curfew: RemoteCurfewLockState = .unlocked
        var rhythm: PhoneStatusSnapshot = .idle
        weak var manager: SingleWindowRemoteManager?
    }

    private let lock = OSAllocatedUnfairLock(initialState: BoxState())

    func attach(manager: SingleWindowRemoteManager) {
        lock.withLock { $0.manager = manager }
    }

    func setCurfewState(_ state: RemoteCurfewLockState) {
        lock.withLock { $0.curfew = state }
    }

    func latestCurfewState() -> RemoteCurfewLockState {
        lock.withLock { $0.curfew }
    }

    func setRhythmSnapshot(_ snapshot: PhoneStatusSnapshot) {
        lock.withLock { $0.rhythm = snapshot }
    }

    func latestRhythmSnapshot() -> PhoneStatusSnapshot {
        lock.withLock { $0.rhythm }
    }

    func pushClipboardImage(_ validatedPNG: Data) -> RemoteClipboardImagePushOutcome {
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                guard let manager = lock.withLock({ $0.manager }) else {
                    return .forbidden(reason: "unavailable")
                }
                return manager.enqueueClipboardImageFromHTTP(validatedPNG)
            }
        }
        let sem = DispatchSemaphore(value: 0)
        let resultBox = OSAllocatedUnfairLock<RemoteClipboardImagePushOutcome>(
            initialState: .forbidden(reason: "timeout")
        )
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                if let manager = self?.lock.withLock({ $0.manager }) {
                    let outcome = manager.enqueueClipboardImageFromHTTP(validatedPNG)
                    resultBox.withLock { $0 = outcome }
                } else {
                    resultBox.withLock { $0 = .forbidden(reason: "unavailable") }
                }
            }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + .milliseconds(500))
        return resultBox.withLock { $0 }
    }

    func fetchEligibleWindows() -> (windows: [EligibleWindowDescriptor], interactive: Bool) {
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                guard let manager = lock.withLock({ $0.manager }) else { return ([], false) }
                return (manager.eligibleWindows(), manager.currentIsInteractive())
            }
        }
        let sem = DispatchSemaphore(value: 0)
        let resultBox = OSAllocatedUnfairLock<([EligibleWindowDescriptor], Bool)>(initialState: ([], false))
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                if let manager = self?.lock.withLock({ $0.manager }) {
                    let listing = (manager.eligibleWindows(), manager.currentIsInteractive())
                    resultBox.withLock { $0 = listing }
                }
            }
            sem.signal()
        }
        _ = sem.wait(timeout: .now() + .milliseconds(500))
        return resultBox.withLock { $0 }
    }
}
