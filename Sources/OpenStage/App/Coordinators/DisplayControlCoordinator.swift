import AppKit
import CoreGraphics
import Foundation
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import os

/// Coordinates Feature 005 Wave 2 external display DDC/CI hardware controls, 15-second
/// resolution auto-revert safety, reconnect arrangement anti-drift restoration, opt-in
/// `NX_SYSDEFINED` keyboard key takeover, single-layer HUD feedback, and deep warm dimming.
@MainActor
public final class DisplayControlCoordinator {
    public let store: any DisplayControlStoring
    public let hardwareController: any DisplayHardwareControlling
    public let modeController: any DisplayModeControlling
    public let revertManager: DisplayModeRevertManager
    public let monitorManager: MonitorManager
    public let warmTintOverlayController: CircadianWarmTintOverlayController
    public let hudController: DisplayControlHUDController

    private weak var eventTapThread: EventTapThread?
    private let languageProvider: () -> AppLanguage

    public private(set) var configuration: DisplayControlConfigurationRecord = .default
    public private(set) var statesByDisplayKey: [String: SettingsViewModel.ExternalDisplayControlMonitorState] = [:]
    public private(set) var lastLoadWarning: String?
    public private(set) var isProbingExternalDisplays: Bool = false

    public var onStateChanged: (() -> Void)?

    private var ddcKeyByMonitorKey: [String: String] = [:]
    private var lastNonZeroVolumeByDisplayKey: [String: Int] = [:]
    private var latestFeatureTargetByKey: [String: (value: Int, maximum: Int)] = [:]
    private var pendingHardwareWriteTasks: [String: Task<Void, Never>] = [:]
    private var probeTask: Task<Void, Never>?
    private var probeGeneration: UInt64 = 0

    private let savedArrangementsLock = OSAllocatedUnfairLock<[SavedDisplayArrangementRecord]>(initialState: [])
    private let ddcSupportedMonitorKeysLock = OSAllocatedUnfairLock<Set<String>>(initialState: [])

    public init(
        store: any DisplayControlStoring,
        hardwareController: any DisplayHardwareControlling,
        modeController: any DisplayModeControlling,
        monitorManager: MonitorManager,
        warmTintOverlayController: CircadianWarmTintOverlayController,
        hudController: DisplayControlHUDController,
        eventTapThread: EventTapThread? = nil,
        revertDuration: Duration = .seconds(15),
        languageProvider: @escaping () -> AppLanguage = { L10n.activeLanguageOverride }
    ) {
        self.store = store
        self.hardwareController = hardwareController
        self.modeController = modeController
        self.revertManager = DisplayModeRevertManager(
            modeController: modeController,
            defaultRevertDuration: revertDuration
        )
        self.monitorManager = monitorManager
        self.warmTintOverlayController = warmTintOverlayController
        self.hudController = hudController
        self.eventTapThread = eventTapThread
        self.languageProvider = languageProvider

        wireInternalCallbacks()
    }

    // MARK: - Lifecycle

    public func start(probeHardwareImmediately: Bool = true) {
        let loadResult = store.loadConfiguration()
        configuration = loadResult.configuration
        lastLoadWarning = loadResult.warning
        syncSavedArrangementsSnapshot()

        monitorManager.configureReconnectArrangementRestoration(
            modeController: modeController,
            savedArrangementsProvider: { [savedArrangementsLock] in
                savedArrangementsLock.withLock { $0 }
            },
            restoreEnabled: configuration.restoreLayoutOnReconnect
        )

        installEventTapMediaKeyHandler()
        eventTapThread?.setNativeKeyTakeoverEnabled(configuration.nativeKeyTakeoverEnabled)

        refreshConnectedDisplayStates()
        applyPerDisplayOverlays()
        onStateChanged?()

        if probeHardwareImmediately {
            probeTask?.cancel()
            probeTask = Task { @MainActor [weak self] in
                await self?.probeExternalDisplays()
            }
        }
    }

    public func handleTopologyChange() {
        refreshConnectedDisplayStates()
        applyPerDisplayOverlays()
        onStateChanged?()

        probeTask?.cancel()
        probeTask = Task { @MainActor [weak self] in
            await self?.probeExternalDisplays()
        }
    }

