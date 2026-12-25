import CoreGraphics
import Foundation

/// Protocol for `SchemaVersioned` records that support decoding/migrating older schema versions.
public protocol SchemaMigratable: SchemaVersioned {
    static func migrate(from version: Int, data: Data, decoder: JSONDecoder) throws -> Self
}

public extension DurableFile {
    /// Returns a `JSONDecoder` configured identically to `DurableFile`'s internal ISO-8601 decoder.
    static func makeISO8601Decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    func readMigratableOrQuarantine<T: SchemaMigratable>(
        _ type: T.Type,
        from url: URL
    ) throws -> T? {
        try readVersionedOrQuarantine(type, from: url) { foundVersion, data in
            try T.migrate(from: foundVersion, data: data, decoder: Self.makeISO8601Decoder())
        }
    }

    func readMigratableOrQuarantineWithOutcome<T: SchemaMigratable>(
        _ type: T.Type,
        from url: URL
    ) throws -> DurableReadOutcome<T> {
        try readVersionedOrQuarantineWithOutcome(type, from: url) { foundVersion, data in
            try T.migrate(from: foundVersion, data: data, decoder: Self.makeISO8601Decoder())
        }
    }
}

// MARK: - Shared Value DTOs

/// Codable, `Sendable` rectangle representation bridging seamlessly to `CGRect`.
public struct PersistedRect: Codable, Sendable, Hashable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public init(_ rect: CGRect) {
        self.x = Double(rect.origin.x)
        self.y = Double(rect.origin.y)
        self.width = Double(rect.size.width)
        self.height = Double(rect.size.height)
    }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: width, height: height)
    }
}

/// Persisted snapshot of a tracked macOS window identity and geometry.
public struct WindowIdentityRecord: Codable, Sendable, Hashable {
    public var windowID: WindowID
    public var pid: Int32
    public var bundleIdentifier: String
    public var appName: String?
    public var title: String?
    public var role: String?
    public var subrole: String?
    public var fingerprintHash: String?
    public var displayKey: String?
    public var lastKnownFrame: PersistedRect?
    public var isNativeFullScreen: Bool
    public var isFloating: Bool
    public var isMinimized: Bool

    public init(
        windowID: WindowID,
        pid: Int32,
        bundleIdentifier: String,
        appName: String? = nil,
        title: String? = nil,
        role: String? = nil,
        subrole: String? = nil,
        fingerprintHash: String? = nil,
        displayKey: String? = nil,
        lastKnownFrame: PersistedRect? = nil,
        isNativeFullScreen: Bool = false,
        isFloating: Bool = false,
        isMinimized: Bool = false
    ) {
        self.windowID = windowID
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.title = title
        self.role = role
        self.subrole = subrole
        self.fingerprintHash = fingerprintHash
        self.displayKey = displayKey
        self.lastKnownFrame = lastKnownFrame
        self.isNativeFullScreen = isNativeFullScreen
        self.isFloating = isFloating
        self.isMinimized = isMinimized
    }
}

/// Persisted snapshot of a single Stage and its assigned windows.
public struct StageSnapshotRecord: Codable, Sendable, Hashable {
    public var id: StageID
    public var name: String
    public var mode: DefaultWindowMode
    public var orderIndex: Int
    public var isPinned: Bool
    public var primaryDisplayKey: String?
    public var windowIDs: [WindowID]
    public var windows: [WindowIdentityRecord]
    public var focusedWindowID: WindowID?
    public var zOrderWindowIDs: [WindowID]
    public var nativeSpaceID: UInt64?
    public var updatedAt: Date

    public init(
        id: StageID,
        name: String,
        mode: DefaultWindowMode = .native,
        orderIndex: Int = 0,
        isPinned: Bool = false,
        primaryDisplayKey: String? = nil,
        windowIDs: [WindowID] = [],
        windows: [WindowIdentityRecord] = [],
        focusedWindowID: WindowID? = nil,
        zOrderWindowIDs: [WindowID] = [],
        nativeSpaceID: UInt64? = nil,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.mode = mode
        self.orderIndex = orderIndex
        self.isPinned = isPinned
        self.primaryDisplayKey = primaryDisplayKey
        self.windowIDs = windowIDs.isEmpty ? windows.map(\.windowID) : windowIDs
        self.windows = windows
        self.focusedWindowID = focusedWindowID
        self.zOrderWindowIDs = zOrderWindowIDs
        self.nativeSpaceID = nativeSpaceID
        self.updatedAt = updatedAt
    }
}

/// Persisted snapshot of a physical monitor's topology and safe area.
public struct DisplayTopologyRecord: Codable, Sendable, Hashable {
    public var fingerprint: DisplayFingerprint
    public var bounds: PersistedRect
    public var safeArea: PersistedRect
    public var isPrimary: Bool
    public var nickname: String?

    public init(
        fingerprint: DisplayFingerprint,
        bounds: PersistedRect,
        safeArea: PersistedRect,
        isPrimary: Bool,
        nickname: String? = nil
    ) {
        self.fingerprint = fingerprint
        self.bounds = bounds
        self.safeArea = safeArea
        self.isPrimary = isPrimary
        self.nickname = nickname
    }
}

