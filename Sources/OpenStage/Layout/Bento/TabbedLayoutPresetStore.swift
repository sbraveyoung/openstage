import OpenStagePersistence
import OpenStageSystem
import Foundation
import os

/// Errors thrown by `TabbedLayoutPresetStore`.
public enum TabbedLayoutPresetStoreError: Error, Sendable, Equatable, LocalizedError {
    case cannotDeleteBuiltInPreset(UUID)
    case presetNotFound(UUID)

    public var errorDescription: String? {
        switch self {
        case let .cannotDeleteBuiltInPreset(id):
            return "Built-in Bento/Tabbed preset \(id.uuidString) cannot be deleted."
        case let .presetNotFound(id):
            return "Bento/Tabbed preset \(id.uuidString) was not found."
        }
    }
}

/// Thread-safe persistent store for Bento / Tabbed layout presets and per-stage preset assignments,
/// persisted atomically to `AppSupportPaths.tabbedPresetsURL` (`tabbed-presets.json`).
public final class TabbedLayoutPresetStore: @unchecked Sendable {
    private struct State: Sendable {
        var presets: [BentoPreset]
        var stagePresetAssignments: [StageID: UUID]
    }

    public let fileURL: URL
    private let durableFile: DurableFile
    private let now: @Sendable () -> Date
    private let lock: OSAllocatedUnfairLock<State>

    // Stable deterministic IDs for built-in presets.
    public static let dualSplitPresetID = UUID(uuidString: "11111111-1111-4111-8111-111111111101")!
    public static let focusSidebarPresetID = UUID(uuidString: "11111111-1111-4111-8111-111111111102")!
    public static let bentoTrioPresetID = UUID(uuidString: "11111111-1111-4111-8111-111111111103")!
    public static let threeColumnsPresetID = UUID(uuidString: "11111111-1111-4111-8111-111111111104")!
    public static let centeredFocusPresetID = UUID(uuidString: "11111111-1111-4111-8111-111111111105")!
    public static let centeredDualPresetID = UUID(uuidString: "11111111-1111-4111-8111-111111111106")!
    public static let topBottomSplitPresetID = UUID(uuidString: "11111111-1111-4111-8111-111111111107")!
    public static let quadGridPresetID = UUID(uuidString: "11111111-1111-4111-8111-111111111108")!
    public static let singleFullTabbedPresetID = UUID(uuidString: "11111111-1111-4111-8111-111111111109")!