    public func performSafeRecovery() {
        probeGeneration &+= 1
        probeTask?.cancel()
        probeTask = nil
        isProbingExternalDisplays = false
        latestFeatureTargetByKey.removeAll()
        for task in pendingHardwareWriteTasks.values {
            task.cancel()
        }
        pendingHardwareWriteTasks.removeAll()

        configuration.nativeKeyTakeoverEnabled = false
        eventTapThread?.setNativeKeyTakeoverEnabled(false)

        revertManager.cancelAndRevertIfNeeded()
        hudController.dismissAll()

        for key in configuration.perDisplayPreferences.keys {
            var pref = configuration.preference(forDisplayKey: key)
            pref.applyWarmPreset(.daylight)
            configuration.perDisplayPreferences[key] = pref
        }
        for key in statesByDisplayKey.keys {
            statesByDisplayKey[key]?.warmPreset = .daylight
            statesByDisplayKey[key]?.warmTintOpacity = 0.0
            statesByDisplayKey[key]?.softwareDimOpacity = 0.0
        }
        warmTintOverlayController.clearPerDisplayOverrides()

        persistConfigurationFailSoft()
        refreshConnectedDisplayStates()
        onStateChanged?()
    }

    public func shutdown() {
        probeGeneration &+= 1
        probeTask?.cancel()
        probeTask = nil
        isProbingExternalDisplays = false
        latestFeatureTargetByKey.removeAll()
        for task in pendingHardwareWriteTasks.values {
            task.cancel()
        }
        pendingHardwareWriteTasks.removeAll()
        eventTapThread?.setNativeKeyTakeoverEnabled(false)
        eventTapThread?.setSystemMediaKeyHandler(nil)
        revertManager.cancelAndRevertIfNeeded()
        hudController.teardown()
    }

    // MARK: - DDC/CI Hardware Probe & Feature Controls

    public static func normalizedPercent(rawValue: Int, maximum: Int) -> Int {
        let safeMax = max(1, maximum)
        let clamped = min(max(0, rawValue), safeMax)
        return Int((Double(clamped) / Double(safeMax) * 100.0).rounded())
    }

    public static func scaledHardwareValue(percent: Int, maximum: Int) -> Int {
        let safeMax = max(1, maximum)
        let clampedPct = min(max(0, percent), 100)
        return safeMax == 100
            ? clampedPct
            : Int((Double(clampedPct) / 100.0 * Double(safeMax)).rounded())
    }

    public func refreshExternalDisplaysFromUI() async {
        probeTask?.cancel()
        probeTask = nil
        await probeExternalDisplays()
    }

