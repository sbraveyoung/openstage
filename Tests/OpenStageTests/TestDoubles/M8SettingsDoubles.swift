@testable import OpenStage
@testable import OpenStageCore
@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import os

public final class FakeMultitouchDeviceWatcher: MultitouchDeviceWatching, @unchecked Sendable {
    private struct State: Sendable {
        var connectedDeviceCount: Int
        var isStarted: Bool = false
        var onChange: (@Sendable (Int) -> Void)?
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(initialDeviceCount: Int = 1) {
        self.lock = OSAllocatedUnfairLock(initialState: State(connectedDeviceCount: initialDeviceCount))
    }

    public var connectedDeviceCount: Int {
        lock.withLock { $0.connectedDeviceCount }
    }

    public var isTrackpadConnected: Bool {
        connectedDeviceCount > 0
    }

    public var isStarted: Bool {
        lock.withLock { $0.isStarted }
    }

    public func start(onChange: @escaping @Sendable (Int) -> Void) {
        lock.withLock { state in
            state.isStarted = true
            state.onChange = onChange
        }
    }

    public func stop() {
        lock.withLock { state in
            state.isStarted = false
            state.onChange = nil
        }
    }

    public func simulateDeviceCount(_ count: Int) {
        let cb = lock.withLock { state -> (@Sendable (Int) -> Void)? in
            state.connectedDeviceCount = count
            return state.onChange
        }
        cb?(count)
    }
}

public final class FakeAppNotificationBadgeProvider: AppNotificationBadgeProviding, @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<[String: String]>

    public init(initialBadges: [String: String] = [:]) {
        self.lock = OSAllocatedUnfairLock(initialState: initialBadges)
    }

    public func setBadges(_ badges: [String: String]) {
        lock.withLock { $0 = badges }
    }

    public func fetchBadgesByBundleID() -> [String: String] {
        lock.withLock { $0 }
    }
}

@MainActor
public final class M8AppTestHarness {
    public let rootURL: URL
    public let userDefaultsSuiteName: String
    public let userDefaults: UserDefaults
    public let paths: AppSupportPaths
    public let secretStore: InMemorySecretStore
    public let tccChecker: FakeTCCChecker
    public let permissionsManager: PermissionsManager
    public let launchAtLoginService: FakeLaunchAtLoginService
    public let launchAtLoginManager: LaunchAtLoginManager
    public let singleInstanceLock: FakeSingleInstanceLock
    public let singleInstanceTransport: InMemorySingleInstanceTransport
    public let singleInstanceCoordinator: SingleInstanceCoordinator
    public let axClient: FakeAXClient
    public let skyLightBridge: FakeSkyLightBridge
    public let displayScreenReader: FakeDisplayScreenReader
    public let displaySerialReader: FakeDisplayHardwareSerialReader
    public let thumbnailProvider: FakeWindowThumbnailProvider
    public let appleScriptExecutor: FakeAppleScriptExecutor
    public let browserScripting: BrowserTabScripting
    public let aiTransport: FakeAIStagingTransport
    public let symbolicHotKeyDriver: FakeSymbolicHotKeyDriver
    public let symbolicHotKeyGuard: SymbolicHotKeyGuard
    public let carbonHotKeyManager: FakeCarbonHotKeyRegister
    public let eventTapManager: FakeEventTapManager
    public let multitouchFrameProvider: FakeMultitouchFrameProvider
    public let multitouchWatcher: FakeMultitouchDeviceWatcher
    public let runningAppProvider: FakeRunningApplicationProvider
    public let notificationBadgeProvider: FakeAppNotificationBadgeProvider
    public let container: AppContainer

