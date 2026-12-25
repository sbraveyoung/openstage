import CryptoKit
import Foundation
import OpenStagePersistence
import os
import Security

public enum PairingVerificationResult: Sendable, Equatable {
    case matched(sessionToken: String)
    case invalidPIN
    case rateLimited(retryAfterSeconds: Int)
}

public struct PairingRateLimiterState: Sendable, Equatable {
    public var consecutiveFailures: Int
    public var lockedUntil: Date?

    public init(consecutiveFailures: Int = 0, lockedUntil: Date? = nil) {
        self.consecutiveFailures = consecutiveFailures
        self.lockedUntil = lockedUntil
    }
}

/// Keychain-backed pairing credential verifier, HMAC-SHA256 session cookie signer,
/// revocation generation guard, and escalating brute-force rate limiter.
/// Never persists raw PINs or writes secrets/tokens to logs.
public final class RemotePairingAuthManager: @unchecked Sendable {
    public static let pinSaltAccount = "remote.pairing.pin_salt.v1"
    public static let pinHashAccount = "remote.pairing.pin_hash.v1"
    public static let signingKeyAccount = "remote.session.signing_key.v1"
    public static let revocationGenAccount = "remote.session.revocation_gen.v1"

    private struct MutableState: Sendable {
        var displayPIN: String?
        var rateLimiter: PairingRateLimiterState = PairingRateLimiterState()
    }

    private let secretStore: any SecretStoring
    private let sessionTTLSeconds: TimeInterval
    private let now: @Sendable () -> Date
    private let state = OSAllocatedUnfairLock(initialState: MutableState())

    public init(
        secretStore: any SecretStoring,
        sessionTTLSeconds: TimeInterval = 86_400,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.secretStore = secretStore
        self.sessionTTLSeconds = max(60, sessionTTLSeconds)
        self.now = now
    }

    public func currentPairingPIN() -> String? {
        state.withLock { $0.displayPIN }
    }

    public func rateLimiterState() -> PairingRateLimiterState {
        state.withLock { $0.rateLimiter }
    }

    public func currentCooldownSeconds() -> Int {
        let current = now()
        return state.withLock { s in
            guard let lockedUntil = s.rateLimiter.lockedUntil else { return 0 }
            let remaining = lockedUntil.timeIntervalSince(current)
            return remaining > 0 ? Int(ceil(remaining)) : 0
        }
    }

    /// Initializes Keychain verifier entries if missing and returns the current in-memory 6-digit PIN.
    /// If a verifier already exists on disk from a prior launch without an in-memory PIN, rotates it
    /// so the user always sees a valid current 6-digit PIN in Settings without storing plaintext in Keychain.
    @discardableResult
    public func ensureInitialized() throws -> String {
        if let existingPIN = state.withLock({ $0.displayPIN }),
           (try? secretStore.loadSecret(account: Self.pinHashAccount)) != nil,
           (try? secretStore.loadSecret(account: Self.pinSaltAccount)) != nil,
           (try? secretStore.loadSecret(account: Self.signingKeyAccount)) != nil {
            return existingPIN
        }
        return try rotatePIN()
    }

    /// Rotates the 6-digit pairing PIN, salt, signing key (if absent), resets rate limiter,
    /// and increments revocation generation so prior sessions become invalid immediately.
    @discardableResult
    public func rotatePIN() throws -> String {
        let pin = try Self.generateSixDigitPIN()
        let salt = try Self.randomBytes(count: 16)
        let digest = Self.hashPIN(pin, salt: salt)
        try secretStore.saveSecret(salt, account: Self.pinSaltAccount)
        try secretStore.saveSecret(digest, account: Self.pinHashAccount)
        if (try? secretStore.loadSecret(account: Self.signingKeyAccount))?.count != 32 {
            let signingKey = try Self.randomBytes(count: 32)
            try secretStore.saveSecret(signingKey, account: Self.signingKeyAccount)
        }
        let nextGen = (loadRevocationGeneration() ?? 0) &+ 1
        try secretStore.saveStringSecret(String(nextGen), account: Self.revocationGenAccount)
        state.withLock { s in
            s.displayPIN = pin
            s.rateLimiter = PairingRateLimiterState()
        }
        return pin
    }

