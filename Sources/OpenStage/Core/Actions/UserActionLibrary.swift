import OpenStagePersistence
import OpenStageSystem
import Foundation
import os

/// Validation and lookup errors thrown by `UserActionLibrary`.
public enum UserActionValidationError: Error, Sendable, Equatable, LocalizedError {
    case emptyName
    case emptyTarget
    case invalidTimeout(Double)
    case invalidShortcutIdentifier(String)
    case actionNotFound(UUID)

    public var errorDescription: String? {
        switch self {
        case .emptyName:
            return "User action name cannot be empty."
        case .emptyTarget:
            return "User action target cannot be empty."
        case let .invalidTimeout(seconds):
            return "User action timeout (\(seconds)s) must be a positive finite number."
        case let .invalidShortcutIdentifier(raw):
            return "Unknown ShortcutAction identifier '\(raw)'."
        case let .actionNotFound(id):
            return "User action \(id.uuidString) was not found."
        }
    }
}

/// Thread-safe, atomically persisted store of user-defined custom actions (`user-actions.json`).
public final class UserActionLibrary: @unchecked Sendable {
    private struct State: Sendable {
        var actions: [UserActionRecord]
        var updatedAt: Date
    }

    public let fileURL: URL
    private let durableFile: DurableFile
    private let now: @Sendable () -> Date
    private let stateLock: OSAllocatedUnfairLock<State>
    private let ioLock = NSLock()

    public init(
        fileURL: URL,
        durableFile: DurableFile = DurableFile(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileURL = fileURL
        self.durableFile = durableFile
        self.now = now
        self.stateLock = OSAllocatedUnfairLock(
            initialState: State(actions: [], updatedAt: now())
        )
    }

    public convenience init(
        paths: AppSupportPaths,
        durableFile: DurableFile = DurableFile(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            fileURL: paths.userActionsURL,
            durableFile: durableFile,
            now: now
        )
    }

    // MARK: - Persistence

    @discardableResult
    public func load() throws -> DurableReadOutcome<UserActionsRecord> {
        ioLock.lock()
        defer { ioLock.unlock() }

        let outcome = try durableFile.readMigratableOrQuarantineWithOutcome(
            UserActionsRecord.self,
            from: fileURL
        )

        let nextState: State
        switch outcome {
        case let .loaded(record):
            var validActions: [UserActionRecord] = []
            validActions.reserveCapacity(record.actions.count)
            for item in record.actions {
                do {
                    validActions.append(try Self.validateAndSanitize(item))
                } catch {
                    OpenStageLog.actions.warning(
                        "Skipping invalid persisted UserAction '\(item.name)' (\(item.id.uuidString)): \(error.localizedDescription)"
                    )
                }
            }
            nextState = State(actions: validActions, updatedAt: record.updatedAt)
        case .missing:
            nextState = State(actions: [], updatedAt: now())
        case let .quarantined(quarantineURL, reason):
            OpenStageLog.actions.warning(
                "Quarantined corrupt user-actions.json to \(quarantineURL.path): \(reason)"
            )
            nextState = State(actions: [], updatedAt: now())
        }

        stateLock.withLock { $0 = nextState }
        return outcome
    }

    public func save() throws {
        ioLock.lock()
        defer { ioLock.unlock() }

        let timestamp = now()
        let record = stateLock.withLock { state -> UserActionsRecord in
            state.updatedAt = timestamp
            return UserActionsRecord(
                schemaVersion: UserActionsRecord.currentSchemaVersion,
                updatedAt: timestamp,
                actions: state.actions
            )
        }
        try durableFile.writeAtomically(record, to: fileURL)
    }

    // MARK: - Queries & CRUD

    public func allActions() -> [UserActionRecord] {
        stateLock.withLock { $0.actions }
    }

    public func enabledActions() -> [UserActionRecord] {
        stateLock.withLock { $0.actions.filter(\.isEnabled) }
    }

    public func action(id: UUID) -> UserActionRecord? {
        stateLock.withLock { $0.actions.first(where: { $0.id == id }) }
    }

    /// Looks up a user action by name (preferring exact match, falling back to trimmed case-insensitive match).
    public func action(named name: String) -> UserActionRecord? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return stateLock.withLock { state in
            if let exact = state.actions.first(where: { $0.name == trimmed }) {
                return exact
            }
            return state.actions.first(where: {
                $0.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    .caseInsensitiveCompare(trimmed) == .orderedSame
            })
        }
    }

