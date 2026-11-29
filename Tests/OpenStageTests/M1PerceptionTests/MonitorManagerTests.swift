@testable import OpenStagePersistence
@testable import OpenStageSystem
import Combine
import CoreGraphics
import Foundation
import Testing

@Suite("M1 MonitorManager Topology & Diffing")
struct MonitorManagerTests {
    private func makeManager(
        displays: [RawDisplayInfo],
        fingerprints: [CGDirectDisplayID: DisplayFingerprint]
    ) throws -> (MonitorManager, FakeDisplayScreenReader, FakeDisplayHardwareSerialReader, MonitorNicknameStore, DisplaySpacingConfiguration, URL) {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageM1Monitor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let paths = AppSupportPaths(rootURL: dir)

        let screenReader = FakeDisplayScreenReader(displays: displays)
        let serialReader = FakeDisplayHardwareSerialReader(fingerprints: fingerprints)
        let nicknameStore = MonitorNicknameStore(paths: paths)
        let spacingConfig = DisplaySpacingConfiguration(paths: paths)

        let manager = MonitorManager(
            screenReader: screenReader,
            serialReader: serialReader,
            nicknameStore: nicknameStore,
            spacingConfig: spacingConfig,
            observeSystemEvents: false
        )
        return (manager, screenReader, serialReader, nicknameStore, spacingConfig, dir)
    }

    @Test("MonitorManager sorts displays deterministically, maps nicknames/spacing, and selects largest-overlap monitor")
    func sortingGeometryAndOverlapSelection() async throws {
        let mainRaw = RawDisplayInfo(
            displayID: 10,
            localizedName: "Main Display",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 40, width: 2560, height: 1370),
            primaryDisplayHeight: 1440,
            isMain: true,
            isBuiltIn: false
        )
        let leftRaw = RawDisplayInfo(
            displayID: 20,
            localizedName: "Built-in Retina",
            appKitFrame: CGRect(x: -1728, y: 0, width: 1728, height: 1117),
            appKitVisibleFrame: CGRect(x: -1728, y: 0, width: 1728, height: 1080),
            primaryDisplayHeight: 1440,
            isMain: false,
            isBuiltIn: true
        )
        let rightRaw = RawDisplayInfo(
            displayID: 30,
            localizedName: "Side Monitor",
            appKitFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 1440,
            isMain: false,
            isBuiltIn: false
        )

        let fpMain = DisplayFingerprint(displayUUID: "UUID-10", hardwareSerial: "SER-MAIN", vendorID: 0x10AC, modelID: 0x01)
        let fpLeft = DisplayFingerprint(displayUUID: "UUID-20", hardwareSerial: "SER-LEFT", vendorID: 0x0610, modelID: 0x02)
        let fpRight = DisplayFingerprint(displayUUID: "UUID-30", hardwareSerial: "SER-RIGHT", vendorID: 0x1E6D, modelID: 0x03)

        let (manager, _, _, nicknames, spacing, dir) = try makeManager(
            displays: [rightRaw, leftRaw, mainRaw],
            fingerprints: [10: fpMain, 20: fpLeft, 30: fpRight]
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        try nicknames.setNickname("Coding Desk", for: fpMain)
        try spacing.setRule(DisplaySpacingRule(outerInsets: .uniform(10), innerGap: 8), for: fpMain)

        let change = await manager.refresh()
        #expect(change.monitors.count == 3)
        // Main display is always index 1, followed by left (-1728) at index 2, right (2560) at index 3.
        #expect(change.monitors.map(\.displayID) == [10, 20, 30])
        #expect(change.monitors.map(\.index) == [1, 2, 3])
        #expect(change.monitors[0].displayName == "Coding Desk")
        #expect(change.monitors[0].safeAreaFrame == CGRect(x: 10, y: 40, width: 2540, height: 1350))
        #expect(manager.safeArea(for: 10) == CGRect(x: 10, y: 40, width: 2540, height: 1350))

        // Straddling window: 70% on right monitor, 30% on main -> selects right monitor (id 30).
        let straddlingRect = CGRect(x: 2360, y: 400, width: 800, height: 500)
        #expect(manager.monitor(containingCGRect: straddlingRect)?.displayID == 30)

        // Point lookup on left monitor (CG coordinates: x in -1728..<0, y in 323..<1440).
        #expect(manager.monitor(containingCGPoint: CGPoint(x: -500, y: 500))?.displayID == 20)
    }

