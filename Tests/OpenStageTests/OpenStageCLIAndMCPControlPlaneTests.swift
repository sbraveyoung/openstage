@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Foundation
import os
import SwiftUI
import Testing

@Suite("OpenStage CLI Extensions, MCP JSON-RPC 2.0 & UI Overlays", .serialized)
@MainActor
struct OpenStageCLIAndMCPControlPlaneTests {
    @Test("CLI command parser handles pack, ui, and events watch commands cleanly")
    func cliCommandParsing() {
        #expect(OpenStageCLICommand.parse(["pack", "list", "--json"]) == .packList(json: true))
        #expect(OpenStageCLICommand.parse(["pack", "enable", "kegel-pacer"]) == .packEnable(target: "kegel-pacer"))
        #expect(OpenStageCLICommand.parse(["pack", "disable", "lunch-break"]) == .packDisable(target: "lunch-break"))
        #expect(OpenStageCLICommand.parse(["pack", "trigger", "kegel-pacer"]) == .packTrigger(target: "kegel-pacer"))
        #expect(OpenStageCLICommand.parse(["pack", "export", "kegel-pacer", "--out", "/tmp/k.json"]) == .packExport(target: "kegel-pacer", outPath: "/tmp/k.json"))
        #expect(OpenStageCLICommand.parse(["ui", "notify", "--title", "Hello", "--body", "World", "--duration", "6"]) == .uiNotify(title: "Hello", body: "World", symbol: "bell.badge.fill", durationSeconds: 6, source: "cli"))
        #expect(OpenStageCLICommand.parse(["ui", "rim", "--text", "Ping", "--duration", "5", "--tone", "calm"]) == .uiRim(text: "Ping", durationSeconds: 5, tone: .calm))
        #expect(OpenStageCLICommand.parse(["ui", "pacer", "--title", "提肛", "--phases", "收缩:5,放松:5", "--cycles", "8", "--audio"]) == .uiPacer(title: "提肛", phasesSpec: "收缩:5,放松:5", cycles: 8, audio: true, placement: .screenCenter))
        #expect(OpenStageCLICommand.parse(["ui", "pacer", "--title", "提肛", "--phases", "收缩:5,放松:5", "--placement", "cursor"]) == .uiPacer(title: "提肛", phasesSpec: "收缩:5,放松:5", cycles: 4, audio: false, placement: .followCursor))
        #expect(OpenStageCLICommand.parse(["ui", "pacer", "--title", "提肛", "--phases", "收缩:5,放松:5", "--placement", "center"]) == .uiPacer(title: "提肛", phasesSpec: "收缩:5,放松:5", cycles: 4, audio: false, placement: .screenCenter))
        if case .invalid = OpenStageCLICommand.parse(["ui", "pacer", "--title", "提肛", "--phases", "收缩:5", "--placement", "invalid"]) {
            // expected
        } else {
            Issue.record("Expected invalid placement parse failure")
        }
        #expect(OpenStageCLICommand.parse(["ui", "pill", "--clear"]) == .uiPill(text: nil, symbol: nil, clear: true))
        #expect(OpenStageCLICommand.parse(["ui", "dismiss"]) == .uiDismiss)
        #expect(OpenStageCLICommand.parse(["events", "watch", "--filter", "stage.,pack.", "--max", "3"]) == .eventsWatch(prefixes: ["stage.", "pack."], maxEvents: 3))
    }