    public func probeExternalDisplays() async {
        probeGeneration &+= 1
        let myGeneration = probeGeneration
        isProbingExternalDisplays = true
        onStateChanged?()
        defer {
            if probeGeneration == myGeneration {
                isProbingExternalDisplays = false
                onStateChanged?()
            }
        }

        let monitors = monitorManager.connectedMonitors().filter { !$0.isMirrored }
        let externalMonitors = monitors.filter { !$0.isBuiltIn }
        let probeStatus = await hardwareController.probeExternalDisplays()
        guard !Task.isCancelled, probeGeneration == myGeneration else { return }

        var nextDDCKeyByMonitorKey: [String: String] = [:]
        var nextSupportedKeys = Set<String>()
        var nextStatesByKey = statesByDisplayKey
        var nextLastNonZeroVolumes = lastNonZeroVolumeByDisplayKey

        switch probeStatus {
        case let .supported(readings):
            var unmatchedReadings = readings
            for monitor in externalMonitors {
                guard !Task.isCancelled, probeGeneration == myGeneration else { return }
                let matchedIndex = unmatchedReadings.firstIndex { reading in
                    reading.displayName.caseInsensitiveCompare(monitor.localizedName) == .orderedSame
                        || reading.displayName.localizedCaseInsensitiveContains(monitor.localizedName)
                        || monitor.localizedName.localizedCaseInsensitiveContains(reading.displayName)
                } ?? (externalMonitors.count == 1 && unmatchedReadings.count == 1 ? 0 : nil)

                guard let idx = matchedIndex else {
                    var unavailable = nextStatesByKey[monitor.stableKey] ?? stateForDisplay(monitor.stableKey)
                    unavailable.ddcSupported = false
                    unavailable.ddcStatusReason = "DDC/CI unavailable"
                    nextStatesByKey[monitor.stableKey] = unavailable
                    continue
                }
                let reading = unmatchedReadings.remove(at: idx)
                nextDDCKeyByMonitorKey[monitor.stableKey] = reading.displayKey
                nextSupportedKeys.insert(monitor.stableKey)

                let contrastReading = await hardwareController.readFeature(.contrast, displayKey: reading.displayKey)
                guard !Task.isCancelled, probeGeneration == myGeneration else { return }
                let volumeReading = await hardwareController.readFeature(.speakerVolume, displayKey: reading.displayKey)
                guard !Task.isCancelled, probeGeneration == myGeneration else { return }
                let inputReading = await hardwareController.readFeature(.inputSource, displayKey: reading.displayKey)
                guard !Task.isCancelled, probeGeneration == myGeneration else { return }

                var state = nextStatesByKey[monitor.stableKey] ?? stateForDisplay(monitor.stableKey)
                state.ddcSupported = true
                state.ddcStatusReason = nil
                state.brightnessMaximum = reading.maximum
                state.brightness = Self.normalizedPercent(rawValue: reading.current, maximum: reading.maximum)
                if let contrastReading {
                    state.contrastMaximum = contrastReading.maximum
                    state.contrast = Self.normalizedPercent(rawValue: contrastReading.current, maximum: contrastReading.maximum)
                }
                if let volumeReading {
                    state.volumeMaximum = volumeReading.maximum
                    let normalizedVol = Self.normalizedPercent(rawValue: volumeReading.current, maximum: volumeReading.maximum)
                    state.volume = normalizedVol
                    if normalizedVol > 0 {
                        nextLastNonZeroVolumes[monitor.stableKey] = normalizedVol
                    }
                }
                if let inputReading,
                   let preset = DisplayInputSourcePreset(rawValue: UInt16(clamping: inputReading.current & 0xFF)) {
                    state.inputSource = preset
                }
                nextStatesByKey[monitor.stableKey] = state
            }
        case let .unavailableFallbackToSoftware(reason):
            for monitor in externalMonitors {
                var unavailable = nextStatesByKey[monitor.stableKey] ?? stateForDisplay(monitor.stableKey)
                unavailable.ddcSupported = false
                unavailable.ddcStatusReason = reason
                nextStatesByKey[monitor.stableKey] = unavailable
            }
        }

        guard !Task.isCancelled, probeGeneration == myGeneration else { return }
        ddcKeyByMonitorKey = nextDDCKeyByMonitorKey
        statesByDisplayKey = nextStatesByKey
        lastNonZeroVolumeByDisplayKey = nextLastNonZeroVolumes
        let supportedSnapshot = nextSupportedKeys
        ddcSupportedMonitorKeysLock.withLock { $0 = supportedSnapshot }
        refreshConnectedDisplayStates()
    }

    public func setBrightness(_ value: Int, forDisplayKey displayKey: String, showHUD: Bool = false) {
        let clamped = min(max(0, value), 100)
        var state = stateForDisplay(displayKey)
        state.brightness = clamped
        statesByDisplayKey[displayKey] = state

        let monitor = monitorManager.connectedMonitors().first { $0.stableKey == displayKey }
        if state.ddcSupported, let ddcKey = ddcKeyByMonitorKey[displayKey] {
            let maxVal = state.brightnessMaximum
            let scaled = Self.scaledHardwareValue(percent: clamped, maximum: maxVal)
            enqueueOrderedHardwareWrite(feature: .brightness, ddcKey: ddcKey, value: scaled, maximum: maxVal)
            if showHUD {
                hudController.showLevel(
                    displayName: monitor?.displayName ?? displayKey,
                    kind: .brightness,
                    percentage: clamped,
                    targetScreenFrame: monitor?.appKitVisibleFrame,
                    language: languageProvider()
                )
            }
        } else {
            // Automatic smooth software dimming fallback when DDC/CI is unavailable
            let fallbackDim = (1.0 - Double(clamped) / 100.0) * PerDisplayControlPreferenceRecord.maxSoftwareDimOpacity
            setSoftwareDimOpacity(fallbackDim, forDisplayKey: displayKey)
            if showHUD {
                hudController.showLevel(
                    displayName: monitor?.displayName ?? displayKey,
                    kind: .softwareDim,
                    percentage: clamped,
                    targetScreenFrame: monitor?.appKitVisibleFrame,
                    language: languageProvider()
                )
            }
            return
        }
        onStateChanged?()
    }

