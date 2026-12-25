import OpenStageLayout
import OpenStagePersistence
import Foundation

/// All 19 discrete AI Staging action kinds supported by `AIStagingAction` and `AIStagingManager`.
public enum AIStagingActionKind: String, Codable, Sendable, CaseIterable, Hashable {
    case createStage
    case renameStage
    case closeStage
    case moveWindow
    case focusWindow
    case closeWindow
    case minimizeWindow
    case setStageMode
    case snapWindow
    case applyBentoPreset
    case tileSplit
    case tileBalance
    case launchApp
    case toggleTileIgnore
    case toggleWindowFloat
    case applyDisplayWarmPreset
    case startDeepWork
    case stopDeepWork
    case gatherFloatingWindows
}

/// Validation result for an `AIStagingAction` against a workspace snapshot.
public enum AIStagingActionValidation: Sendable, Equatable {
    case valid
    case invalid(reason: String)

    public var isValid: Bool {
        if case .valid = self { return true }
        return false
    }

    public var failureReason: String? {
        if case let .invalid(reason) = self { return reason }
        return nil
    }
}

/// Discriminated action union covering all 19 AI Staging window, stage, and ergonomic operations.
public enum AIStagingAction: Codable, Sendable, Equatable {
    case createStage(name: String, mode: DefaultWindowMode?, displayKey: String?, switchToStage: Bool?)
    case renameStage(stageID: StageID?, stageName: String?, newName: String)
    case closeStage(stageID: StageID?, stageName: String?, moveWindowsToStageID: StageID?)
    case moveWindow(
        windowID: WindowID?,
        appBundleID: String?,
        windowTitle: String?,
        targetStageID: StageID?,
        targetStageName: String?,
        targetDisplayKey: String?
    )
    case focusWindow(windowID: WindowID?, appBundleID: String?, windowTitle: String?)
    case closeWindow(windowID: WindowID?, appBundleID: String?, windowTitle: String?)
    case minimizeWindow(windowID: WindowID?, appBundleID: String?, windowTitle: String?)
    case setStageMode(stageID: StageID?, stageName: String?, mode: DefaultWindowMode)
    case snapWindow(
        windowID: WindowID?,
        appBundleID: String?,
        windowTitle: String?,
        zone: SnapZone,
        displayKey: String?
    )
    case applyBentoPreset(stageID: StageID?, stageName: String?, presetID: UUID?, presetName: String?)
    case tileSplit(
        primaryWindowID: WindowID,
        secondaryWindowID: WindowID,
        axis: TileSplitAxis,
        ratio: Double?,
        stageID: StageID?
    )
    case tileBalance(stageID: StageID?, stageName: String?, displayKey: String?)
    case launchApp(bundleIdentifier: String, targetStageID: StageID?, targetStageName: String?)
    case toggleTileIgnore(windowID: WindowID?, appBundleID: String?, windowTitle: String?, enabled: Bool?)
    case toggleWindowFloat(windowID: WindowID?, appBundleID: String?, windowTitle: String?, enabled: Bool?)
    case applyDisplayWarmPreset(preset: DisplayWarmPreset, displayKey: String?)
    case startDeepWork(durationMinutes: Int?, focusLabel: String?)
    case stopDeepWork
    case gatherFloatingWindows(stageID: StageID?, stageName: String?)

    public var kind: AIStagingActionKind {
        switch self {
        case .createStage: return .createStage
        case .renameStage: return .renameStage
        case .closeStage: return .closeStage
        case .moveWindow: return .moveWindow
        case .focusWindow: return .focusWindow
        case .closeWindow: return .closeWindow
        case .minimizeWindow: return .minimizeWindow
        case .setStageMode: return .setStageMode
        case .snapWindow: return .snapWindow
        case .applyBentoPreset: return .applyBentoPreset
        case .tileSplit: return .tileSplit
        case .tileBalance: return .tileBalance
        case .launchApp: return .launchApp
        case .toggleTileIgnore: return .toggleTileIgnore
        case .toggleWindowFloat: return .toggleWindowFloat
        case .applyDisplayWarmPreset: return .applyDisplayWarmPreset
        case .startDeepWork: return .startDeepWork
        case .stopDeepWork: return .stopDeepWork
        case .gatherFloatingWindows: return .gatherFloatingWindows
        }
    }

    public var isDestructive: Bool {
        switch self {
        case .closeWindow, .closeStage:
            return true
        default:
            return false
        }
    }