/// Degradation hierarchy for hiding/restoring windows across Stage transitions.
public enum StashMethod: String, Codable, Sendable, CaseIterable, Hashable {
    case privateSpace
    case alphaOffscreenHide
    case miniaturizeHide
}

/// Write-ahead record of a hidden window so Watchdog or restore can recover it cleanly.
public struct StashedWindowRecord: Codable, Sendable, Hashable {
    public var windowID: WindowID
    public var pid: Int32
    public var bundleIdentifier: String?
    public var stageID: StageID?
    public var stashMethod: StashMethod
    public var stashSpaceID: UInt64?
    public var originalSpaceID: UInt64?
    public var displayUUID: String?
    public var originalFrame: PersistedRect?
    public var originalAlpha: Float
    public var wasMiniaturized: Bool
    public var stashedAt: Date

    public init(
        windowID: WindowID,
        pid: Int32,
        bundleIdentifier: String? = nil,
        stageID: StageID? = nil,
        stashMethod: StashMethod = .privateSpace,
        stashSpaceID: UInt64? = nil,
        originalSpaceID: UInt64? = nil,
        displayUUID: String? = nil,
        originalFrame: PersistedRect? = nil,
        originalAlpha: Float = 1.0,
        wasMiniaturized: Bool = false,
        stashedAt: Date = Date()
    ) {
        self.windowID = windowID
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.stageID = stageID
        self.stashMethod = stashMethod
        self.stashSpaceID = stashSpaceID
        self.originalSpaceID = originalSpaceID
        self.displayUUID = displayUUID
        self.originalFrame = originalFrame
        self.originalAlpha = originalAlpha
        self.wasMiniaturized = wasMiniaturized
        self.stashedAt = stashedAt
    }
}

// MARK: - 1. StageStoreJournalRecord (`stage-store.journal.json`)

public struct FullscreenDetachedOriginRecord: Codable, Sendable, Equatable {
    public var stageIDs: [StageID]
    public var showInAllStages: Bool

    public init(stageIDs: [StageID], showInAllStages: Bool = false) {
        self.stageIDs = stageIDs
        self.showInAllStages = showInAllStages
    }
}

public struct StageStoreSnapshot: Codable, Sendable, Equatable {
    public var activeStageID: StageID?
    public var previousStageID: StageID?
    public var stages: [StageSnapshotRecord]
    public var displayModeOverrides: [String: DefaultWindowMode]
    public var showInAllStagesWindowIDs: [WindowID]
    public var fullscreenDetachedOriginsByWindowID: [String: FullscreenDetachedOriginRecord]

    private enum CodingKeys: String, CodingKey {
        case activeStageID
        case previousStageID
        case stages
        case displayModeOverrides
        case showInAllStagesWindowIDs
        case fullscreenDetachedOriginsByWindowID
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.activeStageID = try c.decodeIfPresent(StageID.self, forKey: .activeStageID)
        self.previousStageID = try c.decodeIfPresent(StageID.self, forKey: .previousStageID)
        self.stages = try c.decodeIfPresent([StageSnapshotRecord].self, forKey: .stages) ?? []
        self.displayModeOverrides = try c.decodeIfPresent([String: DefaultWindowMode].self, forKey: .displayModeOverrides) ?? [:]
        self.showInAllStagesWindowIDs = try c.decodeIfPresent([WindowID].self, forKey: .showInAllStagesWindowIDs) ?? []
        self.fullscreenDetachedOriginsByWindowID = try c.decodeIfPresent(
            [String: FullscreenDetachedOriginRecord].self,
            forKey: .fullscreenDetachedOriginsByWindowID
        ) ?? [:]
    }

    public init(
        activeStageID: StageID? = nil,
        previousStageID: StageID? = nil,
        stages: [StageSnapshotRecord] = [],
        displayModeOverrides: [String: DefaultWindowMode] = [:],
        showInAllStagesWindowIDs: [WindowID] = [],
        fullscreenDetachedOriginsByWindowID: [String: FullscreenDetachedOriginRecord] = [:]
    ) {
        self.activeStageID = activeStageID
        self.previousStageID = previousStageID
        self.stages = stages
        self.displayModeOverrides = displayModeOverrides
        self.showInAllStagesWindowIDs = showInAllStagesWindowIDs
        self.fullscreenDetachedOriginsByWindowID = fullscreenDetachedOriginsByWindowID
    }
}

public enum StageJournalOperation: Codable, Sendable, Equatable {
    case createStage(StageSnapshotRecord)
    case deleteStage(stageID: StageID)
    case renameStage(stageID: StageID, name: String)
    case setStageMode(stageID: StageID, mode: DefaultWindowMode)
    case reorderStages(orderedIDs: [StageID])
    case setActiveStage(stageID: StageID?, previousStageID: StageID?)
    case assignWindow(window: WindowIdentityRecord, toStageID: StageID, zIndex: Int?)
    case shareWindow(window: WindowIdentityRecord, toStageID: StageID, zIndex: Int?)
    case setWindowStages(window: WindowIdentityRecord, stageIDs: [StageID], showInAllStages: Bool)
    case removeWindow(windowID: WindowID, fromStageID: StageID)
    case updateWindowFrame(windowID: WindowID, frame: PersistedRect, displayKey: String?)
    case updateWindowFrameInStage(windowID: WindowID, stageID: StageID, frame: PersistedRect, displayKey: String?)
    case updateFocusAndZOrder(stageID: StageID, focusedWindowID: WindowID?, zOrderWindowIDs: [WindowID])
    case setDisplayModeOverride(displayKey: String, mode: DefaultWindowMode?)
    case setFullscreenDetachedOrigin(windowID: WindowID, origin: FullscreenDetachedOriginRecord?)
}