    public func setContrast(_ value: Int, forDisplayKey displayKey: String) {
        let clamped = min(max(0, value), 100)
        var state = stateForDisplay(displayKey)
        state.contrast = clamped
        statesByDisplayKey[displayKey] = state

        var pref = configuration.preference(forDisplayKey: displayKey)
        pref.lastKnownContrast = clamped
        configuration.perDisplayPreferences[displayKey] = pref
        persistConfigurationFailSoft()

        if state.ddcSupported, let ddcKey = ddcKeyByMonitorKey[displayKey] {
            let maxVal = state.contrastMaximum
            let scaled = Self.scaledHardwareValue(percent: clamped, maximum: maxVal)
            enqueueOrderedHardwareWrite(feature: .contrast, ddcKey: ddcKey, value: scaled, maximum: maxVal)
        }
        onStateChanged?()
    }

    public func setSpeakerVolume(_ value: Int, forDisplayKey displayKey: String, showHUD: Bool = false) {
        let clamped = min(max(0, value), 100)
        var state = stateForDisplay(displayKey)
        state.volume = clamped
        statesByDisplayKey[displayKey] = state
        if clamped > 0 {
            lastNonZeroVolumeByDisplayKey[displayKey] = clamped
        }

        var pref = configuration.preference(forDisplayKey: displayKey)
        pref.lastKnownVolume = clamped
        configuration.perDisplayPreferences[displayKey] = pref
        persistConfigurationFailSoft()

        if state.ddcSupported, let ddcKey = ddcKeyByMonitorKey[displayKey] {
            let maxVal = state.volumeMaximum
            let scaled = Self.scaledHardwareValue(percent: clamped, maximum: maxVal)
            enqueueOrderedHardwareWrite(feature: .speakerVolume, ddcKey: ddcKey, value: scaled, maximum: maxVal)
        }
        if showHUD {
            let monitor = monitorManager.connectedMonitors().first { $0.stableKey == displayKey }
            hudController.showLevel(
                displayName: monitor?.displayName ?? displayKey,
                kind: clamped == 0 ? .muted : .volume,
                percentage: clamped,
                targetScreenFrame: monitor?.appKitVisibleFrame,
                language: languageProvider()
            )
        }
        onStateChanged?()
    }

    public func toggleSpeakerMute(forDisplayKey displayKey: String, showHUD: Bool = true) {
        let current = stateForDisplay(displayKey).volume
        if current > 0 {
            lastNonZeroVolumeByDisplayKey[displayKey] = current
            setSpeakerVolume(0, forDisplayKey: displayKey, showHUD: showHUD)
        } else {
            let restored = max(10, lastNonZeroVolumeByDisplayKey[displayKey] ?? 50)
            setSpeakerVolume(restored, forDisplayKey: displayKey, showHUD: showHUD)
        }
    }

    public func setInputSource(_ preset: DisplayInputSourcePreset, forDisplayKey displayKey: String) {
        var state = stateForDisplay(displayKey)
        state.inputSource = preset
        statesByDisplayKey[displayKey] = state

        var pref = configuration.preference(forDisplayKey: displayKey)
        pref.lastInputSourceCode = preset.rawValue
        configuration.perDisplayPreferences[displayKey] = pref
        persistConfigurationFailSoft()

        if state.ddcSupported, let ddcKey = ddcKeyByMonitorKey[displayKey] {
            enqueueOrderedHardwareWrite(feature: .inputSource, ddcKey: ddcKey, value: Int(preset.rawValue), maximum: 0xFFFF)
            let monitor = monitorManager.connectedMonitors().first { $0.stableKey == displayKey }
            let lang = languageProvider()
            hudController.showLevel(
                displayName: monitor?.displayName ?? displayKey,
                kind: .inputSource,
                percentage: 100,
                detailText: L10n.string(preset.localizationKey, language: lang),
                targetScreenFrame: monitor?.appKitVisibleFrame,
                language: lang
            )
        }
        onStateChanged?()
    }

    // MARK: - Software Dimming & Warm Eye-Care Presets

    public func setSoftwareDimOpacity(_ opacity: Double, forDisplayKey displayKey: String) {
        var pref = configuration.preference(forDisplayKey: displayKey)
        pref.softwareDimOpacity = opacity
        configuration.perDisplayPreferences[displayKey] = pref

        var state = stateForDisplay(displayKey)
        state.softwareDimOpacity = pref.softwareDimOpacity
        statesByDisplayKey[displayKey] = state

        persistConfigurationFailSoft()
        applyPerDisplayOverlays()
        onStateChanged?()
    }