    public static var builtInPresets: [BentoPreset] {
        [
            BentoPreset(
                id: dualSplitPresetID,
                name: "Dual Split (50/50)",
                isBuiltIn: true,
                isLockedStructure: false,
                rootNode: .split(
                    axis: .horizontal,
                    ratio: 0.5,
                    first: .pane(
                        id: UUID(uuidString: "21111111-1111-4111-8111-111111111101")!,
                        title: "Primary",
                        pinnedBundleIDs: [],
                        activeTabIndex: 0
                    ),
                    second: .pane(
                        id: UUID(uuidString: "21111111-1111-4111-8111-111111111102")!,
                        title: "Secondary",
                        pinnedBundleIDs: [],
                        activeTabIndex: 0
                    )
                )
            ),
            BentoPreset(
                id: focusSidebarPresetID,
                name: "Focus + Sidebar (65/35)",
                isBuiltIn: true,
                isLockedStructure: false,
                rootNode: .split(
                    axis: .horizontal,
                    ratio: 0.65,
                    first: .pane(
                        id: UUID(uuidString: "21111111-1111-4111-8111-111111111103")!,
                        title: "Main Focus",
                        pinnedBundleIDs: [],
                        activeTabIndex: 0
                    ),
                    second: .pane(
                        id: UUID(uuidString: "21111111-1111-4111-8111-111111111104")!,
                        title: "Sidebar",
                        pinnedBundleIDs: [],
                        activeTabIndex: 0
                    )
                )
            ),
            BentoPreset(
                id: bentoTrioPresetID,
                name: "Grid Trio (1+2)",
                isBuiltIn: true,
                isLockedStructure: false,
                rootNode: .split(
                    axis: .horizontal,
                    ratio: 0.6,
                    first: .pane(
                        id: UUID(uuidString: "21111111-1111-4111-8111-111111111105")!,
                        title: "Workspace",
                        pinnedBundleIDs: [],
                        activeTabIndex: 0
                    ),
                    second: .split(
                        axis: .vertical,
                        ratio: 0.5,
                        first: .pane(
                            id: UUID(uuidString: "21111111-1111-4111-8111-111111111106")!,
                            title: "Reference",
                            pinnedBundleIDs: [],
                            activeTabIndex: 0
                        ),
                        second: .pane(
                            id: UUID(uuidString: "21111111-1111-4111-8111-111111111107")!,
                            title: "Terminal",
                            pinnedBundleIDs: [],
                            activeTabIndex: 0
                        )
                    )
                )
            ),
            BentoPreset(
                id: threeColumnsPresetID,
                name: "Three Columns",
                isBuiltIn: true,
                isLockedStructure: false,
                rootNode: .split(
                    axis: .horizontal,
                    ratio: 1.0 / 3.0,
                    first: .pane(
                        id: UUID(uuidString: "21111111-1111-4111-8111-111111111108")!,
                        title: "Left",
                        pinnedBundleIDs: [],
                        activeTabIndex: 0
                    ),
                    second: .split(
                        axis: .horizontal,
                        ratio: 0.5,
                        first: .pane(
                            id: UUID(uuidString: "21111111-1111-4111-8111-111111111109")!,
                            title: "Center",
                            pinnedBundleIDs: [],
                            activeTabIndex: 0
                        ),
                        second: .pane(
                            id: UUID(uuidString: "21111111-1111-4111-8111-11111111110A")!,
                            title: "Right",
                            pinnedBundleIDs: [],
                            activeTabIndex: 0
                        )
                    )
                )
            ),
            BentoPreset(
                id: centeredFocusPresetID,
                name: "Centered Focus",
                isBuiltIn: true,
                isLockedStructure: false,
                rootNode: .pane(
                    id: UUID(uuidString: "21111111-1111-4111-8111-11111111110B")!,
                    title: "Focus",
                    pinnedBundleIDs: [],
                    activeTabIndex: 0
                ),
                canvasBounds: BentoPreset.centeredFocusCanvasBounds
            ),
            BentoPreset(
                id: centeredDualPresetID,
                name: "Centered Dual",
                isBuiltIn: true,
                isLockedStructure: false,
                rootNode: .split(
                    axis: .horizontal,
                    ratio: 0.5,
                    first: .pane(
                        id: UUID(uuidString: "21111111-1111-4111-8111-11111111110C")!,
                        title: "Left",
                        pinnedBundleIDs: [],
                        activeTabIndex: 0
                    ),
                    second: .pane(
                        id: UUID(uuidString: "21111111-1111-4111-8111-11111111110D")!,
                        title: "Right",
                        pinnedBundleIDs: [],
                        activeTabIndex: 0
                    )
                ),
                canvasBounds: BentoPreset.centeredWideCanvasBounds
            ),
            BentoPreset(
                id: topBottomSplitPresetID,
                name: "Top + Bottom (50/50)",
                isBuiltIn: true,
                isLockedStructure: false,
                rootNode: .split(
                    axis: .vertical,
                    ratio: 0.5,
                    first: .pane(
                        id: UUID(uuidString: "21111111-1111-4111-8111-11111111110E")!,
                        title: "Top",
                        pinnedBundleIDs: [],
                        activeTabIndex: 0
                    ),
                    second: .pane(
                        id: UUID(uuidString: "21111111-1111-4111-8111-11111111110F")!,
                        title: "Bottom",
                        pinnedBundleIDs: [],
                        activeTabIndex: 0
                    )
                )
            ),
            BentoPreset(
                id: quadGridPresetID,
                name: "2×2 Quad Grid",
                isBuiltIn: true,
                isLockedStructure: false,
                rootNode: .split(
                    axis: .horizontal,
                    ratio: 0.5,
                    first: .split(
                        axis: .vertical,
                        ratio: 0.5,
                        first: .pane(
                            id: UUID(uuidString: "21111111-1111-4111-8111-111111111110")!,
                            title: "Top Left",
                            pinnedBundleIDs: [],
                            activeTabIndex: 0
                        ),
                        second: .pane(
                            id: UUID(uuidString: "21111111-1111-4111-8111-111111111111")!,
                            title: "Bottom Left",
                            pinnedBundleIDs: [],
                            activeTabIndex: 0
                        )
                    ),
                    second: .split(
                        axis: .vertical,
                        ratio: 0.5,
                        first: .pane(
                            id: UUID(uuidString: "21111111-1111-4111-8111-111111111112")!,
                            title: "Top Right",
                            pinnedBundleIDs: [],
                            activeTabIndex: 0
                        ),
                        second: .pane(
                            id: UUID(uuidString: "21111111-1111-4111-8111-111111111113")!,
                            title: "Bottom Right",
                            pinnedBundleIDs: [],
                            activeTabIndex: 0
                        )
                    )
                )
            ),
            BentoPreset(
                id: singleFullTabbedPresetID,
                name: "Single Tabbed Stack",
                isBuiltIn: true,
                isLockedStructure: false,
                rootNode: .pane(
                    id: UUID(uuidString: "21111111-1111-4111-8111-111111111114")!,
                    title: "Main",
                    pinnedBundleIDs: [],
                    activeTabIndex: 0
                )
            )
        ]
    }

