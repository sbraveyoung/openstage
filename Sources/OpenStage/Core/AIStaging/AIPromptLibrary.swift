import OpenStagePersistence
import OpenStageSystem
import Foundation
import os

/// Errors thrown by `AIPromptLibrary`.
public enum AIPromptLibraryError: Error, Sendable, Equatable, LocalizedError {
    case emptyPromptName
    case emptyUserPrompt
    case promptNotFound(UUID)
    case cannotDeleteBuiltInPrompt(UUID)

    public var errorDescription: String? {
        switch self {
        case .emptyPromptName:
            return "Prompt template name cannot be empty."
        case .emptyUserPrompt:
            return "Prompt template content cannot be empty."
        case let .promptNotFound(id):
            return "Prompt template \(id.uuidString) was not found."
        case let .cannotDeleteBuiltInPrompt(id):
            return "Built-in prompt template \(id.uuidString) cannot be deleted."
        }
    }
}

/// Entity classes addressable via `@` mentions inside AI Staging prompts.
public enum AIEntityKind: String, Codable, Sendable, CaseIterable, Hashable {
    case stage
    case app
    case window
    case display
}

/// Parsed `@` mention token extracted from a user prompt.
public struct AIMentionToken: Sendable, Equatable {
    public let rawText: String
    public let explicitKind: AIEntityKind?
    public let query: String
    public let range: Range<String.Index>

    public init(
        rawText: String,
        explicitKind: AIEntityKind?,
        query: String,
        range: Range<String.Index>
    ) {
        self.rawText = rawText
        self.explicitKind = explicitKind
        self.query = query
        self.range = range
    }
}

/// Concrete workspace entity resolved from an `@` mention token.
public struct AIResolvedEntity: Codable, Sendable, Equatable, Identifiable {
    public let id: String
    public let kind: AIEntityKind
    public let mentionText: String
    public let displayLabel: String
    public let stageID: StageID?
    public let windowID: WindowID?
    public let bundleIdentifier: String?
    public let displayKey: String?

    public init(
        id: String,
        kind: AIEntityKind,
        mentionText: String,
        displayLabel: String,
        stageID: StageID? = nil,
        windowID: WindowID? = nil,
        bundleIdentifier: String? = nil,
        displayKey: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.mentionText = mentionText
        self.displayLabel = displayLabel
        self.stageID = stageID
        self.windowID = windowID
        self.bundleIdentifier = bundleIdentifier
        self.displayKey = displayKey
    }
}

/// Resolution outcome for a single `@` mention token.
public enum AIMentionResolutionItem: Sendable, Equatable {
    case resolved(token: AIMentionToken, entity: AIResolvedEntity)
    case ambiguous(token: AIMentionToken, candidates: [AIResolvedEntity])
    case unresolved(token: AIMentionToken)
}

/// Summary of all `@` mentions found in a prompt and whether any are ambiguous or missing.
public struct AIMentionResolutionReport: Sendable, Equatable {
    public let items: [AIMentionResolutionItem]
    public let resolvedEntities: [AIResolvedEntity]
    public let ambiguousMentions: [AIMentionToken]
    public let unresolvedMentions: [AIMentionToken]

    public var hasIssues: Bool {
        !ambiguousMentions.isEmpty || !unresolvedMentions.isEmpty
    }

    public init(
        items: [AIMentionResolutionItem],
        resolvedEntities: [AIResolvedEntity],
        ambiguousMentions: [AIMentionToken],
        unresolvedMentions: [AIMentionToken]
    ) {
        self.items = items
        self.resolvedEntities = resolvedEntities
        self.ambiguousMentions = ambiguousMentions
        self.unresolvedMentions = unresolvedMentions
    }
}

/// Autocomplete suggestion item presented while typing `@...` in the AI Staging composer.
public struct AIMentionSuggestion: Sendable, Equatable, Identifiable {
    public var id: String { entity.id }
    public let kind: AIEntityKind
    public let title: String
    public let subtitle: String
    public let insertText: String
    public let entity: AIResolvedEntity

