import AppKit
import CoreGraphics
import Foundation
import os
@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import SwiftUI
import Testing

@MainActor
private func countGlassViews(in view: NSView?) -> Int {
    guard let view else { return 0 }
    var count = (view is SystemGlassView) ? 1 : 0
    for child in view.subviews {
        count += countGlassViews(in: child)
    }
    return count
}

@MainActor
private func waitUntil(
    timeout: Duration = .seconds(2),
    pollInterval: Duration = .milliseconds(15),
    _ condition: @MainActor () -> Bool
) async {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !condition() && ContinuousClock.now < deadline {
        try? await Task.sleep(for: pollInterval)
    }
}

@Suite("Feature 005 Wave 2 — External Display Control, Resolution Auto-Revert & Anti-Drift Tests", .serialized)
struct ExternalDisplayControlTests {

    // MARK: - 1. DDC/CI Packet Codec (0x10 / 0x12 / 0x62 / 0x60)

    @Test("DisplayDDCPacketCodec encodes VCP 0x10, 0x12, 0x62, 0x60 packets with XOR checksums and rejects malformed replies")
    func ddcPacketCodecAllFeaturesAndValidation() {
        #expect(DisplayVCPFeature.brightness.rawValue == 0x10)
        #expect(DisplayVCPFeature.contrast.rawValue == 0x12)
        #expect(DisplayVCPFeature.speakerVolume.rawValue == 0x62)
        #expect(DisplayVCPFeature.inputSource.rawValue == 0x60)

        for feature in DisplayVCPFeature.allCases {
            let getPacket = DisplayDDCPacketCodec.buildGetVCPPacket(feature: feature)
            let expectedGetChecksum = [UInt8(0x6E), 0x51, 0x82, 0x01, feature.rawValue].reduce(0, ^)
            #expect(getPacket == [0x82, 0x01, feature.rawValue, expectedGetChecksum])

            let setPacket = DisplayDDCPacketCodec.buildSetVCPPacket(feature: feature, value: 42, maximum: 100)
            let expectedSetChecksum = [UInt8(0x6E), 0x51, 0x84, 0x03, feature.rawValue, 0x00, 42].reduce(0, ^)
            #expect(setPacket == [0x84, 0x03, feature.rawValue, 0x00, 42, expectedSetChecksum])

            // Valid reply roundtrip for every feature
            let replyBody: [UInt8] = [0x6E, 0x88, 0x02, 0x00, feature.rawValue, 0x00, 0x00, 0x64, 0x00, 42]
            let replyChecksum = replyBody.reduce(UInt8(0x50), ^)
            let decoded = DisplayDDCPacketCodec.decodeVCPReply(replyBody + [replyChecksum], expectedFeature: feature)
            #expect(decoded?.current == 42)
            #expect(decoded?.maximum == 100)

            // Reject corrupted checksum
            let badChecksumReply = replyBody + [replyChecksum ^ 0xFF]
            #expect(DisplayDDCPacketCodec.decodeVCPReply(badChecksumReply, expectedFeature: feature) == nil)
        }

        // Input source preset packets (USB-C = 0x1B, HDMI1 = 0x11, DP1 = 0x0F)
        let usbCPacket = DisplayDDCPacketCodec.buildSetInputSourcePacket(code: DisplayInputSourcePreset.usbC.rawValue)
        let expectedUSBC = [UInt8(0x6E), 0x51, 0x84, 0x03, 0x60, 0x00, 0x1B].reduce(0, ^)
        #expect(usbCPacket == [0x84, 0x03, 0x60, 0x00, 0x1B, expectedUSBC])

        // Reject wrong VCP code, non-zero result code, short buffer, and zero max
        let contrastBody: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x12, 0x00, 0x00, 0x64, 0x00, 55]
        let contrastReply = contrastBody + [contrastBody.reduce(UInt8(0x50), ^)]
        #expect(DisplayDDCPacketCodec.decodeVCPReply(contrastReply, expectedFeature: .speakerVolume) == nil)
        #expect(DisplayDDCPacketCodec.decodeVCPReply(Array(contrastReply.prefix(9)), expectedFeature: .contrast) == nil)

        let errorBody: [UInt8] = [0x6E, 0x88, 0x02, 0x01, 0x12, 0x00, 0x00, 0x64, 0x00, 55]
        let errorReply = errorBody + [errorBody.reduce(UInt8(0x50), ^)]
        #expect(DisplayDDCPacketCodec.decodeVCPReply(errorReply, expectedFeature: .contrast) == nil)

