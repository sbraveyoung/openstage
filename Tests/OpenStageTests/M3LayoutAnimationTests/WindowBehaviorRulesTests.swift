@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import Testing

@Suite("M3 WindowBehaviorRules")
struct WindowBehaviorRulesTests {
    @Test("Evaluates exclude, float, center, tile-ignore, and runtime toggles with proper precedence")
    func ruleEvaluationPrecedence() {
        let record = AppRoutingRulesRecord(
            popupBundleIDs: ["com.example.Popup"],
            stageExcludedBundleIDs: ["com.example.Excluded"],
            tileIgnoredBundleIDs: ["com.example.IgnoreTile"],
            floatingBundleIDs: ["com.example.Floating"],
            centeredBundleIDs: ["com.example.Centered"]
        )
        let rules = WindowBehaviorRules(rulesRecord: record)

        // Standard tileable window
        let normal = WindowLayoutCandidate(windowID: WindowID(1), pid: 10, bundleIdentifier: "com.apple.Safari")
        let dNormal = rules.evaluate(normal, stageMode: .native, displayStableKey: "MAIN")
        #expect(dNormal.disposition == .tile)
        #expect(dNormal.isTileEligible == true)
        #expect(dNormal.isSnapEligible == true)

        // Exclusions
        let minimized = WindowLayoutCandidate(windowID: WindowID(2), pid: 10, bundleIdentifier: "com.apple.Safari", isMinimized: true)
        #expect(rules.evaluate(minimized, stageMode: .native).disposition == .exclude)

        let fullscreen = WindowLayoutCandidate(windowID: WindowID(3), pid: 10, bundleIdentifier: "com.apple.Safari", isFullscreen: true)
        #expect(rules.evaluate(fullscreen, stageMode: .native).disposition == .exclude)

        let systemDialog = WindowLayoutCandidate(windowID: WindowID(4), pid: 10, bundleIdentifier: "com.apple.Safari", subrole: "AXSystemDialog")
        #expect(rules.evaluate(systemDialog, stageMode: .native).disposition == .exclude)

        let popup = WindowLayoutCandidate(windowID: WindowID(5), pid: 10, bundleIdentifier: "com.example.popup")
        #expect(rules.evaluate(popup, stageMode: .native).disposition == .exclude)

        let stageExcluded = WindowLayoutCandidate(windowID: WindowID(6), pid: 10, bundleIdentifier: "com.example.excluded")
        #expect(rules.evaluate(stageExcluded, stageMode: .native).disposition == .exclude)

        let immovable = WindowLayoutCandidate(windowID: WindowID(7), pid: 10, bundleIdentifier: "com.apple.Safari", isMovable: false)
        #expect(rules.evaluate(immovable, stageMode: .native).disposition == .exclude)

        // Float / Center / IgnoreTile
        let floatingApp = WindowLayoutCandidate(windowID: WindowID(8), pid: 10, bundleIdentifier: "com.example.Floating")
        let dFloat = rules.evaluate(floatingApp, stageMode: .native)
        #expect(dFloat.disposition == .float)
        #expect(dFloat.isTileEligible == false)
        #expect(dFloat.isSnapEligible == true)

        let centeredApp = WindowLayoutCandidate(windowID: WindowID(9), pid: 10, bundleIdentifier: "com.example.Centered")
        #expect(rules.evaluate(centeredApp, stageMode: .native).disposition == .center)

        let ignoredApp = WindowLayoutCandidate(windowID: WindowID(10), pid: 10, bundleIdentifier: "com.example.IgnoreTile")
        #expect(rules.evaluate(ignoredApp, stageMode: .native).disposition == .ignoreTile)

        let nonResizable = WindowLayoutCandidate(windowID: WindowID(11), pid: 10, bundleIdentifier: "com.apple.Safari", isResizable: false)
        #expect(rules.evaluate(nonResizable, stageMode: .native).disposition == .ignoreTile)

        // Runtime per-window toggles
        #expect(rules.toggleWindowFloat(WindowID(1)) == true)
        #expect(rules.evaluate(normal, stageMode: .native).disposition == .float)
        #expect(rules.toggleWindowFloat(WindowID(1)) == false)
        #expect(rules.toggleWindowTileIgnore(WindowID(1)) == true)
        #expect(rules.evaluate(normal, stageMode: .native).disposition == .ignoreTile)
    }