    public init(
        kind: AIEntityKind,
        title: String,
        subtitle: String,
        insertText: String,
        entity: AIResolvedEntity
    ) {
        self.kind = kind
        self.title = title
        self.subtitle = subtitle
        self.insertText = insertText
        self.entity = entity
    }
}

/// Deterministic `@` mention parser, entity resolver, and autocomplete provider over `AIStagingSnapshot`.
public enum AIMentionResolver {
    /// Extracts `@` mentions supporting `@"Quoted Name"`, `@stage:Name`, `@app:Safari`, `@window:101`, `@display:1`, and `@Name`.
    public static func parseTokens(in input: String) -> [AIMentionToken] {
        var tokens: [AIMentionToken] = []
        var index = input.startIndex

        while index < input.endIndex {
            guard input[index] == "@" else {
                index = input.index(after: index)
                continue
            }

            // Require boundary before '@' (start or whitespace/punctuation, not inside email like foo@bar).
            if index > input.startIndex {
                let prev = input[input.index(before: index)]
                if prev.isLetter || prev.isNumber || prev == "_" {
                    index = input.index(after: index)
                    continue
                }
            }

            let afterAt = input.index(after: index)
            guard afterAt < input.endIndex else { break }

            // Check optional kind prefix (`stage:`, `app:`, `window:`, `display:`)
            var cursor = afterAt
            var explicitKind: AIEntityKind?
            if let colonRange = findKindPrefix(in: input, from: afterAt) {
                explicitKind = colonRange.kind
                cursor = colonRange.afterColon
            }

            guard cursor < input.endIndex else {
                index = afterAt
                continue
            }

            let tokenEnd: String.Index
            let rawQuery: String
            if input[cursor] == "\"" {
                let quoteStart = input.index(after: cursor)
                if let closingQuote = input[quoteStart...].firstIndex(of: "\"") {
                    rawQuery = String(input[quoteStart..<closingQuote])
                    tokenEnd = input.index(after: closingQuote)
                } else {
                    rawQuery = String(input[quoteStart...])
                    tokenEnd = input.endIndex
                }
            } else {
                var end = cursor
                while end < input.endIndex {
                    let ch = input[end]
                    if ch.isWhitespace || ch == "," || ch == ";" || ch == ")" || ch == "]" || ch == "!" || ch == "?" {
                        break
                    }
                    end = input.index(after: end)
                }
                while end > cursor {
                    let prevIdx = input.index(before: end)
                    let prevCh = input[prevIdx]
                    if prevCh == "." || prevCh == ":" || prevCh == "…" {
                        end = prevIdx
                    } else {
                        break
                    }
                }
                rawQuery = String(input[cursor..<end])
                tokenEnd = end
            }

            let trimmedQuery = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedQuery.isEmpty {
                let range = index..<tokenEnd
                tokens.append(
                    AIMentionToken(
                        rawText: String(input[range]),
                        explicitKind: explicitKind,
                        query: trimmedQuery,
                        range: range
                    )
                )
            }
            index = max(afterAt, tokenEnd)
        }

        return tokens
    }

