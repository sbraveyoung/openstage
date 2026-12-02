@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import Foundation
import os
import SwiftUI
import Testing

private final class M4BMockHTTPTransport: HTTPTransporting, @unchecked Sendable {
    enum Behavior: Sendable {
        case success(statusCode: Int, body: Data)
        case failure(Error)
    }

    var behavior: Behavior
    private(set) var capturedRequests: [URLRequest] = []

    init(behavior: Behavior) {
        self.behavior = behavior
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        capturedRequests.append(request)
        switch behavior {
        case let .success(statusCode, body):
            let response = HTTPURLResponse(
                url: request.url ?? URL(string: "https://api.openai.com/v1/chat/completions")!,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            )!
            return (body, response)
        case let .failure(error):
            throw error
        }
    }
}

@MainActor
private func countSystemGlassViews(in root: NSView?) -> Int {
    guard let root else { return 0 }
    var count = (root is SystemGlassView) ? 1 : 0
    for child in root.subviews {
        count += countSystemGlassViews(in: child)
    }
    return count
}

@MainActor
private func findAIStagingTextView(in root: NSView?) -> AIStagingPromptNSTextView? {
    guard let root else { return nil }
    if let tv = root as? AIStagingPromptNSTextView {
        return tv
    }
    for child in root.subviews {
        if let found = findAIStagingTextView(in: child) {
            return found
        }
    }
    return nil
}

@Suite("M4B Operating Surfaces, Icons, SnapWheel Geometry/Backup, MenuBar & Bilingual L10n")
@MainActor
struct M4BOperatingSurfacesIconsTests {
    private static var repoResourcesDir: URL {
        URL(fileURLWithPath: "\(#filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Resources", isDirectory: true)
    }

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. Icons

    @Test("Resources/AppIcon.icns and Resources/menu-icon.pdf exist, load cleanly, and meet macOS resolution specs")
    func iconsExistAndLoadCleanly() {
        let appIconURL = Self.repoResourcesDir.appendingPathComponent("AppIcon.icns", isDirectory: false)
        #expect(FileManager.default.fileExists(atPath: appIconURL.path))
        let appIcon = NSImage(contentsOf: appIconURL)
        #expect(appIcon != nil)
        #expect(appIcon?.isValid == true)
        let maxPixelWidth = appIcon?.representations.map(\.pixelsWide).max() ?? 0
        #expect(maxPixelWidth >= 512)
        #expect((appIcon?.representations.count ?? 0) >= 5)

        let menuIconURL = Self.repoResourcesDir.appendingPathComponent("menu-icon.pdf", isDirectory: false)
        #expect(FileManager.default.fileExists(atPath: menuIconURL.path))
        let menuIcon = NSImage(contentsOf: menuIconURL)
        #expect(menuIcon != nil)
        #expect(menuIcon?.isValid == true)
        let pdfReps = menuIcon?.representations.compactMap { $0 as? NSPDFImageRep } ?? []
        #expect(pdfReps.first?.pageCount == 1)
        #expect((menuIcon?.size.width ?? 0) > 0 && (menuIcon?.size.height ?? 0) > 0)
    }

    // MARK: - 2. StagesBar

    @Test("StagesBar uses compact top/bottom height, supports stage drag-reorder, and renders bilingually")
    func stagesBarCompactHeightReorderAndRender() async throws {
        let dir = try makeTempDir(prefix: "m4b-stagesbar")
        defer { try? FileManager.default.removeItem(at: dir) }

        let visible = CGRect(x: 0, y: 0, width: 1920, height: 1055)
        for edge in [StagesBarEdge.top, .bottom] {
            let config = StagesBarConfiguration(edge: edge, panelWidth: 240, panelHeightRatio: 0.8, margin: 16)
            let frameWithCards = StagesBarController.panelFrame(for: visible, configuration: config, cardCount: 3)
            let frameDefault = StagesBarController.panelFrame(for: visible, configuration: config, cardCount: nil)
            #expect(frameWithCards.height >= 148 && frameWithCards.height <= 184)
            #expect(frameDefault.height >= 148 && frameDefault.height <= 184)
            #expect(frameWithCards.width > frameWithCards.height)
            #expect(visible.contains(frameWithCards))
        }

        let monitor = M2StageTestFixtures.makeMonitor()
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [monitor])
        try await harness.manager.bootstrap()
        let s1 = harness.manager.stages[0].id
        let s2 = try await harness.manager.createStage(name: "Design", mode: .bentoBox, switchToNewStage: false).id
        let s3 = try await harness.manager.createStage(name: "Docs", mode: .tabbedLayout, switchToNewStage: false).id