    @Test("Cross-display mixed mode overrides and centeredFrame helper work accurately")
    func crossDisplayMixedModeAndTrackedCandidate() {
        let rules = WindowBehaviorRules(
            rulesRecord: AppRoutingRulesRecord(centeredBundleIDs: ["com.apple.Preview"]),
            displayModeOverrides: ["EXT-BENTO": .bentoBox]
        )

        let mainMonitor = M3TestFixtures.makeMonitor(
            displayID: 1,
            index: 1,
            uuid: "MAIN",
            hardwareSerial: "M1",
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 1080,
            isMain: true
        )
        let extMonitor = M3TestFixtures.makeMonitor(
            displayID: 2,
            index: 2,
            uuid: "EXT",
            hardwareSerial: "E2",
            appKitFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
            appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1440),
            primaryDisplayHeight: 1080,
            isMain: false
        )
        rules.setDisplayModeOverride(.tabbedLayout, forDisplayStableKey: extMonitor.stableKey)

        let tracked = TrackedWindow(
            windowID: WindowID(99),
            pid: 42,
            bundleIdentifier: "com.apple.Notes",
            appName: "Notes",
            title: "Scratchpad",
            frame: CGRect(x: 50, y: 50, width: 800, height: 600),
            displayStableKey: mainMonitor.stableKey,
            displayID: mainMonitor.displayID,
            isMinimized: false,
            isFocused: true,
            isMain: true,
            isFullscreen: false,
            isHiddenByApp: false,
            fingerprint: WindowFingerprint(
                bundleIdentifier: "com.apple.Notes",
                processName: "Notes",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                axIdentifier: nil,
                normalizedTitle: "scratchpad",
                approximateSize: CGSize(width: 800, height: 600)
            ),
            lastSeenAt: Date()
        )

        let candidate = WindowLayoutCandidate(trackedWindow: tracked)
        let onMain = rules.handleCrossDisplayTransition(candidate: candidate, toDisplay: mainMonitor, stageMode: .native)
        let onExt = rules.handleCrossDisplayTransition(candidate: candidate, toDisplay: extMonitor, stageMode: .native)

        #expect(onMain.effectiveMode == .native)
        #expect(onMain.targetDisplayStableKey == mainMonitor.stableKey)
        #expect(onExt.effectiveMode == .tabbedLayout)
        #expect(onExt.targetDisplayStableKey == extMonitor.stableKey)

        // Centered frame inside mainMonitor.safeAreaFrame
        let centered = rules.centeredFrame(for: CGSize(width: 800, height: 600), in: mainMonitor)
        #expect(mainMonitor.safeAreaFrame.contains(centered))
        #expect(centered.size == CGSize(width: 800, height: 600))
        #expect(abs(centered.midX - mainMonitor.safeAreaFrame.midX) <= 1.0)
        #expect(abs(centered.midY - mainMonitor.safeAreaFrame.midY) <= 1.0)
    }

    @Test("WindowBehaviorRules trims displayModeOverrides keys in init and resolves defaultMode fallback")
    func displayModeOverridesTrimmedAndDefaultModeWired() {
        let rules = WindowBehaviorRules(
            displayModeOverrides: ["  EXT-A \n": .bentoBox, "   ": .tabbedLayout],
            defaultMode: .tabbedLayout
        )
        #expect(rules.allDisplayModeOverrides() == ["EXT-A": .bentoBox])
        #expect(rules.resolvedDisplayMode(for: "EXT-A", stageMode: .native) == .bentoBox)
        #expect(rules.resolvedDisplayMode(for: "  EXT-A ", stageMode: .native) == .bentoBox)
        #expect(rules.resolvedDisplayMode(for: "UNKNOWN") == .tabbedLayout)

        rules.setDefaultMode(.bentoBox)
        #expect(rules.resolvedDisplayMode(for: "UNKNOWN") == .bentoBox)
        #expect(rules.resolvedDisplayMode(for: "UNKNOWN", stageMode: .native) == .native)
    }
}