    public static func resolveMentions(in input: String, snapshot: AIStagingSnapshot) -> AIMentionResolutionReport {
        let tokens = parseTokens(in: input)
        let catalog = buildEntityCatalog(from: snapshot)

        var items: [AIMentionResolutionItem] = []
        var resolvedEntities: [AIResolvedEntity] = []
        var seenEntityIDs = Set<String>()
        var ambiguous: [AIMentionToken] = []
        var unresolved: [AIMentionToken] = []

        for token in tokens {
            let pool = token.explicitKind.map { kind in catalog.filter { $0.kind == kind } } ?? catalog
            let matches = matchEntities(for: token.query, in: pool)

            if matches.count == 1, let single = matches.first {
                let entity = AIResolvedEntity(
                    id: single.id,
                    kind: single.kind,
                    mentionText: token.rawText,
                    displayLabel: single.displayLabel,
                    stageID: single.stageID,
                    windowID: single.windowID,
                    bundleIdentifier: single.bundleIdentifier,
                    displayKey: single.displayKey
                )
                items.append(.resolved(token: token, entity: entity))
                if seenEntityIDs.insert(entity.id).inserted {
                    resolvedEntities.append(entity)
                }
            } else if matches.count > 1 {
                items.append(.ambiguous(token: token, candidates: matches))
                ambiguous.append(token)
            } else {
                items.append(.unresolved(token: token))
                unresolved.append(token)
            }
        }

        return AIMentionResolutionReport(
            items: items,
            resolvedEntities: resolvedEntities,
            ambiguousMentions: ambiguous,
            unresolvedMentions: unresolved
        )
    }