        let zeroMaxBody: [UInt8] = [0x6E, 0x88, 0x02, 0x00, 0x12, 0x00, 0x00, 0x00, 0x00, 0x00]
        let zeroMaxReply = zeroMaxBody + [zeroMaxBody.reduce(UInt8(0x50), ^)]
        #expect(DisplayDDCPacketCodec.decodeVCPReply(zeroMaxReply, expectedFeature: .contrast) == nil)
    }

    // MARK: - 2. 120ms Trailing Write Debounce & Hardware Controller Conformance

    @Test("120ms trailing write debounce coalesces rapid updates per (displayKey, feature) off MainActor")
    func ddcTrailingWriteDebounceCoalescing() async {
        let controller = RecordingDisplayHardwareController(
            initialReadings: [
                "dcp-dell": DisplayBrightnessReading(displayKey: "dcp-dell", displayName: "DELL U2725QE", current: 70, maximum: 100)
            ],
            debounceMilliseconds: 120
        )

        #expect(LiveDisplayDDCBridge.defaultWriteDebounceMilliseconds == 120)

        // Rapid sequential slider updates for brightness and contrast within the 120ms trailing window
        var tasks: [Task<Bool, Never>] = []
        for value in [10, 25, 40, 65] {
            tasks.append(Task { await controller.setFeature(.brightness, displayKey: "dcp-dell", value: value, maximum: 100) })
            try? await Task.sleep(for: .milliseconds(12))
        }
        for value in [50, 78] {
            tasks.append(Task { await controller.setFeature(.contrast, displayKey: "dcp-dell", value: value, maximum: 100) })
            try? await Task.sleep(for: .milliseconds(12))
        }

        var results: [Bool] = []
        for task in tasks {
            results.append(await task.value)
        }
        #expect(results.allSatisfy { $0 == true })

        let writes = controller.recordedWrites
        let brightnessWrites = writes.filter { $0.displayKey == "dcp-dell" && $0.feature == .brightness }
        let contrastWrites = writes.filter { $0.displayKey == "dcp-dell" && $0.feature == .contrast }
        #expect(brightnessWrites.count == 1)
        #expect(brightnessWrites.first?.value == 65)
        #expect(contrastWrites.count == 1)
        #expect(contrastWrites.first?.value == 78)
        #expect(writes.allSatisfy { $0.executedOnMainThread == false })

        // Verify input source write & NoOp conformance
        let switched = await controller.setInputSource(displayKey: "dcp-dell", code: DisplayInputSourcePreset.displayPort1.rawValue)
        #expect(switched == true)
        #expect(controller.recordedWrites.last?.feature == .inputSource)
        #expect(controller.recordedWrites.last?.value == Int(DisplayInputSourcePreset.displayPort1.rawValue))

        let noop = NoOpDisplayBrightnessController()
        #expect(await noop.readFeature(.contrast, displayKey: "dcp-dell") == nil)
        #expect(await noop.setFeature(.speakerVolume, displayKey: "dcp-dell", value: 50, maximum: 100) == false)
        #expect(await noop.setInputSource(displayKey: "dcp-dell", code: DisplayInputSourcePreset.hdmi1.rawValue) == false)
    }

    // MARK: - 3. DisplayControlRecords Clamping & DisplayControlStore Corrupt Quarantine

    @Test("DisplayControlRecords decode backward-compatibly, clamp dimming/warmth bounds, and DisplayControlStore quarantines corrupt JSON")
    func persistenceRecordsClampingAndCorruptQuarantine() throws {
        // Warm preset exact defaults per data-model.md
        #expect(DisplayWarmPreset.daylight.softwareDimOpacity == 0.0)
        #expect(DisplayWarmPreset.daylight.warmTintOpacity == 0.0)
        #expect(DisplayWarmPreset.eveningWarm.softwareDimOpacity == 0.12)
        #expect(DisplayWarmPreset.eveningWarm.warmTintOpacity == 0.22)
        #expect(DisplayWarmPreset.nightCandle.softwareDimOpacity == 0.35)
        #expect(DisplayWarmPreset.nightCandle.warmTintOpacity == 0.42)

        // Backward-compatible partial JSON decoding
        let minimalJSON = Data("{\"schemaVersion\": 1}".utf8)
        let decoded = try JSONDecoder().decode(DisplayControlConfigurationRecord.self, from: minimalJSON)
        #expect(decoded.schemaVersion == 1)
        #expect(decoded.nativeKeyTakeoverEnabled == false)
        #expect(decoded.restoreLayoutOnReconnect == true)
        #expect(decoded.perDisplayPreferences.isEmpty)
        #expect(decoded.savedArrangements.isEmpty)

        // Extreme out-of-range JSON values clamp cleanly
        let extremeJSON = Data("""
        {
          "displayKey": "dell-27",
          "softwareDimOpacity": 0.99,
          "warmPreset": "nightCandle",
          "warmTintOpacity": 0.95,
          "lastKnownContrast": 200,
          "lastKnownVolume": -25
        }
        """.utf8)
        var pref = try JSONDecoder().decode(PerDisplayControlPreferenceRecord.self, from: extremeJSON)
        #expect(pref.softwareDimOpacity == 0.75)
        #expect(pref.warmTintOpacity == 0.55)
        #expect(pref.lastKnownContrast == 100)
        #expect(pref.lastKnownVolume == 0)

        // Mutation clamping
        pref.softwareDimOpacity = -0.4
        #expect(pref.softwareDimOpacity == 0.0)
        pref.softwareDimOpacity = 0.92
        #expect(pref.softwareDimOpacity == 0.75)
        pref.warmTintOpacity = 0.88
        #expect(pref.warmTintOpacity == 0.55)

        // Atomic save + roundtrip + corrupt JSON quarantine fail-open
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-display-store-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = AppSupportPaths(rootURL: root)
        #expect(paths.displayControlConfigURL.lastPathComponent == "display-control-config.json")
        let store = DisplayControlStore(paths: paths, durableFile: DurableFile(useFullFsync: false))

        var saved = DisplayControlConfigurationRecord.default
        saved.nativeKeyTakeoverEnabled = true
        saved.restoreLayoutOnReconnect = false
        saved.perDisplayPreferences["dell-27"] = pref
        try store.saveConfiguration(saved)

        let loaded = store.loadConfiguration()
        #expect(loaded.quarantinedURL == nil)
        #expect(loaded.configuration == saved)

        // Corrupt the JSON on disk and verify quarantine fail-open
        try Data("{corrupt-json".utf8).write(to: paths.displayControlConfigURL)
        let recovered = store.loadConfiguration()
        #expect(recovered.configuration == .default)
        #expect(recovered.quarantinedURL != nil)
        #expect(recovered.quarantinedURL?.lastPathComponent.contains(".corrupt") == true)
        #expect(recovered.warning != nil)
    }

    // MARK: - 4. DisplayModeController, 15s Auto-Revert & MonitorManager Reconnect Restoration

    @Test("DisplayModeController filters usable HiDPI modes, reverts unconfirmed switches after timeout, cancels on confirm, and MonitorManager restores layout on reconnect")
    @MainActor
    func displayModeFilteringAutoRevertAndReconnectRestore() async throws {
        let mode4K = DisplayResolutionPresetRecord(
            displayKey: "ext-1",
            label: "1920×1080 HiDPI 120Hz",
            logicalWidth: 1920,
            logicalHeight: 1080,
            pixelWidth: 3840,
            pixelHeight: 2160,
            refreshRateHz: 120,
            isHiDPI: true
        )
        let mode1440 = DisplayResolutionPresetRecord(
            displayKey: "ext-1",
            label: "2560×1440 HiDPI 120Hz",
            logicalWidth: 2560,
            logicalHeight: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            refreshRateHz: 120,
            isHiDPI: true
        )
        let mode1440LowHz = DisplayResolutionPresetRecord(
            displayKey: "ext-1",
            label: "2560×1440 HiDPI 60Hz",
            logicalWidth: 2560,
            logicalHeight: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            refreshRateHz: 60,
            isHiDPI: true
        )
        let tinyLegacy = DisplayResolutionPresetRecord(
            displayKey: "ext-1",
            label: "640×480 60Hz",
            logicalWidth: 640,
            logicalHeight: 480,
            pixelWidth: 640,
            pixelHeight: 480,
            refreshRateHz: 60,
            isHiDPI: false
        )

        // Filtering deduplicates duplicate logical/HiDPI modes keeping higher refresh rate & dropping tiny modes
        let filtered = LiveDisplayModeController.filterUsableModes([tinyLegacy, mode1440LowHz, mode4K, mode1440])
        #expect(filtered.count == 2)
        #expect(filtered[0] == mode1440)
        #expect(filtered[1] == mode4K)

        let mockModeController = MockDisplayModeController(
            modesByDisplayID: [200: [mode1440, mode4K]],
            currentModeByDisplayID: [200: mode1440]
        )

        // Unconfirmed mode auto-reverts when timeout expires
        let revertManager = DisplayModeRevertManager(
            modeController: mockModeController,
            defaultRevertDuration: .milliseconds(80)
        )
        let autoRevertedBox = OSAllocatedUnfairLock<Bool>(initialState: false)
        revertManager.onDidAutoRevert = { _, succeeded in
            autoRevertedBox.withLock { $0 = succeeded }
        }

        let token = try #require(revertManager.applyMode(mode4K, displayID: 200))
        #expect(token.previousMode == mode1440)
        #expect(token.appliedMode == mode4K)
        #expect(Int(token.revertDeadline.timeIntervalSince(token.appliedAt).rounded()) == 15)
        #expect(mockModeController.currentMode(forDisplayID: 200) == mode4K)

        await waitUntil {
            autoRevertedBox.withLock { $0 }
                && revertManager.pendingToken == nil
                && mockModeController.revertCallCount == 1
        }
        #expect(autoRevertedBox.withLock { $0 } == true)
        #expect(revertManager.pendingToken == nil)
        #expect(mockModeController.currentMode(forDisplayID: 200) == mode1440)
        #expect(mockModeController.revertCallCount == 1)

        // Explicit confirm cancels auto-revert and keeps new mode
        let token2 = try #require(revertManager.applyMode(mode4K, displayID: 200))
        #expect(mockModeController.currentMode(forDisplayID: 200) == mode4K)
        let confirmed = revertManager.confirmPendingMode()
        #expect(confirmed == token2)
        #expect(revertManager.pendingToken == nil)

        try await Task.sleep(for: .milliseconds(150))
        #expect(mockModeController.currentMode(forDisplayID: 200) == mode4K)
        #expect(mockModeController.revertCallCount == 1)

        // MonitorManager reconnect arrangement restoration gated by restoreLayoutOnReconnect
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-reconnect-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppSupportPaths(rootURL: root)

        let mainDisplay = RawDisplayInfo(
            displayID: 100,
            localizedName: "Built-in Retina Display",
            appKitFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            primaryDisplayHeight: 982,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: true
        )
        let externalNormal = RawDisplayInfo(
            displayID: 200,
            localizedName: "DELL U2725QE",
            appKitFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 982,
            backingScaleFactor: 2.0,
            isMain: false,
            isBuiltIn: false
        )
        let externalDrifted = RawDisplayInfo(
            displayID: 200,
            localizedName: "DELL U2725QE",
            appKitFrame: CGRect(x: 1800, y: 120, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 1800, y: 120, width: 2560, height: 1415),
            primaryDisplayHeight: 982,
            backingScaleFactor: 2.0,
            isMain: false,
            isBuiltIn: false
        )

        final class MutableScreenReader: DisplayScreenReading, @unchecked Sendable {
            let lock = OSAllocatedUnfairLock<[RawDisplayInfo]>(initialState: [])
            func readDisplays() async -> [RawDisplayInfo] { lock.withLock { $0 } }
        }
        struct StaticSerialReader: DisplayHardwareSerialReading {
            func readFingerprint(for displayID: CGDirectDisplayID) -> DisplayFingerprint {
                DisplayFingerprint(
                    displayUUID: "UUID-\(displayID)",
                    hardwareSerial: "SER-\(displayID)",
                    vendorID: displayID == 100 ? 0x0610 : 0x10AC,
                    modelID: displayID
                )
            }
        }

        let reader = MutableScreenReader()
        reader.lock.withLock { $0 = [mainDisplay, externalNormal] }
        let monitorManager = MonitorManager(
            screenReader: reader,
            serialReader: StaticSerialReader(),
            nicknameStore: MonitorNicknameStore(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            spacingConfig: DisplaySpacingConfiguration(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            observeSystemEvents: false
        )
        _ = await monitorManager.refresh()
        let externalSnap = try #require(monitorManager.monitor(for: 200))

        let savedArrangements = [
            SavedDisplayArrangementRecord(
                displayKey: externalSnap.stableKey,
                originX: Int(externalSnap.frame.origin.x.rounded()),
                originY: Int(externalSnap.frame.origin.y.rounded()),
                preferredResolution: mode1440,
                updatedAt: Date()
            )
        ]
        monitorManager.configureReconnectArrangementRestoration(
            modeController: mockModeController,
            savedArrangementsProvider: { savedArrangements },
            restoreEnabled: true,
            cooldownSeconds: 0
        )

        // Disconnect then reconnect drifted -> arrangement restored automatically
        reader.lock.withLock { $0 = [mainDisplay] }
        _ = await monitorManager.refresh()
        reader.lock.withLock { $0 = [mainDisplay, externalDrifted] }
        _ = await monitorManager.refresh()
        #expect(monitorManager.reconnectArrangementRestoreCount == 1)
        #expect(mockModeController.appliedArrangementBatches.count == 1)
        #expect(mockModeController.appliedArrangementBatches.first?.first?.displayKey == externalSnap.stableKey)

        // Disabled toggle suppresses reconnect restoration
        monitorManager.setRestoreLayoutOnReconnect(false)
        reader.lock.withLock { $0 = [mainDisplay] }
        _ = await monitorManager.refresh()
        reader.lock.withLock { $0 = [mainDisplay, externalDrifted] }
        _ = await monitorManager.refresh()
        #expect(monitorManager.reconnectArrangementRestoreCount == 1)
    }

    // MARK: - 5. EventTapThread Opt-In NX_SYSDEFINED Key Takeover

    @Test("EventTapThread decodes NX_SYSDEFINED brightness/volume keys, intercepts only when opted in, and passes through after disable")
    func eventTapSystemDefinedKeyTakeover() {
        let tap = EventTapThread()
        #expect(tap.isNativeKeyTakeoverEnabled == false)

        func makeData1(key: SystemMediaKeyKind, isDown: Bool, isRepeat: Bool = false) -> Int {
            let state = isDown ? 0x0A : 0x0B
            let flags = (state << 8) | (isRepeat ? 0x01 : 0x00)
            return (key.rawValue << 16) | flags
        }

        let received = OSAllocatedUnfairLock<[SystemDefinedKeyEvent]>(initialState: [])
        tap.setSystemMediaKeyHandler { event in
            received.withLock { $0.append(event) }
            return .consume
        }

        // Disabled by default -> immediate passthrough
        let brightnessUpData = makeData1(key: .brightnessUp, isDown: true)
        #expect(tap.routeSystemDefinedEvent(subtype: 8, data1: brightnessUpData) == .passThrough)
        #expect(received.withLock { $0.isEmpty } == true)

        // Enable takeover -> intercepts brightness up/down & sound up/down/mute
        tap.setNativeKeyTakeoverEnabled(true)
        #expect(tap.isNativeKeyTakeoverEnabled == true)

        for key in SystemMediaKeyKind.allCases {
            let d1 = makeData1(key: key, isDown: true)
            #expect(tap.routeSystemDefinedEvent(subtype: 8, data1: d1) == .consume)
        }
        #expect(received.withLock { $0.map(\.key) } == SystemMediaKeyKind.allCases)
        #expect(received.withLock { $0.allSatisfy(\.isKeyDown) } == true)

        // Non-subtype-8 events always pass through untouched
        #expect(tap.routeSystemDefinedEvent(subtype: 7, data1: brightnessUpData) == .passThrough)

        // Disable (e.g. toggle off or Safe Recovery) -> immediate passthrough
        tap.setNativeKeyTakeoverEnabled(false)
        #expect(tap.routeSystemDefinedEvent(subtype: 8, data1: makeData1(key: .soundDown, isDown: true)) == .passThrough)
        #expect(received.withLock { $0.count } == SystemMediaKeyKind.allCases.count)
    }

    // MARK: - 6. CircadianWarmTintOverlayController Compositing & Single-Window Click-Through

    @Test("CircadianWarmTintOverlayController composites deep software dimming + warm preset in one click-through window per display without weakening Daily Rhythm warmth")
    @MainActor
    func warmTintAndDeepSoftwareDimmingCompositing() {
        let controller = CircadianWarmTintOverlayController(orderPanelsOnScreen: false)
        defer { controller.hide() }

        let f1 = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let f2 = CGRect(x: 1512, y: 0, width: 2560, height: 1440)

        // Backward-compatible update(opacity:displayFrames:)
        controller.update(opacity: 0.25, displayFrames: [f1, f2])
        #expect(controller.activeWindowCount == 2)
        #expect(controller.allWindowsIgnoreMouseEvents == true)
        #expect(controller.currentOpacity() == 0.25)

        // Per-display specs: display 1 is daylight + 0.60 deep dim, display 2 is nightCandle (0.42 warm) + 0.35 dim
        // Daily Rhythm circadian warmth (0.25) MUST NOT be weakened on display 1 (max(0.0, 0.25) == 0.25)
        // and display 2 keeps max(0.42, 0.25) == 0.42 — still ONE click-through NSWindow per display!
        controller.updatePerDisplay([
            DisplayVeilOverlaySpec(displayKey: "builtin", frame: f1, softwareDimOpacity: 0.90, warmTintOpacity: 0.0),
            DisplayVeilOverlaySpec(displayKey: "ext", frame: f2, softwareDimOpacity: 0.35, warmTintOpacity: 0.42)
        ])
        #expect(controller.activeWindowCount == 2)
        #expect(controller.allWindowsIgnoreMouseEvents == true)

        let composites = controller.activeCompositeStates
        #expect(composites.count == 2)
        #expect(composites[0].softwareDimOpacity == 0.75) // clamped from 0.90
        #expect(composites[0].warmTintOpacity == 0.25)    // Daily Rhythm circadian warmth preserved!
        #expect(composites[1].softwareDimOpacity == 0.35)
        #expect(composites[1].warmTintOpacity == 0.42)

        // When Daily Rhythm turns off (0.0), per-display dimming & warm preset still stay active
        controller.update(opacity: 0.0, displayFrames: [f1, f2])
        #expect(controller.activeWindowCount == 2)
        #expect(controller.activeCompositeStates[0].warmTintOpacity == 0.0)
        #expect(controller.activeCompositeStates[0].softwareDimOpacity == 0.75)
        #expect(controller.activeCompositeStates[1].warmTintOpacity == 0.42)

        // Clearing per-display overrides with Daily Rhythm at 0.0 closes all windows
        controller.clearPerDisplayOverrides()
        #expect(controller.activeWindowCount == 0)
    }

    // MARK: - 7. DisplayControlHUDController Single-Layer Glass & Interactive Revert HUD

    @Test("DisplayControlHUDController enforces single-layer SystemGlassView, click-through level HUD, and interactive confirm/revert HUD")
    @MainActor
    func displayControlHUDSingleLayerGlassAndInteractions() {
        let hud = DisplayControlHUDController(
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            levelAutoDismissDelay: .seconds(10)
        )
        defer { hud.teardown() }

        hud.showLevel(
            displayName: "DELL U2725QE",
            kind: .brightness,
            percentage: 68,
            detailText: nil,
            language: .english
        )
        #expect(hud.isShowingLevelHUD == true)
        #expect(hud.activeLevelPanel?.ignoresMouseEvents == true)
        #expect(hud.activeLevelPanel?.level == .popUpMenu)
        #expect(countGlassViews(in: hud.activeLevelPanel?.contentView) == 1)

        var didConfirm = false
        var didRevert = false
        hud.onConfirmResolution = { didConfirm = true }
        hud.onRevertResolution = { didRevert = true }

        hud.showResolutionRevert(
            displayName: "DELL U2725QE",
            resolutionLabel: "2560×1440 HiDPI 120Hz",
            remainingSeconds: 15,
            language: .simplifiedChinese
        )
        #expect(hud.isShowingRevertHUD == true)
        #expect(hud.activeRevertPanel?.ignoresMouseEvents == false)
        #expect(hud.activeRevertPanel?.level == .popUpMenu)
        #expect(countGlassViews(in: hud.activeRevertPanel?.contentView) == 1)

        hud.triggerConfirmResolution()
        #expect(didConfirm == true)
        hud.triggerRevertResolution()
        #expect(didRevert == true)

        hud.dismissAll()
        #expect(hud.isShowingLevelHUD == false)
        #expect(hud.isShowingRevertHUD == false)
    }

    // MARK: - 8. DisplayControlCoordinator End-to-End Lifecycle & Safe Recovery

    @Test("DisplayControlCoordinator routes key takeover to external display, falls back to software dimming, confirms resolution arrangement, and resets cleanly on Safe Recovery")
    @MainActor
    func displayControlCoordinatorLifecycleAndSafeRecovery() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-dc-coord-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = AppSupportPaths(rootURL: root)
        let store = DisplayControlStore(paths: paths, durableFile: DurableFile(useFullFsync: false))

        let builtInRaw = RawDisplayInfo(
            displayID: 100,
            localizedName: "Built-in Retina Display",
            appKitFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            primaryDisplayHeight: 982,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: true
        )
        let externalRaw = RawDisplayInfo(
            displayID: 200,
            localizedName: "DELL U2725QE",
            appKitFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 1512, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 982,
            backingScaleFactor: 2.0,
            isMain: false,
            isBuiltIn: false
        )

        struct FixedReader: DisplayScreenReading {
            let displays: [RawDisplayInfo]
            func readDisplays() async -> [RawDisplayInfo] { displays }
        }
        struct FixedSerialReader: DisplayHardwareSerialReading {
            func readFingerprint(for displayID: CGDirectDisplayID) -> DisplayFingerprint {
                DisplayFingerprint(displayUUID: "DC-\(displayID)", hardwareSerial: "DCS-\(displayID)", vendorID: 0x10AC, modelID: displayID)
            }
        }

        let monitorManager = MonitorManager(
            screenReader: FixedReader(displays: [builtInRaw, externalRaw]),
            serialReader: FixedSerialReader(),
            nicknameStore: MonitorNicknameStore(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            spacingConfig: DisplaySpacingConfiguration(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            observeSystemEvents: false
        )
        _ = await monitorManager.refresh()
        let externalMonitor = try #require(monitorManager.monitor(for: 200))

        let mode1440 = DisplayResolutionPresetRecord(
            displayKey: externalMonitor.stableKey,
            label: "2560×1440 HiDPI 120Hz",
            logicalWidth: 2560,
            logicalHeight: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            refreshRateHz: 120,
            isHiDPI: true
        )
        let mode1080 = DisplayResolutionPresetRecord(
            displayKey: externalMonitor.stableKey,
            label: "1920×1080 HiDPI 120Hz",
            logicalWidth: 1920,
            logicalHeight: 1080,
            pixelWidth: 3840,
            pixelHeight: 2160,
            refreshRateHz: 120,
            isHiDPI: true
        )

        let hardware = RecordingDisplayHardwareController(
            initialReadings: [
                "dcp-dell": DisplayBrightnessReading(displayKey: "dcp-dell", displayName: "DELL U2725QE", current: 70, maximum: 100)
            ],
            debounceMilliseconds: 15
        )
        let modeController = MockDisplayModeController(
            modesByDisplayID: [200: [mode1440, mode1080]],
            currentModeByDisplayID: [200: mode1440]
        )
        let warmOverlay = CircadianWarmTintOverlayController(orderPanelsOnScreen: false)
        let hud = DisplayControlHUDController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        let tap = EventTapThread()

        let coordinator = DisplayControlCoordinator(
            store: store,
            hardwareController: hardware,
            modeController: modeController,
            monitorManager: monitorManager,
            warmTintOverlayController: warmOverlay,
            hudController: hud,
            eventTapThread: tap,
            revertDuration: .seconds(15)
        )
        defer {
            coordinator.shutdown()
            warmOverlay.hide()
        }

        coordinator.start(probeHardwareImmediately: false)
        await coordinator.probeExternalDisplays()

        // DDC probe populates state
        #expect(coordinator.statesByDisplayKey[externalMonitor.stableKey]?.ddcSupported == true)
        #expect(coordinator.statesByDisplayKey[externalMonitor.stableKey]?.brightness == 70)

        // Opt-in key takeover routes external-display keys and passes through built-in display keys
        let brightnessUpData = (SystemMediaKeyKind.brightnessUp.rawValue << 16) | (0x0A << 8)
        let externalPoint = CGPoint(x: externalMonitor.frame.midX, y: externalMonitor.frame.midY)
        let builtInMonitor = try #require(monitorManager.monitor(for: 100))
        let builtInPoint = CGPoint(x: builtInMonitor.frame.midX, y: builtInMonitor.frame.midY)

        #expect(tap.routeSystemDefinedEvent(subtype: 8, data1: brightnessUpData, mouseLocation: externalPoint) == .passThrough)
        coordinator.setNativeKeyTakeoverEnabled(true)
        #expect(tap.routeSystemDefinedEvent(subtype: 8, data1: brightnessUpData, mouseLocation: externalPoint) == .consume)
        #expect(tap.routeSystemDefinedEvent(subtype: 8, data1: brightnessUpData, mouseLocation: builtInPoint) == .passThrough)

        // Apply warm preset + deep dimming -> single click-through window updated
        coordinator.setWarmPreset(.nightCandle, forDisplayKey: externalMonitor.stableKey)
        #expect(warmOverlay.activeWindowCount == 1)
        #expect(warmOverlay.allWindowsIgnoreMouseEvents == true)

        // Apply resolution mode -> interactive HUD appears -> confirm saves preferred resolution
        _ = try #require(coordinator.applyResolutionMode(mode1080, forDisplayKey: externalMonitor.stableKey))
        #expect(hud.isShowingRevertHUD == true)
        coordinator.confirmPendingResolutionMode()
        #expect(hud.isShowingRevertHUD == false)
        #expect(coordinator.configuration.savedArrangements[externalMonitor.stableKey]?.preferredResolution == mode1080)

        // Start another unconfirmed mode switch, then invoke Safe Recovery -> reverts mode, releases keys, clears dimming/warmth
        _ = try #require(coordinator.applyResolutionMode(mode1440, forDisplayKey: externalMonitor.stableKey))
        coordinator.performSafeRecovery()
        #expect(tap.isNativeKeyTakeoverEnabled == false)
        #expect(coordinator.configuration.nativeKeyTakeoverEnabled == false)
        #expect(tap.routeSystemDefinedEvent(subtype: 8, data1: brightnessUpData, mouseLocation: externalPoint) == .passThrough)
        #expect(warmOverlay.activeWindowCount == 0)
        #expect(hud.isShowingRevertHUD == false)
        #expect(modeController.currentMode(forDisplayID: 200) == mode1080)
    }

    @Test("DisplayControlCoordinator falls back smoothly to software dimming when DDC/CI is unavailable and passes through volume keys")
    @MainActor
    func ddcUnavailableSoftwareFallbackAndVolumeKeyPassthrough() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-dc-fallback-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = AppSupportPaths(rootURL: root)
        let store = DisplayControlStore(paths: paths, durableFile: DurableFile(useFullFsync: false))

        let externalRaw = RawDisplayInfo(
            displayID: 300,
            localizedName: "HDMI Adapter Monitor",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 1440,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: false
        )
        struct FixedReader: DisplayScreenReading {
            let displays: [RawDisplayInfo]
            func readDisplays() async -> [RawDisplayInfo] { displays }
        }
        struct FixedSerialReader: DisplayHardwareSerialReading {
            func readFingerprint(for displayID: CGDirectDisplayID) -> DisplayFingerprint {
                DisplayFingerprint(displayUUID: "FB-\(displayID)", hardwareSerial: "FBS-\(displayID)", vendorID: 0x10AC, modelID: displayID)
            }
        }

        let monitorManager = MonitorManager(
            screenReader: FixedReader(displays: [externalRaw]),
            serialReader: FixedSerialReader(),
            nicknameStore: MonitorNicknameStore(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            spacingConfig: DisplaySpacingConfiguration(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            observeSystemEvents: false
        )
        _ = await monitorManager.refresh()
        let ext = try #require(monitorManager.monitor(for: 300))

        let warmOverlay = CircadianWarmTintOverlayController(orderPanelsOnScreen: false)
        let hud = DisplayControlHUDController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        let tap = EventTapThread()
        let coordinator = DisplayControlCoordinator(
            store: store,
            hardwareController: NoOpDisplayBrightnessController(status: .unavailableFallbackToSoftware(reason: "DDC off")),
            modeController: NoOpDisplayModeController(),
            monitorManager: monitorManager,
            warmTintOverlayController: warmOverlay,
            hudController: hud,
            eventTapThread: tap
        )
        defer {
            coordinator.shutdown()
            warmOverlay.hide()
        }

        coordinator.start(probeHardwareImmediately: false)
        await coordinator.probeExternalDisplays()
        #expect(coordinator.statesByDisplayKey[ext.stableKey]?.ddcSupported == false)

        // Setting brightness on a non-DDC monitor smoothly engages software dimming fallback
        coordinator.setBrightness(40, forDisplayKey: ext.stableKey, showHUD: true)
        #expect(warmOverlay.activeWindowCount == 1)
        #expect(warmOverlay.allWindowsIgnoreMouseEvents == true)
        #expect(warmOverlay.activeCompositeStates.first?.softwareDimOpacity ?? 0 > 0.4)
        #expect(hud.isShowingLevelHUD == true)
        #expect(hud.levelKind == .softwareDim)

        // With key takeover enabled on a non-DDC monitor: brightness keys consume (software dim), volume keys pass through to macOS audio
        coordinator.setNativeKeyTakeoverEnabled(true)
        let extPt = CGPoint(x: ext.frame.midX, y: ext.frame.midY)
        let brightnessDown = (SystemMediaKeyKind.brightnessDown.rawValue << 16) | (0x0A << 8)
        let volumeUp = (SystemMediaKeyKind.soundUp.rawValue << 16) | (0x0A << 8)
        #expect(tap.routeSystemDefinedEvent(subtype: 8, data1: brightnessDown, mouseLocation: extPt) == .consume)
        #expect(tap.routeSystemDefinedEvent(subtype: 8, data1: volumeUp, mouseLocation: extPt) == .passThrough)
    }

    @Test("MonitorsSettingsPanel renders External Display Control cleanly in English and Simplified Chinese")
    @MainActor
    func monitorsSettingsPanelHeadlessBilingualRender() async {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let vm = harness.container.settingsViewModel
        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }

        for lang in [AppLanguage.english, .simplifiedChinese] {
            vm.setLanguageOverride(lang)
            let host = NSHostingView(
                rootView: MonitorsSettingsPanel(viewModel: vm)
                    .environment(\.openStageForceVisualEffectFallback, true)
            )
            host.frame = NSRect(x: 0, y: 0, width: 720, height: 760)
            host.layoutSubtreeIfNeeded()
            #expect(countGlassViews(in: host) == 0)
        }
    }

    // MARK: - 9. Reviewer B Remediation Regressions (P0-1 through P3-3)

    @Test("P0-1 & P2-1: CGDisplayConfig is never cancelled after CGCompleteDisplayConfiguration and NSEvent(cgEvent:) is wrapped in autoreleasepool")
    func cgConfigLifecycleAndAutoreleasepoolContract() throws {
        let repoRoot = URL(fileURLWithPath: "\(#filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let modeSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/OpenStage/System/Display/DisplayModeController.swift"),
            encoding: .utf8
        )
        let lines = modeSource.components(separatedBy: .newlines)
        for (idx, line) in lines.enumerated() where line.contains("CGCompleteDisplayConfiguration(") {
            let tailSlice = lines[idx..<min(lines.count, idx + 6)].joined(separator: "\n")
            #expect(
                !tailSlice.contains("CGCancelDisplayConfiguration("),
                "CGCancelDisplayConfiguration must never be called after CGCompleteDisplayConfiguration (line \(idx + 1))"
            )
        }

        let tapSource = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/OpenStage/System/Input/EventTapThread.swift"),
            encoding: .utf8
        )
        let tapLines = tapSource.components(separatedBy: .newlines)
        var foundNSEvent = false
        for (idx, line) in tapLines.enumerated() where line.contains("NSEvent(cgEvent:") {
            foundNSEvent = true
            let windowSlice = tapLines[max(0, idx - 3)...idx].joined(separator: "\n")
            #expect(windowSlice.contains("autoreleasepool"), "NSEvent(cgEvent:) on EventTapThread must run inside autoreleasepool")
        }
        #expect(foundNSEvent == true)
    }

    @Test("P1-1: Chained DisplayModeRevertManager.applyMode failure preserves existing pendingToken and 15s auto-revert countdown")
    @MainActor
    func chainedModeSwitchFailurePreservesAutoRevert() async throws {
        let modeA = DisplayResolutionPresetRecord(
            displayKey: "ext-1",
            label: "2560×1440 HiDPI 120Hz",
            logicalWidth: 2560,
            logicalHeight: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            refreshRateHz: 120,
            isHiDPI: true
        )
        let modeB = DisplayResolutionPresetRecord(
            displayKey: "ext-1",
            label: "1920×1080 HiDPI 120Hz",
            logicalWidth: 1920,
            logicalHeight: 1080,
            pixelWidth: 3840,
            pixelHeight: 2160,
            refreshRateHz: 120,
            isHiDPI: true
        )
        let modeC = DisplayResolutionPresetRecord(
            displayKey: "ext-1",
            label: "3008×1692 HiDPI 60Hz",
            logicalWidth: 3008,
            logicalHeight: 1692,
            pixelWidth: 6016,
            pixelHeight: 3384,
            refreshRateHz: 60,
            isHiDPI: true
        )

        let controller = MockDisplayModeController(
            modesByDisplayID: [200: [modeA, modeB, modeC]],
            currentModeByDisplayID: [200: modeA]
        )
        let revertManager = DisplayModeRevertManager(
            modeController: controller,
            defaultRevertDuration: .milliseconds(90)
        )
        let revertedFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        revertManager.onDidAutoRevert = { _, ok in
            revertedFlag.withLock { $0 = ok }
        }

        let tokenB = try #require(revertManager.applyMode(modeB, displayID: 200))
        #expect(controller.currentMode(forDisplayID: 200) == modeB)

        // Now force chained switch to modeC to fail; modeB's countdown MUST remain alive and revert to modeA!
        controller.setShouldFailApply(true)
        let failedTokenC = revertManager.applyMode(modeC, displayID: 200)
        #expect(failedTokenC == nil)
        #expect(revertManager.pendingToken?.id == tokenB.id)

        await waitUntil {
            revertedFlag.withLock { $0 } && revertManager.pendingToken == nil
        }
        #expect(revertedFlag.withLock { $0 } == true)
        #expect(revertManager.pendingToken == nil)
        #expect(controller.currentMode(forDisplayID: 200) == modeA)

        // Chained switch success preserves original confirmed modeA as previousMode
        controller.setShouldFailApply(false)
        _ = try #require(revertManager.applyMode(modeB, displayID: 200))
        let tokenC = try #require(revertManager.applyMode(modeC, displayID: 200))
        #expect(tokenC.previousMode == modeA)
        #expect(revertManager.revertPendingModeNow() == true)
        #expect(controller.currentMode(forDisplayID: 200) == modeA)
    }

    @Test("P1-3: DisplayDDCPacketCodec decodes Dell-style non-continuous VCP 0x60 replies (MH/ML=0x0000, SH flags, SL>max) while keeping strict checks for continuous VCPs")
    func ddcInputSourceNonContinuousReplyDecoding() {
        func signedReply(_ body: [UInt8]) -> [UInt8] {
            body + [body.reduce(UInt8(0x50), ^)]
        }

        // Case 1: MH/ML = 0x0000, SH = 0x00, SL = 0x1B (USB-C)
        let zeroMaxInput = signedReply([0x6E, 0x88, 0x02, 0x00, 0x60, 0x00, 0x00, 0x00, 0x00, 0x1B])
        let decoded1 = DisplayDDCPacketCodec.decodeVCPReply(zeroMaxInput, expectedFeature: .inputSource)
        #expect(decoded1?.current == 0x1B)
        #expect((decoded1?.maximum ?? 0) >= 0x1B)

        // Case 2: Dell-style SH flag bits (0x0F1B) and ML=0x12 < SL=0x1B
        let dellShFlagInput = signedReply([0x6E, 0x88, 0x02, 0x00, 0x60, 0x00, 0x00, 0x12, 0x0F, 0x1B])
        let decoded2 = DisplayDDCPacketCodec.decodeVCPReply(dellShFlagInput, expectedFeature: .inputSource)
        #expect(decoded2?.current == 0x1B)
        #expect(DisplayDDCPacketCodec.decodeVCPInputSourceReply(dellShFlagInput) == DisplayInputSourcePreset.usbC.rawValue)

        // Continuous VCP 0x10 with maxValue == 0 MUST still be rejected
        let zeroMaxBrightness = signedReply([0x6E, 0x88, 0x02, 0x00, 0x10, 0x00, 0x00, 0x00, 0x00, 0x32])
        #expect(DisplayDDCPacketCodec.decodeVCPReply(zeroMaxBrightness, expectedFeature: .brightness) == nil)
    }

    @Test("P1-2: DisplayControlCoordinator normalizes non-100 hardware maximum (255) on probe and scales writes back across brightness, contrast, and volume")
    @MainActor
    func non100HardwareMaximumNormalizationAndScaling() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-dc-max255-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let paths = AppSupportPaths(rootURL: root)
        let store = DisplayControlStore(paths: paths, durableFile: DurableFile(useFullFsync: false))

        let externalRaw = RawDisplayInfo(
            displayID: 210,
            localizedName: "Pro Display 255",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 1440,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: false
        )
        struct FixedReader: DisplayScreenReading {
            let displays: [RawDisplayInfo]
            func readDisplays() async -> [RawDisplayInfo] { displays }
        }
        struct FixedSerialReader: DisplayHardwareSerialReading {
            func readFingerprint(for displayID: CGDirectDisplayID) -> DisplayFingerprint {
                DisplayFingerprint(displayUUID: "M255-\(displayID)", hardwareSerial: "M255-\(displayID)", vendorID: 0x10AC, modelID: displayID)
            }
        }
        let monitorManager = MonitorManager(
            screenReader: FixedReader(displays: [externalRaw]),
            serialReader: FixedSerialReader(),
            nicknameStore: MonitorNicknameStore(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            spacingConfig: DisplaySpacingConfiguration(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            observeSystemEvents: false
        )
        _ = await monitorManager.refresh()
        let ext = try #require(monitorManager.monitor(for: 210))

        let hardware = RecordingDisplayHardwareController(
            initialReadings: [
                "dcp-255": DisplayBrightnessReading(displayKey: "dcp-255", displayName: "Pro Display 255", current: 180, maximum: 255)
            ],
            initialFeatureValues: [
                "dcp-255": [
                    .brightness: (180, 255),
                    .contrast: (128, 255),
                    .speakerVolume: (204, 255),
                    .inputSource: (0x1B, 0x1B)
                ]
            ],
            debounceMilliseconds: 10
        )

        let warmOverlay = CircadianWarmTintOverlayController(orderPanelsOnScreen: false)
        let hud = DisplayControlHUDController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        let coordinator = DisplayControlCoordinator(
            store: store,
            hardwareController: hardware,
            modeController: NoOpDisplayModeController(),
            monitorManager: monitorManager,
            warmTintOverlayController: warmOverlay,
            hudController: hud
        )
        defer {
            coordinator.shutdown()
            warmOverlay.hide()
        }

        coordinator.start(probeHardwareImmediately: false)
        await coordinator.probeExternalDisplays()

        let probed = try #require(coordinator.statesByDisplayKey[ext.stableKey])
        #expect(probed.brightness == 71) // round(180/255 * 100)
        #expect(probed.brightnessMaximum == 255)
        #expect(probed.contrast == 50)   // round(128/255 * 100)
        #expect(probed.contrastMaximum == 255)
        #expect(probed.volume == 80)     // round(204/255 * 100)
        #expect(probed.volumeMaximum == 255)

        // Pressing Brightness Down must decrease (65% -> 166/255), NOT jump to 255/255!
        coordinator.handleSystemMediaKey(
            SystemDefinedKeyEvent(key: .brightnessDown, isKeyDown: true),
            targetMonitor: ext
        )
        coordinator.setContrast(40, forDisplayKey: ext.stableKey)
        coordinator.setSpeakerVolume(50, forDisplayKey: ext.stableKey)

        await waitUntil {
            hardware.recordedWrites.contains(where: { $0.feature == .brightness })
                && hardware.recordedWrites.contains(where: { $0.feature == .contrast })
                && hardware.recordedWrites.contains(where: { $0.feature == .speakerVolume })
        }
        let bWrite = try #require(hardware.recordedWrites.last(where: { $0.feature == .brightness }))
        let cWrite = try #require(hardware.recordedWrites.last(where: { $0.feature == .contrast }))
        let vWrite = try #require(hardware.recordedWrites.last(where: { $0.feature == .speakerVolume }))
        #expect(bWrite.maximum == 255)
        #expect(bWrite.value == 166) // round(65/100 * 255)
        #expect(cWrite.maximum == 255)
        #expect(cWrite.value == 102) // round(40/100 * 255)
        #expect(vWrite.maximum == 255)
        #expect(vWrite.value == 128) // round(50/100 * 255)
    }

    @Test("P1-4: MonitorManager handles duplicate stableKeys without crashing and never calls applyArrangement for mirrored displays")
    @MainActor
    func monitorManagerDuplicateKeyAndMirrorSafety() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-dup-mirror-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppSupportPaths(rootURL: root)

        let mainDisplay = RawDisplayInfo(
            displayID: 100,
            localizedName: "Main",
            appKitFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            primaryDisplayHeight: 982,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: true
        )
        let dupA = RawDisplayInfo(
            displayID: 201,
            localizedName: "Generic Monitor",
            appKitFrame: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 1512, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 982,
            backingScaleFactor: 1.0,
            isMain: false,
            isBuiltIn: false
        )
        let dupB = RawDisplayInfo(
            displayID: 202,
            localizedName: "Generic Monitor",
            appKitFrame: CGRect(x: 3432, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 3432, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 982,
            backingScaleFactor: 1.0,
            isMain: false,
            isBuiltIn: false
        )
        let mirroredDisplay = RawDisplayInfo(
            displayID: 203,
            localizedName: "Projector",
            appKitFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944),
            primaryDisplayHeight: 982,
            backingScaleFactor: 2.0,
            isMain: false,
            isBuiltIn: false,
            mirroredMasterDisplayID: 100
        )

        final class MutableReader: DisplayScreenReading, @unchecked Sendable {
            let lock = OSAllocatedUnfairLock<[RawDisplayInfo]>(initialState: [])
            func readDisplays() async -> [RawDisplayInfo] { lock.withLock { $0 } }
        }
        struct DuplicateSerialReader: DisplayHardwareSerialReading {
            func readFingerprint(for displayID: CGDirectDisplayID) -> DisplayFingerprint {
                if displayID == 201 || displayID == 202 {
                    // Two identical panels with the same dummy EDID serial -> duplicate stableKey!
                    return DisplayFingerprint(displayUUID: "UUID-\(displayID)", hardwareSerial: "DUMMY000", vendorID: 0x10AC, modelID: 0x9999)
                }
                return DisplayFingerprint(displayUUID: "UUID-\(displayID)", hardwareSerial: "S-\(displayID)", vendorID: 0x0610, modelID: displayID)
            }
        }

        let reader = MutableReader()
        reader.lock.withLock { $0 = [mainDisplay] }
        let manager = MonitorManager(
            screenReader: reader,
            serialReader: DuplicateSerialReader(),
            nicknameStore: MonitorNicknameStore(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            spacingConfig: DisplaySpacingConfiguration(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            observeSystemEvents: false
        )
        _ = await manager.refresh()

        let mockModes = MockDisplayModeController()
        let duplicateStableKey = DuplicateSerialReader().readFingerprint(for: 201).stableKey
        let mirrorStableKey = DuplicateSerialReader().readFingerprint(for: 203).stableKey
        manager.configureReconnectArrangementRestoration(
            modeController: mockModes,
            savedArrangementsProvider: {
                [
                    SavedDisplayArrangementRecord(displayKey: duplicateStableKey, originX: 1600, originY: 0),
                    SavedDisplayArrangementRecord(displayKey: mirrorStableKey, originX: 2000, originY: 0)
                ]
            },
            restoreEnabled: true,
            cooldownSeconds: 0
        )

        // 1. Connecting a mirrored display MUST NOT trigger applyArrangement (which would unmirror it)
        reader.lock.withLock { $0 = [mainDisplay, mirroredDisplay] }
        _ = await manager.refresh()
        #expect(mockModes.appliedArrangementBatches.isEmpty == true)

        // 2. Connecting two displays sharing an identical stableKey MUST NOT crash
        reader.lock.withLock { $0 = [mainDisplay, dupA, dupB] }
        _ = await manager.refresh()
        #expect(mockModes.appliedArrangementBatches.count == 1)
    }

    @Test("P1-5: Overlapping DisplayControlCoordinator probes abort stale probe and keep isProbingExternalDisplays accurate")
    @MainActor
    func overlappingProbesRespectGenerationGuard() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-probe-gen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppSupportPaths(rootURL: root)
        let store = DisplayControlStore(paths: paths, durableFile: DurableFile(useFullFsync: false))

        let extRaw = RawDisplayInfo(
            displayID: 220,
            localizedName: "DELL U2725QE",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 1440,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: false
        )
        struct FixedReader: DisplayScreenReading {
            let displays: [RawDisplayInfo]
            func readDisplays() async -> [RawDisplayInfo] { displays }
        }
        struct FixedSerialReader: DisplayHardwareSerialReading {
            func readFingerprint(for displayID: CGDirectDisplayID) -> DisplayFingerprint {
                DisplayFingerprint(displayUUID: "PG-\(displayID)", hardwareSerial: "PG-\(displayID)", vendorID: 0x10AC, modelID: displayID)
            }
        }
        final class SequencedSlowHardwareController: DisplayHardwareControlling, @unchecked Sendable {
            let callCount = OSAllocatedUnfairLock<Int>(initialState: 0)
            func probeExternalDisplays() async -> DisplayDDCStatus {
                let idx = callCount.withLock { n -> Int in n += 1; return n }
                if idx == 1 {
                    try? await Task.sleep(for: .milliseconds(140))
                    return .supported(displays: [
                        DisplayBrightnessReading(displayKey: "dcp-old", displayName: "DELL U2725QE", current: 15, maximum: 100)
                    ])
                }
                try? await Task.sleep(for: .milliseconds(20))
                return .supported(displays: [
                    DisplayBrightnessReading(displayKey: "dcp-new", displayName: "DELL U2725QE", current: 85, maximum: 100)
                ])
            }
            func readBrightness(displayKey: String) async -> DisplayBrightnessReading? { nil }
            func setBrightness(displayKey: String, value: Int, maximum: Int) async -> Bool { true }
            func readFeature(_ feature: DisplayVCPFeature, displayKey: String) async -> DisplayBrightnessReading? { nil }
            func setFeature(_ feature: DisplayVCPFeature, displayKey: String, value: Int, maximum: Int) async -> Bool { true }
            func setInputSource(displayKey: String, code: UInt16) async -> Bool { true }
        }

        let monitorManager = MonitorManager(
            screenReader: FixedReader(displays: [extRaw]),
            serialReader: FixedSerialReader(),
            nicknameStore: MonitorNicknameStore(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            spacingConfig: DisplaySpacingConfiguration(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            observeSystemEvents: false
        )
        _ = await monitorManager.refresh()
        let ext = try #require(monitorManager.monitor(for: 220))

        let hardware = SequencedSlowHardwareController()
        let warmOverlay = CircadianWarmTintOverlayController(orderPanelsOnScreen: false)
        let hud = DisplayControlHUDController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        let coordinator = DisplayControlCoordinator(
            store: store,
            hardwareController: hardware,
            modeController: NoOpDisplayModeController(),
            monitorManager: monitorManager,
            warmTintOverlayController: warmOverlay,
            hudController: hud
        )
        defer {
            coordinator.shutdown()
            warmOverlay.hide()
        }

        coordinator.start(probeHardwareImmediately: false)
        let slowProbe = Task { @MainActor in await coordinator.probeExternalDisplays() }
        try await Task.sleep(for: .milliseconds(15))
        let fastProbe = Task { @MainActor in await coordinator.probeExternalDisplays() }
        await fastProbe.value
        #expect(coordinator.statesByDisplayKey[ext.stableKey]?.brightness == 85)
        await slowProbe.value
        // Slow stale probe (brightness=15) MUST NOT overwrite newer probe (brightness=85)
        #expect(coordinator.statesByDisplayKey[ext.stableKey]?.brightness == 85)
        #expect(coordinator.isProbingExternalDisplays == false)
    }

    @Test("P2-2: Partial CircadianWarmTintOverlayController.updatePerDisplay preserves Daily Rhythm warmth on uncovered displays")
    @MainActor
    func partialPerDisplayUpdatePreservesDailyRhythmWarmth() {
        let controller = CircadianWarmTintOverlayController(orderPanelsOnScreen: false)
        defer { controller.hide() }

        let f1 = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let f2 = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
        controller.update(opacity: 0.25, displayFrames: [f1, f2])
        #expect(controller.activeWindowCount == 2)

        // Update only f2 -> f1 MUST still retain Daily Rhythm warmth (0.25)
        controller.updatePerDisplay([
            DisplayVeilOverlaySpec(displayKey: "ext", frame: f2, softwareDimOpacity: 0.35, warmTintOpacity: 0.42)
        ])
        #expect(controller.activeWindowCount == 2)
        #expect(controller.allWindowsIgnoreMouseEvents == true)
        #expect(controller.activeCompositeStates.contains { $0.frame == f1 && abs($0.warmTintOpacity - 0.25) < 0.001 })
        #expect(controller.activeCompositeStates.contains { $0.frame == f2 && abs($0.warmTintOpacity - 0.42) < 0.001 && abs($0.softwareDimOpacity - 0.35) < 0.001 })
    }

    @Test("P2-3, P2-4 & P3-1: Mute ignores auto-repeat, modified media keys pass through, mirrored displays skip duplicate veils, and Safe Recovery cancels stale queued writes")
    @MainActor
    func mediaKeyEdgeCasesMirrorOverlayAndSafeRecoveryWriteClear() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-p234-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = AppSupportPaths(rootURL: root)
        let store = DisplayControlStore(paths: paths, durableFile: DurableFile(useFullFsync: false))

        let extPrimary = RawDisplayInfo(
            displayID: 230,
            localizedName: "DELL U2725QE",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 1440,
            backingScaleFactor: 2.0,
            isMain: true,
            isBuiltIn: false
        )
        let mirroredClone = RawDisplayInfo(
            displayID: 231,
            localizedName: "DELL U2725QE Mirror",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415),
            primaryDisplayHeight: 1440,
            backingScaleFactor: 2.0,
            isMain: false,
            isBuiltIn: false,
            mirroredMasterDisplayID: 230
        )
        struct FixedReader: DisplayScreenReading {
            let displays: [RawDisplayInfo]
            func readDisplays() async -> [RawDisplayInfo] { displays }
        }
        struct FixedSerialReader: DisplayHardwareSerialReading {
            func readFingerprint(for displayID: CGDirectDisplayID) -> DisplayFingerprint {
                DisplayFingerprint(displayUUID: "M-\(displayID)", hardwareSerial: "M-\(displayID)", vendorID: 0x10AC, modelID: displayID)
            }
        }

        let monitorManager = MonitorManager(
            screenReader: FixedReader(displays: [extPrimary, mirroredClone]),
            serialReader: FixedSerialReader(),
            nicknameStore: MonitorNicknameStore(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            spacingConfig: DisplaySpacingConfiguration(paths: paths, durableFile: DurableFile(useFullFsync: false)),
            observeSystemEvents: false
        )
        _ = await monitorManager.refresh()
        let ext = try #require(monitorManager.monitor(for: 230))

        let hardware = RecordingDisplayHardwareController(
            initialReadings: [
                "dcp-dell": DisplayBrightnessReading(displayKey: "dcp-dell", displayName: "DELL U2725QE", current: 70, maximum: 100)
            ],
            debounceMilliseconds: 10
        )
        let warmOverlay = CircadianWarmTintOverlayController(orderPanelsOnScreen: false)
        let hud = DisplayControlHUDController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        let tap = EventTapThread()
        let coordinator = DisplayControlCoordinator(
            store: store,
            hardwareController: hardware,
            modeController: NoOpDisplayModeController(),
            monitorManager: monitorManager,
            warmTintOverlayController: warmOverlay,
            hudController: hud,
            eventTapThread: tap
        )
        defer {
            coordinator.shutdown()
            warmOverlay.hide()
        }

        coordinator.start(probeHardwareImmediately: false)
        await coordinator.probeExternalDisplays()
        coordinator.setNativeKeyTakeoverEnabled(true)

        // P2-3: Option+Brightness / Command+Volume MUST pass through to macOS
        let extPt = CGPoint(x: ext.frame.midX, y: ext.frame.midY)
        let brightnessUpData = (SystemMediaKeyKind.brightnessUp.rawValue << 16) | (0x0A << 8)
        let volumeUpData = (SystemMediaKeyKind.soundUp.rawValue << 16) | (0x0A << 8)
        #expect(tap.routeSystemDefinedEvent(subtype: 8, data1: brightnessUpData, modifiers: [.option], mouseLocation: extPt) == .passThrough)
        #expect(tap.routeSystemDefinedEvent(subtype: 8, data1: volumeUpData, modifiers: [.command], mouseLocation: extPt) == .passThrough)
        #expect(tap.routeSystemDefinedEvent(subtype: 8, data1: brightnessUpData, modifiers: [], mouseLocation: extPt) == .consume)

        // P2-3: Auto-repeat Mute MUST NOT unmute immediately
        coordinator.handleSystemMediaKey(
            SystemDefinedKeyEvent(key: .soundMute, isKeyDown: true, isAutoRepeat: false),
            targetMonitor: ext
        )
        #expect(coordinator.statesByDisplayKey[ext.stableKey]?.volume == 0)
        coordinator.handleSystemMediaKey(
            SystemDefinedKeyEvent(key: .soundMute, isKeyDown: true, isAutoRepeat: true),
            targetMonitor: ext
        )
        #expect(coordinator.statesByDisplayKey[ext.stableKey]?.volume == 0)

        // P2-4: Mirrored displays MUST NOT stack duplicate veil windows
        coordinator.setWarmPreset(.nightCandle, forDisplayKey: ext.stableKey)
        #expect(warmOverlay.activeWindowCount == 1)

        // P3-1: Safe Recovery clears pending hardware targets so pre-recovery queued write does not fire
        let writesBefore = hardware.recordedWrites.count
        coordinator.setBrightness(20, forDisplayKey: ext.stableKey)
        coordinator.performSafeRecovery()
        try await Task.sleep(for: .milliseconds(50))
        #expect(hardware.recordedWrites.count == writesBefore)
    }

    @Test("P2-5, P3-2 & P3-3: Fractional-Hz picker deduplication, HUD inputSource a11y label without 100%, and probing fallback suppression")
    @MainActor
    func pickerDeduplicationHUDA11yAndProbingNoticeSuppression() {
        // P2-5: Fractional 119.88Hz currentMode vs 120.0Hz availableMode must share 1 unique ForEach ID
        let mode120 = DisplayResolutionPresetRecord(
            displayKey: "dell",
            label: "2560×1440 HiDPI 120Hz",
            logicalWidth: 2560,
            logicalHeight: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            refreshRateHz: 120.0,
            isHiDPI: true
        )
        let mode11988 = DisplayResolutionPresetRecord(
            displayKey: "dell",
            label: "2560×1440 HiDPI 120Hz",
            logicalWidth: 2560,
            logicalHeight: 1440,
            pixelWidth: 5120,
            pixelHeight: 2880,
            refreshRateHz: 119.88,
            isHiDPI: true
        )
        let pickerState = MonitorsSettingsPanel.resolvedResolutionPickerState(
            availableModes: [mode120],
            currentMode: mode11988
        )
        #expect(pickerState.modes.count == 1)
        #expect(Set(pickerState.modes.map(\.id)).count == pickerState.modes.count)
        #expect(pickerState.selectedID == mode120.id)

        // P3-2: .inputSource HUD a11y label includes detailText ("USB-C") and omits "100%"
        let inputA11y = DisplayControlHUDController.accessibilitySummary(
            displayName: "DELL U2725QE",
            kind: .inputSource,
            percentage: 100,
            detailText: "USB-C",
            language: .english
        )
        #expect(inputA11y.contains("USB-C"))
        #expect(!inputA11y.contains("100%"))

        // P3-3: Fallback notice is suppressed while initial probe is in flight
        #expect(
            MonitorsSettingsPanel.shouldShowFallbackNotice(
                isBuiltIn: false,
                ddcSupported: false,
                isProbing: true,
                ddcStatusReason: nil
            ) == false
        )
        #expect(
            MonitorsSettingsPanel.shouldShowFallbackNotice(
                isBuiltIn: false,
                ddcSupported: false,
                isProbing: false,
                ddcStatusReason: "DDC off"
            ) == true
        )
    }
}