    public func setWarmPreset(_ preset: DisplayWarmPreset, forDisplayKey displayKey: String) {
        var pref = configuration.preference(forDisplayKey: displayKey)
        pref.applyWarmPreset(preset)
        configuration.perDisplayPreferences[displayKey] = pref

        var state = stateForDisplay(displayKey)
        state.warmPreset = pref.warmPreset
        state.warmTintOpacity = pref.warmTintOpacity
        state.softwareDimOpacity = pref.softwareDimOpacity
        statesByDisplayKey[displayKey] = state

        persistConfigurationFailSoft()
        applyPerDisplayOverlays()
        onStateChanged?()
    }

    // MARK: - Resolution Switching (15s Auto-Revert) & Reconnect Arrangement Protection

    @discardableResult
    public func applyResolutionMode(
        _ mode: DisplayResolutionPresetRecord,
        forDisplayKey displayKey: String
    ) -> DisplayModeApplyToken? {
        guard let monitor = monitorManager.connectedMonitors().first(where: { $0.stableKey == displayKey }) else {
            return nil
        }
        var taggedMode = mode
        taggedMode.displayKey = displayKey
        guard let token = revertManager.applyMode(taggedMode, displayID: monitor.displayID) else {
            return nil
        }
        refreshConnectedDisplayStates()
        onStateChanged?()
        return token
    }

    public func confirmPendingResolutionMode() {
        guard let confirmed = revertManager.confirmPendingMode() else { return }
        hudController.dismissResolutionRevertHUD()
        if let monitor = monitorManager.connectedMonitors().first(where: { $0.stableKey == confirmed.displayKey }) {
            configuration.savedArrangements[confirmed.displayKey] = SavedDisplayArrangementRecord(
                displayKey: confirmed.displayKey,
                originX: Int(monitor.frame.origin.x.rounded()),
                originY: Int(monitor.frame.origin.y.rounded()),
                preferredResolution: confirmed.appliedMode,
                updatedAt: Date()
            )
            syncSavedArrangementsSnapshot()
            persistConfigurationFailSoft()
        }
        refreshConnectedDisplayStates()
        onStateChanged?()
    }

    public func revertPendingResolutionMode() {
        _ = revertManager.revertPendingModeNow()
        hudController.dismissResolutionRevertHUD()
        refreshConnectedDisplayStates()
        onStateChanged?()
    }

    public func setNativeKeyTakeoverEnabled(_ enabled: Bool) {
        configuration.nativeKeyTakeoverEnabled = enabled
        eventTapThread?.setNativeKeyTakeoverEnabled(enabled)
        persistConfigurationFailSoft()
        onStateChanged?()
    }

    public func setRestoreLayoutOnReconnect(_ enabled: Bool) {
        configuration.restoreLayoutOnReconnect = enabled
        monitorManager.setRestoreLayoutOnReconnect(enabled)
        persistConfigurationFailSoft()
        onStateChanged?()
    }

    public func saveCurrentArrangements() {
        let now = Date()
        for monitor in monitorManager.connectedMonitors() where !monitor.isMirrored {
            let currentMode = modeController.currentMode(forDisplayID: monitor.displayID)
            configuration.savedArrangements[monitor.stableKey] = SavedDisplayArrangementRecord(
                displayKey: monitor.stableKey,
                originX: Int(monitor.frame.origin.x.rounded()),
                originY: Int(monitor.frame.origin.y.rounded()),
                preferredResolution: currentMode,
                updatedAt: now
            )
        }
        syncSavedArrangementsSnapshot()
        persistConfigurationFailSoft()
        onStateChanged?()
    }

