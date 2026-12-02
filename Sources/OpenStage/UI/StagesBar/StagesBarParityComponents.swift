import AppKit
import CoreGraphics
import Foundation
import OpenStageCore
import OpenStagePersistence
import OpenStageSystem
import SwiftUI

// MARK: - 3-State Visibility Machine (P2-3)

/// 3-state StagesBar visibility tier: `.hidden`, `.peek` (narrow edge tab preview), `.revealed` (full sidebar).
public enum StagesBarPresentationTier: String, Codable, Sendable, Equatable, CaseIterable {
    case hidden
    case peek
    case revealed
}

// MARK: - Shared App Icon Cache (P2-3)

@MainActor
public final class StagesBarAppIconCache {
    public static let shared = StagesBarAppIconCache()
    private var cache: [String: NSImage] = [:]

    public init() {}

    public func icon(forBundleIdentifier bundleID: String?, pointSize: CGFloat = 18) -> NSImage? {
        guard let bundleID, !bundleID.isEmpty else { return nil }
        let key = "\(bundleID)#\(Int(pointSize.rounded()))"
        if let cached = cache[key] {
            return cached
        }
        guard let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let img = NSWorkspace.shared.icon(forFile: appURL.path)
        img.size = NSSize(width: pointSize, height: pointSize)
        cache[key] = img
        return img
    }

    public func clear() {
        cache.removeAll()
    }
}

// MARK: - Notch Avoidance Geometry (P2-3)

public enum StagesBarNotchGeometry: Sendable {
    /// Returns a safe top margin when StagesBar is docked at `.top`, clearing the MacBook notch / MenuBar.
    public static func topSafeClearance(for monitor: MonitorSnapshot) -> CGFloat {
        let menuBarDelta = max(0, monitor.visibleFrame.minY - monitor.frame.minY)
        return max(menuBarDelta, monitor.isBuiltIn ? 38.0 : 28.0)
    }

    /// Adjusts a top-edge panel frame so it never clips under a built-in display camera housing notch.
    public static func notchSafeTopFrame(_ rawFrame: CGRect, on monitor: MonitorSnapshot) -> CGRect {
        let clearance = topSafeClearance(for: monitor)
        let maxAllowedTop = monitor.appKitFrame.maxY - clearance
        if rawFrame.maxY > maxAllowedTop {
            var adjusted = rawFrame
            adjusted.origin.y = max(monitor.appKitVisibleFrame.minY, maxAllowedTop - rawFrame.height)
            return adjusted
        }
        return rawFrame
    }
}

// MARK: - NewStageCardView `+` Drop Card (P2-3)

public struct NewStageCardView: View {
    @Environment(\.colorScheme) private var colorScheme
    public let isDropTargeted: Bool
    public let language: AppLanguage
    public let onCreateStage: () -> Void

    public init(
        isDropTargeted: Bool = false,
        language: AppLanguage = L10n.activeLanguageOverride,
        onCreateStage: @escaping () -> Void
    ) {
        self.isDropTargeted = isDropTargeted
        self.language = language
        self.onCreateStage = onCreateStage
    }

