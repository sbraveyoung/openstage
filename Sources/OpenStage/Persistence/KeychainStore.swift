import Foundation
import Security

public protocol SecretStoring: Sendable {
    func saveSecret(_ data: Data, account: String) throws
    func loadSecret(account: String) throws -> Data?
    func deleteSecret(account: String) throws
    func hasSecret(account: String) -> Bool
}

public extension SecretStoring {
    func hasSecret(account: String) -> Bool {
        (try? loadStringSecret(account: account))?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    func saveStringSecret(_ secret: String, account: String) throws {
        guard let data = secret.data(using: .utf8) else {
            throw KeychainError.invalidData
        }
        try saveSecret(data, account: account)
    }

    func loadStringSecret(account: String) throws -> String? {
        guard let data = try loadSecret(account: account) else {
            return nil
        }
        guard let string = String(data: data, encoding: .utf8) else {
            throw KeychainError.invalidData
        }
        return string
    }
}

public enum KeychainError: Error, Equatable, Sendable, LocalizedError {
    case missingEntitlement
    case interactionNotAllowed
    case invalidParameters
    case invalidData
    case unexpectedStatus(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .missingEntitlement:
            return "Keychain access requires valid code-signing entitlements."
        case .interactionNotAllowed:
            return "Keychain interaction is not allowed in the current context."
        case .invalidParameters:
            return "Invalid parameters passed to Keychain Services."
        case .invalidData:
            return "Secret data could not be encoded or decoded as UTF-8."
        case let .unexpectedStatus(status):
            return "Keychain operation failed with OSStatus \(status)."
        }
    }
}

/// Live macOS Keychain storage backed by `Security.framework` `SecItem*` APIs.
public struct KeychainSecretStore: SecretStoring, Sendable {
    public let service: String

    public init(service: String = "com.openstage.secrets") {
        self.service = service
    }

    public func saveSecret(_ data: Data, account: String) throws {
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecDuplicateItem {
            let attributesToUpdate: [String: Any] = [
                kSecValueData as String: data
            ]
            let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributesToUpdate as CFDictionary)
            if let mapped = Self.mapStatus(updateStatus) {
                throw mapped
            }
            return
        }

        if let mapped = Self.mapStatus(addStatus) {
            throw mapped
        }
    }

    public func loadSecret(account: String) throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnData as String: true
        ]

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound {
            return nil
        }
        if let mapped = Self.mapStatus(status) {
            throw mapped
        }
        guard let data = result as? Data else {
            throw KeychainError.invalidData
        }
        return data
    }

    public func hasSecret(account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecMatchLimit as String: kSecMatchLimitOne,
            kSecReturnAttributes as String: true
        ]
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    public func deleteSecret(account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]

        let status = SecItemDelete(query as CFDictionary)
        if status == errSecItemNotFound {
            return
        }
        if let mapped = Self.mapStatus(status) {
            throw mapped
        }
    }

    public static func mapStatus(_ status: OSStatus) -> KeychainError? {
        switch status {
        case errSecSuccess:
            return nil
        case errSecMissingEntitlement:
            return .missingEntitlement
        case errSecInteractionNotAllowed:
            return .interactionNotAllowed
        case errSecParam:
            return .invalidParameters
        default:
            return .unexpectedStatus(status)
        }
    }
}

public typealias KeychainStore = KeychainSecretStore