    /// Synchronously persists and applies a validated Display Control configuration snapshot
    /// (used by SettingsBackup import/rollback and reset-to-defaults).
    public func applyConfiguration(_ rawConfig: DisplayControlConfigurationRecord) throws {
        let sanitized = DisplayControlConfigurationRecord(
            schemaVersion: rawConfig.schemaVersion,
            nativeKeyTakeoverEnabled: rawConfig.nativeKeyTakeoverEnabled,
            restoreLayoutOnReconnect: rawConfig.restoreLayoutOnReconnect,
            perDisplayPreferences: rawConfig.perDisplayPreferences,
            savedArrangements: rawConfig.savedArrangements
        )
        try store.saveConfiguration(sanitized)
        configuration = sanitized
        lastLoadWarning = nil
        syncSavedArrangementsSnapshot()
        monitorManager.setRestoreLayoutOnReconnect(configuration.restoreLayoutOnReconnect)
        eventTapThread?.setNativeKeyTakeoverEnabled(configuration.nativeKeyTakeoverEnabled)

        var refreshedStates: [String: SettingsViewModel.ExternalDisplayControlMonitorState] = [:]
        for monitor in monitorManager.connectedMonitors() {
            let existing = statesByDisplayKey[monitor.stableKey]
            let pref = configuration.preference(forDisplayKey: monitor.stableKey)
            refreshedStates[monitor.stableKey] = SettingsViewModel.ExternalDisplayControlMonitorState(
                displayKey: monitor.stableKey,
                ddcSupported: existing?.ddcSupported ?? false,
                ddcStatusReason: existing?.ddcStatusReason,
                brightness: existing?.brightness ?? 75,
                brightnessMaximum: existing?.brightnessMaximum ?? 100,
                contrast: pref.lastKnownContrast ?? existing?.contrast ?? 75,
                contrastMaximum: existing?.contrastMaximum ?? 100,
                volume: pref.lastKnownVolume ?? existing?.volume ?? 50,
                volumeMaximum: existing?.volumeMaximum ?? 100,
                inputSource: pref.lastInputSourceCode.flatMap(DisplayInputSourcePreset.init(rawValue:)),
                softwareDimOpacity: pref.softwareDimOpacity,
                warmPreset: pref.warmPreset,
                warmTintOpacity: pref.warmTintOpacity,
                availableModes: modeController.availableModes(forDisplayID: monitor.displayID),
                currentMode: modeController.currentMode(forDisplayID: monitor.displayID)
            )
        }
        statesByDisplayKey = refreshedStates
        applyPerDisplayOverlays()
        onStateChanged?()
    }

    // MARK: - Media Key Step Routing

    public func handleSystemMediaKey(_ event: SystemDefinedKeyEvent, targetMonitor: MonitorSnapshot) {
        guard event.isKeyDown else { return }
        let step = 6
        let state = stateForDisplay(targetMonitor.stableKey)
        switch event.key {
        case .brightnessUp:
            if state.ddcSupported {
                setBrightness(state.brightness + step, forDisplayKey: targetMonitor.stableKey, showHUD: true)
            } else {
                let nextDim = max(0.0, state.softwareDimOpacity - 0.06)
                setSoftwareDimOpacity(nextDim, forDisplayKey: targetMonitor.stableKey)
                let perceivedPct = Int(((1.0 - nextDim / PerDisplayControlPreferenceRecord.maxSoftwareDimOpacity) * 100.0).rounded())
                hudController.showLevel(
                    displayName: targetMonitor.displayName,
                    kind: .softwareDim,
                    percentage: perceivedPct,
                    targetScreenFrame: targetMonitor.appKitVisibleFrame,
                    language: languageProvider()
                )
            }
        case .brightnessDown:
            if state.ddcSupported {
                setBrightness(state.brightness - step, forDisplayKey: targetMonitor.stableKey, showHUD: true)
            } else {
                let nextDim = min(PerDisplayControlPreferenceRecord.maxSoftwareDimOpacity, state.softwareDimOpacity + 0.06)
                setSoftwareDimOpacity(nextDim, forDisplayKey: targetMonitor.stableKey)
                let perceivedPct = Int(((1.0 - nextDim / PerDisplayControlPreferenceRecord.maxSoftwareDimOpacity) * 100.0).rounded())
                hudController.showLevel(
                    displayName: targetMonitor.displayName,
                    kind: .softwareDim,
                    percentage: perceivedPct,
                    targetScreenFrame: targetMonitor.appKitVisibleFrame,
                    language: languageProvider()
                )
            }
        case .soundUp:
            setSpeakerVolume(state.volume + step, forDisplayKey: targetMonitor.stableKey, showHUD: true)
        case .soundDown:
            setSpeakerVolume(state.volume - step, forDisplayKey: targetMonitor.stableKey, showHUD: true)
        case .soundMute:
            guard !event.isAutoRepeat else { return }
            toggleSpeakerMute(forDisplayKey: targetMonitor.stableKey, showHUD: true)
        }
    }

    // MARK: - Private Helpers