    public init(
        fileURL: URL,
        durableFile: DurableFile = DurableFile(),
        seedBuiltIns: Bool = true,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.fileURL = fileURL
        self.durableFile = durableFile
        self.now = now
        self.lock = OSAllocatedUnfairLock(
            initialState: State(
                presets: seedBuiltIns ? Self.builtInPresets : [],
                stagePresetAssignments: [:]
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
            fileURL: paths.tabbedPresetsURL,
            durableFile: durableFile,
            seedBuiltIns: seedBuiltIns,
            now: now
        )
    }

    // MARK: - Persistence

    @discardableResult
    public func load(ensureBuiltInsPresent: Bool = true) throws -> DurableReadOutcome<TabbedPresetStoreRecord> {
        let outcome = try durableFile.readMigratableOrQuarantineWithOutcome(
            TabbedPresetStoreRecord.self,
            from: fileURL
        )

        switch outcome {
        case let .loaded(record):
            let loadedPresets = record.presets.map(BentoPreset.init(record:))
            let reconciled: (presets: [BentoPreset], didChange: Bool) = ensureBuiltInsPresent
                ? Self.reconcileAndMergeBuiltIns(into: loadedPresets)
                : (loadedPresets, false)
            let merged = reconciled.presets
            let validIDs = Set(merged.map(\.id))
            let validAssignments = record.stagePresetAssignments.filter { validIDs.contains($0.value) }
            let assignmentsChanged = validAssignments.count != record.stagePresetAssignments.count
            lock.withLock { state in
                state.presets = merged
                state.stagePresetAssignments = validAssignments
            }
            if reconciled.didChange || assignmentsChanged {
                try? save()
            }
        case .missing:
            lock.withLock { state in
                state.presets = ensureBuiltInsPresent ? Self.builtInPresets : []
                state.stagePresetAssignments = [:]
            }
        case let .quarantined(quarantineURL, reason):
            OpenStageLog.layout.warning(
                "Quarantined corrupt tabbed-presets.json to \(quarantineURL.path): \(reason)"
            )
            lock.withLock { state in
                state.presets = ensureBuiltInsPresent ? Self.builtInPresets : []
                state.stagePresetAssignments = [:]
            }
        }
        return outcome
    }

    public func save() throws {
        let snapshot = lock.withLock { $0 }
        let record = TabbedPresetStoreRecord(
            updatedAt: now(),
            presets: snapshot.presets.map(\.record),
            stagePresetAssignments: snapshot.stagePresetAssignments
        )
        try durableFile.writeAtomically(record, to: fileURL)
    }

    // MARK: - Queries & CRUD

    public func allPresets() -> [BentoPreset] {
        lock.withLock { $0.presets }
    }

    public func preset(id: UUID) -> BentoPreset? {
        lock.withLock { $0.presets.first(where: { $0.id == id }) }
    }

    private static let builtInPresetIDs: Set<UUID> = Set(builtInPresets.map(\.id))

    public func upsertPreset(_ preset: BentoPreset, persist: Bool = true) throws {
        lock.withLock { state in
            var sanitized = preset
            if let index = state.presets.firstIndex(where: { $0.id == preset.id }) {
                if state.presets[index].isBuiltIn || Self.builtInPresetIDs.contains(preset.id) {
                    sanitized.isBuiltIn = true
                }
                state.presets[index] = sanitized
            } else {
                if Self.builtInPresetIDs.contains(preset.id) {
                    sanitized.isBuiltIn = true
                }
                state.presets.append(sanitized)
            }
        }
        if persist {
            try save()
        }
    }

    public func deletePreset(id: UUID, persist: Bool = true) throws {
        try lock.withLock { state in
            guard let index = state.presets.firstIndex(where: { $0.id == id }) else {
                throw TabbedLayoutPresetStoreError.presetNotFound(id)
            }
            if state.presets[index].isBuiltIn {
                throw TabbedLayoutPresetStoreError.cannotDeleteBuiltInPreset(id)
            }
            state.presets.remove(at: index)
            state.stagePresetAssignments = state.stagePresetAssignments.filter { $0.value != id }
        }
        if persist {
            try save()
        }
    }

    public func setLockedStructure(_ isLocked: Bool, forPresetID id: UUID, persist: Bool = true) throws {
        try lock.withLock { state in
            guard let index = state.presets.firstIndex(where: { $0.id == id }) else {
                throw TabbedLayoutPresetStoreError.presetNotFound(id)
            }
            state.presets[index].isLockedStructure = isLocked
        }
        if persist {
            try save()
        }
    }

    /// Sets or clears the per-preset preferred layout mode override without mutating preset geometry.
    public func setPreferredMode(_ preferredMode: DefaultWindowMode?, forPresetID id: UUID, persist: Bool = true) throws {
        try lock.withLock { state in
            guard let index = state.presets.firstIndex(where: { $0.id == id }) else {
                throw TabbedLayoutPresetStoreError.presetNotFound(id)
            }
            state.presets[index].preferredMode = preferredMode
        }
        if persist {
            try save()
        }
    }

    // MARK: - Stage Assignments

    public func assignPreset(_ presetID: UUID, to stageID: StageID, persist: Bool = true) throws {
        try lock.withLock { state in
            guard state.presets.contains(where: { $0.id == presetID }) else {
                throw TabbedLayoutPresetStoreError.presetNotFound(presetID)
            }
            state.stagePresetAssignments[stageID] = presetID
        }
        if persist {
            try save()
        }
    }

    public func clearAssignment(for stageID: StageID, persist: Bool = true) throws {
        lock.withLock { state in
            _ = state.stagePresetAssignments.removeValue(forKey: stageID)
        }
        if persist {
            try save()
        }
    }

    public func assignedPresetID(for stageID: StageID) -> UUID? {
        lock.withLock { $0.stagePresetAssignments[stageID] }
    }

    public func assignedPreset(for stageID: StageID) -> BentoPreset? {
        lock.withLock { state in
            guard let id = state.stagePresetAssignments[stageID] else { return nil }
            return state.presets.first(where: { $0.id == id })
        }
    }

    public func allStageAssignments() -> [StageID: UUID] {
        lock.withLock { $0.stagePresetAssignments }
    }

    public static func builtInPreset(id: UUID) -> BentoPreset? {
        builtInPresets.first(where: { $0.id == id })
    }

    public static func hasCanonicalBuiltInTopology(_ preset: BentoPreset) -> Bool {
        guard let canonical = builtInPreset(id: preset.id) else {
            return false
        }
        return splitAxisTopologyMatches(preset.rootNode, canonical.rootNode)
    }

    public static func matchesCanonicalBuiltInGeometry(
        _ preset: BentoPreset,
        tolerance: Double = 0.002
    ) -> Bool {
        guard let canonical = builtInPreset(id: preset.id) else {
            return false
        }
        return canvasBoundsMatches(preset.canvasBounds, canonical.canvasBounds, tolerance: tolerance)
            && nodeGeometryMatches(preset.rootNode, canonical.rootNode, tolerance: tolerance)
    }

    public func resetBuiltInPreset(id: UUID, persist: Bool = true) throws {
        guard let canonical = Self.builtInPreset(id: id) else {
            throw TabbedLayoutPresetStoreError.presetNotFound(id)
        }
        lock.withLock { state in
            if let index = state.presets.firstIndex(where: { $0.id == id }) {
                let existing = state.presets[index]
                var restored = canonical
                restored.hotkey = existing.hotkey
                restored.isLockedStructure = existing.isLockedStructure
                restored.preferredMode = existing.preferredMode
                restored.rootNode = Self.applyingPinnedBundleIDs(from: existing.rootNode, to: canonical.rootNode)
                state.presets[index] = restored
            } else {
                state.presets.append(canonical)
            }
        }
        if persist {
            try save()
        }
    }

    public func resetAllBuiltInPresets(persist: Bool = true) throws {
        lock.withLock { state in
            for canonical in Self.builtInPresets {
                if let index = state.presets.firstIndex(where: { $0.id == canonical.id }) {
                    let existing = state.presets[index]
                    var restored = canonical
                    restored.hotkey = existing.hotkey
                    restored.isLockedStructure = existing.isLockedStructure
                    restored.preferredMode = existing.preferredMode
                    restored.rootNode = Self.applyingPinnedBundleIDs(from: existing.rootNode, to: canonical.rootNode)
                    state.presets[index] = restored
                } else {
                    state.presets.append(canonical)
                }
            }
        }
        if persist {
            try save()
        }
    }

    private static let legacyBuiltInNameRenames: [UUID: [String: String]] = [
        bentoTrioPresetID: ["Bento Trio (1+2)": "Grid Trio (1+2)"],
        focusSidebarPresetID: ["Main + Sidebar (65/35)": "Focus + Sidebar (65/35)"]
    ]

    private static func reconcileAndMergeBuiltIns(into presets: [BentoPreset]) -> (presets: [BentoPreset], didChange: Bool) {
        var didChange = false
        var result: [BentoPreset] = presets.map { preset in
            guard preset.isBuiltIn || builtInPresetIDs.contains(preset.id) else {
                return preset
            }
            var updated = preset
            if builtInPresetIDs.contains(preset.id) && !updated.isBuiltIn {
                updated.isBuiltIn = true
                didChange = true
            }
            if let renames = legacyBuiltInNameRenames[preset.id],
               let canonicalName = renames[preset.name] {
                updated.name = canonicalName
                didChange = true
            }
            if let canonical = builtInPreset(id: preset.id) {
                if !splitAxisTopologyMatches(updated.rootNode, canonical.rootNode) {
                    updated.rootNode = applyingPinnedBundleIDs(from: updated.rootNode, to: canonical.rootNode)
                    updated.canvasBounds = canonical.canvasBounds
                    didChange = true
                } else if preset.id == threeColumnsPresetID,
                          case let .split(rootID, .horizontal, rootRatio, first, .split(childID, .horizontal, childRatio, second, third)) = updated.rootNode,
                          case .pane = first,
                          case .pane = second,
                          case .pane = third,
                          abs(rootRatio - 0.33) < 0.002,
                          abs(childRatio - 0.5) < 0.002 {
                    updated.rootNode = .split(
                        id: rootID,
                        axis: .horizontal,
                        ratio: 1.0 / 3.0,
                        first: first,
                        second: .split(id: childID, axis: .horizontal, ratio: childRatio, first: second, second: third)
                    )
                    didChange = true
                }
            }
            return updated
        }
        let existingIDs = Set(result.map(\.id))
        for builtIn in builtInPresets where !existingIDs.contains(builtIn.id) {
            result.append(builtIn)
            didChange = true
        }
        return (result, didChange)
    }

    private static func splitAxisTopologyMatches(_ lhs: BentoPresetNode, _ rhs: BentoPresetNode) -> Bool {
        switch (lhs, rhs) {
        case (.pane, .pane):
            return true
        case let (.split(_, axisL, _, firstL, secondL), .split(_, axisR, _, firstR, secondR)):
            return axisL == axisR
                && splitAxisTopologyMatches(firstL, firstR)
                && splitAxisTopologyMatches(secondL, secondR)
        default:
            return false
        }
    }

    private static func nodeGeometryMatches(
        _ lhs: BentoPresetNode,
        _ rhs: BentoPresetNode,
        tolerance: Double
    ) -> Bool {
        switch (lhs, rhs) {
        case (.pane, .pane):
            return true
        case let (.split(_, axisL, ratioL, firstL, secondL), .split(_, axisR, ratioR, firstR, secondR)):
            return axisL == axisR
                && abs(ratioL - ratioR) <= tolerance
                && nodeGeometryMatches(firstL, firstR, tolerance: tolerance)
                && nodeGeometryMatches(secondL, secondR, tolerance: tolerance)
        default:
            return false
        }
    }

    private static func canvasBoundsMatches(
        _ lhs: PersistedRect,
        _ rhs: PersistedRect,
        tolerance: Double
    ) -> Bool {
        abs(lhs.x - rhs.x) <= tolerance
            && abs(lhs.y - rhs.y) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    private static func applyingPinnedBundleIDs(
        from source: BentoPresetNode,
        to target: BentoPresetNode
    ) -> BentoPresetNode {
        let pinnedByID = Dictionary(
            source.allPaneDescriptors().compactMap { desc -> (UUID, [String])? in
                desc.pinnedBundleIDs.isEmpty ? nil : (desc.id, desc.pinnedBundleIDs)
            },
            uniquingKeysWith: { first, _ in first }
        )
        guard !pinnedByID.isEmpty else { return target }
        return mapPanes(in: target) { id, title, existingPinned, activeTabIndex in
            .pane(
                id: id,
                title: title,
                pinnedBundleIDs: pinnedByID[id] ?? existingPinned,
                activeTabIndex: activeTabIndex
            )
        }
    }

    private static func mapPanes(
        in node: BentoPresetNode,
        transform: (UUID, String?, [String], Int) -> BentoPresetNode
    ) -> BentoPresetNode {
        switch node {
        case let .pane(id, title, pinnedBundleIDs, activeTabIndex):
            return transform(id, title, pinnedBundleIDs, activeTabIndex)
        case let .split(id, axis, ratio, first, second):
            return .split(
                id: id,
                axis: axis,
                ratio: ratio,
                first: mapPanes(in: first, transform: transform),
                second: mapPanes(in: second, transform: transform)
            )
        }
    }
}