    public init(
        axGranted: Bool = true,
        screenRecordingGranted: Bool = true,
        automationStatus: TCCPermissionStatus = .granted,
        enableLiveInputHooks: Bool = false,
        displays: [RawDisplayInfo]? = nil
    ) {
        let uuid = UUID().uuidString
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenStageM8-\(uuid)", isDirectory: true)
        self.rootURL = root
        self.paths = AppSupportPaths(rootURL: root)
        let suiteName = "com.openstage.m8tests.\(uuid)"
        self.userDefaultsSuiteName = suiteName
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        self.userDefaults = defaults

        self.secretStore = InMemorySecretStore()
        self.tccChecker = FakeTCCChecker(
            accessibilityTrusted: axGranted,
            screenRecordingGranted: screenRecordingGranted,
            automationStatus: automationStatus
        )
        self.permissionsManager = PermissionsManager(
            checker: tccChecker,
            fastPollingInterval: .milliseconds(25),
            normalPollingInterval: .milliseconds(50),
            observeSystemNotifications: false
        )
        self.launchAtLoginService = FakeLaunchAtLoginService(initialStatus: .notRegistered)
        self.launchAtLoginManager = LaunchAtLoginManager(service: launchAtLoginService)
        self.singleInstanceLock = FakeSingleInstanceLock()
        self.singleInstanceTransport = InMemorySingleInstanceTransport()
        self.singleInstanceCoordinator = SingleInstanceCoordinator(
            lock: singleInstanceLock,
            transport: singleInstanceTransport
        )
        self.axClient = FakeAXClient()
        self.skyLightBridge = FakeSkyLightBridge()

        let defaultDisplays = displays ?? [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: true,
                isBuiltIn: true
            ),
            RawDisplayInfo(
                displayID: 202,
                localizedName: "Secondary Ultrawide",
                appKitFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1080),
                appKitVisibleFrame: CGRect(x: 1920, y: 0, width: 2560, height: 1055),
                primaryDisplayHeight: 1080,
                backingScaleFactor: 2.0,
                isMain: false,
                isBuiltIn: false
            )
        ]
        self.displayScreenReader = FakeDisplayScreenReader(displays: defaultDisplays)
        self.displaySerialReader = FakeDisplayHardwareSerialReader(fingerprints: [
            101: DisplayFingerprint(displayUUID: "disp-main-101", hardwareSerial: "101", vendorID: 1, modelID: 1),
            202: DisplayFingerprint(displayUUID: "disp-ext-202", hardwareSerial: "202", vendorID: 2, modelID: 2)
        ])
        self.thumbnailProvider = FakeWindowThumbnailProvider()
        self.appleScriptExecutor = FakeAppleScriptExecutor()
        self.browserScripting = BrowserTabScripting(executor: appleScriptExecutor)
        self.aiTransport = FakeAIStagingTransport()
        self.symbolicHotKeyDriver = FakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true,
            .commandBacktick: true
        ])
        self.symbolicHotKeyGuard = SymbolicHotKeyGuard(
            driver: symbolicHotKeyDriver,
            observeAppTermination: false,
            persistenceURL: paths.rootURL.appendingPathComponent("symbolic-hotkey-guard.json", isDirectory: false)
        )
        self.carbonHotKeyManager = FakeCarbonHotKeyRegister()
        self.eventTapManager = FakeEventTapManager()
        self.multitouchFrameProvider = FakeMultitouchFrameProvider()
        self.multitouchWatcher = FakeMultitouchDeviceWatcher(initialDeviceCount: 1)
        self.runningAppProvider = FakeRunningApplicationProvider()
        let badgeProvider = FakeAppNotificationBadgeProvider()
        self.notificationBadgeProvider = badgeProvider

        let repoCustomSymbols = Self.repositoryResourcesURL().appendingPathComponent("CustomSymbols", isDirectory: true)
        let symbolLoader = CustomSymbolLoader(searchDirectories: [repoCustomSymbols])

        let runtimeConfig = AppRuntimeConfiguration(
            orderPanelsOnScreen: false,
            forceVisualEffectFallback: true,
            enableLiveInputHooks: enableLiveInputHooks,
            enableDisplayLink: false,
            observeSystemNotifications: false,
            installStatusItem: false
        )

        self.container = AppContainer(
            paths: paths,
            durableFile: DurableFile(),
            secretStore: secretStore,
            permissionsManager: permissionsManager,
            launchAtLoginManager: launchAtLoginManager,
            singleInstanceCoordinator: singleInstanceCoordinator,
            symbolLoader: symbolLoader,
            urlRouter: URLSchemeRouter(),
            userDefaults: defaults,
            runtimeConfiguration: runtimeConfig,
            axClient: axClient,
            skyLightBridge: skyLightBridge,
            displayScreenReader: displayScreenReader,
            displaySerialReader: displaySerialReader,
            windowThumbnailProvider: thumbnailProvider,
            browserScripting: browserScripting,
            aiTransport: aiTransport,
            symbolicHotKeyGuard: symbolicHotKeyGuard,
            carbonHotKeyManager: carbonHotKeyManager,
            eventTapManager: eventTapManager,
            multitouchFrameProvider: multitouchFrameProvider,
            multitouchWatcher: multitouchWatcher,
            runningAppProvider: runningAppProvider,
            notificationBadgeProvider: badgeProvider
        )
    }

    public func cleanup() {
        container.shutdown()
        userDefaults.removePersistentDomain(forName: userDefaultsSuiteName)
        try? FileManager.default.removeItem(at: rootURL)
    }

    public static func repositoryRootURL(filePath: StaticString = #filePath) -> URL {
        // .../Tests/OpenStageTests/TestDoubles/M8SettingsDoubles.swift -> repo root
        URL(fileURLWithPath: "\(filePath)")
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    public static func repositoryResourcesURL(filePath: StaticString = #filePath) -> URL {
        repositoryRootURL(filePath: filePath).appendingPathComponent("Resources", isDirectory: true)
    }
}