    public func verifyPINAndIssueSession(_ rawCandidate: String) -> PairingVerificationResult {
        let currentTime = now()
        let activeCooldown = state.withLock { s -> Int in
            guard let lockedUntil = s.rateLimiter.lockedUntil else { return 0 }
            let remaining = lockedUntil.timeIntervalSince(currentTime)
            return remaining > 0 ? Int(ceil(remaining)) : 0
        }
        if activeCooldown > 0 {
            return .rateLimited(retryAfterSeconds: activeCooldown)
        }

        let candidate = rawCandidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard candidate.count == 6,
              candidate.allSatisfy(\.isASCII),
              candidate.allSatisfy(\.isNumber),
              let salt = try? secretStore.loadSecret(account: Self.pinSaltAccount),
              let expectedHash = try? secretStore.loadSecret(account: Self.pinHashAccount),
              salt.count == 16,
              expectedHash.count == 32 else {
            return registerFailure(at: currentTime)
        }

        let candidateHash = Self.hashPIN(candidate, salt: salt)
        guard Self.constantTimeEqual(candidateHash, expectedHash) else {
            return registerFailure(at: currentTime)
        }

        guard let signingKey = try? secretStore.loadSecret(account: Self.signingKeyAccount),
              signingKey.count == 32,
              let generation = loadRevocationGeneration() else {
            return .invalidPIN
        }

        state.withLock { s in
            s.rateLimiter = PairingRateLimiterState()
        }
        let expiresAt = UInt64(max(0, currentTime.addingTimeInterval(sessionTTLSeconds).timeIntervalSince1970))
        let nonce = (try? Self.randomBytes(count: 16)) ?? Data(UUID().uuidString.utf8.prefix(16))
        let payload = "v1.\(generation).\(expiresAt).\(Self.base64URLEncode(nonce))"
        let signature = Self.hmacSignature(for: payload, key: signingKey)
        return .matched(sessionToken: "\(payload).\(Self.base64URLEncode(signature))")
    }

    public func verifySessionToken(_ token: String?) -> Bool {
        guard let token, !token.isEmpty, token.count <= 256 else { return false }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 5, parts[0] == "v1" else { return false }
        guard let tokenGen = UInt64(parts[1]),
              let expiresAt = UInt64(parts[2]),
              let currentGen = loadRevocationGeneration(),
              tokenGen == currentGen,
              let signingKey = try? secretStore.loadSecret(account: Self.signingKeyAccount),
              signingKey.count == 32,
              let providedSig = Self.base64URLDecode(String(parts[4])) else {
            return false
        }

        let nowUnix = UInt64(max(0, now().timeIntervalSince1970))
        guard expiresAt > nowUnix else { return false }

        let payload = parts[0...3].joined(separator: ".")
        let expectedSig = Self.hmacSignature(for: payload, key: signingKey)
        return Self.constantTimeEqual(providedSig, expectedSig)
    }

    public func revokeAllSessions() throws {
        let nextGen = (loadRevocationGeneration() ?? 0) &+ 1
        try secretStore.saveStringSecret(String(nextGen), account: Self.revocationGenAccount)
    }

    public func clearForSafeRecovery() throws {
        try? secretStore.deleteSecret(account: Self.pinSaltAccount)
        try? secretStore.deleteSecret(account: Self.pinHashAccount)
        let nextGen = (loadRevocationGeneration() ?? 0) &+ 1
        try secretStore.saveStringSecret(String(nextGen), account: Self.revocationGenAccount)
        state.withLock { s in
            s.displayPIN = nil
            s.rateLimiter = PairingRateLimiterState()
        }
    }

    // MARK: - Helpers

    private func registerFailure(at currentTime: Date) -> PairingVerificationResult {
        state.withLock { s in
            s.rateLimiter.consecutiveFailures += 1
            let count = s.rateLimiter.consecutiveFailures
            let lockoutSeconds: Int
            if count < 5 {
                lockoutSeconds = 0
            } else if count == 5 {
                lockoutSeconds = 30
            } else if count == 6 {
                lockoutSeconds = 60
            } else {
                lockoutSeconds = 300
            }
            if lockoutSeconds > 0 {
                s.rateLimiter.lockedUntil = currentTime.addingTimeInterval(TimeInterval(lockoutSeconds))
                return .rateLimited(retryAfterSeconds: lockoutSeconds)
            }
            s.rateLimiter.lockedUntil = nil
            return .invalidPIN
        }
    }

    private func loadRevocationGeneration() -> UInt64? {
        guard let str = try? secretStore.loadStringSecret(account: Self.revocationGenAccount) else {
            return nil
        }
        return UInt64(str.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private static func hashPIN(_ pin: String, salt: Data) -> Data {
        var input = Data()
        input.append(salt)
        input.append(Data(pin.utf8))
        return Data(SHA256.hash(data: input))
    }

    private static func hmacSignature(for payload: String, key: Data) -> Data {
        let symKey = SymmetricKey(data: key)
        let code = HMAC<SHA256>.authenticationCode(for: Data(payload.utf8), using: symKey)
        return Data(code)
    }

    private static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var diff: UInt8 = 0
        for (a, b) in zip(lhs, rhs) {
            diff |= (a ^ b)
        }
        return diff == 0
    }

    private static func generateSixDigitPIN() throws -> String {
        // Rejection sampling against the largest multiple of 1_000_000 <= UInt32.max
        // (4_294_000_000) to avoid modulo bias completely.
        let upperBound: UInt32 = 4_294_000_000
        while true {
            let bytes = try randomBytes(count: 4)
            var rawValue: UInt32 = 0
            for byte in bytes {
                rawValue = (rawValue << 8) | UInt32(byte)
            }
            if rawValue < upperBound {
                return String(format: "%06u", rawValue % 1_000_000)
            }
        }
    }

    private static func randomBytes(count: Int) throws -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        guard status == errSecSuccess else {
            throw KeychainError.unexpectedStatus(status)
        }
        return Data(bytes)
    }

    private static func base64URLEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecode(_ string: String) -> Data? {
        var padded = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = padded.count % 4
        if remainder > 0 {
            padded += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: padded)
    }
}