    public var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        let title = isDropTargeted
            ? L10n.string("stagesbar.drop_new_stage", language: language, fallback: "Drop to New Stage")
            : L10n.string("stagesbar.new_stage", language: language, fallback: "New Stage")
        Button(action: onCreateStage) {
            VStack(spacing: 6) {
                Image(systemName: isDropTargeted ? "plus.rectangle.on.rectangle.fill" : "plus.circle")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(isDropTargeted ? accent : .secondary)
                Text(title)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(isDropTargeted ? ObsidianTheme.accentText(for: colorScheme) : .secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(
                RoundedRectangle(cornerRadius: ObsidianTheme.panelCornerRadius, style: .continuous)
                    .strokeBorder(
                        isDropTargeted ? accent : Color.primary.opacity(0.18),
                        style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: [5, 4])
                    )
                    .background(
                        RoundedRectangle(cornerRadius: ObsidianTheme.panelCornerRadius, style: .continuous)
                            .fill(isDropTargeted ? accent.opacity(0.14) : Color.primary.opacity(0.03))
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

// MARK: - WindowStagesPicker Cross-Stage Sharing Popover (P2-3 / #22)

public struct WindowStagesPickerView: View {
    public let windowTitle: String
    public let stages: [Stage]
    public let assignedStageIDs: Set<StageID>
    public let initialShowInAllStages: Bool
    public let ineligibility: WindowStageSharingIneligibility?
    public let language: AppLanguage
    public let onCancel: (() -> Void)?
    public let onApply: (Set<StageID>, Bool) -> Void

    @State private var draftStageIDs: Set<StageID>
    @State private var draftShowInAllStages: Bool

    public init(
        windowTitle: String,
        stages: [Stage],
        assignedStageIDs: Set<StageID>,
        initialShowInAllStages: Bool = false,
        ineligibility: WindowStageSharingIneligibility? = nil,
        language: AppLanguage = L10n.activeLanguageOverride,
        onCancel: (() -> Void)? = nil,
        onApply: @escaping (Set<StageID>, Bool) -> Void
    ) {
        self.windowTitle = windowTitle
        self.stages = stages
        self.assignedStageIDs = assignedStageIDs
        self.initialShowInAllStages = initialShowInAllStages
        self.ineligibility = ineligibility
        self.language = language
        self.onCancel = onCancel
        self.onApply = onApply
        let initialSet = assignedStageIDs.isEmpty
            ? Set(stages.first.map { [$0.id] } ?? [])
            : assignedStageIDs
        self._draftStageIDs = State(initialValue: initialSet)
        self._draftShowInAllStages = State(initialValue: initialShowInAllStages)
    }

    private var canShare: Bool {
        ineligibility == nil
    }

    private var canApply: Bool {
        if !canShare {
            return draftStageIDs.count == 1 && !draftShowInAllStages
        }
        return draftShowInAllStages || !draftStageIDs.isEmpty
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.string("stagesbar.window_stages_picker_title", language: language))
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(windowTitle)
                .font(.subheadline.weight(.medium))
                .lineLimit(1)

            if let ineligibility {
                let noticeKey: String = switch ineligibility {
                case .pinnedDisplay:
                    "window_stages.ineligible.pinned_display"
                case .stageExcludedApp:
                    "window_stages.ineligible.stage_excluded"
                case .unsupportedWindow:
                    "window_stages.ineligible.unsupported"
                }
                GlassBanner(
                    tone: .warning,
                    iconName: "exclamationmark.triangle.fill",
                    message: L10n.string(noticeKey, language: language)
                )
            }

            Divider()

            Toggle(
                L10n.string("window_stages.all_stages_toggle", language: language),
                isOn: Binding(
                    get: { draftShowInAllStages },
                    set: { enabled in
                        guard canShare else { return }
                        draftShowInAllStages = enabled
                        if enabled {
                            draftStageIDs = Set(stages.map(\.id))
                        }
                    }
                )
            )
            .toggleStyle(.checkbox)
            .disabled(!canShare)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                ForEach(stages, id: \.id) { stage in
                    let isMember = draftShowInAllStages || draftStageIDs.contains(stage.id)
                    Toggle(
                        stage.name,
                        isOn: Binding(
                            get: { isMember },
                            set: { enabled in
                                if draftShowInAllStages {
                                    draftShowInAllStages = false
                                    draftStageIDs = Set(stages.map(\.id))
                                }
                                if enabled {
                                    if !canShare {
                                        draftStageIDs = [stage.id]
                                    } else {
                                        draftStageIDs.insert(stage.id)
                                    }
                                } else if draftStageIDs.count > 1 {
                                    draftStageIDs.remove(stage.id)
                                }
                            }
                        )
                    )
                    .toggleStyle(.checkbox)
                    .disabled(!canShare && !isMember && draftStageIDs.count >= 1 ? false : (draftShowInAllStages && !canShare))
                }
            }

            Divider()

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if let onCancel {
                    Button(L10n.string("common.cancel", language: language)) {
                        onCancel()
                    }
                    .keyboardShortcut(.cancelAction)
                }
                Button(L10n.string("common.apply", language: language)) {
                    let finalIDs = draftShowInAllStages ? Set(stages.map(\.id)) : draftStageIDs
                    onApply(finalIDs, draftShowInAllStages)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canApply)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(12)
        .frame(minWidth: 240)
    }
}
