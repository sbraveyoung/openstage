import Foundation
import Observation
import ServiceManagement

public enum LaunchAtLoginStatus: String, Equatable, Sendable, CaseIterable {
    case notRegistered
    case enabled
    case requiresApproval
    case notFound
}

public protocol LaunchAtLoginServicing: Sendable {
    var status: LaunchAtLoginStatus { get }
    func register() throws
    func unregister() throws
    func openSystemSettingsLoginItems()
}

public struct LiveSMAppService: LaunchAtLoginServicing {
    public init() {}

    public var status: LaunchAtLoginStatus {
        Self.mapStatus(SMAppService.mainApp.status)
    }

    public func register() throws {
        try SMAppService.mainApp.register()
    }

    public func unregister() throws {
        try SMAppService.mainApp.unregister()
    }

    public func openSystemSettingsLoginItems() {
        SMAppService.openSystemSettingsLoginItems()
    }

    public static func mapStatus(_ status: SMAppService.Status) -> LaunchAtLoginStatus {
        switch status {
        case .notRegistered:
            return .notRegistered
        case .enabled:
            return .enabled
        case .requiresApproval:
            return .requiresApproval
        case .notFound:
            return .notFound
        @unknown default:
            return .notFound
        }
    }
}

/// Manages macOS Login Item registration via `SMAppService.mainApp`.
@MainActor
@Observable
public final class LaunchAtLoginManager {
    public private(set) var status: LaunchAtLoginStatus

    @ObservationIgnored
    private let service: any LaunchAtLoginServicing

    public init(service: any LaunchAtLoginServicing = LiveSMAppService()) {
        self.service = service
        self.status = service.status
    }

    public var isEnabled: Bool {
        status == .enabled
    }

    @discardableResult
    public func refresh() -> LaunchAtLoginStatus {
        let latest = service.status
        status = latest
        return latest
    }

    public func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try service.register()
        } else {
            try service.unregister()
        }
        status = service.status
    }

    public func openSystemSettings() {
        service.openSystemSettingsLoginItems()
    }
}