    public static func autocompleteSuggestions(
        for input: String,
        cursorUTF16Offset: Int? = nil,
        in snapshot: AIStagingSnapshot,
        limit: Int = 12
    ) -> (activeTokenRange: Range<String.Index>?, suggestions: [AIMentionSuggestion]) {
        let cursorIndex: String.Index
        if let offset = cursorUTF16Offset {
            let clamped = max(0, min(offset, input.utf16.count))
            var candidate = input.utf16.index(input.utf16.startIndex, offsetBy: clamped)
            while candidate > input.utf16.startIndex && candidate.samePosition(in: input) == nil {
                candidate = input.utf16.index(before: candidate)
            }
            cursorIndex = candidate.samePosition(in: input) ?? input.startIndex
        } else {
            cursorIndex = input.endIndex
        }

        let prefixSlice = input[..<cursorIndex]
        guard let atIndex = prefixSlice.lastIndex(of: "@") else {
            return (nil, [])
        }

        if atIndex > input.startIndex {
            let prev = input[input.index(before: atIndex)]
            if prev.isLetter || prev.isNumber || prev == "_" {
                return (nil, [])
            }
        }

        let afterAt = input.index(after: atIndex)
        let fragmentSlice = input[afterAt..<cursorIndex]
        if fragmentSlice.contains("\n") {
            return (nil, [])
        }

        var explicitKind: AIEntityKind?
        let bodyStart: String.Index
        if let colon = findKindPrefix(in: input, from: afterAt), colon.afterColon <= cursorIndex {
            explicitKind = colon.kind
            bodyStart = colon.afterColon
        } else {
            bodyStart = afterAt
        }

        let bodySlice = input[bodyStart..<cursorIndex]
        let query: String
        if bodySlice.first == "\"" {
            let quoteContentStart = input.index(after: bodyStart)
            let quotedRemainder = input[quoteContentStart..<cursorIndex]
            if quotedRemainder.contains("\"") {
                return (nil, [])
            }
            query = String(quotedRemainder).trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            if bodySlice.contains(where: { ch in
                ch.isWhitespace || ch == "," || ch == ";" || ch == ")" || ch == "]" || ch == "!" || ch == "?"
            }) {
                return (nil, [])
            }
            query = String(bodySlice).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let catalog = buildEntityCatalog(from: snapshot)
        let filteredPool = explicitKind.map { kind in catalog.filter { $0.kind == kind } } ?? catalog

        let matched: [AIResolvedEntity]
        if query.isEmpty {
            matched = filteredPool
        } else {
            let lowerQuery = query.lowercased()
            matched = filteredPool.filter { entity in
                entity.displayLabel.lowercased().contains(lowerQuery)
                    || (entity.bundleIdentifier?.lowercased().contains(lowerQuery) == true)
                    || (entity.displayKey?.lowercased().contains(lowerQuery) == true)
                    || (entity.windowID.map { String($0.rawValue).contains(lowerQuery) } == true)
            }
        }

        let suggestions = Array(matched.prefix(max(1, limit))).map { entity in
            makeSuggestion(for: entity)
        }
        return (atIndex..<cursorIndex, suggestions)
    }

    // MARK: - Catalog & Matching

    private static func findKindPrefix(in input: String, from start: String.Index) -> (kind: AIEntityKind, afterColon: String.Index)? {
        for kind in AIEntityKind.allCases {
            let prefix = "\(kind.rawValue):"
            if input[start...].lowercased().hasPrefix(prefix),
               let end = input.index(start, offsetBy: prefix.count, limitedBy: input.endIndex) {
                return (kind, end)
            }
        }
        return nil
    }

    private static func buildEntityCatalog(from snapshot: AIStagingSnapshot) -> [AIResolvedEntity] {
        var entities: [AIResolvedEntity] = []

        for stage in snapshot.stages {
            entities.append(
                AIResolvedEntity(
                    id: "stage:\(stage.stageID.rawValue.uuidString)",
                    kind: .stage,
                    mentionText: formatMention(prefix: "stage", value: stage.name),
                    displayLabel: stage.name,
                    stageID: stage.stageID
                )
            )
        }

        var seenBundles = Set<String>()
        for win in snapshot.windows where !win.bundleIdentifier.isEmpty {
            let lower = win.bundleIdentifier.lowercased()
            if seenBundles.insert(lower).inserted {
                entities.append(
                    AIResolvedEntity(
                        id: "app:\(lower)",
                        kind: .app,
                        mentionText: formatMention(prefix: "app", value: win.appName),
                        displayLabel: win.appName,
                        bundleIdentifier: win.bundleIdentifier
                    )
                )
            }
        }

        for win in snapshot.windows {
            let label = win.title.isEmpty ? "\(win.appName) #\(win.windowID.rawValue)" : "\(win.appName): \(win.title)"
            entities.append(
                AIResolvedEntity(
                    id: "window:\(win.windowID.rawValue)",
                    kind: .window,
                    mentionText: "@window:\(win.windowID.rawValue)",
                    displayLabel: label,
                    stageID: win.stageID,
                    windowID: win.windowID,
                    bundleIdentifier: win.bundleIdentifier.isEmpty ? nil : win.bundleIdentifier
                )
            )
        }

        for display in snapshot.displays {
            entities.append(
                AIResolvedEntity(
                    id: "display:\(display.stableKey)",
                    kind: .display,
                    mentionText: formatMention(prefix: "display", value: display.name),
                    displayLabel: display.name,
                    displayKey: display.stableKey
                )
            )
        }

        return entities
    }

    private static func matchEntities(for query: String, in pool: [AIResolvedEntity]) -> [AIResolvedEntity] {
        let lower = query.lowercased()

        // 1. Exact identifier match (stage UUID, window ID, bundleID, display stableKey)
        let exactIDMatches = pool.filter { entity in
            if let sid = entity.stageID, entity.kind == .stage, sid.rawValue.uuidString.lowercased() == lower {
                return true
            }
            if let wid = entity.windowID, entity.kind == .window, String(wid.rawValue) == lower {
                return true
            }
            if let bundle = entity.bundleIdentifier, entity.kind == .app, bundle.lowercased() == lower {
                return true
            }
            if let dkey = entity.displayKey, entity.kind == .display, dkey.lowercased() == lower {
                return true
            }
            return false
        }
        if !exactIDMatches.isEmpty {
            return exactIDMatches
        }

        // 2. Exact case-insensitive display label match
        let exactLabelMatches = pool.filter { $0.displayLabel.lowercased() == lower }
        if !exactLabelMatches.isEmpty {
            return exactLabelMatches
        }

        // 3. Prefix match on displayLabel or app bundle tail
        let prefixMatches = pool.filter { entity in
            if entity.displayLabel.lowercased().hasPrefix(lower) {
                return true
            }
            if entity.kind == .app,
               let tail = entity.bundleIdentifier?.split(separator: ".").last,
               tail.lowercased().hasPrefix(lower) {
                return true
            }
            return false
        }
        if !prefixMatches.isEmpty {
            return prefixMatches
        }

        // 4. Substring match
        return pool.filter { entity in
            entity.displayLabel.lowercased().contains(lower)
                || (entity.bundleIdentifier?.lowercased().contains(lower) == true)
                || (entity.displayKey?.lowercased().contains(lower) == true)
        }
    }

    private static func makeSuggestion(for entity: AIResolvedEntity) -> AIMentionSuggestion {
        let subtitle: String
        let insertText: String
        switch entity.kind {
        case .stage:
            subtitle = "Stage"
            insertText = formatMention(prefix: "stage", value: entity.displayLabel)
        case .app:
            subtitle = entity.bundleIdentifier ?? "Application"
            insertText = formatMention(prefix: "app", value: entity.displayLabel)
        case .window:
            subtitle = "Window #\(entity.windowID?.rawValue ?? 0)"
            insertText = "@window:\(entity.windowID?.rawValue ?? 0)"
        case .display:
            subtitle = entity.displayKey ?? "Display"
            insertText = formatMention(prefix: "display", value: entity.displayLabel)
        }
        return AIMentionSuggestion(
            kind: entity.kind,
            title: entity.displayLabel,
            subtitle: subtitle,
            insertText: insertText,
            entity: entity
        )
    }

    private static func formatMention(prefix: String, value: String) -> String {
        if value.contains(where: \.isWhitespace) {
            return "@\(prefix):\"\(value)\""
        }
        return "@\(prefix):\(value)"
    }
}

/// Persistent prompt template and active BYOAI provider configuration store (`ai-prompts.json`).
/// Never stores API keys (keys reside exclusively in `SecretStoring` / Keychain).
public final class AIPromptLibrary: @unchecked Sendable {
    private struct State: Sendable {
        var activeProvider: AIProviderKind
        var endpointURLString: String?
        var modelIdentifier: String
        var prompts: [AIPromptTemplateRecord]
        var updatedAt: Date
    }