    @Test("MCP server handles initialize, tools/list (15 tools), tools/call, resources/list (3), resources/read, and errors")
    func mcpProtocolHandshakeToolsAndResources() throws {
        let sender: OpenStageMCPServer.CLISender = { req in
            switch req.arguments.first {
            case "status":
                return .success(message: "ok", jsonPayload: #"{"stageCount":2}"#)
            case "stage":
                return .success(message: "ok", jsonPayload: #"[{"index":1,"name":"Main"}]"#)
            case "pack":
                if req.arguments.contains("trigger") {
                    return .failure(exitCode: .curfewBlocked, errorCode: "curfew_active", message: "Curfew active: blocked.")
                }
                return .success(message: "ok", jsonPayload: #"[{"slug":"kegel-pacer","enabled":false}]"#)
            default:
                return .success(message: "Done: \(req.arguments.joined(separator: " "))")
            }
        }

        func callJSON(_ dict: [String: Any]) throws -> [String: Any] {
            let input = try JSONSerialization.data(withJSONObject: dict)
            let reply = try #require(OpenStageMCPServer.handleLine(input, sendRequest: sender))
            return try #require(try JSONSerialization.jsonObject(with: reply) as? [String: Any])
        }

        // initialize
        let initResp = try callJSON(["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": [:]])
        let initResult = try #require(initResp["result"] as? [String: Any])
        #expect(initResult["protocolVersion"] as? String == OpenStageMCPServer.protocolVersion)

        // notifications/initialized returns nil
        let notifData = try JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "method": "notifications/initialized"])
        #expect(OpenStageMCPServer.handleLine(notifData, sendRequest: sender) == nil)

        // tools/list returns 15 tools
        let toolsResp = try callJSON(["jsonrpc": "2.0", "id": 2, "method": "tools/list"])
        let tools = try #require((toolsResp["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        #expect(tools.count == 15)

        // resources/list returns 3 resources
        let resResp = try callJSON(["jsonrpc": "2.0", "id": 3, "method": "resources/list"])
        let resources = try #require((resResp["result"] as? [String: Any])?["resources"] as? [[String: Any]])
        #expect(resources.count == 3)

        // resources/read returns openstage://packs
        let readResp = try callJSON(["jsonrpc": "2.0", "id": 4, "method": "resources/read", "params": ["uri": "openstage://packs"]])
        let contents = try #require((readResp["result"] as? [String: Any])?["contents"] as? [[String: Any]])
        #expect(contents.first?["text"] as? String == #"[{"slug":"kegel-pacer","enabled":false}]"#)

        // tools/call forwards curfew rejection as isError: true
        let curfewResp = try callJSON([
            "jsonrpc": "2.0",
            "id": 5,
            "method": "tools/call",
            "params": ["name": "openstage_pack_trigger", "arguments": ["target": "kegel-pacer"]]
        ])
        let curfewResult = try #require(curfewResp["result"] as? [String: Any])
        #expect(curfewResult["isError"] as? Bool == true)

        // tools/call ui_pacer forwards placement
        let pacerResp = try callJSON([
            "jsonrpc": "2.0",
            "id": 6,
            "method": "tools/call",
            "params": ["name": "openstage_ui_pacer", "arguments": ["title": "Kegel", "phases": "Contract:5,Relax:5", "cycles": 4, "placement": "cursor"]]
        ])
        let pacerResult = try #require(pacerResp["result"] as? [String: Any])
        #expect(pacerResult["isError"] as? Bool == false)
        let pacerContent = try #require((pacerResult["content"] as? [[String: Any]])?.first?["text"] as? String)
        #expect(pacerContent.contains("--placement cursor"))

        // malformed JSON returns -32700
        let badReply = try #require(OpenStageMCPServer.handleLine(Data("{oops".utf8), sendRequest: sender))
        let badObj = try #require(try JSONSerialization.jsonObject(with: badReply) as? [String: Any])
        #expect((badObj["error"] as? [String: Any])?["code"] as? Int == -32700)

        // Bool must NOT coerce to Int for numeric arguments
        let boolResp = try callJSON([
            "jsonrpc": "2.0",
            "id": 7,
            "method": "tools/call",
            "params": ["name": "openstage_display_brightness", "arguments": ["percent": true]]
        ])
        let boolResult = try #require(boolResp["result"] as? [String: Any])
        #expect(boolResult["isError"] as? Bool == true)

        // Empty or non-string placement returns isError: true instead of silently defaulting
        for badPlacement in ["", 123, true] as [Any] {
            let badPlaceResp = try callJSON([
                "jsonrpc": "2.0",
                "id": 8,
                "method": "tools/call",
                "params": ["name": "openstage_ui_pacer", "arguments": ["title": "Kegel", "phases": "Contract:5", "placement": badPlacement]]
            ])
            let badPlaceResult = try #require(badPlaceResp["result"] as? [String: Any])
            #expect(badPlaceResult["isError"] as? Bool == true)
        }
    }

    @Test("URLSchemeRouter parses extensions panel aliases and pack trigger route")
    func urlSchemeRoutes() throws {
        let router = URLSchemeRouter()
        for alias in ["extensions", "plugins", "modules", "packs", "mcp"] {
            let url = try #require(URL(string: "openstage://settings/\(alias)"))
            #expect(try router.parse(url) == .openSettings(panel: .extensions))
        }
        let triggerURL = try #require(URL(string: "openstage://pack/trigger?slug=kegel-pacer"))
        #expect(try router.parse(triggerURL) == .triggerPack(query: "kegel-pacer"))
    }

    @Test("Headless overlay controllers and ExtensionsSettingsPanel render cleanly in en and zh-Hans")
    func headlessOverlaysAndSettingsPanelRender() async throws {
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        let cardCtrl = SurfaceCardOverlayController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        let rimCtrl = SurfaceRimGlowOverlayController(orderPanelsOnScreen: false)
        let pacerCtrl = PacerRingOverlayController(orderPanelsOnScreen: false, forceVisualEffectFallback: true)
        defer {
            cardCtrl.dismiss()
            rimCtrl.hide()
            pacerCtrl.dismiss()
        }

        cardCtrl.present(
            payload: SurfaceCardPayload(title: "Lunch", body: "Step away", sourceLabel: "lunch-break", todayCount: 1, hasPacer: false),
            language: .english
        )
        #expect(cardCtrl.isVisible == true)

        rimCtrl.present(
            payload: SurfaceRimPayload(text: "Hydrate", tone: .calm, durationSeconds: 10, endsAt: Date().addingTimeInterval(10)),
            language: .english,
            displayFrames: [CGRect(x: 0, y: 0, width: 1280, height: 800)]
        )
        #expect(rimCtrl.isVisible == true)
        #expect(rimCtrl.allWindowsIgnoreMouseEvents == true)

        pacerCtrl.present(
            payload: SurfacePacerPayload(
                title: "提肛",
                phases: [
                    PacerPhaseStepRecord(label: "收缩", kind: .contract, durationSeconds: 2),
                    PacerPhaseStepRecord(label: "放松", kind: .relax, durationSeconds: 2)
                ],
                cycles: 1,
                enableAudioCue: false
            ),
            language: .simplifiedChinese,
            audioGuide: NoOpSleepAudioGuide()
        )
        #expect(pacerCtrl.isVisible == true)
        pacerCtrl.advanceOneSecond()
        #expect(pacerCtrl.viewModel.remainingInPhaseSeconds == 1)
        pacerCtrl.advanceOneSecond()
        #expect(pacerCtrl.viewModel.currentPhaseIndex == 1)
        pacerCtrl.advanceOneSecond()
        pacerCtrl.advanceOneSecond()
        #expect(pacerCtrl.viewModel.isCompleted == true)

        // Render ExtensionsSettingsPanel in both tabs and languages
        let vm = harness.container.settingsViewModel
        vm.selectedPanel = .extensions
        for lang in [AppLanguage.english, .simplifiedChinese] {
            harness.container.preferencesStore.languageOverride = lang
            for tab in ExtensionsSettingsTab.allCases {
                vm.selectedExtensionsTab = tab
                let host = NSHostingView(
                    rootView: ExtensionsSettingsPanel(viewModel: vm)
                        .environment(\.openStageForceVisualEffectFallback, true)
                )
                host.frame = NSRect(x: 0, y: 0, width: 680, height: 600)
                host.layoutSubtreeIfNeeded()
            }
        }
    }

    @Test("Cursor-following pacer halo is click-through, flips pill near right edge, switches modes cleanly, and auto-completes")
    func cursorFollowingPacerHaloBehavior() async throws {
        let screen = CGRect(x: 0, y: 0, width: 1280, height: 800)

        // Centered pointer keeps pill on right with ring centered on pointer
        let normal = PacerRingOverlayController.computeCursorWindowLayout(pointer: NSPoint(x: 400, y: 400), screenFrame: screen)
        #expect(normal.pillOnLeft == false)
        #expect(abs((normal.windowFrame.minX + PacerRingOverlayController.cursorRingCenterOffset) - 400) < 0.01)
        #expect(abs(normal.windowFrame.midY - 400) < 0.01)

        // Near right edge flips pill to left and keeps window fully inside screen bounds
        let rightEdge = PacerRingOverlayController.computeCursorWindowLayout(pointer: NSPoint(x: 1240, y: 400), screenFrame: screen)
        #expect(rightEdge.pillOnLeft == true)
        #expect(rightEdge.windowFrame.maxX <= screen.maxX)

        // Negative-origin secondary display clamps inside that monitor's bounds
        let negScreen = CGRect(x: -1440, y: -200, width: 1440, height: 900)
        let negLayout = PacerRingOverlayController.computeCursorWindowLayout(pointer: NSPoint(x: -30, y: -195), screenFrame: negScreen)
        #expect(negLayout.pillOnLeft == true)
        #expect(negLayout.windowFrame.maxX <= negScreen.maxX)
        #expect(negLayout.windowFrame.minY >= negScreen.minY)

        // Narrow screen (width < canvas width) clamps safely without crashing
        let narrowScreen = CGRect(x: 0, y: 0, width: 200, height: 150)
        let narrowLayout = PacerRingOverlayController.computeCursorWindowLayout(pointer: NSPoint(x: 100, y: 75), screenFrame: narrowScreen)
        #expect(narrowLayout.windowFrame.minX == 4)
        #expect(narrowLayout.windowFrame.minY >= 4)

        // Controller integration
        let pointerBox = OSAllocatedUnfairLock<NSPoint>(initialState: NSPoint(x: 400, y: 400))
        let ctrl = PacerRingOverlayController(
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            pointerLocationProvider: { pointerBox.withLock { $0 } },
            screenFrameProvider: { _ in screen },
            cursorAutoCompleteDelay: .milliseconds(30)
        )
        defer { ctrl.dismiss() }

        var autoCompleted = false
        ctrl.onComplete = { autoCompleted = true }

        let cursorPayload = SurfacePacerPayload(
            title: "定时提肛",
            phases: [
                PacerPhaseStepRecord(label: "收缩", kind: .contract, durationSeconds: 1),
                PacerPhaseStepRecord(label: "放松", kind: .relax, durationSeconds: 1)
            ],
            cycles: 1,
            enableAudioCue: false,
            placement: .followCursor
        )
        ctrl.present(payload: cursorPayload, language: .simplifiedChinese, audioGuide: NoOpSleepAudioGuide())
        #expect(ctrl.isVisible == true)
        #expect(ctrl.activePlacement == .followCursor)
        #expect(ctrl.isClickThrough == true)
        #expect(ctrl.viewModel.pillOnLeft == false)

        // Move pointer near right edge -> pill flips left
        pointerBox.withLock { $0 = NSPoint(x: 1250, y: 300) }
        ctrl.updateCursorPositionNow()
        #expect(ctrl.viewModel.pillOnLeft == true)
        #expect((ctrl.currentWindowFrame?.maxX ?? 0) <= screen.maxX)

        // Switching same controller to screenCenter replaces click-through cursor window with interactive panel
        let centerPayload = SurfacePacerPayload(
            title: "拉伸",
            phases: [PacerPhaseStepRecord(label: "伸展", kind: .move, durationSeconds: 2)],
            cycles: 1,
            enableAudioCue: false,
            placement: .screenCenter
        )
        ctrl.present(payload: centerPayload, language: .simplifiedChinese, audioGuide: NoOpSleepAudioGuide())
        #expect(ctrl.activePlacement == .screenCenter)
        #expect(ctrl.isClickThrough == false)

        // Switch back to followCursor and verify auto-completion triggers onComplete
        ctrl.present(payload: cursorPayload, language: .simplifiedChinese, audioGuide: NoOpSleepAudioGuide())
        #expect(ctrl.activePlacement == .followCursor)
        ctrl.advanceOneSecond()
        #expect(ctrl.viewModel.currentPhaseIndex == 1)
        ctrl.advanceOneSecond()
        #expect(ctrl.viewModel.isCompleted == true)
        try await Task.sleep(for: .milliseconds(120))
        #expect(autoCompleted == true)
    }
}