public struct StageJournalEntry: Codable, Sendable, Equatable {
    public var sequence: UInt64
    public var timestamp: Date
    public var operation: StageJournalOperation

    public init(sequence: UInt64, timestamp: Date = Date(), operation: StageJournalOperation) {
        self.sequence = sequence
        self.timestamp = timestamp
        self.operation = operation
    }
}

public struct StageStoreJournalRecord: SchemaMigratable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var lastCompactedAt: Date
    public var nextSequenceNumber: UInt64
    public var snapshot: StageStoreSnapshot
    public var entries: [StageJournalEntry]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        lastCompactedAt: Date = Date(),
        nextSequenceNumber: UInt64 = 1,
        snapshot: StageStoreSnapshot = StageStoreSnapshot(),
        entries: [StageJournalEntry] = []
    ) {
        self.schemaVersion = schemaVersion
        self.lastCompactedAt = lastCompactedAt
        self.nextSequenceNumber = nextSequenceNumber
        self.snapshot = snapshot
        self.entries = entries
    }

    public static func migrate(from version: Int, data: Data, decoder: JSONDecoder) throws -> Self {
        if version == currentSchemaVersion {
            return try decoder.decode(Self.self, from: data)
        }
        throw SchemaError.legacyVersionRequiresMigration(found: version, current: currentSchemaVersion)
    }
}

// MARK: - 2. WindowStashJournalRecord (`window-stash.journal.json`)

public struct ParkedTabWindowRecord: Codable, Sendable, Equatable {
    public var windowID: WindowID
    public var pid: pid_t
    public var bundleIdentifier: String
    public var stageID: StageID
    public var displayKey: String
    public var paneID: UUID
    public var originalFrame: PersistedRect
    public var parkedAt: Date

    public init(
        windowID: WindowID,
        pid: pid_t,
        bundleIdentifier: String,
        stageID: StageID,
        displayKey: String,
        paneID: UUID,
        originalFrame: PersistedRect,
        parkedAt: Date = Date()
    ) {
        self.windowID = windowID
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.stageID = stageID
        self.displayKey = displayKey
        self.paneID = paneID
        self.originalFrame = originalFrame
        self.parkedAt = parkedAt
    }
}

public struct WindowStashJournalRecord: SchemaMigratable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var ownerPID: Int32
    public var sessionID: UUID
    public var updatedAt: Date
    public var stashSpaceID: UInt64?
    public var stashMethod: StashMethod
    public var entries: [StashedWindowRecord]
    public var parkedTabEntries: [ParkedTabWindowRecord]

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case ownerPID
        case sessionID
        case updatedAt
        case stashSpaceID
        case stashMethod
        case entries
        case parkedTabEntries
    }

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        ownerPID: Int32,
        sessionID: UUID = UUID(),
        updatedAt: Date = Date(),
        stashSpaceID: UInt64? = nil,
        stashMethod: StashMethod = .privateSpace,
        entries: [StashedWindowRecord] = [],
        parkedTabEntries: [ParkedTabWindowRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.ownerPID = ownerPID
        self.sessionID = sessionID
        self.updatedAt = updatedAt
        self.stashSpaceID = stashSpaceID
        self.stashMethod = stashMethod
        self.entries = entries
        self.parkedTabEntries = parkedTabEntries
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        self.ownerPID = try c.decode(Int32.self, forKey: .ownerPID)
        self.sessionID = try c.decode(UUID.self, forKey: .sessionID)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.stashSpaceID = try c.decodeIfPresent(UInt64.self, forKey: .stashSpaceID)
        self.stashMethod = try c.decode(StashMethod.self, forKey: .stashMethod)
        self.entries = try c.decode([StashedWindowRecord].self, forKey: .entries)
        self.parkedTabEntries = try c.decodeIfPresent([ParkedTabWindowRecord].self, forKey: .parkedTabEntries) ?? []
    }

    public static func migrate(from version: Int, data: Data, decoder: JSONDecoder) throws -> Self {
        if version == currentSchemaVersion {
            return try decoder.decode(Self.self, from: data)
        }
        throw SchemaError.legacyVersionRequiresMigration(found: version, current: currentSchemaVersion)
    }
}

// MARK: - 3. WorkspaceCheckpointRecord (`workspace-checkpoint.json`)

public enum CheckpointReason: String, Codable, Sendable, Equatable {
    case preSleep
    case topologyChange
    case manual
    case periodic
}

public struct DisplayHoldingStageRecord: Codable, Sendable, Equatable {
    public var id: StageID
    public var missingDisplayKey: String
    public var displayFingerprint: DisplayFingerprint
    public var stages: [StageSnapshotRecord]
    public var heldAt: Date