    public static let focusCodingPromptID = UUID(uuidString: "A1111111-1111-4111-8111-111111111101")!
    public static let twoColumnSplitPromptID = UUID(uuidString: "A1111111-1111-4111-8111-111111111102")!
    public static let cleanWorkspacePromptID = UUID(uuidString: "A1111111-1111-4111-8111-111111111103")!
    public static let dualDisplayLayoutPromptID = UUID(uuidString: "A1111111-1111-4111-8111-111111111104")!

    public static var builtInPrompts: [AIPromptTemplateRecord] {
        let epoch = Date(timeIntervalSince1970: 1_700_000_000)
        return [
            AIPromptTemplateRecord(
                id: focusCodingPromptID,
                name: "Focus Coding",
                systemPrompt: "Prioritize code editor and terminal visibility; minimize distracting chat windows.",
                userPrompt: "Arrange my coding editor and terminal side by side in the active Stage, apply a balanced or Grid Trio layout if appropriate, and minimize distracting windows.",
                isBuiltIn: true,
                updatedAt: epoch
            ),
            AIPromptTemplateRecord(
                id: twoColumnSplitPromptID,
                name: "Two-Column Split",
                systemPrompt: "Use snapWindow leftHalf and rightHalf for the two main focused windows.",
                userPrompt: "Snap the two primary windows in the active Stage into a clean 50/50 left and right split.",
                isBuiltIn: true,
                updatedAt: epoch
            ),
            AIPromptTemplateRecord(
                id: cleanWorkspacePromptID,
                name: "Clean Workspace",
                systemPrompt: "Keep the workspace tidy using BSP balancing and minimizing idle background windows.",
                userPrompt: "Balance all tiled windows in the active Stage using BSP auto-tiling and minimize idle clutter.",
                isBuiltIn: true,
                updatedAt: epoch
            ),
            AIPromptTemplateRecord(
                id: dualDisplayLayoutPromptID,
                name: "Dual Display Layout",
                systemPrompt: "Distribute windows cleanly across connected displays while respecting Stage memberships.",
                userPrompt: "Organize reference apps onto the secondary display and primary work windows onto the main display.",
                isBuiltIn: true,
                updatedAt: epoch
            )
        ]
    }

