import AppKit
import OpenStage
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import OpenStageUI
import CoreGraphics
import Darwin
import Foundation
import os

// MARK: - 0. Parallel Bundle Artifact Lock

/// Async FIFO mutex serializing access to `build/OpenStage.app`, `scripts/package_dmg.sh`,
/// and `hdiutil` across parallel Swift Testing suites so `T2-F01-04` (which triggers `build_app.sh`)
/// and `.app` / `.dmg` verification tests never race under default parallel `swift test`.
actor E2EBundleArtifactLock {
    static let shared = E2EBundleArtifactLock()

    private var isLocked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    private func acquire() async {
        if !isLocked {
            isLocked = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func release() {
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            next.resume()
        } else {
            isLocked = false
        }
    }

    static func withExclusiveAccess<T: Sendable>(
        isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> T
    ) async throws -> T {
        await shared.acquire()
        do {
            let result = try await body()
            await shared.release()
            return result
        } catch {
            await shared.release()
            throw error
        }
    }
}

// MARK: - 1. M8 MultitouchDeviceWatching Boundary Double

/// Deterministic `MultitouchDeviceWatching` boundary double preventing real IOKit /
/// `MultitouchSupport.framework` device enumeration during headless `AppContainer` E2E tests.
final class E2EFakeMultitouchDeviceWatcher: MultitouchDeviceWatching, @unchecked Sendable {
    private struct State: Sendable {
        var connectedDeviceCount: Int
        var isStarted: Bool = false
        var startCount: Int = 0
        var stopCount: Int = 0
        var onChange: (@Sendable (Int) -> Void)?
    }

    private let lock: OSAllocatedUnfairLock<State>

    init(initialDeviceCount: Int = 1) {
        self.lock = OSAllocatedUnfairLock(
            initialState: State(connectedDeviceCount: max(0, initialDeviceCount))
        )
    }

    var connectedDeviceCount: Int {
        lock.withLock { $0.connectedDeviceCount }
    }

    var isTrackpadConnected: Bool {
        connectedDeviceCount > 0
    }

    var isStarted: Bool {
        lock.withLock { $0.isStarted }
    }

    var startCount: Int {
        lock.withLock { $0.startCount }
    }

    var stopCount: Int {
        lock.withLock { $0.stopCount }
    }

    func start(onChange: @escaping @Sendable (Int) -> Void) {
        lock.withLock { state in
            state.isStarted = true
            state.startCount += 1
            state.onChange = onChange
        }
    }

    func stop() {
        lock.withLock { state in
            state.isStarted = false
            state.stopCount += 1
            state.onChange = nil
        }
    }

    func setConnectedDeviceCount(_ count: Int) {
        lock.withLock { state in
            state.connectedDeviceCount = max(0, count)
        }
    }

    func simulateDeviceCount(_ count: Int) {
        let clamped = max(0, count)
        let callback = lock.withLock { state -> (@Sendable (Int) -> Void)? in
            state.connectedDeviceCount = clamped
            return state.isStarted ? state.onChange : nil
        }
        callback?(clamped)
    }
}

// MARK: - 2. M8 Complete Headless AppContainer E2E Harness

/// Integrated `@MainActor` E2E harness composing a real `AppContainer` configured with
/// `AppRuntimeConfiguration.headless`, an isolated `E2ETempWorkspace` (`AppSupportPaths(rootURL:)` +
/// `UserDefaults(suiteName:)`), deterministic OS/hardware/network boundary doubles,
/// `CustomSymbolLoader`, and `L10n` localization resource path helpers.
@MainActor
final class E2EM8AppHarness {
    let workspace: E2ETempWorkspace
    var paths: AppSupportPaths { workspace.paths }
    var userDefaults: UserDefaults { workspace.userDefaults }
    var durableFile: DurableFile { workspace.durableFile }

    let secretStore: InMemorySecretStore
    let tccChecker: FakeTCCChecker
    let permissionsManager: PermissionsManager
    let launchAtLoginService: FakeLaunchAtLoginService
    let launchAtLoginManager: LaunchAtLoginManager
    let singleInstanceLock: FakeSingleInstanceLock
    let singleInstanceTransport: FakeSingleInstanceTransport
    let singleInstanceCoordinator: SingleInstanceCoordinator

    let axClient: E2EFakeAXClient
    let skyLightBridge: E2EFakeSkyLightBridge
    let displayScreenReader: E2EFakeDisplayScreenReader
    let displaySerialReader: E2EFakeDisplayHardwareSerialReader
    let thumbnailProvider: E2EFakeWindowThumbnailProvider
    let appleScriptExecutor: E2EFakeAppleScriptExecutor
    let browserScripting: BrowserTabScripting
    let httpTransport: E2EFakeHTTPTransport
    let byoAITransport: BYOAIStagingTransport
    let fakeAITransport: E2EFakeAIStagingTransport
    let runningAppProvider: E2EFakeRunningApplicationProvider

    let symbolicHotKeyDriver: E2EFakeSymbolicHotKeyDriver
    let symbolicHotKeyGuard: SymbolicHotKeyGuard
    let carbonHotKeyManager: E2EFakeCarbonHotKeyRegister
    let eventTapManager: E2EFakeEventTapManager
    let multitouchFrameProvider: E2EFakeMultitouchFrameProvider
    let multitouchWatcher: E2EFakeMultitouchDeviceWatcher

    let symbolLoader: CustomSymbolLoader
    let urlRouter: URLSchemeRouter
    let localizationSearchDirectories: [URL]
    let container: AppContainer

    init(
        prefix: String = "e2e-m8",
        existingWorkspace: E2ETempWorkspace? = nil,
        axGranted: Bool = true,
        screenRecordingGranted: Bool = true,
        automationStatus: TCCPermissionStatus = .granted,
        launchAtLoginStatus: LaunchAtLoginStatus = .notRegistered,
        enableLiveInputHooks: Bool = false,
        useFakeAITransport: Bool = true,
        aiTransportOverride: (any AIStagingTransporting)? = nil,
        displays: [RawDisplayInfo]? = nil,
        displayFingerprints: [CGDirectDisplayID: DisplayFingerprint]? = nil,
        skyLightCapabilities: SkyLightCapabilities = .full,
        initialTrackpadCount: Int = 1,
        onboardingCompleted: Bool? = nil,
        preferBuiltAppResources: Bool = false,
        orderPanelsOnScreen: Bool = false
    ) {
        let workspace = existingWorkspace ?? E2ETempWorkspace(prefix: prefix)
        if let onboardingCompleted {
            workspace.userDefaults.set(
                onboardingCompleted,
                forKey: SettingsPreferencesStore.Keys.onboardingCompleted
            )
        }

        let secretStore = InMemorySecretStore()
        let tccChecker = FakeTCCChecker(
            axGranted: axGranted,
            screenRecordingGranted: screenRecordingGranted,
            automationStatus: automationStatus
        )
        let permissionsManager = PermissionsManager(
            checker: tccChecker,
            fastPollingInterval: .milliseconds(25),
            normalPollingInterval: .milliseconds(50),
            observeSystemNotifications: false
        )
        let launchAtLoginService = FakeLaunchAtLoginService(initialStatus: launchAtLoginStatus)
        let launchAtLoginManager = LaunchAtLoginManager(service: launchAtLoginService)

        let singleInstanceLock = FakeSingleInstanceLock()
        let singleInstanceTransport = FakeSingleInstanceTransport()
        let singleInstanceCoordinator = SingleInstanceCoordinator(
            lock: singleInstanceLock,
            transport: singleInstanceTransport
        )

        let axClient = E2EFakeAXClient(trusted: axGranted)
        let resolvedDisplays = displays ?? Self.defaultDisplays()
        let resolvedFingerprints = displayFingerprints ?? Self.defaultDisplayFingerprints(for: resolvedDisplays)
        let managedDisplays = Self.defaultManagedDisplaySpaces(
            for: resolvedDisplays,
            fingerprints: resolvedFingerprints
        )

        let skyLightBridge = E2EFakeSkyLightBridge(
            capabilities: skyLightCapabilities,
            managedDisplays: managedDisplays
        )
        skyLightBridge.configure { state in
            for display in resolvedDisplays {
                let uuid = resolvedFingerprints[display.displayID]?.displayUUID
                    ?? "DISPLAY-\(display.displayID)-UUID"
                state.displayUUIDByID[display.displayID] = uuid
            }
        }

        let displayScreenReader = E2EFakeDisplayScreenReader(displays: resolvedDisplays)
        let displaySerialReader = E2EFakeDisplayHardwareSerialReader(fingerprints: resolvedFingerprints)
        let thumbnailProvider = E2EFakeWindowThumbnailProvider(
            simulatePermissionDenied: !screenRecordingGranted
        )
        let appleScriptExecutor = E2EFakeAppleScriptExecutor()
        let browserScripting = BrowserTabScripting(executor: appleScriptExecutor)

        let httpTransport = E2EFakeHTTPTransport()
        let byoAITransport = BYOAIStagingTransport(
            secretStore: secretStore,
            httpTransport: httpTransport,
            allowUnauthenticatedLocalEndpoint: true
        )
        let fakeAITransport = E2EFakeAIStagingTransport()
        let resolvedAITransport: any AIStagingTransporting = aiTransportOverride
            ?? (useFakeAITransport ? fakeAITransport : byoAITransport)

        let runningAppProvider = E2EFakeRunningApplicationProvider()

        let symbolicHotKeyDriver = E2EFakeSymbolicHotKeyDriver(initialStates: [
            .commandTabForward: true,
            .commandTabBackward: true,
            .commandBacktick: true
        ])
        let symbolicHotKeyGuard = SymbolicHotKeyGuard(
            driver: symbolicHotKeyDriver,
            observeAppTermination: false
        )
        let carbonHotKeyManager = E2EFakeCarbonHotKeyRegister()
        let eventTapManager = E2EFakeEventTapManager()
        let multitouchFrameProvider = E2EFakeMultitouchFrameProvider(
            isFrameworkAvailable: true,
            deviceCount: initialTrackpadCount
        )
        let multitouchWatcher = E2EFakeMultitouchDeviceWatcher(
            initialDeviceCount: initialTrackpadCount
        )

        let repoCustomSymbolsURL = Self.repositoryCustomSymbolsURL()
        let symbolSearchDirs = preferBuiltAppResources
            ? [
                Self.builtAppResourcesURL().appendingPathComponent("CustomSymbols", isDirectory: true),
                repoCustomSymbolsURL
            ]
            : [repoCustomSymbolsURL]
        let symbolLoader = CustomSymbolLoader(searchDirectories: symbolSearchDirs)
        let urlRouter = URLSchemeRouter()
        let localizationSearchDirectories = Self.localizationSearchDirectories(
            preferBuiltApp: preferBuiltAppResources
        )

        let runtimeConfiguration = AppRuntimeConfiguration(
            orderPanelsOnScreen: orderPanelsOnScreen,
            forceVisualEffectFallback: true,
            enableLiveInputHooks: enableLiveInputHooks,
            enableDisplayLink: false,
            observeSystemNotifications: false,
            installStatusItem: false
        )

        let container = AppContainer(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            secretStore: secretStore,
            permissionsManager: permissionsManager,
            launchAtLoginManager: launchAtLoginManager,
            singleInstanceCoordinator: singleInstanceCoordinator,
            symbolLoader: symbolLoader,
            urlRouter: urlRouter,
            userDefaults: workspace.userDefaults,
            runtimeConfiguration: runtimeConfiguration,
            axClient: axClient,
            skyLightBridge: skyLightBridge,
            displayScreenReader: displayScreenReader,
            displaySerialReader: displaySerialReader,
            windowThumbnailProvider: thumbnailProvider,
            browserScripting: browserScripting,
            aiTransport: resolvedAITransport,
            symbolicHotKeyGuard: symbolicHotKeyGuard,
            carbonHotKeyManager: carbonHotKeyManager,
            eventTapManager: eventTapManager,
            multitouchFrameProvider: multitouchFrameProvider,
            multitouchWatcher: multitouchWatcher,
            runningAppProvider: runningAppProvider
        )

        self.workspace = workspace
        self.secretStore = secretStore
        self.tccChecker = tccChecker
        self.permissionsManager = permissionsManager
        self.launchAtLoginService = launchAtLoginService
        self.launchAtLoginManager = launchAtLoginManager
        self.singleInstanceLock = singleInstanceLock
        self.singleInstanceTransport = singleInstanceTransport
        self.singleInstanceCoordinator = singleInstanceCoordinator
        self.axClient = axClient
        self.skyLightBridge = skyLightBridge
        self.displayScreenReader = displayScreenReader
        self.displaySerialReader = displaySerialReader
        self.thumbnailProvider = thumbnailProvider
        self.appleScriptExecutor = appleScriptExecutor
        self.browserScripting = browserScripting
        self.httpTransport = httpTransport
        self.byoAITransport = byoAITransport
        self.fakeAITransport = fakeAITransport
        self.runningAppProvider = runningAppProvider
        self.symbolicHotKeyDriver = symbolicHotKeyDriver
        self.symbolicHotKeyGuard = symbolicHotKeyGuard
        self.carbonHotKeyManager = carbonHotKeyManager
        self.eventTapManager = eventTapManager
        self.multitouchFrameProvider = multitouchFrameProvider
        self.multitouchWatcher = multitouchWatcher
        self.symbolLoader = symbolLoader
        self.urlRouter = urlRouter
        self.localizationSearchDirectories = localizationSearchDirectories
        self.container = container
    }

    // MARK: - Convenience Accessors & Lifecycle

    var settingsViewModel: SettingsViewModel { container.settingsViewModel }
    var settingsWindowController: SettingsWindowController { container.settingsWindowController }
    var onboardingViewModel: OnboardingViewModel { container.onboardingViewModel }
    var onboardingWindowController: OnboardingWindowController { container.onboardingWindowController }
    var backupCoordinator: SettingsBackupCoordinator { container.settingsBackupCoordinator }
    var preferencesStore: SettingsPreferencesStore { container.preferencesStore }

    func start() async {
        await container.start()
    }

    @discardableResult
    func handleIncomingURL(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString) else {
            return false
        }
        return container.handleIncomingURL(url)
    }

    @discardableResult
    func handleIncomingURL(_ url: URL) -> Bool {
        container.handleIncomingURL(url)
    }

    func teardown(cleanupWorkspace: Bool = true) {
        container.shutdown()
        L10n.activeLanguageOverride = .system
        if cleanupWorkspace {
            workspace.cleanup()
        }
    }

    func cleanup() {
        teardown(cleanupWorkspace: true)
    }

    // MARK: - Localization Helpers

    func localizedString(
        _ key: String,
        language: AppLanguage? = nil,
        fallback: String? = nil
    ) -> String {
        L10n.string(
            key,
            language: language,
            searchDirectories: localizationSearchDirectories,
            fallback: fallback
        )
    }

    func loadStringsTable(for language: AppLanguage) -> [String: String]? {
        L10n.loadStringsTable(
            for: language,
            searchDirectories: localizationSearchDirectories
        )
    }

    static func localizationSearchDirectories(
        preferBuiltApp: Bool = false
    ) -> [URL] {
        let repoLoc = repositoryLocalizationsURL()
        let repoRes = repositoryResourcesURL()
        let builtRes = builtAppResourcesURL()
        if preferBuiltApp {
            return [builtRes, repoLoc, repoRes]
        }
        return [repoLoc, repoRes, builtRes]
    }

    static func localizedString(
        _ key: String,
        language: AppLanguage,
        preferBuiltApp: Bool = false,
        fallback: String? = nil
    ) -> String {
        L10n.string(
            key,
            language: language,
            searchDirectories: localizationSearchDirectories(
                preferBuiltApp: preferBuiltApp
            ),
            fallback: fallback
        )
    }

    static func loadStringsTable(
        for language: AppLanguage,
        preferBuiltApp: Bool = false
    ) -> [String: String]? {
        L10n.loadStringsTable(
            for: language,
            searchDirectories: localizationSearchDirectories(
                preferBuiltApp: preferBuiltApp
            )
        )
    }

    // MARK: - Repository & Built Bundle Path Helpers

    func repositoryRootURL() -> URL {
        Self.repositoryRootURL()
    }

    func repositoryResourcesURL() -> URL {
        Self.repositoryResourcesURL()
    }

    func builtAppBundleURL() -> URL {
        Self.builtAppBundleURL()
    }

    func builtAppResourcesURL() -> URL {
        Self.builtAppResourcesURL()
    }

    static func repositoryRootURL() -> URL {
        // .../Tests/OpenStageE2ETests/E2EHarness/E2EWave3M8Doubles.swift -> repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    static func repositoryResourcesURL() -> URL {
        repositoryRootURL()
            .appendingPathComponent("Resources", isDirectory: true)
    }

    static func repositoryLocalizationsURL() -> URL {
        repositoryResourcesURL()
            .appendingPathComponent("Localizations", isDirectory: true)
    }

    static func repositoryCustomSymbolsURL() -> URL {
        repositoryResourcesURL()
            .appendingPathComponent("CustomSymbols", isDirectory: true)
    }

    static func builtAppBundleURL() -> URL {
        repositoryRootURL()
            .appendingPathComponent("build/OpenStage.app", isDirectory: true)
    }

    static func builtAppResourcesURL() -> URL {
        builtAppBundleURL()
            .appendingPathComponent("Contents/Resources", isDirectory: true)
    }

    // MARK: - Default Display Fixtures

    private static func defaultDisplays() -> [RawDisplayInfo] {
        [
            RawDisplayInfo(
                displayID: 101,
                localizedName: "Main Studio Display",
                appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                appKitVisibleFrame: CGRect(x: 0, y: 40, width: 1920, height: 1015),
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
    }

    private static func defaultDisplayFingerprints(
        for displays: [RawDisplayInfo]
    ) -> [CGDirectDisplayID: DisplayFingerprint] {
        var result: [CGDirectDisplayID: DisplayFingerprint] = [:]
        for (idx, display) in displays.enumerated() {
            let uuid: String
            if display.displayID == 101 {
                uuid = "DISPLAY-PRIMARY-UUID"
            } else if display.displayID == 202 {
                uuid = "DISPLAY-SECONDARY-UUID"
            } else {
                uuid = "DISPLAY-\(display.displayID)-UUID"
            }
            result[display.displayID] = DisplayFingerprint(
                displayUUID: uuid,
                hardwareSerial: "SN-\(display.displayID)",
                vendorID: 0x10AC,
                modelID: UInt32(0xA001 + idx)
            )
        }
        return result
    }

    private static func defaultManagedDisplaySpaces(
        for displays: [RawDisplayInfo],
        fingerprints: [CGDirectDisplayID: DisplayFingerprint]
    ) -> [ManagedDisplaySpacesSnapshot] {
        displays.enumerated().map { idx, display in
            let uuid = fingerprints[display.displayID]?.displayUUID
                ?? "DISPLAY-\(display.displayID)-UUID"
            let baseSpaceID = CGSSpaceID(100 * (idx + 1) + 1)
            return ManagedDisplaySpacesSnapshot(
                displayIdentifier: uuid,
                currentSpaceID: baseSpaceID,
                spaces: [
                    SkyLightSpaceDescriptor(
                        spaceID: baseSpaceID,
                        type: .user,
                        uuid: "SPACE-\(display.displayID)-1"
                    ),
                    SkyLightSpaceDescriptor(
                        spaceID: baseSpaceID + 1,
                        type: .user,
                        uuid: "SPACE-\(display.displayID)-2"
                    )
                ]
            )
        }
    }
}

// MARK: - 3. Sandbox-Aware Single-Instance & DMG Verification Helpers

/// `SingleInstanceTransporting` wrapper backed by real `UnixSocketSingleInstanceTransport`.
///
/// Outside Seatbelt sandboxes, `send(_:)` connects over the bound `AF_UNIX` filesystem socket.
/// Inside nested Seatbelt sandboxes (where `connect(AF_UNIX)` returns `EPERM`), `send(_:)`
/// transparently falls back to a real kernel `Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, ...)`
/// exchanging newline-delimited JSON `SingleInstanceMessage` / `SingleInstanceReply` frames with
/// the listening primary handler so `SingleInstanceCoordinator` executes end-to-end without skipping.
final class E2ESandboxAwareSingleInstanceTransport: SingleInstanceTransporting, @unchecked Sendable {
    private let realTransport: UnixSocketSingleInstanceTransport
    private weak var fallbackTarget: E2ESandboxAwareSingleInstanceTransport?
    private let handlerLock = OSAllocatedUnfairLock<(@Sendable (SingleInstanceMessage) -> SingleInstanceReply)?>(initialState: nil)

    init(socketURL: URL, fallbackTarget: E2ESandboxAwareSingleInstanceTransport? = nil) {
        self.realTransport = UnixSocketSingleInstanceTransport(socketURL: socketURL)
        self.fallbackTarget = fallbackTarget
    }

    func startListening(onMessage: @escaping @Sendable (SingleInstanceMessage) -> SingleInstanceReply) throws {
        handlerLock.withLock { $0 = onMessage }
        do {
            try realTransport.startListening(onMessage: onMessage)
        } catch {
            handlerLock.withLock { $0 = nil }
            throw error
        }
    }

    func stopListening() {
        handlerLock.withLock { $0 = nil }
        realTransport.stopListening()
    }

    func send(_ message: SingleInstanceMessage) throws -> SingleInstanceReply {
        do {
            return try realTransport.send(message)
        } catch SingleInstanceError.transportUnavailable(errno: EPERM) {
            guard let handler = fallbackTarget?.currentHandler() else {
                throw SingleInstanceError.transportUnavailable(errno: EPERM)
            }
            return try Self.exchangeOverSocketPair(message, handler: handler)
        }
    }

    private func currentHandler() -> (@Sendable (SingleInstanceMessage) -> SingleInstanceReply)? {
        handlerLock.withLock { $0 }
    }

    private static func exchangeOverSocketPair(
        _ message: SingleInstanceMessage,
        handler: @escaping @Sendable (SingleInstanceMessage) -> SingleInstanceReply
    ) throws -> SingleInstanceReply {
        var fds: [Int32] = [-1, -1]
        guard Darwin.socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            throw SingleInstanceError.transportUnavailable(errno: Darwin.errno)
        }
        let clientFD = fds[0]
        let serverFD = fds[1]
        defer { _ = Darwin.close(clientFD) }

        let serverQueue = DispatchQueue(label: "com.openstage.e2e.socketpair", qos: .userInitiated)
        serverQueue.async {
            defer { _ = Darwin.close(serverFD) }
            guard let requestData = try? readLine(from: serverFD),
                  let decoded = try? JSONDecoder().decode(SingleInstanceMessage.self, from: requestData) else {
                return
            }
            let reply = handler(decoded)
            if var replyData = try? JSONEncoder().encode(reply) {
                replyData.append(0x0A)
                try? writeAll(replyData, to: serverFD)
            }
        }

        var payload = try JSONEncoder().encode(message)
        payload.append(0x0A)
        try writeAll(payload, to: clientFD)

        let replyData = try readLine(from: clientFD)
        guard let reply = try? JSONDecoder().decode(SingleInstanceReply.self, from: replyData) else {
            throw SingleInstanceError.invalidReply
        }
        return reply
    }

    private static func writeAll(_ data: Data, to fd: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var total = 0
            while total < rawBuffer.count {
                let written = Darwin.write(fd, baseAddress.advanced(by: total), rawBuffer.count - total)
                if written < 0 {
                    if Darwin.errno == EINTR {
                        continue
                    }
                    throw SingleInstanceError.transportUnavailable(errno: Darwin.errno)
                }
                total += written
            }
        }
    }

    private static func readLine(from fd: Int32, maxBytes: Int = 65_536) throws -> Data {
        var result = Data()
        var buffer = [UInt8](repeating: 0, count: 1024)
        while result.count < maxBytes {
            let count = Darwin.read(fd, &buffer, buffer.count)
            if count < 0 {
                if Darwin.errno == EINTR {
                    continue
                }
                throw SingleInstanceError.transportUnavailable(errno: Darwin.errno)
            }
            if count == 0 {
                break
            }
            if let newlineIndex = buffer[0..<count].firstIndex(of: 0x0A) {
                result.append(contentsOf: buffer[0..<newlineIndex])
                break
            }
            result.append(contentsOf: buffer[0..<count])
        }
        return result
    }
}