    public init(
        id: StageID,
        missingDisplayKey: String,
        displayFingerprint: DisplayFingerprint,
        stages: [StageSnapshotRecord],
        heldAt: Date = Date()
    ) {
        self.id = id
        self.missingDisplayKey = missingDisplayKey
        self.displayFingerprint = displayFingerprint
        self.stages = stages
        self.heldAt = heldAt
    }
}

public struct WorkspaceCheckpointRecord: SchemaMigratable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var capturedAt: Date
    public var reason: CheckpointReason
    public var connectedDisplays: [DisplayTopologyRecord]
    public var activeStageID: StageID?
    public var stages: [StageSnapshotRecord]
    public var holdingStages: [DisplayHoldingStageRecord]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        capturedAt: Date = Date(),
        reason: CheckpointReason = .periodic,
        connectedDisplays: [DisplayTopologyRecord] = [],
        activeStageID: StageID? = nil,
        stages: [StageSnapshotRecord] = [],
        holdingStages: [DisplayHoldingStageRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.capturedAt = capturedAt
        self.reason = reason
        self.connectedDisplays = connectedDisplays
        self.activeStageID = activeStageID
        self.stages = stages
        self.holdingStages = holdingStages
    }

    public static func migrate(from version: Int, data: Data, decoder: JSONDecoder) throws -> Self {
        if version == currentSchemaVersion {
            return try decoder.decode(Self.self, from: data)
        }
        throw SchemaError.legacyVersionRequiresMigration(found: version, current: currentSchemaVersion)
    }
}

// MARK: - 4. SavedSetupRecord (`saved-setups/<UUID>.json`)

public enum MissingDisplayPolicy: String, Codable, Sendable, Equatable {
    case moveToPrimary
    case holdInDisplayHoldingStage
    case skip
}

public struct SavedBrowserTabRecord: Codable, Sendable, Equatable {
    public var urlString: String
    public var title: String?
    public var isPinned: Bool
    public var isActive: Bool

    public init(
        urlString: String,
        title: String? = nil,
        isPinned: Bool = false,
        isActive: Bool = false
    ) {
        self.urlString = urlString
        self.title = title
        self.isPinned = isPinned
        self.isActive = isActive
    }
}

public struct SavedBrowserTabGroupRecord: Codable, Sendable, Equatable {
    public var browserBundleID: String
    public var windowTitle: String?
    public var tabs: [SavedBrowserTabRecord]

    public init(
        browserBundleID: String,
        windowTitle: String? = nil,
        tabs: [SavedBrowserTabRecord] = []
    ) {
        self.browserBundleID = browserBundleID
        self.windowTitle = windowTitle
        self.tabs = tabs
    }
}

public struct SavedSetupWindowRecord: Codable, Sendable, Equatable {
    public var bundleIdentifier: String
    public var appName: String?
    public var titlePattern: String?
    public var frame: PersistedRect
    public var launchPath: String?
    public var browserTabs: [SavedBrowserTabGroupRecord]

    public init(
        bundleIdentifier: String,
        appName: String? = nil,
        titlePattern: String? = nil,
        frame: PersistedRect,
        launchPath: String? = nil,
        browserTabs: [SavedBrowserTabGroupRecord] = []
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.appName = appName
        self.titlePattern = titlePattern
        self.frame = frame
        self.launchPath = launchPath
        self.browserTabs = browserTabs
    }
}

public struct SavedSetupPaneRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var title: String?
    public var displayKey: String?
    public var windowIndices: [Int]
    public var activeTabIndex: Int

    public init(
        id: UUID = UUID(),
        title: String? = nil,
        displayKey: String? = nil,
        windowIndices: [Int] = [],
        activeTabIndex: Int = 0
    ) {
        self.id = id
        self.title = title
        self.displayKey = displayKey
        self.windowIndices = windowIndices
        self.activeTabIndex = max(0, activeTabIndex)
    }
}

public struct SavedSetupStageRecord: Codable, Sendable, Equatable {
    public var stageID: StageID
    public var name: String
    public var mode: DefaultWindowMode
    public var displayKey: String?
    public var windows: [SavedSetupWindowRecord]
    public var panes: [SavedSetupPaneRecord]

    private enum CodingKeys: String, CodingKey {
        case stageID
        case name
        case mode
        case displayKey
        case windows
        case panes
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.stageID = try c.decodeIfPresent(StageID.self, forKey: .stageID) ?? StageID()
        self.name = try c.decode(String.self, forKey: .name)
        self.mode = try c.decodeIfPresent(DefaultWindowMode.self, forKey: .mode) ?? .native
        self.displayKey = try c.decodeIfPresent(String.self, forKey: .displayKey)
        self.windows = try c.decodeIfPresent([SavedSetupWindowRecord].self, forKey: .windows) ?? []
        self.panes = try c.decodeIfPresent([SavedSetupPaneRecord].self, forKey: .panes) ?? []
    }