    private static let builtInPromptIDs: Set<UUID> = Set(builtInPrompts.map(\.id))

    public let fileURL: URL
    private let durableFile: DurableFile
    private let now: @Sendable () -> Date
    private let stateLock: OSAllocatedUnfairLock<State>
    private let ioLock = NSLock()

    public init(
        fileURL: URL,
        durableFile: DurableFile = DurableFile(),
        seedBuiltIns: Bool = true,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileURL = fileURL
        self.durableFile = durableFile
        self.now = now
        self.stateLock = OSAllocatedUnfairLock(
            initialState: State(
                activeProvider: .openAI,
                endpointURLString: nil,
                modelIdentifier: "gpt-4o",
                prompts: seedBuiltIns ? Self.builtInPrompts : [],
                updatedAt: now()
            )
        )
    }

    public convenience init(
        paths: AppSupportPaths,
        durableFile: DurableFile = DurableFile(),
        seedBuiltIns: Bool = true,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.init(
            fileURL: paths.aiPromptsURL,
            durableFile: durableFile,
            seedBuiltIns: seedBuiltIns,
            now: now
        )
    }

    // MARK: - Persistence

    @discardableResult
    public func load(ensureBuiltInsPresent: Bool = true) throws -> DurableReadOutcome<AIPromptsRecord> {
        ioLock.lock()
        defer { ioLock.unlock() }

        let outcome = try durableFile.readMigratableOrQuarantineWithOutcome(
            AIPromptsRecord.self,
            from: fileURL
        )

        let nextState: State
        switch outcome {
        case let .loaded(record):
            let merged = ensureBuiltInsPresent
                ? Self.mergeMissingBuiltIns(into: record.prompts)
                : record.prompts
            nextState = State(
                activeProvider: record.activeProvider,
                endpointURLString: Self.trimOptional(record.endpointURLString),
                modelIdentifier: record.modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? Self.defaultModel(for: record.activeProvider)
                    : record.modelIdentifier,
                prompts: merged,
                updatedAt: record.updatedAt
            )
        case .missing:
            nextState = State(
                activeProvider: .openAI,
                endpointURLString: nil,
                modelIdentifier: "gpt-4o",
                prompts: ensureBuiltInsPresent ? Self.builtInPrompts : [],
                updatedAt: now()
            )
        case let .quarantined(quarantineURL, reason):
            OpenStageLog.ai.warning(
                "Quarantined corrupt ai-prompts.json to \(quarantineURL.path): \(reason)"
            )
            nextState = State(
                activeProvider: .openAI,
                endpointURLString: nil,
                modelIdentifier: "gpt-4o",
                prompts: ensureBuiltInsPresent ? Self.builtInPrompts : [],
                updatedAt: now()
            )
        }

        stateLock.withLock { $0 = nextState }
        return outcome
    }

    public func save() throws {
        ioLock.lock()
        defer { ioLock.unlock() }

        let timestamp = now()
        let record = stateLock.withLock { state -> AIPromptsRecord in
            state.updatedAt = timestamp
            return Self.makeRecord(from: state)
        }
        try durableFile.writeAtomically(record, to: fileURL)
    }

    // MARK: - Provider Config (Non-Secret)

    public func providerSettings() -> (provider: AIProviderKind, endpointURLString: String?, modelIdentifier: String) {
        stateLock.withLock { ($0.activeProvider, $0.endpointURLString, $0.modelIdentifier) }
    }

