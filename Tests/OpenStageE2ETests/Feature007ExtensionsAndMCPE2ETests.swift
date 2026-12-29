@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Darwin
import Foundation
import os
import Testing

@Suite("Feature 007 E2E — Ritual Packs, Live IPC Sockets, Events Stream & MCP", .serialized)
@MainActor
struct Feature007ExtensionsAndMCPE2ETests {
    @Test("End-to-end live cli.sock + events.sock + pack trigger + curfew interlock + MCP tool + backup round-trip")
    func fullControlPlaneEndToEnd() async throws {
        let base = E2EM8AppHarness(prefix: "e2e-f007")
        let shortID = String(UUID().uuidString.prefix(8))
        let cliSock = URL(fileURLWithPath: "/tmp/os-f007-cli-\(shortID).sock", isDirectory: false)
        let evSock = URL(fileURLWithPath: "/tmp/os-f007-ev-\(shortID).sock", isDirectory: false)

        var runtime = AppRuntimeConfiguration.headless
        runtime.enableCLISocketServer = true

        let container = AppContainer(
            paths: base.paths,
            durableFile: base.durableFile,
            secretStore: base.secretStore,
            permissionsManager: base.permissionsManager,
            launchAtLoginManager: base.launchAtLoginManager,
            singleInstanceCoordinator: base.singleInstanceCoordinator,
            symbolLoader: base.symbolLoader,
            urlRouter: base.urlRouter,
            userDefaults: base.userDefaults,
            runtimeConfiguration: runtime,
            axClient: base.axClient,
            skyLightBridge: base.skyLightBridge,
            displayScreenReader: base.displayScreenReader,
            displaySerialReader: base.displaySerialReader,
            windowThumbnailProvider: base.thumbnailProvider,
            browserScripting: base.browserScripting,
            aiTransport: base.fakeAITransport,
            symbolicHotKeyGuard: base.symbolicHotKeyGuard,
            carbonHotKeyManager: base.carbonHotKeyManager,
            eventTapManager: base.eventTapManager,
            multitouchFrameProvider: base.multitouchFrameProvider,
            multitouchWatcher: base.multitouchWatcher,
            runningAppProvider: base.runningAppProvider,
            cliSocketURL: cliSock,
            eventsSocketURL: evSock
        )
        defer {
            container.shutdown()
            _ = Darwin.unlink(cliSock.path)
            _ = Darwin.unlink(evSock.path)
            base.cleanup()
        }

        await container.start()
        #expect(container.cliSocketServer.isListening == true)
        #expect(container.extensionsCoordinator.eventBus.isListening == true)

        let cliClient = OpenStageCLIClient(socketURL: cliSock)

        // 1. List packs over live Unix socket
        let listResp = try await cliClient.sendAsync(OpenStageCLIRequest(arguments: ["pack", "list", "--json"]))
        #expect(listResp.ok == true)
        let listJSON = try #require(listResp.jsonPayload)
        #expect(listJSON.contains("kegel-pacer"))

        // 2. Enable & trigger Kegel pack over live socket, then verify event subscriber receives pack.enabled & pack.triggered
        let connectedFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        let evClient = OpenStageEventStreamClient(socketURL: evSock)
        let streamTask = Task.detached(priority: .userInitiated) { () -> [String] in
            let collected = OSAllocatedUnfairLock<[String]>(initialState: [])
            try? evClient.stream(
                prefixes: ["pack."],
                maxEvents: 2,
                timeoutSeconds: 4,
                onConnected: { connectedFlag.withLock { $0 = true } },
                onLine: { line in collected.withLock { $0.append(line) } }
            )
            return collected.withLock { $0 }
        }

        for _ in 0..<40 where !connectedFlag.withLock({ $0 }) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(connectedFlag.withLock { $0 } == true)
        // Let server acceptQueue finish handshake read.
        try await Task.sleep(for: .milliseconds(250))

        let enableResp = try await cliClient.sendAsync(OpenStageCLIRequest(arguments: ["pack", "enable", "kegel-pacer"]))
        #expect(enableResp.ok == true)

        let triggerResp = try await cliClient.sendAsync(OpenStageCLIRequest(arguments: ["pack", "trigger", "kegel-pacer"]))
        #expect(triggerResp.ok == true)
        #expect(container.extensionsCoordinator.engine.activePacer?.packSlug == "kegel-pacer")

        let lines = await streamTask.value
        #expect(lines.count == 2)
        #expect(lines.contains(where: { $0.contains("pack.enabled") }))
        #expect(lines.contains(where: { $0.contains("pack.triggered") }))

        // 3. Call MCP tool over live cli.sock to set pill & dismiss overlay
        let pillReq = try JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0",
            "id": 10,
            "method": "tools/call",
            "params": ["name": "openstage_ui_pill", "arguments": ["text": "Build OK"]]
        ])
        let pillReply = await Task.detached(priority: .userInitiated) {
            OpenStageMCPServer.handleLine(pillReq) { req in try cliClient.send(req) }
        }.value
        let unwrappedReply = try #require(pillReply)
        let pillObj = try #require(try JSONSerialization.jsonObject(with: unwrappedReply) as? [String: Any])
        #expect((pillObj["result"] as? [String: Any])?["isError"] as? Bool == false)
        #expect(container.menuBarManager.externalStatusPillText == "Build OK")

        let dismissResp = try await cliClient.sendAsync(OpenStageCLIRequest(arguments: ["ui", "dismiss"]))
        #expect(dismissResp.ok == true)
        #expect(container.extensionsCoordinator.engine.hasAnyActiveSurface == false)

        // 4. controlPlaneEnabled == false stops events.sock & blocks mutating/export/dismiss CLI calls while status/list remain readable
        container.extensionsCoordinator.engine.setControlPlanePolicies(
            controlPlaneEnabled: false,
            externalUISurfacesEnabled: true
        )
        container.extensionsCoordinator.reconcileEventSocket()
        #expect(container.extensionsCoordinator.eventBus.isListening == false)

        let blockedTrigger = try await cliClient.sendAsync(OpenStageCLIRequest(arguments: ["pack", "trigger", "kegel-pacer"]))
        #expect(blockedTrigger.ok == false)
        #expect(blockedTrigger.errorCode == "control_plane_disabled")
        let blockedNotify = try await cliClient.sendAsync(OpenStageCLIRequest(arguments: ["ui", "notify", "--title", "Should Block"]))
        #expect(blockedNotify.ok == false)
        let blockedDismiss = try await cliClient.sendAsync(OpenStageCLIRequest(arguments: ["ui", "dismiss"]))
        #expect(blockedDismiss.ok == false)
        let blockedExportOut = try await cliClient.sendAsync(OpenStageCLIRequest(arguments: ["pack", "export", "kegel-pacer", "--out", "/tmp/os-should-block.json"]))
        #expect(blockedExportOut.ok == false)
        let blockedSwitch = try await cliClient.sendAsync(OpenStageCLIRequest(arguments: ["stage", "switch", "1"]))
        #expect(blockedSwitch.ok == false)
        let stillListable = try await cliClient.sendAsync(OpenStageCLIRequest(arguments: ["pack", "list", "--json"]))
        #expect(stillListable.ok == true)
        container.extensionsCoordinator.engine.setControlPlanePolicies(
            controlPlaneEnabled: true,
            externalUISurfacesEnabled: true
        )
        container.extensionsCoordinator.reconcileEventSocket()
        #expect(container.extensionsCoordinator.eventBus.isListening == true)

        // 4b. status --json exposes resolved eventsSocketPath
        let statusResp = try await cliClient.sendAsync(OpenStageCLIRequest(arguments: ["status", "--json"]))
        #expect(statusResp.ok == true)
        #expect(statusResp.jsonPayload?.contains("eventsSocketPath") == true)

        // 5. SettingsBackup 2.0 round-trip preserves ritualPacks
        let backupURL = base.paths.rootURL.appendingPathComponent("f007-backup.json")
        _ = try container.settingsBackupCoordinator.exportBackup(to: backupURL)
        _ = try container.extensionsCoordinator.engine.setPackEnabled(false, matching: "kegel-pacer")
        #expect(container.extensionsCoordinator.engine.pack(matching: "kegel-pacer")?.enabled == false)
        _ = try container.settingsBackupCoordinator.importBackup(from: backupURL)
        #expect(container.extensionsCoordinator.engine.pack(matching: "kegel-pacer")?.enabled == true)
    }
}