    public init(
        stageID: StageID = StageID(),
        name: String,
        mode: DefaultWindowMode = .native,
        displayKey: String? = nil,
        windows: [SavedSetupWindowRecord] = [],
        panes: [SavedSetupPaneRecord] = []
    ) {
        self.stageID = stageID
        self.name = name
        self.mode = mode
        self.displayKey = displayKey
        self.windows = windows
        self.panes = panes
    }
}

public struct SavedSetupRecord: SchemaMigratable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var id: UUID
    public var name: String
    public var createdAt: Date
    public var updatedAt: Date
    public var displayTopology: [DisplayTopologyRecord]
    public var stages: [SavedSetupStageRecord]
    public var missingDisplayPolicy: MissingDisplayPolicy
    public var hotkey: PersistedKeyComboRecord?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case id
        case name
        case createdAt
        case updatedAt
        case displayTopology
        case stages
        case missingDisplayPolicy
        case hotkey
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.name = try c.decode(String.self, forKey: .name)
        self.createdAt = try c.decode(Date.self, forKey: .createdAt)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.displayTopology = try c.decodeIfPresent([DisplayTopologyRecord].self, forKey: .displayTopology) ?? []
        self.stages = try c.decodeIfPresent([SavedSetupStageRecord].self, forKey: .stages) ?? []
        self.missingDisplayPolicy = try c.decodeIfPresent(MissingDisplayPolicy.self, forKey: .missingDisplayPolicy) ?? .moveToPrimary
        self.hotkey = try c.decodeIfPresent(PersistedKeyComboRecord.self, forKey: .hotkey)
    }

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        id: UUID = UUID(),
        name: String,
        createdAt: Date = Date(),
        updatedAt: Date = Date(),
        displayTopology: [DisplayTopologyRecord] = [],
        stages: [SavedSetupStageRecord] = [],
        missingDisplayPolicy: MissingDisplayPolicy = .moveToPrimary,
        hotkey: PersistedKeyComboRecord? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.displayTopology = displayTopology
        self.stages = stages
        self.missingDisplayPolicy = missingDisplayPolicy
        self.hotkey = hotkey
    }

    public static func migrate(from version: Int, data: Data, decoder: JSONDecoder) throws -> Self {
        if version == currentSchemaVersion {
            return try decoder.decode(Self.self, from: data)
        }
        throw SchemaError.legacyVersionRequiresMigration(found: version, current: currentSchemaVersion)
    }
}

// MARK: - 5. TabbedPresetStoreRecord (`tabbed-presets.json`)

public enum BentoSplitAxisRecord: String, Codable, Sendable, Equatable {
    case horizontal
    case vertical
}

public indirect enum BentoPresetNodeRecord: Codable, Sendable, Equatable {
    case split(axis: BentoSplitAxisRecord, ratio: Double, first: BentoPresetNodeRecord, second: BentoPresetNodeRecord)
    case pane(id: UUID, title: String?, pinnedBundleIDs: [String], activeTabIndex: Int)
}

public struct PersistedKeyComboRecord: Codable, Sendable, Equatable, Hashable {
    public var keyCode: UInt16
    public var modifiersRawValue: UInt32

    public init(keyCode: UInt16, modifiersRawValue: UInt32) {
        self.keyCode = keyCode
        self.modifiersRawValue = modifiersRawValue
    }
}

/// Controls which window management mode is used when applying a Bento preset to a Stage.
public enum PresetApplyTargetMode: String, Codable, Sendable, CaseIterable, Hashable {
    case followStage
    case native
    case bentoBox
    case tabbedLayout

    public func resolvedMode(currentStageMode: DefaultWindowMode) -> DefaultWindowMode {
        switch self {
        case .followStage:
            return currentStageMode
        case .native:
            return .native
        case .bentoBox:
            return .bentoBox
        case .tabbedLayout:
            return .tabbedLayout
        }
    }
}

public struct BentoPresetRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var isBuiltIn: Bool
    public var isLockedStructure: Bool
    public var rootNode: BentoPresetNodeRecord
    public var canvasBounds: PersistedRect?
    public var hotkey: PersistedKeyComboRecord?
    public var preferredMode: DefaultWindowMode?

    private enum CodingKeys: String, CodingKey {
        case id
        case name
        case isBuiltIn
        case isLockedStructure
        case rootNode
        case canvasBounds
        case hotkey
        case preferredMode
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.isBuiltIn = try container.decodeIfPresent(Bool.self, forKey: .isBuiltIn) ?? false
        self.isLockedStructure = try container.decodeIfPresent(Bool.self, forKey: .isLockedStructure) ?? false
        self.rootNode = try container.decode(BentoPresetNodeRecord.self, forKey: .rootNode)
        self.canvasBounds = try container.decodeIfPresent(PersistedRect.self, forKey: .canvasBounds)
        self.hotkey = try container.decodeIfPresent(PersistedKeyComboRecord.self, forKey: .hotkey)
        if let rawPreferredMode = try container.decodeIfPresent(String.self, forKey: .preferredMode) {
            self.preferredMode = DefaultWindowMode(rawValue: rawPreferredMode)
        } else {
            self.preferredMode = nil
        }
    }

    public init(
        id: UUID = UUID(),
        name: String,
        isBuiltIn: Bool = false,
        isLockedStructure: Bool = false,
        rootNode: BentoPresetNodeRecord,
        canvasBounds: PersistedRect? = nil,
        hotkey: PersistedKeyComboRecord? = nil,
        preferredMode: DefaultWindowMode? = nil
    ) {
        self.id = id
        self.name = name
        self.isBuiltIn = isBuiltIn
        self.isLockedStructure = isLockedStructure
        self.rootNode = rootNode
        self.canvasBounds = canvasBounds
        self.hotkey = hotkey
        self.preferredMode = preferredMode
    }
}