    public func updateProviderSettings(
        provider: AIProviderKind,
        endpointURLString: String?,
        modelIdentifier: String,
        persist: Bool = true
    ) throws {
        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        candidate.activeProvider = provider
        candidate.endpointURLString = Self.trimOptional(endpointURLString)
        let trimmedModel = modelIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
        candidate.modelIdentifier = trimmedModel.isEmpty ? Self.defaultModel(for: provider) : trimmedModel
        candidate.updatedAt = now()

        try commitState(candidate, persist: persist)
    }

    // MARK: - Prompt CRUD

    public func allPrompts() -> [AIPromptTemplateRecord] {
        stateLock.withLock { $0.prompts }
    }

    public func prompt(id: UUID) -> AIPromptTemplateRecord? {
        stateLock.withLock { $0.prompts.first(where: { $0.id == id }) }
    }

    public func upsertPrompt(_ prompt: AIPromptTemplateRecord, persist: Bool = true) throws {
        let trimmedName = prompt.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw AIPromptLibraryError.emptyPromptName
        }
        let trimmedUserPrompt = prompt.userPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedUserPrompt.isEmpty else {
            throw AIPromptLibraryError.emptyUserPrompt
        }

        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        let isProtectedBuiltIn = Self.builtInPromptIDs.contains(prompt.id)
            || candidate.prompts.first(where: { $0.id == prompt.id })?.isBuiltIn == true

        let sanitized = AIPromptTemplateRecord(
            id: prompt.id,
            name: trimmedName,
            systemPrompt: Self.trimOptional(prompt.systemPrompt),
            userPrompt: trimmedUserPrompt,
            isBuiltIn: isProtectedBuiltIn || prompt.isBuiltIn,
            updatedAt: now()
        )

        if let idx = candidate.prompts.firstIndex(where: { $0.id == sanitized.id }) {
            candidate.prompts[idx] = sanitized
        } else {
            candidate.prompts.append(sanitized)
        }
        candidate.updatedAt = now()

        try commitState(candidate, persist: persist)
    }

    public func deletePrompt(id: UUID, persist: Bool = true) throws {
        ioLock.lock()
        defer { ioLock.unlock() }

        var candidate = stateLock.withLock { $0 }
        guard let idx = candidate.prompts.firstIndex(where: { $0.id == id }) else {
            throw AIPromptLibraryError.promptNotFound(id)
        }
        if candidate.prompts[idx].isBuiltIn || Self.builtInPromptIDs.contains(id) {
            throw AIPromptLibraryError.cannotDeleteBuiltInPrompt(id)
        }
        candidate.prompts.remove(at: idx)
        candidate.updatedAt = now()

        try commitState(candidate, persist: persist)
    }

    // MARK: - Helpers

    private func commitState(_ nextState: State, persist: Bool) throws {
        if persist {
            try durableFile.writeAtomically(Self.makeRecord(from: nextState), to: fileURL)
        }
        stateLock.withLock { $0 = nextState }
    }

    private static func makeRecord(from state: State) -> AIPromptsRecord {
        AIPromptsRecord(
            schemaVersion: AIPromptsRecord.currentSchemaVersion,
            updatedAt: state.updatedAt,
            activeProvider: state.activeProvider,
            endpointURLString: state.endpointURLString,
            modelIdentifier: state.modelIdentifier,
            prompts: state.prompts
        )
    }

    private static func mergeMissingBuiltIns(into existing: [AIPromptTemplateRecord]) -> [AIPromptTemplateRecord] {
        var result = existing
        let existingIDs = Set(existing.map(\.id))
        for builtIn in builtInPrompts where !existingIDs.contains(builtIn.id) {
            result.append(builtIn)
        }
        return result
    }

    private static func trimOptional(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func defaultModel(for provider: AIProviderKind) -> String {
        switch provider {
        case .appleIntelligence: return "apple-on-device"
        case .openAI: return "gpt-4o"
        case .anthropic: return "claude-3-7-sonnet-latest"
        case .openAICompatible: return "local-model"
        }
    }
}