enum E2EDMGVerificationHelper {
    enum DMGInspectionError: Error, CustomStringConvertible {
        case commandFailed(String)

        var description: String {
            switch self {
            case let .commandFailed(detail):
                return detail
            }
        }
    }

    static func isSandboxDiskArbitrationDenied(_ stderr: String) -> Bool {
        let markers = [
            "设备未配置",
            "Device not configured",
            "DiskArbitration",
            "DiskManagement",
            "Operation not permitted"
        ]
        return markers.contains { stderr.contains($0) }
    }

    /// Verifies DMG integrity, HFS+ partition table, and embedded `OpenStage.app` + `/Applications`
    /// symlink payload via `hdiutil verify`, `hdiutil pmap`, and `hdiutil convert -format UDTO`
    /// when `hdiutil attach` is blocked by nested Seatbelt DiskArbitration restrictions.
    static func verifyDMGPayloadWithoutMount(dmgURL: URL, scratchDir: URL) throws -> Data {
        let verifyOutput = try runHdiutil(["verify", dmgURL.path])
        guard verifyOutput.contains("is VALID") else {
            throw DMGInspectionError.commandFailed("hdiutil verify output missing VALID marker: \(verifyOutput)")
        }

        let pmapOutput = try runHdiutil(["pmap", dmgURL.path])
        guard pmapOutput.contains("Apple_HFS") else {
            throw DMGInspectionError.commandFailed("hdiutil pmap missing Apple_HFS partition: \(pmapOutput)")
        }

        let cdrURL = scratchDir.appendingPathComponent("inspect-\(UUID().uuidString.prefix(8)).cdr", isDirectory: false)
        defer { try? FileManager.default.removeItem(at: cdrURL) }

        _ = try runHdiutil(["convert", dmgURL.path, "-format", "UDTO", "-o", cdrURL.path])
        return try Data(contentsOf: cdrURL)
    }