public struct TabbedPresetStoreRecord: SchemaMigratable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var updatedAt: Date
    public var presets: [BentoPresetRecord]
    public var stagePresetAssignments: [StageID: UUID]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        updatedAt: Date = Date(),
        presets: [BentoPresetRecord] = [],
        stagePresetAssignments: [StageID: UUID] = [:]
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.presets = presets
        self.stagePresetAssignments = stagePresetAssignments
    }

    public static func migrate(from version: Int, data: Data, decoder: JSONDecoder) throws -> Self {
        if version == currentSchemaVersion {
            return try decoder.decode(Self.self, from: data)
        }
        throw SchemaError.legacyVersionRequiresMigration(found: version, current: currentSchemaVersion)
    }
}

// MARK: - 6. SnapWheelConfigRecord (`snap-wheel.json`)

public struct SnapWheelSectorRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var orderIndex: Int
    public var label: String
    public var iconName: String?
    public var actionIdentifier: String
    public var subItems: [SnapWheelSectorRecord]
    public var localizationKeyOverride: String?

    public init(
        id: UUID = UUID(),
        orderIndex: Int,
        label: String,
        iconName: String? = nil,
        actionIdentifier: String,
        subItems: [SnapWheelSectorRecord] = [],
        localizationKeyOverride: String? = nil
    ) {
        self.id = id
        self.orderIndex = orderIndex
        self.label = label
        self.iconName = iconName
        self.actionIdentifier = actionIdentifier
        self.subItems = subItems
        self.localizationKeyOverride = localizationKeyOverride
    }
}

public struct SnapWheelConfigRecord: SchemaMigratable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var updatedAt: Date
    public var triggerShortcut: String?
    public var enableHaptics: Bool
    public var innerRingRadius: Double
    public var outerRingRadius: Double
    public var antiMisfireDwellMilliseconds: Int
    public var sectors: [SnapWheelSectorRecord]
    public var outerSectors: [SnapWheelSectorRecord]
    public var stylePresetRawValue: String
    public var middleClickTriggerEnabled: Bool
    public var ctrlOptRightClickTriggerEnabled: Bool
    public var triggerModeRawValue: String
    public var deadZoneRadius: Double
    public var submenuBandWidth: Double
    public var customInnerRingHex: String?
    public var customOuterRingHex: String?
    public var customAccentHex: String?
    public var hapticStrengthRawValue: String?

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, updatedAt, triggerShortcut, enableHaptics, innerRingRadius, outerRingRadius
        case antiMisfireDwellMilliseconds, sectors, outerSectors
        case stylePresetRawValue, middleClickTriggerEnabled, ctrlOptRightClickTriggerEnabled
        case triggerModeRawValue, deadZoneRadius, submenuBandWidth
        case customInnerRingHex, customOuterRingHex, customAccentHex
        case hapticStrengthRawValue
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.triggerShortcut = try c.decodeIfPresent(String.self, forKey: .triggerShortcut)
        self.enableHaptics = try c.decode(Bool.self, forKey: .enableHaptics)
        self.innerRingRadius = try c.decode(Double.self, forKey: .innerRingRadius)
        self.outerRingRadius = try c.decode(Double.self, forKey: .outerRingRadius)
        self.antiMisfireDwellMilliseconds = try c.decode(Int.self, forKey: .antiMisfireDwellMilliseconds)
        self.sectors = try c.decode([SnapWheelSectorRecord].self, forKey: .sectors)
        self.outerSectors = try c.decodeIfPresent([SnapWheelSectorRecord].self, forKey: .outerSectors) ?? []
        self.stylePresetRawValue = try c.decodeIfPresent(String.self, forKey: .stylePresetRawValue) ?? "glass"
        self.middleClickTriggerEnabled = try c.decodeIfPresent(Bool.self, forKey: .middleClickTriggerEnabled) ?? true
        self.ctrlOptRightClickTriggerEnabled = try c.decodeIfPresent(Bool.self, forKey: .ctrlOptRightClickTriggerEnabled) ?? true
        self.triggerModeRawValue = try c.decodeIfPresent(String.self, forKey: .triggerModeRawValue) ?? "toggle"
        self.deadZoneRadius = try c.decodeIfPresent(Double.self, forKey: .deadZoneRadius) ?? 28.0
        self.submenuBandWidth = try c.decodeIfPresent(Double.self, forKey: .submenuBandWidth) ?? 64.0
        self.customInnerRingHex = try c.decodeIfPresent(String.self, forKey: .customInnerRingHex)
        self.customOuterRingHex = try c.decodeIfPresent(String.self, forKey: .customOuterRingHex)
        self.customAccentHex = try c.decodeIfPresent(String.self, forKey: .customAccentHex)
        self.hapticStrengthRawValue = try c.decodeIfPresent(String.self, forKey: .hapticStrengthRawValue)
    }

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        updatedAt: Date = Date(),
        triggerShortcut: String? = nil,
        enableHaptics: Bool = true,
        innerRingRadius: Double = 72.0,
        outerRingRadius: Double = 160.0,
        antiMisfireDwellMilliseconds: Int = 90,
        sectors: [SnapWheelSectorRecord] = [],
        outerSectors: [SnapWheelSectorRecord] = [],
        stylePresetRawValue: String = "glass",
        middleClickTriggerEnabled: Bool = true,
        ctrlOptRightClickTriggerEnabled: Bool = true,
        triggerModeRawValue: String = "toggle",
        deadZoneRadius: Double = 28.0,
        submenuBandWidth: Double = 64.0,
        customInnerRingHex: String? = nil,
        customOuterRingHex: String? = nil,
        customAccentHex: String? = nil,
        hapticStrengthRawValue: String? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.triggerShortcut = triggerShortcut
        self.enableHaptics = enableHaptics
        self.innerRingRadius = innerRingRadius
        self.outerRingRadius = outerRingRadius
        self.antiMisfireDwellMilliseconds = antiMisfireDwellMilliseconds
        self.sectors = sectors
        self.outerSectors = outerSectors
        self.stylePresetRawValue = stylePresetRawValue
        self.middleClickTriggerEnabled = middleClickTriggerEnabled
        self.ctrlOptRightClickTriggerEnabled = ctrlOptRightClickTriggerEnabled
        self.triggerModeRawValue = triggerModeRawValue
        self.deadZoneRadius = deadZoneRadius
        self.submenuBandWidth = submenuBandWidth
        self.customInnerRingHex = customInnerRingHex
        self.customOuterRingHex = customOuterRingHex
        self.customAccentHex = customAccentHex
        self.hapticStrengthRawValue = hapticStrengthRawValue
    }

    public static func migrate(from version: Int, data: Data, decoder: JSONDecoder) throws -> Self {
        if version == currentSchemaVersion {
            return try decoder.decode(Self.self, from: data)
        }
        throw SchemaError.legacyVersionRequiresMigration(found: version, current: currentSchemaVersion)
    }
}