    @Test("MonitorManager diffs connect, disconnect, reconfigure, mirror, unmirror and matches reassigned displayIDs by fingerprint")
    func topologyDiffAndFingerprintMatching() async throws {
        let mainRaw = RawDisplayInfo(
            displayID: 1,
            localizedName: "Main",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1410),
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

        let fp1 = DisplayFingerprint(displayUUID: "U1", hardwareSerial: "SER-1", vendorID: 0x05AC, modelID: 0x0001)
        let fp2 = DisplayFingerprint(displayUUID: "U2", hardwareSerial: "SER-2", vendorID: 0x10AC, modelID: 0x0002)

        let (manager, screenReader, serialReader, _, _, dir) = try makeManager(
            displays: [mainRaw],
            fingerprints: [1: fp1]
        )
        defer { try? FileManager.default.removeItem(at: dir) }

        var combineChanges: [DisplayTopologyChange] = []
        let cancellable = manager.topologyPublisher.dropFirst().sink { combineChanges.append($0) }
        defer { cancellable.cancel() }

        let initial = await manager.refresh()
        #expect(initial.events.count == 1)
        if case let .connected(mon) = initial.events.first {
            #expect(mon.displayID == 1)
        } else {
            Issue.record("Expected .connected event")
        }

        // Connect external display.
        serialReader.setFingerprint(fp2, for: 2)
        screenReader.setDisplays([mainRaw, extRaw])
        let connectChange = await manager.refresh()
        #expect(connectChange.events.contains(where: {
            if case let .connected(mon) = $0 { return mon.displayID == 2 }
            return false
        }))

        // Mirror external display onto main display.
        let mirroredExt = RawDisplayInfo(
            displayID: 2,
            localizedName: "External",
            appKitFrame: mainRaw.appKitFrame,
            appKitVisibleFrame: mainRaw.appKitVisibleFrame,
            primaryDisplayHeight: 1440,
            isMain: false,
            mirroredMasterDisplayID: 1
        )
        screenReader.setDisplays([mainRaw, mirroredExt])
        let mirrorChange = await manager.refresh()
        #expect(mirrorChange.events.contains(.mirrored(displayID: 2, masterDisplayID: 1)))

        // Unmirror external display.
        screenReader.setDisplays([mainRaw, extRaw])
        let unmirrorChange = await manager.refresh()
        #expect(unmirrorChange.events.contains(where: {
            if case let .unmirrored(mon) = $0 { return mon.displayID == 2 }
            return false
        }))

        // Disconnect external display, then reconnect on a different port with a new CGDirectDisplayID (99) & UUID.
        screenReader.setDisplays([mainRaw])
        let disconnectChange = await manager.refresh()
        #expect(disconnectChange.events.contains(where: {
            if case let .disconnected(mon) = $0 { return mon.displayID == 2 }
            return false
        }))

        let reassignedFingerprint = DisplayFingerprint(displayUUID: "U2-NEW-PORT", hardwareSerial: "SER-2", vendorID: 0x10AC, modelID: 0x0002)
        let reassignedRaw = RawDisplayInfo(
            displayID: 99,
            localizedName: "External",
            appKitFrame: extRaw.appKitFrame,
            appKitVisibleFrame: extRaw.appKitVisibleFrame,
            primaryDisplayHeight: 1440,
            isMain: false
        )
        serialReader.setFingerprint(reassignedFingerprint, for: 99)
        screenReader.setDisplays([mainRaw, reassignedRaw])
        _ = await manager.refresh()

        let matched = manager.monitor(for: fp2)
        #expect(matched?.displayID == 99)
        #expect(combineChanges.count == 6)
    }

    @Test("MonitorManager serializes overlapping refresh calls so stale snapshots cannot overwrite newer topology")
    func refreshSerializationPreventsOutOfOrderOverwrite() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageM1MonitorRace-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let mainRaw = RawDisplayInfo(
            displayID: 1,
            localizedName: "Main",
            appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1410),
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

        let gatedReader = GatedDisplayScreenReader(
            queuedResponses: [[mainRaw], [mainRaw, extRaw]],
            pauseFirstRead: true
        )
        let serialReader = FakeDisplayHardwareSerialReader(fingerprints: [
            1: DisplayFingerprint(displayUUID: "U1"),
            2: DisplayFingerprint(displayUUID: "U2")
        ])
        let manager = MonitorManager(
            screenReader: gatedReader,
            serialReader: serialReader,
            nicknameStore: MonitorNicknameStore(paths: paths),
            spacingConfig: DisplaySpacingConfiguration(paths: paths),
            observeSystemEvents: false
        )

        let firstRefresh = Task { await manager.refresh() }
        await gatedReader.waitUntilFirstReadEntered()

        let secondRefresh = Task { await manager.refresh() }
        for _ in 0..<10 {
            await Task.yield()
        }
        // Second refresh must wait behind first refresh gate rather than completing early.
        #expect(manager.connectedMonitors().isEmpty)

        gatedReader.resumeFirstRead()
        _ = await firstRefresh.value
        _ = await secondRefresh.value

        #expect(manager.connectedMonitors().map(\.displayID) == [1, 2])
    }
}
