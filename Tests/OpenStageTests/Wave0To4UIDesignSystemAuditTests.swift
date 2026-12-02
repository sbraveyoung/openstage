import AppKit
@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import SwiftUI
import Testing

@Suite("Wave 0-4 Full UI Design System, Accessibility & Site Audit Tests")
struct Wave0To4UIDesignSystemAuditTests {
    private static func repoRootURL(filePath: StaticString = #filePath) -> URL {
        URL(fileURLWithPath: "\(filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private static func swiftFiles(under relativeDir: String) -> [URL] {
        let dirURL = repoRootURL().appendingPathComponent(relativeDir, isDirectory: true)
        guard let enumerator = FileManager.default.enumerator(
            at: dirURL,
            includingPropertiesForKeys: nil
        ) else {
            return []
        }
        var urls: [URL] = []
        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            urls.append(fileURL)
        }
        return urls.sorted { $0.path < $1.path }
    }

    @Test("Wave 0: ObsidianTheme exports integer HUD typography scale, hit target, and traffic-light tokens")
    @MainActor
    func obsidianThemeExtendedTokensAndGlassDefaults() {
        #expect(ObsidianTheme.hudTinyFontSize == 10.0)
        #expect(ObsidianTheme.hudCaptionFontSize == 11.0)
        #expect(ObsidianTheme.hudBodyFontSize == 12.0)
        #expect(ObsidianTheme.hudLabelFontSize == 13.0)
        #expect(ObsidianTheme.hudSubtitleFontSize == 15.0)
        #expect(ObsidianTheme.hudTitleFontSize == 16.0)
        #expect(ObsidianTheme.iconButtonMinHitSize == 24.0)

        let _ = ObsidianTheme.trafficRed
        let _ = ObsidianTheme.trafficYellow
        let _ = ObsidianTheme.trafficGreen
        let _ = ObsidianTheme.notificationDotRed

        let defaultGlass = SystemGlassView(forceVisualEffectFallback: true)
        #expect(defaultGlass.cornerRadius == ObsidianTheme.panelCornerRadius)

        let defaultPanel = LiquidGlassPanel(
            contentRect: NSRect(x: 0, y: 0, width: 220, height: 140),
            forceVisualEffectFallback: true
        )
        #expect(defaultPanel.glassView.cornerRadius == ObsidianTheme.panelCornerRadius)
        defaultPanel.close()
    }

    @Test("Wave 0: KeyRecorderNSView clear button uses vector symbol image and exposes accessibility metadata")
    @MainActor
    func keyRecorderVectorIconAndAccessibility() {
        let recorder = KeyRecorderNSView(useGlassBackground: false)
        recorder.frame = NSRect(x: 0, y: 0, width: 160, height: 28)
        recorder.layoutSubtreeIfNeeded()

        func findButtons(in view: NSView) -> [NSButton] {
            var collected: [NSButton] = []
            if let btn = view as? NSButton {
                collected.append(btn)
            }
            for sub in view.subviews {
                collected.append(contentsOf: findButtons(in: sub))
            }
            return collected
        }

        let buttons = findButtons(in: recorder)
        #expect(!buttons.isEmpty)
        if let clearButton = buttons.first {
            #expect(clearButton.title.isEmpty)
            #expect(clearButton.image != nil)
            #expect((clearButton.accessibilityLabel() ?? "").isEmpty == false)
        }
        #expect((recorder.accessibilityLabel() ?? "").isEmpty == false)
    }

    @Test("Wave 0-3: Settings panels disallow nested double-glass KeyRecorderView and .rulesync avoids TS boilerplate")
    func doubleGlassAndRulesyncContract() throws {
        let settingsFiles = Self.swiftFiles(under: "Sources/OpenStage/UI/Settings")
        #expect(!settingsFiles.isEmpty)
        for url in settingsFiles {
            let text = try String(contentsOf: url, encoding: .utf8)
            let lines = text.components(separatedBy: .newlines)
            for (idx, line) in lines.enumerated() where line.contains("KeyRecorderView(") {
                let end = min(lines.count, idx + 15)
                let slice = lines[idx..<end].joined(separator: "\n")
                #expect(
                    slice.contains("useGlassBackground: false"),
                    "Nested glass in \(url.lastPathComponent):\(idx + 1)"
                )
            }
        }