    public func upsertAction(_ action: UserActionRecord, persist: Bool = true) throws {
        let sanitized = try Self.validateAndSanitize(action)

        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        if let index = candidate.actions.firstIndex(where: { $0.id == sanitized.id }) {
            candidate.actions[index] = sanitized
        } else {
            candidate.actions.append(sanitized)
        }
        candidate.updatedAt = now()

        try commitState(candidate, persist: persist)
    }

    @discardableResult
    public func deleteAction(id: UUID, persist: Bool = true) throws -> Bool {
        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        let before = candidate.actions.count
        candidate.actions.removeAll { $0.id == id }
        guard candidate.actions.count != before else {
            return false
        }
        candidate.updatedAt = now()

        try commitState(candidate, persist: persist)
        return true
    }

    public func setEnabled(_ isEnabled: Bool, forActionID id: UUID, persist: Bool = true) throws {
        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        guard let index = candidate.actions.firstIndex(where: { $0.id == id }) else {
            throw UserActionValidationError.actionNotFound(id)
        }
        candidate.actions[index].isEnabled = isEnabled
        candidate.updatedAt = now()

        try commitState(candidate, persist: persist)
    }

    // MARK: - Validation

    public static func validateAndSanitize(_ action: UserActionRecord) throws -> UserActionRecord {
        let trimmedName = action.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw UserActionValidationError.emptyName
        }

        let trimmedTarget = action.target.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedShortcut = action.shortcutIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedShortcut = (trimmedShortcut?.isEmpty == false) ? trimmedShortcut : nil

        if action.kind == .shortcut {
            let candidateRaw = normalizedShortcut ?? trimmedTarget
            guard !candidateRaw.isEmpty else {
                throw UserActionValidationError.emptyTarget
            }
            guard let resolvedShortcut = resolveShortcutAction(rawIdentifier: candidateRaw) else {
                throw UserActionValidationError.invalidShortcutIdentifier(candidateRaw)
            }
            guard action.timeoutSeconds.isFinite && action.timeoutSeconds > 0 else {
                throw UserActionValidationError.invalidTimeout(action.timeoutSeconds)
            }
            let normalizedTarget = trimmedTarget.isEmpty ? resolvedShortcut.rawValue : trimmedTarget
            return UserActionRecord(
                id: action.id,
                name: trimmedName,
                kind: action.kind,
                target: normalizedTarget,
                arguments: action.arguments,
                workingDirectory: trimOptional(action.workingDirectory),
                shortcutIdentifier: resolvedShortcut.rawValue,
                timeoutSeconds: action.timeoutSeconds,
                isEnabled: action.isEnabled
            )
        }

        guard !trimmedTarget.isEmpty else {
            throw UserActionValidationError.emptyTarget
        }
        guard action.timeoutSeconds.isFinite && action.timeoutSeconds > 0 else {
            throw UserActionValidationError.invalidTimeout(action.timeoutSeconds)
        }

        return UserActionRecord(
            id: action.id,
            name: trimmedName,
            kind: action.kind,
            target: trimmedTarget,
            arguments: action.arguments,
            workingDirectory: trimOptional(action.workingDirectory),
            shortcutIdentifier: normalizedShortcut,
            timeoutSeconds: action.timeoutSeconds,
            isEnabled: action.isEnabled
        )
    }

    public static func resolveShortcutAction(rawIdentifier: String) -> ShortcutAction? {
        let trimmed = rawIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let exact = ShortcutAction(rawValue: trimmed) {
            return exact
        }
        return ShortcutAction.allCases.first {
            $0.rawValue.caseInsensitiveCompare(trimmed) == .orderedSame
        }
    }

    private func commitState(_ nextState: State, persist: Bool) throws {
        if persist {
            let record = UserActionsRecord(
                schemaVersion: UserActionsRecord.currentSchemaVersion,
                updatedAt: nextState.updatedAt,
                actions: nextState.actions
            )
            try durableFile.writeAtomically(record, to: fileURL)
        }
        stateLock.withLock { $0 = nextState }
    }

    private static func trimOptional(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