    private func wireInternalCallbacks() {
        revertManager.onStateChanged = { [weak self] token, remaining in
            guard let self else { return }
            if let token {
                let monitor = self.monitorManager.connectedMonitors().first { $0.stableKey == token.displayKey }
                self.hudController.showResolutionRevert(
                    displayName: monitor?.displayName ?? token.displayKey,
                    resolutionLabel: token.appliedMode.label,
                    remainingSeconds: remaining,
                    targetScreenFrame: monitor?.appKitVisibleFrame,
                    language: self.languageProvider()
                )
            } else {
                self.hudController.dismissResolutionRevertHUD()
            }
            self.onStateChanged?()
        }
        revertManager.onDidAutoRevert = { [weak self] _, _ in
            guard let self else { return }
            self.refreshConnectedDisplayStates()
            self.onStateChanged?()
        }
        hudController.onConfirmResolution = { [weak self] in
            self?.confirmPendingResolutionMode()
        }
        hudController.onRevertResolution = { [weak self] in
            self?.revertPendingResolutionMode()
        }
    }

    private func installEventTapMediaKeyHandler() {
        guard let eventTapThread else { return }
        let monitorManagerRef = monitorManager
        let ddcSupportedLock = ddcSupportedMonitorKeysLock
        eventTapThread.setSystemMediaKeyHandler { [weak self] event in
            // Preserve macOS modified media-key shortcuts (e.g. Option+Brightness/Volume -> System Settings).
            guard event.modifiers.isEmpty else { return .passThrough }

            let monitors = monitorManagerRef.connectedMonitors()
            let externalMonitors = monitors.filter { !$0.isBuiltIn && !$0.isMirrored }
            guard !externalMonitors.isEmpty else { return .passThrough }

            let target: MonitorSnapshot?
            if let underCursor = monitorManagerRef.monitor(containingCGPoint: event.mouseLocation) {
                target = underCursor.isBuiltIn ? nil : underCursor
            } else {
                target = externalMonitors.first
            }
            guard let resolvedTarget = target else { return .passThrough }

            // Volume/mute keys pass through to macOS audio unless the targeted external monitor supports DDC/CI.
            let isAudioKey = (event.key == .soundUp || event.key == .soundDown || event.key == .soundMute)
            if isAudioKey {
                let hasDDC = ddcSupportedLock.withLock { $0.contains(resolvedTarget.stableKey) }
                guard hasDDC else { return .passThrough }
            }

            if event.isKeyDown {
                Task { @MainActor [weak self] in
                    guard let self, self.configuration.nativeKeyTakeoverEnabled else { return }
                    self.handleSystemMediaKey(event, targetMonitor: resolvedTarget)
                }
            }
            return .consume
        }
    }

    private func stateForDisplay(_ displayKey: String) -> SettingsViewModel.ExternalDisplayControlMonitorState {
        if let existing = statesByDisplayKey[displayKey] {
            return existing
        }
        let pref = configuration.preference(forDisplayKey: displayKey)
        return SettingsViewModel.ExternalDisplayControlMonitorState(
            displayKey: displayKey,
            contrast: pref.lastKnownContrast ?? 75,
            volume: pref.lastKnownVolume ?? 50,
            inputSource: pref.lastInputSourceCode.flatMap(DisplayInputSourcePreset.init(rawValue:)),
            softwareDimOpacity: pref.softwareDimOpacity,
            warmPreset: pref.warmPreset,
            warmTintOpacity: pref.warmTintOpacity
        )
    }

    private func refreshConnectedDisplayStates() {
        let monitors = monitorManager.connectedMonitors()
        for monitor in monitors {
            var state = stateForDisplay(monitor.stableKey)
            let pref = configuration.preference(forDisplayKey: monitor.stableKey)
            state.softwareDimOpacity = pref.softwareDimOpacity
            state.warmPreset = pref.warmPreset
            state.warmTintOpacity = pref.warmTintOpacity
            state.availableModes = modeController.availableModes(forDisplayID: monitor.displayID)
            state.currentMode = modeController.currentMode(forDisplayID: monitor.displayID)
            statesByDisplayKey[monitor.stableKey] = state
        }
    }

    private func applyPerDisplayOverlays() {
        let monitors = monitorManager.connectedMonitors().filter { !$0.isMirrored }
        guard !monitors.isEmpty else {
            warmTintOverlayController.clearPerDisplayOverrides()
            return
        }
        let specs: [DisplayVeilOverlaySpec] = monitors.map { monitor in
            let pref = configuration.preference(forDisplayKey: monitor.stableKey)
            return DisplayVeilOverlaySpec(preference: pref, frame: monitor.appKitFrame)
        }
        let anyActive = specs.contains { $0.softwareDimOpacity > 0.005 || $0.warmTintOpacity > 0.005 }
        if anyActive {
            warmTintOverlayController.updatePerDisplay(specs)
        } else {
            warmTintOverlayController.clearPerDisplayOverrides()
        }
    }