        let overviewURL = Self.repoRootURL().appendingPathComponent(".rulesync/rules/overview.md")
        let overview = try String(contentsOf: overviewURL, encoding: .utf8)
        #expect(!overview.contains("Use TypeScript for all new code"))
        #expect(overview.contains("Swift 6"))
    }

    @Test("Wave 0-3: Zero bare Color.accentColor, Color.orange/red/green, or unapproved Color(red:) remain in migrated UI modules")
    func semanticColorAndThemeTokenCompliance() throws {
        let uiFiles = Self.swiftFiles(under: "Sources/OpenStage/UI")
        #expect(!uiFiles.isEmpty)

        let forbiddenNamedColors = ["Color.orange", "Color.red", "Color.green", "Color.blue", "Color.purple"]
        let bareRGBAllowedFiles = Set(["ObsidianTheme.swift", "SnapWheelParityComponents.swift"])
        let accentDisallowedDirs = [
            "/StagesBar/",
            "/Switcher/",
            "/AIStaging/",
            "/Onboarding/",
            "/Settings/"
        ]
        let accentDisallowedOverlayFiles = Set([
            "PresetPaneTabOverlay.swift",
            "NativeTabGroupStripOverlay.swift",
            "GlassSurface.swift",
            "TabStackDropOverlay.swift",
            "WorkspaceRestoreHUDController.swift",
            "DisconnectedDisplayReminderController.swift",
            "BSPResizeOverlay.swift"
        ])

        for url in uiFiles {
            let path = url.path
            let name = url.lastPathComponent
            let text = try String(contentsOf: url, encoding: .utf8)
            let lines = text.components(separatedBy: .newlines)

            for (idx, line) in lines.enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("//") { continue }
                for forbidden in forbiddenNamedColors {
                    #expect(!trimmed.contains(forbidden), "\(forbidden) in \(name):\(idx + 1)")
                }
                if !bareRGBAllowedFiles.contains(name) {
                    #expect(!trimmed.contains("Color(red:"), "Bare Color(red:) in \(name):\(idx + 1)")
                }
                if accentDisallowedDirs.contains(where: { path.contains($0) }) || accentDisallowedOverlayFiles.contains(name) {
                    #expect(
                        !trimmed.contains("Color.accentColor") && !trimmed.contains(".accentColor"),
                        "Color.accentColor in \(name):\(idx + 1)"
                    )
                }
            }
        }
    }

    @Test("Wave 1-3: High-frequency HUD views eliminate <=9.5pt/half-point fonts and protect animations with reduceMotion")
    func typographyMotionAndAccessibilityCompliance() throws {
        let strictFontFiles = [
            "Sources/OpenStage/UI/StagesBar/StagesBarView.swift",
            "Sources/OpenStage/UI/Overlays/PresetPaneTabOverlay.swift",
            "Sources/OpenStage/UI/Overlays/NativeTabGroupStripOverlay.swift",
            "Sources/OpenStage/UI/SnapWheel/SnapWheelView.swift",
            "Sources/OpenStage/UI/Shared/ObsidianTheme.swift"
        ]
        let fontRegex = try NSRegularExpression(pattern: #"\.system\(size:\s*([0-9]+(?:\.[0-9]+)?)"#)
        for rel in strictFontFiles {
            let url = Self.repoRootURL().appendingPathComponent(rel)
            let text = try String(contentsOf: url, encoding: .utf8)
            let nsText = text as NSString
            let matches = fontRegex.matches(in: text, range: NSRange(location: 0, length: nsText.length))
            for m in matches {
                let sizeStr = nsText.substring(with: m.range(at: 1))
                let size = Double(sizeStr) ?? 0
                #expect(!sizeStr.contains("."), "Half-point font \(sizeStr) in \(url.lastPathComponent)")
                #expect(size >= 10.0, "Tiny font \(sizeStr)pt in \(url.lastPathComponent)")
            }
        }

        let motionGuardedFiles = [
            "Sources/OpenStage/UI/AIStaging/AIStagingView.swift",
            "Sources/OpenStage/UI/Overlays/BSPResizeOverlay.swift",
            "Sources/OpenStage/UI/Overlays/PresetPaneTabOverlay.swift",
            "Sources/OpenStage/UI/StagesBar/StagesBarView.swift"
        ]
        for rel in motionGuardedFiles {
            let url = Self.repoRootURL().appendingPathComponent(rel)
            let text = try String(contentsOf: url, encoding: .utf8)
            #expect(text.contains("accessibilityReduceMotion"), "Missing accessibilityReduceMotion in \(url.lastPathComponent)")
        }

        let a11yRequiredDirs = [
            "Sources/OpenStage/UI/Settings",
            "Sources/OpenStage/UI/Onboarding",
            "Sources/OpenStage/UI/StagesBar",
            "Sources/OpenStage/UI/SnapWheel",
            "Sources/OpenStage/UI/Switcher",
            "Sources/OpenStage/UI/AIStaging",
            "Sources/OpenStage/UI/Overlays"
        ]
        var totalA11yCount = 0
        for dir in a11yRequiredDirs {
            var dirCount = 0
            for url in Self.swiftFiles(under: dir) {
                let text = try String(contentsOf: url, encoding: .utf8)
                dirCount += text.components(separatedBy: "accessibilityLabel").count - 1
            }
            totalA11yCount += dirCount
            #expect(dirCount > 0, "Expected accessibilityLabel coverage in \(dir)")
        }
        #expect(totalA11yCount >= 25)
    }

    @Test("Wave 2: OnboardingViewModel.reportStatus updates visible banner error state deterministically")
    @MainActor
    func onboardingViewModelReportStatus() {
        let suite = "com.openstage.wave2.onb.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let pm = PermissionsManager(
            checker: FakeTCCChecker(),
            observeSystemNotifications: false
        )
        let vm = OnboardingViewModel(
            permissionsManager: pm,
            launchAtLogin: NoOpLaunchAtLoginController(),
            shortcutPresetStore: ShortcutPresetStore(userDefaults: defaults),
            preferencesStore: SettingsPreferencesStore(userDefaults: defaults)
        )
        vm.reportStatus("Stage Manager failed", isError: true)
        #expect(vm.lastStatusMessage == "Stage Manager failed")
        #expect(vm.lastStatusIsError == true)

        vm.reportStatus("Stage Manager disabled", isError: false)
        #expect(vm.lastStatusMessage == "Stage Manager disabled")
        #expect(vm.lastStatusIsError == false)
    }

    @Test("Wave 4: Static site enforces skip-link, nowrap badges, :root traffic tokens, and responsive minmax grids")
    func staticSiteCSSAndHTMLContracts() throws {
        let root = Self.repoRootURL()
        let indexHTML = try String(contentsOf: root.appendingPathComponent("site/index.html"), encoding: .utf8)
        let docsHTML = try String(contentsOf: root.appendingPathComponent("site/docs.html"), encoding: .utf8)
        let stylesCSS = try String(contentsOf: root.appendingPathComponent("site/styles.css"), encoding: .utf8)

        #expect(indexHTML.contains("class=\"skip-link\""))
        #expect(indexHTML.contains("id=\"main-content\""))
        #expect(docsHTML.contains("class=\"skip-link\""))
        #expect(docsHTML.contains("id=\"main-content\""))

        #expect(stylesCSS.contains(".skip-link"))
        #expect(stylesCSS.contains("--tl-red:"))
        #expect(stylesCSS.contains("--btn-primary-fg:"))
        #expect(stylesCSS.contains("white-space: nowrap;"))
        #expect(stylesCSS.contains("grid-template-columns: minmax(0, 1fr);"))
    }
}