    public func humanReadableDescription(in snapshot: AIStagingSnapshot? = nil) -> String {
        switch self {
        case let .createStage(name, mode, displayKey, switchToStage):
            let modeText = mode.map { " (\($0.rawValue))" } ?? ""
            let displayText = displayKey.map { " on \($0)" } ?? ""
            let switchText = (switchToStage == true) ? " and switch to it" : ""
            return "Create Stage '\(name)'\(modeText)\(displayText)\(switchText)"
        case let .renameStage(stageID, stageName, newName):
            let target = describeStage(stageID: stageID, stageName: stageName, in: snapshot)
            return "Rename \(target) to '\(newName)'"
        case let .closeStage(stageID, stageName, _):
            let target = describeStage(stageID: stageID, stageName: stageName, in: snapshot)
            return "Close \(target)"
        case let .moveWindow(windowID, appBundleID, windowTitle, targetStageID, targetStageName, targetDisplayKey):
            let win = describeWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot)
            let stage = describeStage(stageID: targetStageID, stageName: targetStageName, in: snapshot)
            let display = targetDisplayKey.map { " (display \($0))" } ?? ""
            return "Move \(win) to \(stage)\(display)"
        case let .focusWindow(windowID, appBundleID, windowTitle):
            return "Focus \(describeWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot))"
        case let .closeWindow(windowID, appBundleID, windowTitle):
            return "Close \(describeWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot))"
        case let .minimizeWindow(windowID, appBundleID, windowTitle):
            return "Minimize \(describeWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot))"
        case let .setStageMode(stageID, stageName, mode):
            return "Set \(describeStage(stageID: stageID, stageName: stageName, in: snapshot)) mode to \(mode.rawValue)"
        case let .snapWindow(windowID, appBundleID, windowTitle, zone, displayKey):
            let win = describeWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot)
            let disp = displayKey.map { " on \($0)" } ?? ""
            return "Snap \(win) to \(zone.displayTitle)\(disp)"
        case let .applyBentoPreset(stageID, stageName, presetID, presetName):
            let stage = describeStage(stageID: stageID, stageName: stageName, in: snapshot)
            let presetLabel = presetName ?? presetID?.uuidString ?? "Bento preset"
            return "Apply Bento preset '\(presetLabel)' to \(stage)"
        case let .tileSplit(primary, secondary, axis, ratio, _):
            let ratioText = ratio.map { String(format: " (%.0f%%)", $0 * 100) } ?? ""
            return "Split window #\(primary.rawValue) with #\(secondary.rawValue) (\(axis.rawValue)\(ratioText))"
        case let .tileBalance(stageID, stageName, _):
            return "Balance BSP tiles in \(describeStage(stageID: stageID, stageName: stageName, in: snapshot))"
        case let .launchApp(bundleIdentifier, targetStageID, targetStageName):
            if targetStageID != nil || targetStageName != nil {
                return "Launch \(bundleIdentifier) in \(describeStage(stageID: targetStageID, stageName: targetStageName, in: snapshot))"
            }
            return "Launch \(bundleIdentifier)"
        case let .toggleTileIgnore(windowID, appBundleID, windowTitle, enabled):
            let win = describeWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot)
            if let enabled {
                return (enabled ? "Enable" : "Disable") + " tile-ignore on \(win)"
            }
            return "Toggle tile-ignore on \(win)"
        case let .toggleWindowFloat(windowID, appBundleID, windowTitle, enabled):
            let win = describeWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot)
            if let enabled {
                return (enabled ? "Float" : "Unfloat") + " \(win)"
            }
            return "Toggle float on \(win)"
        case let .applyDisplayWarmPreset(preset, displayKey):
            let trimmedDisplay = displayKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmedDisplay, !trimmedDisplay.isEmpty {
                return "Apply display warm preset '\(preset.rawValue)' on \(trimmedDisplay)"
            }
            return "Apply display warm preset '\(preset.rawValue)' across displays"
        case let .startDeepWork(durationMinutes, focusLabel):
            let clamped = min(max(15, durationMinutes ?? 45), 180)
            let trimmedLabel = focusLabel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !trimmedLabel.isEmpty {
                return "Start Deep Work (\(clamped)m — \(trimmedLabel))"
            }
            return "Start Deep Work (\(clamped)m)"
        case .stopDeepWork:
            return "Stop active Deep Work session"
        case let .gatherFloatingWindows(stageID, stageName):
            return "Gather floating windows in \(describeStage(stageID: stageID, stageName: stageName, in: snapshot))"
        }
    }

    private struct BatchProjectionState {
        var stageIDToName: [StageID: String]
        var createdStageNames: [String]
        var activeStageID: StageID?
        var activeStageName: String?
        var stageCount: Int

        init(snapshot: AIStagingSnapshot) {
            var idToName: [StageID: String] = [:]
            for stage in snapshot.stages {
                idToName[stage.stageID] = stage.name.lowercased()
            }
            self.stageIDToName = idToName
            self.createdStageNames = []
            self.activeStageID = snapshot.activeStageID
            self.activeStageName = snapshot.activeStageID.flatMap { idToName[$0] }
            self.stageCount = snapshot.stages.count
        }

        enum ResolvedTarget {
            case snapshotStage(id: StageID, lowerName: String)
            case createdStage(index: Int, lowerName: String)
        }

        func resolveTarget(
            stageID: StageID?,
            stageName: String?,
            snapshot: AIStagingSnapshot,
            allowActiveFallback: Bool
        ) -> ResolvedTarget? {
            if let stageID, let currentName = stageIDToName[stageID] {
                return .snapshotStage(id: stageID, lowerName: currentName)
            }
            if let rawName = stageName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
                let lower = rawName.lowercased()
                if let match = snapshot.stages.first(where: { stageIDToName[$0.stageID] == lower }) {
                    return .snapshotStage(id: match.stageID, lowerName: lower)
                }
                if let idx = createdStageNames.firstIndex(of: lower) {
                    return .createdStage(index: idx, lowerName: lower)
                }
                return nil
            }
            if allowActiveFallback && stageID == nil && stageName == nil {
                if let activeID = activeStageID, let name = stageIDToName[activeID] {
                    return .snapshotStage(id: activeID, lowerName: name)
                }
                if let activeName = activeStageName, let idx = createdStageNames.firstIndex(of: activeName) {
                    return .createdStage(index: idx, lowerName: activeName)
                }
                if let firstSnap = snapshot.stages.first(where: { stageIDToName[$0.stageID] != nil }),
                   let name = stageIDToName[firstSnap.stageID] {
                    return .snapshotStage(id: firstSnap.stageID, lowerName: name)
                }
                if !createdStageNames.isEmpty {
                    return .createdStage(index: 0, lowerName: createdStageNames[0])
                }
            }
            return nil
        }

        mutating func apply(_ action: AIStagingAction, snapshot: AIStagingSnapshot) {
            switch action {
            case let .createStage(name, _, _, switchToStage):
                let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                let lower = trimmed.lowercased()
                createdStageNames.append(lower)
                stageCount += 1
                if switchToStage == true {
                    activeStageID = nil
                    activeStageName = lower
                }

            case let .renameStage(stageID, stageName, newName):
                let trimmedNew = newName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedNew.isEmpty else { return }
                let lowerNew = trimmedNew.lowercased()
                guard let target = resolveTarget(
                    stageID: stageID,
                    stageName: stageName,
                    snapshot: snapshot,
                    allowActiveFallback: true
                ) else { return }
                switch target {
                case let .snapshotStage(id, _):
                    stageIDToName[id] = lowerNew
                    if activeStageID == id {
                        activeStageName = lowerNew
                    }
                case let .createdStage(index, oldName):
                    if activeStageID == nil && activeStageName == oldName {
                        activeStageName = lowerNew
                    }
                    createdStageNames[index] = lowerNew
                }

            case let .closeStage(stageID, stageName, moveWindowsToStageID):
                guard let target = resolveTarget(
                    stageID: stageID,
                    stageName: stageName,
                    snapshot: snapshot,
                    allowActiveFallback: true
                ) else { return }
                switch target {
                case let .snapshotStage(id, _):
                    stageIDToName.removeValue(forKey: id)
                    if activeStageID == id {
                        activeStageID = moveWindowsToStageID.flatMap { stageIDToName[$0] != nil ? $0 : nil }
                            ?? snapshot.stages.first(where: { stageIDToName[$0.stageID] != nil })?.stageID
                        activeStageName = activeStageID.flatMap { stageIDToName[$0] } ?? createdStageNames.first
                    }
                case let .createdStage(index, oldName):
                    createdStageNames.remove(at: index)
                    if activeStageID == nil && activeStageName == oldName {
                        activeStageID = moveWindowsToStageID.flatMap { stageIDToName[$0] != nil ? $0 : nil }
                            ?? snapshot.stages.first(where: { stageIDToName[$0.stageID] != nil })?.stageID
                        activeStageName = activeStageID.flatMap { stageIDToName[$0] } ?? createdStageNames.first
                    }
                }
                stageCount = max(1, stageCount - 1)

            default:
                break
            }
        }
    }

    public func validate(
        against snapshot: AIStagingSnapshot,
        presetStore: TabbedLayoutPresetStore? = nil
    ) -> AIStagingActionValidation {
        let projection = BatchProjectionState(snapshot: snapshot)
        return validate(
            against: snapshot,
            projection: projection,
            presetStore: presetStore
        )
    }

    /// Validates an ordered batch of actions while accounting for earlier `createStage`/`renameStage`/`closeStage` steps.
    public static func validateBatch(
        _ actions: [AIStagingAction],
        against snapshot: AIStagingSnapshot,
        presetStore: TabbedLayoutPresetStore? = nil
    ) -> [AIStagingActionValidation] {
        var projection = BatchProjectionState(snapshot: snapshot)

        return actions.map { action in
            let result = action.validate(
                against: snapshot,
                projection: projection,
                presetStore: presetStore
            )
            if result.isValid {
                projection.apply(action, snapshot: snapshot)
            }
            return result
        }
    }

    private func validate(
        against snapshot: AIStagingSnapshot,
        projection: BatchProjectionState,
        presetStore: TabbedLayoutPresetStore?
    ) -> AIStagingActionValidation {
        switch self {
        case let .createStage(name, _, _, _):
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? .invalid(reason: "Stage name cannot be empty.") : .valid

        case let .renameStage(stageID, stageName, newName):
            guard !newName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return .invalid(reason: "New Stage name cannot be empty.")
            }
            return stageExists(stageID: stageID, stageName: stageName, snapshot: snapshot, projection: projection, allowActiveFallback: true)
                ? .valid
                : .invalid(reason: "Target Stage to rename was not found.")

        case let .closeStage(stageID, stageName, moveWindowsToStageID):
            guard projection.stageCount > 1 else {
                return .invalid(reason: "Cannot close the last remaining Stage.")
            }
            guard let target = projection.resolveTarget(
                stageID: stageID,
                stageName: stageName,
                snapshot: snapshot,
                allowActiveFallback: true
            ) else {
                return .invalid(reason: "Target Stage to close was not found.")
            }
            if let moveTo = moveWindowsToStageID {
                let targetIsSameSnapshotStage: Bool
                if case let .snapshotStage(targetID, _) = target {
                    targetIsSameSnapshotStage = (moveTo == targetID)
                } else {
                    targetIsSameSnapshotStage = false
                }
                guard !targetIsSameSnapshotStage, projection.stageIDToName[moveTo] != nil else {
                    return .invalid(reason: "Destination Stage for moved windows is invalid.")
                }
            }
            return .valid

        case let .moveWindow(windowID, appBundleID, windowTitle, targetStageID, targetStageName, _):
            guard resolveSnapshotWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot) != nil else {
                return .invalid(reason: "Target window to move was not found in snapshot.")
            }
            guard stageExists(stageID: targetStageID, stageName: targetStageName, snapshot: snapshot, projection: projection, allowActiveFallback: false) else {
                return .invalid(reason: "Destination Stage for moveWindow was not found.")
            }
            return .valid

        case let .focusWindow(windowID, appBundleID, windowTitle):
            return resolveSnapshotWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot) != nil
                ? .valid
                : .invalid(reason: "Target window to focus was not found.")

        case let .closeWindow(windowID, appBundleID, windowTitle):
            return resolveSnapshotWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot) != nil
                ? .valid
                : .invalid(reason: "Target window to close was not found.")

        case let .minimizeWindow(windowID, appBundleID, windowTitle):
            return resolveSnapshotWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot) != nil
                ? .valid
                : .invalid(reason: "Target window to minimize was not found.")

        case let .setStageMode(stageID, stageName, _):
            return stageExists(stageID: stageID, stageName: stageName, snapshot: snapshot, projection: projection, allowActiveFallback: true)
                ? .valid
                : .invalid(reason: "Target Stage for setStageMode was not found.")

        case let .snapWindow(windowID, appBundleID, windowTitle, _, _):
            guard !snapshot.displays.isEmpty else {
                return .invalid(reason: "No connected display available for snapWindow.")
            }
            return resolveSnapshotWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot) != nil
                ? .valid
                : .invalid(reason: "Target window to snap was not found.")

        case let .applyBentoPreset(stageID, stageName, presetID, presetName):
            guard stageExists(stageID: stageID, stageName: stageName, snapshot: snapshot, projection: projection, allowActiveFallback: true) else {
                return .invalid(reason: "Target Stage for applyBentoPreset was not found.")
            }
            if resolvePresetID(presetID: presetID, presetName: presetName, snapshot: snapshot, presetStore: presetStore) == nil {
                return .invalid(reason: "Requested Bento preset was not found.")
            }
            return .valid

        case let .tileSplit(primary, secondary, _, _, stageID):
            guard primary != secondary else {
                return .invalid(reason: "tileSplit requires two distinct window IDs.")
            }
            guard snapshot.window(for: primary) != nil, snapshot.window(for: secondary) != nil else {
                return .invalid(reason: "Both windows for tileSplit must exist in snapshot.")
            }
            if let stageID, projection.stageIDToName[stageID] == nil {
                return .invalid(reason: "Target Stage for tileSplit was not found.")
            }
            return .valid

        case let .tileBalance(stageID, stageName, _):
            guard !snapshot.displays.isEmpty else {
                return .invalid(reason: "No connected display available for tileBalance.")
            }
            return stageExists(stageID: stageID, stageName: stageName, snapshot: snapshot, projection: projection, allowActiveFallback: true)
                ? .valid
                : .invalid(reason: "Target Stage for tileBalance was not found.")

        case let .launchApp(bundleIdentifier, targetStageID, targetStageName):
            let trimmed = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                return .invalid(reason: "launchApp requires a non-empty bundleIdentifier.")
            }
            if targetStageID != nil || targetStageName != nil {
                guard stageExists(stageID: targetStageID, stageName: targetStageName, snapshot: snapshot, projection: projection, allowActiveFallback: false) else {
                    return .invalid(reason: "Target Stage for launchApp was not found.")
                }
            }
            return .valid

        case let .toggleTileIgnore(windowID, appBundleID, windowTitle, _):
            return resolveSnapshotWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot) != nil
                ? .valid
                : .invalid(reason: "Target window for toggleTileIgnore was not found.")

        case let .toggleWindowFloat(windowID, appBundleID, windowTitle, _):
            return resolveSnapshotWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot) != nil
                ? .valid
                : .invalid(reason: "Target window for toggleWindowFloat was not found.")

        case let .applyDisplayWarmPreset(_, displayKey):
            guard !snapshot.displays.isEmpty else {
                return .invalid(reason: "No connected display available for applyDisplayWarmPreset.")
            }
            if let rawDisplay = displayKey?.trimmingCharacters(in: .whitespacesAndNewlines), !rawDisplay.isEmpty {
                let matched = snapshot.displays.contains {
                    $0.stableKey.caseInsensitiveCompare(rawDisplay) == .orderedSame
                        || $0.name.caseInsensitiveCompare(rawDisplay) == .orderedSame
                }
                guard matched else {
                    return .invalid(reason: "Target display '\(rawDisplay)' for applyDisplayWarmPreset was not found.")
                }
            }
            return .valid

        case .startDeepWork:
            return .valid

        case .stopDeepWork:
            return .valid

        case let .gatherFloatingWindows(stageID, stageName):
            guard !snapshot.displays.isEmpty else {
                return .invalid(reason: "No connected display available for gatherFloatingWindows.")
            }
            return stageExists(stageID: stageID, stageName: stageName, snapshot: snapshot, projection: projection, allowActiveFallback: true)
                ? .valid
                : .invalid(reason: "Target Stage for gatherFloatingWindows was not found.")
        }
    }

    // MARK: - Resolution Helpers

    public func resolveSnapshotWindow(
        windowID: WindowID?,
        appBundleID: String?,
        windowTitle: String?,
        in snapshot: AIStagingSnapshot
    ) -> AIStagingWindowSnapshot? {
        Self.resolveWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot)
    }

    public static func resolveWindow(
        windowID: WindowID?,
        appBundleID: String?,
        windowTitle: String?,
        in snapshot: AIStagingSnapshot
    ) -> AIStagingWindowSnapshot? {
        if let windowID, let direct = snapshot.window(for: windowID) {
            return direct
        }
        let normalizedBundle = appBundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let normalizedTitle = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        let candidates = snapshot.windows.filter { win in
            let bundleOK: Bool
            if let normalizedBundle, !normalizedBundle.isEmpty {
                bundleOK = win.bundleIdentifier.lowercased() == normalizedBundle
                    || win.appName.lowercased() == normalizedBundle
            } else {
                bundleOK = true
            }
            let titleOK: Bool
            if let normalizedTitle, !normalizedTitle.isEmpty {
                titleOK = win.title.lowercased().contains(normalizedTitle)
            } else {
                titleOK = true
            }
            return bundleOK && titleOK
        }
        if (normalizedBundle?.isEmpty == false) || (normalizedTitle?.isEmpty == false) {
            return candidates.first(where: \.isFocused) ?? candidates.first
        }
        return nil
    }

    public static func resolveSnapshotStage(
        stageID: StageID?,
        stageName: String?,
        in snapshot: AIStagingSnapshot
    ) -> AIStagingStageSnapshot? {
        if let stageID, let byID = snapshot.stage(for: stageID) {
            return byID
        }
        if let stageName, let byName = snapshot.stage(named: stageName) {
            return byName
        }
        if stageID == nil && stageName == nil, let activeID = snapshot.activeStageID {
            return snapshot.stage(for: activeID)
        }
        return nil
    }

    private func stageExists(
        stageID: StageID?,
        stageName: String?,
        snapshot: AIStagingSnapshot,
        projection: BatchProjectionState,
        allowActiveFallback: Bool
    ) -> Bool {
        projection.resolveTarget(
            stageID: stageID,
            stageName: stageName,
            snapshot: snapshot,
            allowActiveFallback: allowActiveFallback
        ) != nil
    }

    private func resolveSnapshotStage(
        stageID: StageID?,
        stageName: String?,
        in snapshot: AIStagingSnapshot
    ) -> AIStagingStageSnapshot? {
        Self.resolveSnapshotStage(stageID: stageID, stageName: stageName, in: snapshot)
    }

    private func resolvePresetID(
        presetID: UUID?,
        presetName: String?,
        snapshot: AIStagingSnapshot,
        presetStore: TabbedLayoutPresetStore?
    ) -> UUID? {
        if let presetID {
            if snapshot.availablePresets.contains(where: { $0.presetID == presetID }) {
                return presetID
            }
            if presetStore?.preset(id: presetID) != nil {
                return presetID
            }
        }
        if let rawName = presetName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawName.isEmpty {
            if let snapPreset = snapshot.availablePresets.first(where: {
                $0.name.caseInsensitiveCompare(rawName) == .orderedSame
                    || $0.name.localizedCaseInsensitiveContains(rawName)
            }) {
                return snapPreset.presetID
            }
            if let storePreset = presetStore?.allPresets().first(where: {
                $0.name.caseInsensitiveCompare(rawName) == .orderedSame
                    || $0.name.localizedCaseInsensitiveContains(rawName)
            }) {
                return storePreset.id
            }
        }
        return nil
    }

    private func describeStage(stageID: StageID?, stageName: String?, in snapshot: AIStagingSnapshot?) -> String {
        if let snapshot, let resolved = Self.resolveSnapshotStage(stageID: stageID, stageName: stageName, in: snapshot) {
            return "Stage '\(resolved.name)'"
        }
        if let stageName, !stageName.isEmpty {
            return "Stage '\(stageName)'"
        }
        if let stageID {
            return "Stage \(stageID.rawValue.uuidString.prefix(8))"
        }
        return "active Stage"
    }

    private func describeWindow(
        windowID: WindowID?,
        appBundleID: String?,
        windowTitle: String?,
        in snapshot: AIStagingSnapshot?
    ) -> String {
        if let snapshot, let win = Self.resolveWindow(windowID: windowID, appBundleID: appBundleID, windowTitle: windowTitle, in: snapshot) {
            let label = win.title.isEmpty ? win.appName : "\(win.appName) (\(win.title))"
            return "\(label) [#\(win.windowID.rawValue)]"
        }
        if let windowID {
            return "window #\(windowID.rawValue)"
        }
        if let appBundleID, !appBundleID.isEmpty {
            return windowTitle.map { "\(appBundleID) (\($0))" } ?? appBundleID
        }
        return windowTitle ?? "window"
    }

    // MARK: - Discriminated JSON Codable

    private enum CodingKeys: String, CodingKey {
        case type
        case action
        case name
        case mode
        case displayKey
        case switchToStage
        case stageID
        case stageName
        case newName
        case moveWindowsToStageID
        case windowID
        case appBundleID
        case windowTitle
        case targetStageID
        case targetStageName
        case targetDisplayKey
        case zone
        case presetID
        case presetName
        case primaryWindowID
        case secondaryWindowID
        case axis
        case ratio
        case bundleIdentifier
        case enabled
        case preset
        case durationMinutes
        case focusLabel
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let rawKind: AIStagingActionKind
        if let t = try container.decodeIfPresent(AIStagingActionKind.self, forKey: .type) {
            rawKind = t
        } else if let a = try container.decodeIfPresent(AIStagingActionKind.self, forKey: .action) {
            rawKind = a
        } else {
            throw DecodingError.keyNotFound(
                CodingKeys.type,
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "Missing 'type' or 'action' discriminator.")
            )
        }

        switch rawKind {
        case .createStage:
            self = .createStage(
                name: try container.decode(String.self, forKey: .name),
                mode: try container.decodeIfPresent(DefaultWindowMode.self, forKey: .mode),
                displayKey: try container.decodeIfPresent(String.self, forKey: .displayKey),
                switchToStage: try container.decodeIfPresent(Bool.self, forKey: .switchToStage)
            )
        case .renameStage:
            self = .renameStage(
                stageID: try Self.decodeOptionalStageID(container, forKey: .stageID),
                stageName: try container.decodeIfPresent(String.self, forKey: .stageName),
                newName: try container.decode(String.self, forKey: .newName)
            )
        case .closeStage:
            self = .closeStage(
                stageID: try Self.decodeOptionalStageID(container, forKey: .stageID),
                stageName: try container.decodeIfPresent(String.self, forKey: .stageName),
                moveWindowsToStageID: try Self.decodeOptionalStageID(container, forKey: .moveWindowsToStageID)
            )
        case .moveWindow:
            self = .moveWindow(
                windowID: try Self.decodeOptionalWindowID(container, forKey: .windowID),
                appBundleID: try container.decodeIfPresent(String.self, forKey: .appBundleID),
                windowTitle: try container.decodeIfPresent(String.self, forKey: .windowTitle),
                targetStageID: try Self.decodeOptionalStageID(container, forKey: .targetStageID),
                targetStageName: try container.decodeIfPresent(String.self, forKey: .targetStageName),
                targetDisplayKey: try container.decodeIfPresent(String.self, forKey: .targetDisplayKey)
            )
        case .focusWindow:
            self = .focusWindow(
                windowID: try Self.decodeOptionalWindowID(container, forKey: .windowID),
                appBundleID: try container.decodeIfPresent(String.self, forKey: .appBundleID),
                windowTitle: try container.decodeIfPresent(String.self, forKey: .windowTitle)
            )
        case .closeWindow:
            self = .closeWindow(
                windowID: try Self.decodeOptionalWindowID(container, forKey: .windowID),
                appBundleID: try container.decodeIfPresent(String.self, forKey: .appBundleID),
                windowTitle: try container.decodeIfPresent(String.self, forKey: .windowTitle)
            )
        case .minimizeWindow:
            self = .minimizeWindow(
                windowID: try Self.decodeOptionalWindowID(container, forKey: .windowID),
                appBundleID: try container.decodeIfPresent(String.self, forKey: .appBundleID),
                windowTitle: try container.decodeIfPresent(String.self, forKey: .windowTitle)
            )
        case .setStageMode:
            self = .setStageMode(
                stageID: try Self.decodeOptionalStageID(container, forKey: .stageID),
                stageName: try container.decodeIfPresent(String.self, forKey: .stageName),
                mode: try container.decode(DefaultWindowMode.self, forKey: .mode)
            )
        case .snapWindow:
            self = .snapWindow(
                windowID: try Self.decodeOptionalWindowID(container, forKey: .windowID),
                appBundleID: try container.decodeIfPresent(String.self, forKey: .appBundleID),
                windowTitle: try container.decodeIfPresent(String.self, forKey: .windowTitle),
                zone: try container.decode(SnapZone.self, forKey: .zone),
                displayKey: try container.decodeIfPresent(String.self, forKey: .displayKey)
            )
        case .applyBentoPreset:
            self = .applyBentoPreset(
                stageID: try Self.decodeOptionalStageID(container, forKey: .stageID),
                stageName: try container.decodeIfPresent(String.self, forKey: .stageName),
                presetID: try container.decodeIfPresent(UUID.self, forKey: .presetID),
                presetName: try container.decodeIfPresent(String.self, forKey: .presetName)
            )
        case .tileSplit:
            guard let primary = try Self.decodeOptionalWindowID(container, forKey: .primaryWindowID),
                  let secondary = try Self.decodeOptionalWindowID(container, forKey: .secondaryWindowID) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .primaryWindowID,
                    in: container,
                    debugDescription: "tileSplit requires primaryWindowID and secondaryWindowID."
                )
            }
            self = .tileSplit(
                primaryWindowID: primary,
                secondaryWindowID: secondary,
                axis: try container.decode(TileSplitAxis.self, forKey: .axis),
                ratio: try container.decodeIfPresent(Double.self, forKey: .ratio),
                stageID: try Self.decodeOptionalStageID(container, forKey: .stageID)
            )
        case .tileBalance:
            self = .tileBalance(
                stageID: try Self.decodeOptionalStageID(container, forKey: .stageID),
                stageName: try container.decodeIfPresent(String.self, forKey: .stageName),
                displayKey: try container.decodeIfPresent(String.self, forKey: .displayKey)
            )
        case .launchApp:
            self = .launchApp(
                bundleIdentifier: try container.decode(String.self, forKey: .bundleIdentifier),
                targetStageID: try Self.decodeOptionalStageID(container, forKey: .targetStageID),
                targetStageName: try container.decodeIfPresent(String.self, forKey: .targetStageName)
            )
        case .toggleTileIgnore:
            self = .toggleTileIgnore(
                windowID: try Self.decodeOptionalWindowID(container, forKey: .windowID),
                appBundleID: try container.decodeIfPresent(String.self, forKey: .appBundleID),
                windowTitle: try container.decodeIfPresent(String.self, forKey: .windowTitle),
                enabled: try container.decodeIfPresent(Bool.self, forKey: .enabled)
            )
        case .toggleWindowFloat:
            self = .toggleWindowFloat(
                windowID: try Self.decodeOptionalWindowID(container, forKey: .windowID),
                appBundleID: try container.decodeIfPresent(String.self, forKey: .appBundleID),
                windowTitle: try container.decodeIfPresent(String.self, forKey: .windowTitle),
                enabled: try container.decodeIfPresent(Bool.self, forKey: .enabled)
            )
        case .applyDisplayWarmPreset:
            self = .applyDisplayWarmPreset(
                preset: try container.decode(DisplayWarmPreset.self, forKey: .preset),
                displayKey: try container.decodeIfPresent(String.self, forKey: .displayKey)
            )
        case .startDeepWork:
            self = .startDeepWork(
                durationMinutes: try container.decodeIfPresent(Int.self, forKey: .durationMinutes),
                focusLabel: try container.decodeIfPresent(String.self, forKey: .focusLabel)
            )
        case .stopDeepWork:
            self = .stopDeepWork
        case .gatherFloatingWindows:
            self = .gatherFloatingWindows(
                stageID: try Self.decodeOptionalStageID(container, forKey: .stageID),
                stageName: try container.decodeIfPresent(String.self, forKey: .stageName)
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(kind, forKey: .type)

        switch self {
        case let .createStage(name, mode, displayKey, switchToStage):
            try container.encode(name, forKey: .name)
            try container.encodeIfPresent(mode, forKey: .mode)
            try container.encodeIfPresent(displayKey, forKey: .displayKey)
            try container.encodeIfPresent(switchToStage, forKey: .switchToStage)
        case let .renameStage(stageID, stageName, newName):
            try container.encodeIfPresent(stageID, forKey: .stageID)
            try container.encodeIfPresent(stageName, forKey: .stageName)
            try container.encode(newName, forKey: .newName)
        case let .closeStage(stageID, stageName, moveWindowsToStageID):
            try container.encodeIfPresent(stageID, forKey: .stageID)
            try container.encodeIfPresent(stageName, forKey: .stageName)
            try container.encodeIfPresent(moveWindowsToStageID, forKey: .moveWindowsToStageID)
        case let .moveWindow(windowID, appBundleID, windowTitle, targetStageID, targetStageName, targetDisplayKey):
            try container.encodeIfPresent(windowID, forKey: .windowID)
            try container.encodeIfPresent(appBundleID, forKey: .appBundleID)
            try container.encodeIfPresent(windowTitle, forKey: .windowTitle)
            try container.encodeIfPresent(targetStageID, forKey: .targetStageID)
            try container.encodeIfPresent(targetStageName, forKey: .targetStageName)
            try container.encodeIfPresent(targetDisplayKey, forKey: .targetDisplayKey)
        case let .focusWindow(windowID, appBundleID, windowTitle):
            try container.encodeIfPresent(windowID, forKey: .windowID)
            try container.encodeIfPresent(appBundleID, forKey: .appBundleID)
            try container.encodeIfPresent(windowTitle, forKey: .windowTitle)
        case let .closeWindow(windowID, appBundleID, windowTitle):
            try container.encodeIfPresent(windowID, forKey: .windowID)
            try container.encodeIfPresent(appBundleID, forKey: .appBundleID)
            try container.encodeIfPresent(windowTitle, forKey: .windowTitle)
        case let .minimizeWindow(windowID, appBundleID, windowTitle):
            try container.encodeIfPresent(windowID, forKey: .windowID)
            try container.encodeIfPresent(appBundleID, forKey: .appBundleID)
            try container.encodeIfPresent(windowTitle, forKey: .windowTitle)
        case let .setStageMode(stageID, stageName, mode):
            try container.encodeIfPresent(stageID, forKey: .stageID)
            try container.encodeIfPresent(stageName, forKey: .stageName)
            try container.encode(mode, forKey: .mode)
        case let .snapWindow(windowID, appBundleID, windowTitle, zone, displayKey):
            try container.encodeIfPresent(windowID, forKey: .windowID)
            try container.encodeIfPresent(appBundleID, forKey: .appBundleID)
            try container.encodeIfPresent(windowTitle, forKey: .windowTitle)
            try container.encode(zone, forKey: .zone)
            try container.encodeIfPresent(displayKey, forKey: .displayKey)
        case let .applyBentoPreset(stageID, stageName, presetID, presetName):
            try container.encodeIfPresent(stageID, forKey: .stageID)
            try container.encodeIfPresent(stageName, forKey: .stageName)
            try container.encodeIfPresent(presetID, forKey: .presetID)
            try container.encodeIfPresent(presetName, forKey: .presetName)
        case let .tileSplit(primary, secondary, axis, ratio, stageID):
            try container.encode(primary, forKey: .primaryWindowID)
            try container.encode(secondary, forKey: .secondaryWindowID)
            try container.encode(axis, forKey: .axis)
            try container.encodeIfPresent(ratio, forKey: .ratio)
            try container.encodeIfPresent(stageID, forKey: .stageID)
        case let .tileBalance(stageID, stageName, displayKey):
            try container.encodeIfPresent(stageID, forKey: .stageID)
            try container.encodeIfPresent(stageName, forKey: .stageName)
            try container.encodeIfPresent(displayKey, forKey: .displayKey)
        case let .launchApp(bundleIdentifier, targetStageID, targetStageName):
            try container.encode(bundleIdentifier, forKey: .bundleIdentifier)
            try container.encodeIfPresent(targetStageID, forKey: .targetStageID)
            try container.encodeIfPresent(targetStageName, forKey: .targetStageName)
        case let .toggleTileIgnore(windowID, appBundleID, windowTitle, enabled):
            try container.encodeIfPresent(windowID, forKey: .windowID)
            try container.encodeIfPresent(appBundleID, forKey: .appBundleID)
            try container.encodeIfPresent(windowTitle, forKey: .windowTitle)
            try container.encodeIfPresent(enabled, forKey: .enabled)
        case let .toggleWindowFloat(windowID, appBundleID, windowTitle, enabled):
            try container.encodeIfPresent(windowID, forKey: .windowID)
            try container.encodeIfPresent(appBundleID, forKey: .appBundleID)
            try container.encodeIfPresent(windowTitle, forKey: .windowTitle)
            try container.encodeIfPresent(enabled, forKey: .enabled)
        case let .applyDisplayWarmPreset(preset, displayKey):
            try container.encode(preset, forKey: .preset)
            try container.encodeIfPresent(displayKey, forKey: .displayKey)
        case let .startDeepWork(durationMinutes, focusLabel):
            try container.encodeIfPresent(durationMinutes, forKey: .durationMinutes)
            try container.encodeIfPresent(focusLabel, forKey: .focusLabel)
        case .stopDeepWork:
            break
        case let .gatherFloatingWindows(stageID, stageName):
            try container.encodeIfPresent(stageID, forKey: .stageID)
            try container.encodeIfPresent(stageName, forKey: .stageName)
        }
    }

    private static func decodeOptionalWindowID(
        _ container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) throws -> WindowID? {
        if let wid = try? container.decodeIfPresent(WindowID.self, forKey: key) {
            return wid
        }
        if let str = try? container.decodeIfPresent(String.self, forKey: key),
           let raw = UInt32(str.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return WindowID(raw)
        }
        return nil
    }

    private static func decodeOptionalStageID(
        _ container: KeyedDecodingContainer<CodingKeys>,
        forKey key: CodingKeys
    ) throws -> StageID? {
        if let sid = try? container.decodeIfPresent(StageID.self, forKey: key) {
            return sid
        }
        if let str = try? container.decodeIfPresent(String.self, forKey: key),
           let uuid = UUID(uuidString: str.trimmingCharacters(in: .whitespacesAndNewlines)) {
            return StageID(uuid)
        }
        return nil
    }

    /// JSON schema instructions embedded into BYOAI system prompts.
    public static var jsonSchemaDescription: String {
        let zones = SnapZone.allCases.map(\.rawValue).joined(separator: ", ")
        return """
        Return ONLY valid JSON matching:
        {
          "summary": "short human-readable overview",
          "warnings": ["optional warning strings"],
          "actions": [
            { "type": "createStage", "name": "String", "mode": "native|bentoBox|tabbedLayout", "displayKey": "String?", "switchToStage": true },
            { "type": "renameStage", "stageID": "UUID?", "stageName": "String?", "newName": "String" },
            { "type": "closeStage", "stageID": "UUID?", "stageName": "String?", "moveWindowsToStageID": "UUID?" },
            { "type": "moveWindow", "windowID": 123, "appBundleID": "String?", "windowTitle": "String?", "targetStageID": "UUID?", "targetStageName": "String?", "targetDisplayKey": "String?" },
            { "type": "focusWindow", "windowID": 123, "appBundleID": "String?", "windowTitle": "String?" },
            { "type": "closeWindow", "windowID": 123, "appBundleID": "String?", "windowTitle": "String?" },
            { "type": "minimizeWindow", "windowID": 123, "appBundleID": "String?", "windowTitle": "String?" },
            { "type": "setStageMode", "stageID": "UUID?", "stageName": "String?", "mode": "native|bentoBox|tabbedLayout" },
            { "type": "snapWindow", "windowID": 123, "appBundleID": "String?", "windowTitle": "String?", "zone": "\(zones)", "displayKey": "String?" },
            { "type": "applyBentoPreset", "stageID": "UUID?", "stageName": "String?", "presetID": "UUID?", "presetName": "String?" },
            { "type": "tileSplit", "primaryWindowID": 123, "secondaryWindowID": 456, "axis": "horizontal|vertical", "ratio": 0.5, "stageID": "UUID?" },
            { "type": "tileBalance", "stageID": "UUID?", "stageName": "String?", "displayKey": "String?" },
            { "type": "launchApp", "bundleIdentifier": "com.example.app", "targetStageID": "UUID?", "targetStageName": "String?" },
            { "type": "toggleTileIgnore", "windowID": 123, "appBundleID": "String?", "windowTitle": "String?", "enabled": true },
            { "type": "toggleWindowFloat", "windowID": 123, "appBundleID": "String?", "windowTitle": "String?", "enabled": true },
            { "type": "applyDisplayWarmPreset", "preset": "daylight|eveningWarm|nightCandle", "displayKey": "String?" },
            { "type": "startDeepWork", "durationMinutes": 45, "focusLabel": "String?" },
            { "type": "stopDeepWork" },
            { "type": "gatherFloatingWindows", "stageID": "UUID?", "stageName": "String?" }
          ]
        }
        """
    }
}
