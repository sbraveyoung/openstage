import AppKit
@testable import OpenStage
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Foundation
import Testing

@Suite("M0 UI Shared, LaunchAtLogin, Logging, and AppContainer")
@MainActor
struct UISharedAndLifecycleTests {
    @Test("SystemGlassView selects NSGlassEffectView on macOS 26+ and NSVisualEffectView fallback when requested")
    func systemGlassViewBackends() {
        let primaryView = SystemGlassView(frame: NSRect(x: 0, y: 0, width: 200, height: 100), style: .clear, cornerRadius: 20)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 50))
        primaryView.setContentView(content)

        if #available(macOS 26.0, *) {
            #expect(primaryView.activeBackend == .liquidGlass)
            #expect(NSStringFromClass(type(of: primaryView.underlyingEffectView)) == "NSGlassEffectView")
            #expect(primaryView.glassContentContainer === content)
        } else {
            #expect(primaryView.activeBackend == .visualEffect)
            #expect(primaryView.underlyingEffectView is NSVisualEffectView)
            #expect(content.superview === primaryView.underlyingEffectView)
        }

        let fallbackView = SystemGlassView(
            frame: NSRect(x: 0, y: 0, width: 200, height: 100),
            style: .hud,
            cornerRadius: 12,
            forceVisualEffectFallback: true
        )
        let fallbackContent = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 50))
        fallbackView.setContentView(fallbackContent)

        #expect(fallbackView.activeBackend == .visualEffect)
        #expect(fallbackView.underlyingEffectView is NSVisualEffectView)
        #expect(fallbackContent.superview === fallbackView.underlyingEffectView)
        #expect((fallbackView.underlyingEffectView as? NSVisualEffectView)?.material == .hudWindow)
    }

    @Test("LiquidGlassPanel configures non-activating floating panel behavior")
    func liquidGlassPanelConfiguration() {
        let panel = LiquidGlassPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 180),
            cornerRadius: 18,
            glassStyle: .regular,
            forceVisualEffectFallback: true
        )

        #expect(panel.isFloatingPanel)
        #expect(panel.becomesKeyOnlyIfNeeded)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.level == .floating)
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(panel.contentView === panel.glassView)
    }

    @Test("CustomSymbolLoader loads template SVG from search directory and falls back to SF Symbol")
    func customSymbolLoaderSVGAndFallback() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageSymbols-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" width="16" height="16" viewBox="0 0 16 16">
          <rect x="1" y="2" width="4" height="12" fill="black"/>
        </svg>
        """
        let svgURL = dir.appendingPathComponent("third_left.svg")
        try Data(svg.utf8).write(to: svgURL)

        let loader = CustomSymbolLoader(searchDirectories: [dir])
        let customImage = loader.loadSymbol(named: "third_left", pointSize: 18)
        #expect(customImage != nil)
        #expect(customImage?.isTemplate == true)
        #expect(customImage?.size == NSSize(width: 18, height: 18))

        let fallbackImage = loader.loadSymbol(
            named: "nonexistent_custom_symbol",
            fallbackSystemSymbol: "rectangle.split.3x1"
        )
        #expect(fallbackImage != nil)
        #expect(fallbackImage?.isTemplate == true)
    }

    @Test("LaunchAtLoginManager toggles registration state via LaunchAtLoginServicing")
    func launchAtLoginTransitions() throws {
        let fakeService = FakeLaunchAtLoginService(initialStatus: .notRegistered)
        let manager = LaunchAtLoginManager(service: fakeService)

        #expect(manager.status == .notRegistered)
        #expect(!manager.isEnabled)

        try manager.setEnabled(true)
        #expect(manager.status == .enabled)
        #expect(manager.isEnabled)
        #expect(fakeService.registerCalls == 1)

        try manager.setEnabled(false)
        #expect(manager.status == .notRegistered)
        #expect(!manager.isEnabled)
        #expect(fakeService.unregisterCalls == 1)

        manager.openSystemSettings()
        #expect(fakeService.openedSettingsCount == 1)
    }

    @Test("OpenStageLog and Signpost measure operations cleanly")
    func loggingAndSignpostSmoke() {
        #expect(OpenStageLog.subsystem == "com.openstage.macos")
        let result = Signpost.measure(.persistence, name: "test_write") {
            Signpost.event(.stageSwitch, name: "test_event")
            return 42
        }
        #expect(result == 42)
    }

    @Test("AppContainer boots, routes URLs, and shuts down cleanly using injected doubles")
    func appContainerLifecycle() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageContainer-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let checker = FakeTCCChecker(accessibilityTrusted: true, screenRecordingGranted: true)
        let permissions = PermissionsManager(checker: checker, observeSystemNotifications: false)
        let loginManager = LaunchAtLoginManager(service: FakeLaunchAtLoginService())
        let lock = FakeSingleInstanceLock()
        let transport = InMemorySingleInstanceTransport()
        let coordinator = SingleInstanceCoordinator(lock: lock, transport: transport)

        let container = AppContainer(
            paths: paths,
            durableFile: DurableFile(),
            secretStore: InMemorySecretStore(),
            permissionsManager: permissions,
            launchAtLoginManager: loginManager,
            singleInstanceCoordinator: coordinator
        )

        await container.start()
        #expect(container.isStarted)
        #expect(FileManager.default.fileExists(atPath: paths.savedSetupsDirectory.path))

        let handled = container.handleIncomingURL(URL(string: "openstage://settings/general")!)
        #expect(handled)
        #expect(container.lastHandledRoute == .openSettings(panel: .general))

        let rejected = container.handleIncomingURL(URL(string: "http://invalid.example.com")!)
        #expect(!rejected)

        container.shutdown()
        #expect(!container.isStarted)
        #expect(!permissions.isMonitoring)
    }

    @Test("AppDelegate queues multiple pre-start open URLs without dropping earlier ones")
    func appDelegateQueuesMultiplePreStartURLs() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageAppDelegate-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let checker = FakeTCCChecker(accessibilityTrusted: true, screenRecordingGranted: true)
        let permissions = PermissionsManager(checker: checker, observeSystemNotifications: false)
        let loginManager = LaunchAtLoginManager(service: FakeLaunchAtLoginService())
        let lock = FakeSingleInstanceLock()
        let transport = InMemorySingleInstanceTransport()
        let coordinator = SingleInstanceCoordinator(lock: lock, transport: transport)

        let container = AppContainer(
            paths: paths,
            durableFile: DurableFile(),
            secretStore: InMemorySecretStore(),
            permissionsManager: permissions,
            launchAtLoginManager: loginManager,
            singleInstanceCoordinator: coordinator,
            runtimeConfiguration: .headless
        )
        defer { container.shutdown() }
        let delegate = AppDelegate(container: container)

        let u1 = URL(string: "openstage://settings/general")!
        let u2 = URL(string: "openstage://settings/tiling")!
        let u3 = URL(string: "openstage://stage/next")!

        delegate.application(NSApplication.shared, open: [u1, u2])
        delegate.application(NSApplication.shared, open: [u3])

        #expect(delegate.pendingLaunchURLs == [u1, u2, u3])
    }
}