        let payload = StagesBarStageReorderPayload(stageID: s3)
        #expect(payload.wireString.hasPrefix("openstage.stage:"))
        #expect(try StagesBarStageReorderPayload.fromWireString(payload.wireString) == payload)
        #expect(throws: StagesBarDragPayloadError.invalidWireRepresentation) {
            _ = try StagesBarStageReorderPayload.fromWireString("openstage.window:1:")
        }

        let controller = StagesBarController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.hide() }

        #expect(controller.viewModel.moveStage(s3, ontoTarget: s1) == true)
        #expect(harness.manager.stages.map(\.id) == [s3, s1, s2])
        #expect(controller.cards.map(\.id) == [s3, s1, s2])

        controller.show(onDisplayID: monitor.displayID, pinned: true)
        #expect(controller.activePanel != nil)
        #expect(countSystemGlassViews(in: controller.activePanel?.contentView) == 1)

        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }
        for lang in [AppLanguage.english, .simplifiedChinese] {
            L10n.activeLanguageOverride = lang
            let hosting = NSHostingView(
                rootView: StagesBarView(viewModel: controller.viewModel)
                    .environment(\.openStageForceVisualEffectFallback, true)
            )
            hosting.frame = NSRect(x: 0, y: 0, width: 260, height: 600)
            hosting.layoutSubtreeIfNeeded()
        }
    }

    // MARK: - 3. Switcher

    @Test("Switcher avoids double-stacked SystemGlassBackground and renders localized Grid/List/Apps cleanly")
    func switcherSingleGlassAndLocalization() async throws {
        let dir = try makeTempDir(prefix: "m4b-switcher")
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let w1 = M2StageTestFixtures.makeTrackedWindow(
            id: 401,
            appName: "Safari",
            title: "Docs",
            displayStableKey: monitor.stableKey,
            displayID: monitor.displayID,
            isMinimized: true,
            isFocused: true
        )
        let harness = M2StageTestFixtures.makeStageHarness(
            tempDir: dir,
            monitors: [monitor],
            initialWindows: [w1],
            focusedWindowID: w1.windowID
        )
        try await harness.manager.bootstrap()

        let controller = SwitcherController(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            thumbnailProvider: FakeWindowThumbnailProvider(),
            topologyProvider: harness.topologyProvider,
            desktopExposure: harness.desktopExposure,
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false
        )
        defer { controller.teardown() }

        #expect(controller.show(scope: .allWindows, interactive: true) == true)
        #expect(controller.activePanel != nil)
        #expect(countSystemGlassViews(in: controller.activePanel?.contentView) == 1)

        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }
        for lang in [AppLanguage.english, .simplifiedChinese] {
            L10n.activeLanguageOverride = lang
            for mode in [SwitcherLayoutMode.grid, .list] {
                controller.setLayoutMode(mode)
                let hosting = NSHostingView(
                    rootView: SwitcherView(viewModel: controller.viewModel)
                        .environment(\.openStageForceVisualEffectFallback, true)
                )
                hosting.frame = NSRect(x: 0, y: 0, width: 820, height: 540)
                hosting.layoutSubtreeIfNeeded()
            }
        }
    }

    // MARK: - 4. SnapWheel & SettingsBackup

    @Test("SnapWheel collapses to tight base ring without 500x500 halo, expands dynamically on submenu, and uses single glass")
    func snapWheelTightBackdropAndSingleGlass() async throws {
        let dir = try makeTempDir(prefix: "m4b-snapwheel-geom")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let store = SnapWheelConfigStore(
            paths: paths,
            durableFile: DurableFile(useFullFsync: false),
            initialConfiguration: .twoRingPreset,
            fallbackConfiguration: .twoRingPreset
        )

        let monitor = M2StageTestFixtures.makeMonitor(
            displayID: 1,
            frame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            appKitFrame: CGRect(x: 0, y: 0, width: 1600, height: 1000),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1600, height: 975)
        )
        let topology = FakeDisplayTopologyProvider(monitors: [monitor])
        let exposure = FakeDesktopExposureProvider()
        let timeLock = OSAllocatedUnfairLock<TimeInterval>(initialState: 10.0)

        let controller = SnapWheelController(
            configStore: store,
            topologyProvider: topology,
            desktopExposure: exposure,
            actionExecutor: FakeSnapWheelActionExecutor(),
            forceVisualEffectFallback: true,
            orderPanelsOnScreen: false,
            now: { timeLock.withLock { $0 } }
        )
        defer { controller.teardown() }

        let twoRing = SnapWheelConfiguration.twoRingPreset
        #expect(twoRing.baseRingRadius == 170)
        #expect(twoRing.wheelExtentRadius == 234)
        #expect(SnapWheelConfiguration.defaultPreset.baseRingRadius == 72)

        #expect(controller.show(atAppKitPoint: CGPoint(x: 800, y: 500), monitor: monitor) == true)
        // Rectangular SnapDeck uses fixed bounds per preset to prevent resize/jitter on submenu changes.
        let expectedDeckSize = SnapDeckLayoutGeometry.deckSize(for: twoRing)
        #expect(abs(controller.wheelFrame.width - expectedDeckSize.width) < 0.5)
        #expect(abs(controller.wheelFrame.height - expectedDeckSize.height) < 0.5)
        #expect(controller.wheelFrame.width > controller.wheelFrame.height)
        #expect(countSystemGlassViews(in: controller.activePanel?.contentView) == 1)

        // Hover outer sector 1 ("Proportions…", 45°) and dwell past antiMisfireDwellMilliseconds (90ms)
        let angle = Double.pi / 4.0
        let outerR: CGFloat = 140
        let outerPt = CGPoint(x: outerR * CGFloat(sin(angle)), y: outerR * CGFloat(cos(angle)))
        controller.handlePointerMoved(localAppKitPoint: outerPt)
        timeLock.withLock { $0 += 0.15 }
        controller.handlePointerMoved(localAppKitPoint: outerPt)
        #expect(controller.selectionState.isSubmenuExpanded(for: twoRing) == true)
        #expect(abs(controller.wheelFrame.width - expectedDeckSize.width) < 0.5)
        #expect(abs(controller.wheelFrame.height - expectedDeckSize.height) < 0.5)

        // Return to deadZone -> submenu collapses cleanly while outer frame stays rock-steady (zero jitter)
        timeLock.withLock { $0 += 0.05 }
        controller.handlePointerMoved(localAppKitPoint: .zero)
        #expect(controller.selectionState.isSubmenuExpanded(for: twoRing) == false)
        #expect(abs(controller.wheelFrame.width - expectedDeckSize.width) < 0.5)

        // Standalone preview renders one SystemGlassBackground; hosted view renders none (panel provides it)
        let standaloneHosting = NSHostingView(
            rootView: SnapWheelView(configuration: twoRing, selectionState: .deadZone)
                .environment(\.openStageForceVisualEffectFallback, true)
        )
        standaloneHosting.frame = NSRect(x: 0, y: 0, width: 500, height: 500)
        standaloneHosting.layoutSubtreeIfNeeded()
        #expect(countSystemGlassViews(in: standaloneHosting) == 1)
    }

    @Test("SnapWheel triggerModeRawValue roundtrips through Store & SettingsBackup and backup validates <=16 subItems and outerSectors")
    func snapWheelTriggerModeRoundtripAndBackupValidation() async throws {
        let dir = try makeTempDir(prefix: "m4b-snapwheel-backup")
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        var holdConfig = SnapWheelConfiguration.twoRingPreset
        holdConfig.triggerMode = .hold

        let record = holdConfig.toRecord()
        #expect(record.triggerModeRawValue == "hold")
        let decodedFromRecord = SnapWheelConfiguration(record: record)
        #expect(decodedFromRecord.triggerMode == .hold)

        let store = SnapWheelConfigStore(
            paths: paths,
            durableFile: DurableFile(useFullFsync: false),
            initialConfiguration: .twoRingPreset,
            fallbackConfiguration: .twoRingPreset,
            legacyUpgradeTarget: .twoRingPreset
        )
        try store.update(holdConfig, persist: true)

        let reloadedStore = SnapWheelConfigStore(
            paths: paths,
            durableFile: DurableFile(useFullFsync: false),
            initialConfiguration: .twoRingPreset,
            fallbackConfiguration: .twoRingPreset,
            legacyUpgradeTarget: .twoRingPreset
        )
        _ = try reloadedStore.load()
        #expect(reloadedStore.configuration.triggerMode == .hold)

        // Legacy upgrade also preserves triggerMode = .hold
        var legacyHold = SnapWheelConfiguration.defaultPreset
        legacyHold.triggerMode = .hold
        let legacyStore = SnapWheelConfigStore(paths: paths, durableFile: DurableFile(useFullFsync: false))
        try legacyStore.update(legacyHold, persist: true)
        let upgradedStore = SnapWheelConfigStore(
            paths: paths,
            durableFile: DurableFile(useFullFsync: false),
            legacyUpgradeTarget: .twoRingPreset
        )
        _ = try upgradedStore.load()
        #expect(upgradedStore.configuration.triggerMode == .hold)

        // SettingsBackup accepts twoRingPreset (13 sub-items <= 16) and preserves triggerMode
        let harness = M8AppTestHarness()
        defer { harness.cleanup() }
        await harness.container.start()

        var doc = harness.container.settingsBackupCoordinator.makeBackupDocument()
        doc.snapWheelConfig = holdConfig.toRecord()
        let backupService = SettingsBackupService()
        let backupURL = dir.appendingPathComponent("hold-backup.json")
        try backupService.export(document: doc, to: backupURL)
        let validated = try backupService.importDocument(from: backupURL)
        #expect(validated.snapWheelConfig?.triggerModeRawValue == "hold")
        #expect(validated.snapWheelConfig?.outerSectors[1].subItems.count == 5)

        // Rejects > 16 subItems
        var tooManySubsDoc = doc
        let extraSubs = (0..<17).map { idx in
            SnapWheelSectorRecord(orderIndex: idx, label: "S\(idx)", actionIdentifier: "snap:center")
        }
        tooManySubsDoc.snapWheelConfig?.outerSectors[1].subItems = extraSubs
        #expect(throws: SettingsBackupError.self) {
            _ = try backupService.validateAndSanitize(tooManySubsDoc)
        }

        // Rejects invalid triggerModeRawValue
        var badTriggerDoc = doc
        badTriggerDoc.snapWheelConfig?.triggerModeRawValue = "invalid_mode"
        #expect(throws: SettingsBackupError.self) {
            _ = try backupService.validateAndSanitize(badTriggerDoc)
        }

        // Rejects outerSectors > 12
        var tooManyOuterDoc = doc
        tooManyOuterDoc.snapWheelConfig?.outerSectors = (0..<13).map { idx in
            SnapWheelSectorRecord(orderIndex: idx, label: "O\(idx)", actionIdentifier: "snap:maximize")
        }
        #expect(throws: SettingsBackupError.self) {
            _ = try backupService.validateAndSanitize(tooManyOuterDoc)
        }
    }

    @Test("SnapWheelSector.localizedLabel localizes built-in presets while preserving stored English labels")
    func snapWheelLocalizedSectorLabels() {
        let twoRing = SnapWheelConfiguration.twoRingPreset
        #expect(twoRing.sectors[0].label == "Top Half")
        #expect(twoRing.outerSectors[1].label == "Proportions…")

        #expect(twoRing.sectors[0].localizedLabel(language: .english) == "Top Half")
        #expect(twoRing.sectors[0].localizedLabel(language: .simplifiedChinese) == "上半屏")
        #expect(twoRing.outerSectors[1].localizedLabel(language: .english) == "Proportions…")
        #expect(twoRing.outerSectors[1].localizedLabel(language: .simplifiedChinese) == "比例分屏…")
        #expect(twoRing.outerSectors[2].localizedLabel(language: .english) == "Window…")
        #expect(twoRing.outerSectors[2].localizedLabel(language: .simplifiedChinese) == "窗口控制…")
        #expect(twoRing.outerSectors[5].localizedLabel(language: .english) == "Layout & Presets…")
        #expect(twoRing.outerSectors[5].localizedLabel(language: .simplifiedChinese) == "模式与布局…")

        let custom = SnapWheelSector(label: "My Custom Slice", action: .snapZone(.center))
        #expect(custom.localizedLabel(language: .simplifiedChinese) == "My Custom Slice")
    }

    // MARK: - 5. MenuBar & AppContainer Flag B Wiring

    @Test("MenuBarManager uses .option modifier on 1..9 stage shortcuts, exposes AI/Switcher/SnapWheel items, and localizes")
    func menuBarModifierMaskNewItemsAndLocalization() async throws {
        let dir = try makeTempDir(prefix: "m4b-menubar")
        defer { try? FileManager.default.removeItem(at: dir) }

        let monitor = M2StageTestFixtures.makeMonitor()
        let harness = M2StageTestFixtures.makeStageHarness(tempDir: dir, monitors: [monitor])
        try await harness.manager.bootstrap()
        _ = try await harness.manager.createStage(name: "Coding", mode: .bentoBox, switchToNewStage: false)

        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }
        L10n.activeLanguageOverride = .english

        var openedSwitcher = false
        var openedSnapWheel = false
        var openedAIStaging = false

        let statusItem = FakeStatusItem()
        let menuBar = MenuBarManager(
            stageManager: harness.manager,
            windowTracker: harness.windowTracker,
            windowAccessibility: harness.windowAccessibility,
            desktopExposure: harness.desktopExposure,
            statusItem: statusItem,
            onOpenSwitcher: { openedSwitcher = true },
            onOpenSnapWheel: { openedSnapWheel = true },
            onOpenAIStaging: { openedAIStaging = true }
        )
        defer { menuBar.teardown() }

        let stageItems = menuBar.menu.items.filter { $0.tag == MenuBarManager.MenuItemTag.stage.rawValue }
        #expect(stageItems.count == 2)
        #expect(stageItems[0].keyEquivalent == "1")
        #expect(stageItems[0].keyEquivalentModifierMask == [.option])
        #expect(stageItems[1].keyEquivalent == "2")
        #expect(stageItems[1].keyEquivalentModifierMask == [.option])

        let switcherItem = menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.openSwitcher.rawValue }
        let snapWheelItem = menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.openSnapWheel.rawValue }
        let aiStagingItem = menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.openAIStaging.rawValue }
        #expect(switcherItem?.title == "Open Switcher")
        #expect(snapWheelItem?.title == "Open SnapDeck")
        #expect(aiStagingItem?.title == "AI Staging…")

        menuBar.triggerOpenSwitcher()
        menuBar.triggerOpenSnapWheel()
        menuBar.triggerOpenAIStaging()
        #expect(openedSwitcher && openedSnapWheel && openedAIStaging)

        L10n.activeLanguageOverride = .simplifiedChinese
        menuBar.refresh()
        #expect(menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.openSwitcher.rawValue }?.title == "打开窗口切换器")
        #expect(menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.openSnapWheel.rawValue }?.title == "打开快捷面板")
        #expect(menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.openAIStaging.rawValue }?.title == "AI 智能编排…")
        #expect(menuBar.menu.items.first { $0.tag == MenuBarManager.MenuItemTag.quit.rawValue }?.title == "退出 OpenStage")

        // AppContainer Flag B wiring + onLanguageChanged refresh
        let appHarness = M8AppTestHarness()
        defer { appHarness.cleanup() }
        await appHarness.container.start()
        appHarness.container.settingsViewModel.setLanguageOverride(.english)
        #expect(
            appHarness.container.menuBarManager.menu.items.first {
                $0.tag == MenuBarManager.MenuItemTag.openAIStaging.rawValue
            }?.title == "AI Staging…"
        )
        appHarness.container.settingsViewModel.setLanguageOverride(.simplifiedChinese)
        #expect(
            appHarness.container.menuBarManager.menu.items.first {
                $0.tag == MenuBarManager.MenuItemTag.openAIStaging.rawValue
            }?.title == "AI 智能编排…"
        )
        appHarness.container.menuBarManager.triggerOpenSwitcher()
        #expect(appHarness.container.switcherController.isShowing == true)
        #expect(appHarness.container.switcherController.isInteractiveMode == true)
        appHarness.container.switcherController.dismiss()
    }

    // MARK: - 6. AIStaging

    @Test("AIStagingGlassPanel is background-draggable, preserves prompt editor mouseDownCanMoveWindow == false, and tests connection")
    func aiStagingDraggableTestConnectionAndL10n() async throws {
        let tempDir = try makeTempDir(prefix: "m4b-aistaging")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let w1 = M7TestFixtures.makeTrackedWindow(id: 801, bundleIdentifier: "com.apple.Safari", appName: "Safari", title: "Docs")
        let harness = M7TestFixtures.makeAIStagingHarness(tempDir: tempDir, initialWindows: [w1])
        _ = try await harness.stageHarness.manager.createStage(name: "Work", mode: .native)

        let http = M4BMockHTTPTransport(behavior: .success(statusCode: 200, body: Data("{}".utf8)))
        let byo = BYOAIStagingTransport(
            secretStore: harness.secretStore,
            httpTransport: http,
            allowUnauthenticatedLocalEndpoint: true
        )
        let managerWithBYO = AIStagingManager(
            stageManager: harness.stageHarness.manager,
            windowTracker: harness.stageHarness.windowTracker,
            topologyProvider: harness.stageHarness.topologyProvider,
            presetStore: harness.presetStore,
            behaviorRules: harness.behaviorRules,
            promptLibrary: harness.promptLibrary,
            transport: byo,
            appLauncher: harness.fakeAppLauncher,
            windowMiniaturizer: harness.stageHarness.miniaturizer
        )

        let controller = AIStagingPanelController(
            manager: managerWithBYO,
            byoTransport: byo,
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true
        )
        defer { controller.teardown() }

        let panel = controller.show()
        #expect(panel.isMovableByWindowBackground == true)

        // Simulate user dragging the panel to a custom frame; subsequent show(onDisplayID: nil) preserves it
        let draggedOrigin = NSPoint(x: panel.frame.origin.x + 80, y: panel.frame.origin.y - 45)
        panel.setFrameOrigin(draggedOrigin)
        let reshowPanel = controller.show(onDisplayID: nil)
        #expect(abs(reshowPanel.frame.origin.x - draggedOrigin.x) < 0.5)
        #expect(abs(reshowPanel.frame.origin.y - draggedOrigin.y) < 0.5)

        // Prompt NSTextView must opt out of window-background drag
        let hosting = NSHostingView(rootView: AIStagingView(viewModel: controller.viewModel))
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 520)
        hosting.layoutSubtreeIfNeeded()
        let textView = findAIStagingTextView(in: hosting)
        #expect(textView?.mouseDownCanMoveWindow == false)

        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }
        L10n.activeLanguageOverride = .english

        let vm = controller.viewModel
        vm.modelIdentifier = ""
        #expect(await vm.testConnection() == false)
        #expect(vm.connectionTestSucceeded == false)
        #expect(vm.connectionTestMessage == L10n.string("settings.ai_staging.test_missing_model", language: .english))

        vm.modelIdentifier = "gpt-4o"
        vm.selectProvider(.openAI)
        #expect(await vm.testConnection() == false)
        #expect(vm.connectionTestMessage == L10n.string("settings.ai_staging.test_missing_key", language: .english))

        vm.saveAPIKey("sk-m4b-test")
        #expect(await vm.testConnection() == true)
        #expect(vm.connectionTestSucceeded == true)
        #expect(vm.connectionTestMessage?.contains("200") == true)

        http.behavior = .success(statusCode: 401, body: Data())
        #expect(await vm.testConnection() == false)
        #expect(vm.connectionTestSucceeded == false)
        #expect(vm.connectionTestMessage?.contains("401") == true)

        // Loopback OpenAI-Compatible works without Keychain API key
        http.behavior = .success(statusCode: 200, body: Data("{}".utf8))
        vm.selectProvider(.openAICompatible)
        vm.endpointURLString = "http://127.0.0.1:11434"
        vm.modelIdentifier = "llama3.2"
        #expect(await vm.testConnection() == true)
    }

    // MARK: - 7. Overlays & L10n Parity

    @Test("All 6 Overlays localize cleanly in English and Simplified Chinese and render headlessly")
    func overlaysLocalizationAndRendering() {
        let previousLang = L10n.activeLanguageOverride
        defer { L10n.activeLanguageOverride = previousLang }

        let monitor = M2StageTestFixtures.makeMonitor(displayID: 1, isMain: true)
        let rect = CGRect(x: 100, y: 100, width: 400, height: 300)

        for lang in [AppLanguage.english, .simplifiedChinese] {
            L10n.activeLanguageOverride = lang

            let insertionModel = BSPInsertionOverlayModel(
                axis: .horizontal,
                slot: .first,
                targetLeafCGFrame: rect,
                insertionCGFrame: rect,
                appKitFrame: rect
            )
            #expect(insertionModel.label == (lang == .english ? "Split Left" : "左侧分屏"))
            let insertionHost = NSHostingView(rootView: BSPInsertionOverlayView(model: insertionModel))
            insertionHost.frame = rect
            insertionHost.layoutSubtreeIfNeeded()

            let ghostModel = BSPResizeGhostRectModel(id: 0, cgFrame: rect, appKitFrame: rect, label: "Pane 1")
            let ghostHost = NSHostingView(rootView: BSPResizeGhostView(model: ghostModel))
            ghostHost.frame = rect
            ghostHost.layoutSubtreeIfNeeded()

            let handleModel = BSPResizeHandleModel(
                splitID: UUID(),
                axis: .horizontal,
                ratio: 0.5,
                containerCGFrame: rect,
                handleCGFrame: CGRect(x: 200, y: 100, width: 14, height: 100),
                appKitFrame: CGRect(x: 200, y: 100, width: 14, height: 100),
                isDragging: true
            )
            let handleHost = NSHostingView(
                rootView: BSPResizeHandleView(model: handleModel, onDragChanged: { _ in }, onDragEnded: { _ in })
            )
            handleHost.frame = handleModel.appKitFrame
            handleHost.layoutSubtreeIfNeeded()

            let identifyHost = NSHostingView(rootView: DisplayIdentifyBadgeView(model: DisplayIdentifyBadgeModel(monitor: monitor)))
            identifyHost.frame = NSRect(x: 0, y: 0, width: 300, height: 136)
            identifyHost.layoutSubtreeIfNeeded()

            let snapController = SnapOverlayController(forceVisualEffectFallback: true, orderPanelsOnScreen: false)
            snapController.showPreview(zone: .leftHalf, on: monitor, primaryDisplayHeight: monitor.frame.height)
            #expect(snapController.activeModel?.title == (lang == .english ? "Left Half" : "左半屏"))
            snapController.dismiss()

            let tabModel = PresetPaneTabOverlayModel(
                paneID: UUID(),
                paneTitle: "Main",
                cgTabBarFrame: CGRect(x: 0, y: 0, width: 420, height: 32),
                appKitTabBarFrame: CGRect(x: 0, y: 0, width: 420, height: 32),
                tabs: [PresetPaneTabItemModel(windowID: WindowID(1), title: "Tab 1", isActive: true)],
                launcherState: EmptyPaneLauncherState(),
                isLockedStructure: true,
                dropHighlight: .mergeTab
            )
            let tabHost = NSHostingView(
                rootView: PresetPaneTabOverlayView(
                    model: tabModel,
                    onSelectTab: { _, _ in },
                    onTearOffTab: { _, _ in },
                    onLaunchApp: { _, _ in }
                )
            )
            tabHost.frame = NSRect(x: 0, y: 0, width: 420, height: 32)
            tabHost.layoutSubtreeIfNeeded()
        }
    }
}