// MARK: - 7. AppRoutingRulesRecord (`app-routing-rules.json`)

public struct AppRoutingRuleRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var bundleIdentifier: String
    public var titleRegex: String?
    public var targetStageID: StageID?
    public var targetStageName: String?
    public var preferredMode: DefaultWindowMode?
    public var preferredDisplayKey: String?
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        bundleIdentifier: String,
        titleRegex: String? = nil,
        targetStageID: StageID? = nil,
        targetStageName: String? = nil,
        preferredMode: DefaultWindowMode? = nil,
        preferredDisplayKey: String? = nil,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.bundleIdentifier = bundleIdentifier
        self.titleRegex = titleRegex
        self.targetStageID = targetStageID
        self.targetStageName = targetStageName
        self.preferredMode = preferredMode
        self.preferredDisplayKey = preferredDisplayKey
        self.isEnabled = isEnabled
    }
}

public enum WindowBehaviorModeRecord: String, Codable, Sendable, CaseIterable, Equatable, Hashable {
    case automatic
    case manageInLayout
    case keepFloating
}

public enum WindowTitleMatchKindRecord: String, Codable, Sendable, CaseIterable, Equatable, Hashable {
    case any
    case exact
    case contains
    case regex
}

public struct WindowBehaviorRuleRecord: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: UUID
    public var appBundleID: String
    public var appName: String?
    public var titleMatchKind: WindowTitleMatchKindRecord
    public var titlePattern: String
    public var behavior: WindowBehaviorModeRecord
    public var isEnabled: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        appBundleID: String,
        appName: String? = nil,
        titleMatchKind: WindowTitleMatchKindRecord = .any,
        titlePattern: String = "",
        behavior: WindowBehaviorModeRecord = .keepFloating,
        isEnabled: Bool = true,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.appBundleID = appBundleID
        self.appName = appName
        self.titleMatchKind = titleMatchKind
        self.titlePattern = titlePattern
        self.behavior = behavior
        self.isEnabled = isEnabled
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