    private func syncSavedArrangementsSnapshot() {
        let values = Array(configuration.savedArrangements.values)
        savedArrangementsLock.withLock { $0 = values }
    }

    private func enqueueOrderedHardwareWrite(
        feature: DisplayVCPFeature,
        ddcKey: String,
        value: Int,
        maximum: Int
    ) {
        let tokenKey = "\(ddcKey)#\(feature.rawValue)"
        latestFeatureTargetByKey[tokenKey] = (value, maximum)
        pendingHardwareWriteTasks[tokenKey]?.cancel()
        pendingHardwareWriteTasks[tokenKey] = Task { @MainActor [weak self, hardwareController] in
            guard let self, !Task.isCancelled, let latest = self.latestFeatureTargetByKey[tokenKey] else { return }
            if feature == .inputSource {
                _ = await hardwareController.setInputSource(displayKey: ddcKey, code: UInt16(clamping: latest.value))
            } else {
                _ = await hardwareController.setFeature(feature, displayKey: ddcKey, value: latest.value, maximum: latest.maximum)
            }
        }
    }

    private func persistConfigurationFailSoft() {
        do {
            try store.saveConfiguration(configuration)
        } catch {
            OpenStageLog.display.warning("DisplayControlStore save failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - Minimal AppContainer Wiring Extension

extension AppContainer {
    func wireDisplayControlCallbacks() {
        let coordinator = displayControlCoordinator
        let vm = settingsViewModel

        coordinator.onStateChanged = { [weak vm, weak coordinator] in
            guard let vm, let coordinator else { return }
            vm.displayControlConfig = coordinator.configuration
            vm.displayControlStatesByKey = coordinator.statesByDisplayKey
            vm.pendingDisplayModeRevertToken = coordinator.revertManager.pendingToken
            vm.pendingDisplayModeRevertSeconds = coordinator.revertManager.remainingSeconds
            vm.displayControlWarningMessage = coordinator.lastLoadWarning
            vm.isProbingExternalDisplays = coordinator.isProbingExternalDisplays
        }

        vm.onDisplayControlRefreshRequested = { [weak coordinator] in
            await coordinator?.refreshExternalDisplaysFromUI()
        }
        vm.onDisplayControlBrightnessChanged = { [weak coordinator] displayKey, value in
            coordinator?.setBrightness(value, forDisplayKey: displayKey)
        }
        vm.onDisplayControlContrastChanged = { [weak coordinator] displayKey, value in
            coordinator?.setContrast(value, forDisplayKey: displayKey)
        }
        vm.onDisplayControlVolumeChanged = { [weak coordinator] displayKey, value in
            coordinator?.setSpeakerVolume(value, forDisplayKey: displayKey)
        }
        vm.onDisplayControlInputSourceSelected = { [weak coordinator] displayKey, preset in
            coordinator?.setInputSource(preset, forDisplayKey: displayKey)
        }
        vm.onDisplayControlSoftwareDimChanged = { [weak coordinator] displayKey, opacity in
            coordinator?.setSoftwareDimOpacity(opacity, forDisplayKey: displayKey)
        }
        vm.onDisplayControlWarmPresetSelected = { [weak coordinator] displayKey, preset in
            coordinator?.setWarmPreset(preset, forDisplayKey: displayKey)
        }
        vm.onDisplayControlResolutionSelected = { [weak coordinator] displayKey, mode in
            _ = coordinator?.applyResolutionMode(mode, forDisplayKey: displayKey)
        }
        vm.onDisplayControlConfirmResolution = { [weak coordinator] in
            coordinator?.confirmPendingResolutionMode()
        }
        vm.onDisplayControlRevertResolution = { [weak coordinator] in
            coordinator?.revertPendingResolutionMode()
        }
        vm.onDisplayControlKeyTakeoverChanged = { [weak coordinator] enabled in
            coordinator?.setNativeKeyTakeoverEnabled(enabled)
        }
        vm.onDisplayControlRestoreLayoutOnReconnectChanged = { [weak coordinator] enabled in
            coordinator?.setRestoreLayoutOnReconnect(enabled)
        }
        vm.onDisplayControlSaveArrangementRequested = { [weak coordinator] in
            coordinator?.saveCurrentArrangements()
        }
    }
}