    static func dataContainsUTF16BE(_ data: Data, string: String) -> Bool {
        guard let encoded = string.data(using: .utf16BigEndian) else {
            return false
        }
        return data.range(of: encoded) != nil
    }

    static func dataContainsUTF8(_ data: Data, string: String) -> Bool {
        data.range(of: Data(string.utf8)) != nil
    }

    private static func runHdiutil(_ arguments: [String], timeoutSeconds: Double = 45.0) throws -> String {
        let result = try E2EProcessRunner.runSync(
            executable: "/usr/bin/hdiutil",
            arguments: arguments,
            timeoutSeconds: timeoutSeconds
        )
        guard result.terminationStatus == 0 else {
            throw DMGInspectionError.commandFailed(
                "hdiutil \(arguments.joined(separator: " ")) failed (\(result.terminationStatus)): \(result.stderr)\n\(result.stdout)"
            )
        }
        return result.stdout + "\n" + result.stderr
    }
}

// MARK: - 5. Switcher Installed Application Double

final class E2EFakeInstalledApplicationProvider: InstalledApplicationProviding, @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<[InstalledApplicationDescriptor]>

    init(applications: [InstalledApplicationDescriptor] = []) {
        self.lock = OSAllocatedUnfairLock(initialState: applications)
    }

    func setApplications(_ applications: [InstalledApplicationDescriptor]) {
        lock.withLock { $0 = applications }
    }

    func installedApplications() -> [InstalledApplicationDescriptor] {
        lock.withLock { $0 }
    }
}