public struct AppRoutingRulesRecord: SchemaMigratable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var updatedAt: Date
    public var routingRules: [AppRoutingRuleRecord]
    public var popupBundleIDs: [String]
    public var stageExcludedBundleIDs: [String]
    public var tileIgnoredBundleIDs: [String]
    public var floatingBundleIDs: [String]
    public var centeredBundleIDs: [String]
    public var windowBehaviorRules: [WindowBehaviorRuleRecord]

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case updatedAt
        case routingRules
        case popupBundleIDs
        case stageExcludedBundleIDs
        case tileIgnoredBundleIDs
        case floatingBundleIDs
        case centeredBundleIDs
        case windowBehaviorRules
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.schemaVersion = try c.decode(Int.self, forKey: .schemaVersion)
        self.updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        self.routingRules = try c.decode([AppRoutingRuleRecord].self, forKey: .routingRules)
        self.popupBundleIDs = try c.decode([String].self, forKey: .popupBundleIDs)
        self.stageExcludedBundleIDs = try c.decode([String].self, forKey: .stageExcludedBundleIDs)
        self.tileIgnoredBundleIDs = try c.decode([String].self, forKey: .tileIgnoredBundleIDs)
        self.floatingBundleIDs = try c.decode([String].self, forKey: .floatingBundleIDs)
        self.centeredBundleIDs = try c.decode([String].self, forKey: .centeredBundleIDs)
        self.windowBehaviorRules = try c.decodeIfPresent([WindowBehaviorRuleRecord].self, forKey: .windowBehaviorRules) ?? []
    }

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        updatedAt: Date = Date(),
        routingRules: [AppRoutingRuleRecord] = [],
        popupBundleIDs: [String] = [],
        stageExcludedBundleIDs: [String] = [],
        tileIgnoredBundleIDs: [String] = [],
        floatingBundleIDs: [String] = [],
        centeredBundleIDs: [String] = [],
        windowBehaviorRules: [WindowBehaviorRuleRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.routingRules = routingRules
        self.popupBundleIDs = popupBundleIDs
        self.stageExcludedBundleIDs = stageExcludedBundleIDs
        self.tileIgnoredBundleIDs = tileIgnoredBundleIDs
        self.floatingBundleIDs = floatingBundleIDs
        self.centeredBundleIDs = centeredBundleIDs
        self.windowBehaviorRules = windowBehaviorRules
    }

    public static func migrate(from version: Int, data: Data, decoder: JSONDecoder) throws -> Self {
        if version == currentSchemaVersion {
            return try decoder.decode(Self.self, from: data)
        }
        throw SchemaError.legacyVersionRequiresMigration(found: version, current: currentSchemaVersion)
    }
}

// MARK: - 8. UserActionsRecord (`user-actions.json`)

public enum UserActionKindRecord: String, Codable, Sendable, Equatable {
    case openApplication
    case openFile
    case command
    case shortcut
}

public struct UserActionRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var kind: UserActionKindRecord
    public var target: String
    public var arguments: [String]
    public var workingDirectory: String?
    public var shortcutIdentifier: String?
    public var timeoutSeconds: Double
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        kind: UserActionKindRecord,
        target: String,
        arguments: [String] = [],
        workingDirectory: String? = nil,
        shortcutIdentifier: String? = nil,
        timeoutSeconds: Double = 30.0,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.target = target
        self.arguments = arguments
        self.workingDirectory = workingDirectory
        self.shortcutIdentifier = shortcutIdentifier
        self.timeoutSeconds = timeoutSeconds
        self.isEnabled = isEnabled
    }
}

public struct UserActionsRecord: SchemaMigratable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var updatedAt: Date
    public var actions: [UserActionRecord]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        updatedAt: Date = Date(),
        actions: [UserActionRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.actions = actions
    }

    public static func migrate(from version: Int, data: Data, decoder: JSONDecoder) throws -> Self {
        if version == currentSchemaVersion {
            return try decoder.decode(Self.self, from: data)
        }
        throw SchemaError.legacyVersionRequiresMigration(found: version, current: currentSchemaVersion)
    }
}

// MARK: - 9. AIPromptsRecord (`ai-prompts.json`) — API keys strictly stored in Keychain (`SecretStoring`)

public enum AIProviderKind: String, Codable, Sendable, Equatable {
    case appleIntelligence
    case openAI
    case anthropic
    case openAICompatible

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        self = AIProviderKind(rawValue: raw) ?? .openAI
    }
}

public struct AIPromptTemplateRecord: Codable, Sendable, Equatable {
    public var id: UUID
    public var name: String
    public var systemPrompt: String?
    public var userPrompt: String
    public var isBuiltIn: Bool
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        name: String,
        systemPrompt: String? = nil,
        userPrompt: String,
        isBuiltIn: Bool = false,
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.name = name
        self.systemPrompt = systemPrompt
        self.userPrompt = userPrompt
        self.isBuiltIn = isBuiltIn
        self.updatedAt = updatedAt
    }
}

public struct AIPromptsRecord: SchemaMigratable, Equatable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var updatedAt: Date
    public var activeProvider: AIProviderKind
    public var endpointURLString: String?
    public var modelIdentifier: String
    public var prompts: [AIPromptTemplateRecord]

    public init(
        schemaVersion: Int = Self.currentSchemaVersion,
        updatedAt: Date = Date(),
        activeProvider: AIProviderKind = .openAI,
        endpointURLString: String? = nil,
        modelIdentifier: String = "gpt-4o",
        prompts: [AIPromptTemplateRecord] = []
    ) {
        self.schemaVersion = schemaVersion
        self.updatedAt = updatedAt
        self.activeProvider = activeProvider
        self.endpointURLString = endpointURLString
        self.modelIdentifier = modelIdentifier
        self.prompts = prompts
    }

    public static func migrate(from version: Int, data: Data, decoder: JSONDecoder) throws -> Self {
        if version == currentSchemaVersion {
            return try decoder.decode(Self.self, from: data)
        }
        throw SchemaError.legacyVersionRequiresMigration(found: version, current: currentSchemaVersion)
    }
}
