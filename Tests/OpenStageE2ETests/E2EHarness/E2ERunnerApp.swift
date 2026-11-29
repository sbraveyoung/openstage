@testable import OpenStage
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import Foundation

/// Composition wrapper around the real `AppContainer` wired with an isolated `E2ETempWorkspace`
/// and deterministic M0 OS-boundary test doubles.
@MainActor
final class E2ERunnerApp {
    let workspace: E2ETempWorkspace
    let tccChecker: FakeTCCChecker
    let secretStore: InMemorySecretStore
    let launchAtLoginService: FakeLaunchAtLoginService
    let permissionsManager: PermissionsManager
    let launchAtLoginManager: LaunchAtLoginManager
    let singleInstanceCoordinator: SingleInstanceCoordinator
    let container: AppContainer

    init(
        workspace: E2ETempWorkspace = E2ETempWorkspace(),
        axGranted: Bool = true,
        screenRecordingGranted: Bool = true,
        automationStatus: TCCPermissionStatus = .granted,
        launchAtLoginStatus: LaunchAtLoginStatus = .notRegistered,
        useRealSingleInstance: Bool = true
    ) {
        self.workspace = workspace
        self.tccChecker = FakeTCCChecker(
            axGranted: axGranted,
            screenRecordingGranted: screenRecordingGranted,
            automationStatus: automationStatus
        )
        self.secretStore = InMemorySecretStore()
        self.launchAtLoginService = FakeLaunchAtLoginService(initialStatus: launchAtLoginStatus)
        self.permissionsManager = PermissionsManager(
            checker: tccChecker,
            observeSystemNotifications: false
        )
        self.launchAtLoginManager = LaunchAtLoginManager(service: launchAtLoginService)

        if useRealSingleInstance {
            let lock = DistributedSingleInstanceLock(lockURL: workspace.paths.singleInstanceLockURL)
            let socketURL = workspace.resolvedSingleInstanceSocketURL()
            let transport = UnixSocketSingleInstanceTransport(socketURL: socketURL)
            self.singleInstanceCoordinator = SingleInstanceCoordinator(lock: lock, transport: transport)
        } else {
            self.singleInstanceCoordinator = SingleInstanceCoordinator(
                lock: FakeSingleInstanceLock(),
                transport: FakeSingleInstanceTransport()
            )
        }

        self.container = AppContainer(
            paths: workspace.paths,
            durableFile: workspace.durableFile,
            secretStore: secretStore,
            permissionsManager: permissionsManager,
            launchAtLoginManager: launchAtLoginManager,
            singleInstanceCoordinator: singleInstanceCoordinator,
            symbolLoader: CustomSymbolLoader(),
            urlRouter: URLSchemeRouter()
        )
    }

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

    func shutdown() {
        container.shutdown()
        permissionsManager.stopMonitoring()
        workspace.cleanup()
    }
}
