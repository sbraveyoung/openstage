import AppKit
import Observation
import OpenStageCore
import OpenStagePersistence
import SwiftUI
import UniformTypeIdentifiers

/// Observable bridge supplying 3-second Stage-Switch Breadcrumb notes to `StagesBarView`
/// without altering `StagesBarController` or `StagesBarModels`.
@MainActor
@Observable
public final class StagesBarBreadcrumbStore {
    public static let shared = StagesBarBreadcrumbStore()

    public var breadcrumbsByStageID: [UUID: StageBreadcrumbNoteRecord] = [:]

    @ObservationIgnored
    public var onSaveBreadcrumb: (@MainActor (UUID, String) -> Void)?
    @ObservationIgnored
    public var onClearBreadcrumb: (@MainActor (UUID) -> Void)?

    public init() {}

    public func noteText(for stageID: StageID) -> String? {
        guard let text = breadcrumbsByStageID[stageID.rawValue]?.noteText, !text.isEmpty else {
            return nil
        }
        return text
    }

    public func save(stageID: StageID, text: String) {
        let sanitized = StageBreadcrumbNoteRecord.sanitizeNoteText(text)
        if sanitized.isEmpty {
            breadcrumbsByStageID.removeValue(forKey: stageID.rawValue)
            onClearBreadcrumb?(stageID.rawValue)
        } else {
            breadcrumbsByStageID[stageID.rawValue] = StageBreadcrumbNoteRecord(
                stageID: stageID.rawValue,
                noteText: sanitized,
                updatedAt: Date()
            )
            onSaveBreadcrumb?(stageID.rawValue, sanitized)
        }
    }

    public func clear(stageID: StageID) {
        breadcrumbsByStageID.removeValue(forKey: stageID.rawValue)
        onClearBreadcrumb?(stageID.rawValue)
    }
}

public struct StagesBarView: View {
    @Bindable public var viewModel: StagesBarViewModel
    @Bindable private var breadcrumbStore: StagesBarBreadcrumbStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var renamingStageID: StageID?
    @State private var renameDraft: String = ""
    @State private var editingBreadcrumbStageID: StageID?
    @State private var breadcrumbDraft: String = ""
    @State private var breadcrumbFocusToken: Int = 0
    @State private var targetedStageID: StageID?
    @State private var isNewStageDropTargeted: Bool = false
    @State private var cardSizesByID: [StageID: CGSize] = [:]
    @State private var languageRevision: UInt64 = 0
    @FocusState private var focusedRenameStageID: StageID?

    public init(viewModel: StagesBarViewModel, breadcrumbStore: StagesBarBreadcrumbStore = .shared) {
        self.viewModel = viewModel
        self.breadcrumbStore = breadcrumbStore
    }

    public init(controller: StagesBarController, breadcrumbStore: StagesBarBreadcrumbStore = .shared) {
        self.viewModel = controller.viewModel
        self.breadcrumbStore = breadcrumbStore
    }

    public var body: some View {
        let _ = languageRevision
        VStack(alignment: .leading, spacing: 8) {
            headerBar
                .layoutPriority(1)
                .fixedSize(horizontal: false, vertical: true)
            Divider()
                .overlay(ObsidianTheme.border(for: colorScheme))
            cardContainer
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .clipped()
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .obsidianPanelChrome(cornerRadius: ObsidianTheme.panelCornerRadius)
        .onChange(of: viewModel.isDraggingWindow) { _, isDragging in
            if !isDragging {
                targetedStageID = nil
            }
        }
        .onChange(of: viewModel.isDraggingStage) { _, isDragging in
            if !isDragging {
                viewModel.clearStageReorderEdgeHint()
            } else {
                targetedStageID = nil
                isNewStageDropTargeted = false
            }
        }
        .onChange(of: viewModel.isInlineRenameActive) { _, isActive in
            if !isActive {
                if renamingStageID != nil {
                    renamingStageID = nil
                    focusedRenameStageID = nil
                }
                if editingBreadcrumbStageID != nil {
                    editingBreadcrumbStageID = nil
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: L10n.languageDidChangeNotification)) { _ in
            languageRevision &+= 1
        }
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            Label(L10n.string("stagesbar.title", fallback: "Stages"), systemImage: "square.stack.3d.up")
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)

            Spacer(minLength: 4)

            Button {
                viewModel.setPinned(!viewModel.isPinned)
            } label: {
                Image(systemName: viewModel.isPinned ? "pin.fill" : "pin")
                    .font(.caption.weight(.semibold))
                    .frame(width: ObsidianTheme.iconButtonMinHitSize, height: ObsidianTheme.iconButtonMinHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(
                viewModel.isPinned
                    ? L10n.string("stagesbar.tooltip.unpin", fallback: "Unpin StageStrip")
                    : L10n.string("stagesbar.tooltip.pin", fallback: "Pin StageStrip")
            )
            .compactHoverTooltip(
                viewModel.isPinned
                    ? L10n.string("stagesbar.tooltip.unpin", fallback: "Unpin StageStrip")
                    : L10n.string("stagesbar.tooltip.pin", fallback: "Pin StageStrip"),
                placement: .bottom
            )

            Button {
                Task { @MainActor in
                    await viewModel.createStage()
                }
            } label: {
                Image(systemName: "plus")
                    .font(.caption.weight(.bold))
                    .frame(width: ObsidianTheme.iconButtonMinHitSize, height: ObsidianTheme.iconButtonMinHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.string("stagesbar.tooltip.new_stage", fallback: "Create New Stage"))
            .compactHoverTooltip(
                L10n.string("stagesbar.tooltip.new_stage", fallback: "Create New Stage"),
                placement: .bottom
            )

            Button {
                viewModel.hide()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.semibold))
                    .frame(width: ObsidianTheme.iconButtonMinHitSize, height: ObsidianTheme.iconButtonMinHitSize)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(L10n.string("stagesbar.tooltip.hide", fallback: "Hide StageStrip"))
            .compactHoverTooltip(
                L10n.string("stagesbar.tooltip.hide", fallback: "Hide StageStrip"),
                placement: .bottom
            )
        }
    }

    @ViewBuilder
    private var cardContainer: some View {
        let displayed = viewModel.displayedCards
        let displayedIDs = displayed.map(\.id)
        let reorderAnim = ObsidianTheme.reorderAnimation(reduceMotion: reduceMotion)
        let hintAnim = ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)
        let gapDelegate = StageStackGapDropDelegate(
            viewModel: viewModel,
            reduceMotion: reduceMotion
        )
        if viewModel.isHorizontal {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: StagesBarStageReorderLogic.defaultCardSpacing) {
                    stageCards(displayed: displayed)
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .animation(reorderAnim, value: displayedIDs)
                .animation(reorderAnim, value: viewModel.draggingStageID)
                .animation(hintAnim, value: viewModel.reorderEdgeHint)
                .onDrop(of: [.utf8PlainText, .plainText], delegate: gapDelegate)
            }
            .onPreferenceChange(StageCardSizePreferenceKey.self) { sizes in
                if cardSizesByID != sizes {
                    cardSizesByID = sizes
                }
            }
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: StagesBarStageReorderLogic.defaultCardSpacing) {
                    stageCards(displayed: displayed)
                }
                .padding(.horizontal, 2)
                .padding(.vertical, 4)
                .animation(reorderAnim, value: displayedIDs)
                .animation(reorderAnim, value: viewModel.draggingStageID)
                .animation(hintAnim, value: viewModel.reorderEdgeHint)
                .onDrop(of: [.utf8PlainText, .plainText], delegate: gapDelegate)
            }
            .onPreferenceChange(StageCardSizePreferenceKey.self) { sizes in
                if cardSizesByID != sizes {
                    cardSizesByID = sizes
                }
            }
        }
    }

    @ViewBuilder
    private func stageCards(displayed: [StageCardViewModel]) -> some View {
        let canReorder = viewModel.cards.count > 1
        ForEach(Array(displayed.enumerated()), id: \.element.id) { index, card in
            let edgeHint: StagesBarInsertionEdge? = (viewModel.reorderEdgeHint?.stageID == card.id)
                ? viewModel.reorderEdgeHint?.edge
                : nil
            let cardSize = cardSizesByID[card.id] ?? .zero
            let draggedSize = viewModel.draggingStageID.flatMap { cardSizesByID[$0] }
            let targetExtent = viewModel.isHorizontal ? cardSize.width : cardSize.height
            let sourceExtent = draggedSize.map { viewModel.isHorizontal ? $0.width : $0.height }
            StageCardView(
                card: card,
                displayIndex: index,
                isHorizontal: viewModel.isHorizontal,
                canDelete: viewModel.cards.count > 1,
                canReorder: canReorder,
                isDropTargeted: !viewModel.isDraggingStage && (targetedStageID == card.id || viewModel.externalDropTargetedStageID == card.id),
                isOptionShareActive: viewModel.isOptionDragModifierActive,
                isBeingDragged: viewModel.draggingStageID == card.id,
                isAnyStageDragging: viewModel.isDraggingStage,
                insertionEdge: edgeHint,
                isRenaming: renamingStageID == card.id,
                renameDraft: $renameDraft,
                focusedRenameStageID: $focusedRenameStageID,
                breadcrumbNote: breadcrumbStore.noteText(for: card.id),
                isEditingBreadcrumb: editingBreadcrumbStageID == card.id,
                breadcrumbDraft: $breadcrumbDraft,
                breadcrumbFocusToken: breadcrumbFocusToken,
                onBeginBreadcrumbEdit: {
                    renamingStageID = nil
                    focusedRenameStageID = nil
                    editingBreadcrumbStageID = card.id
                    breadcrumbDraft = breadcrumbStore.noteText(for: card.id) ?? ""
                    breadcrumbFocusToken &+= 1
                    viewModel.beginInlineRename()
                },
                onCommitBreadcrumb: {
                    guard !viewModel.hasActiveMarkedText else { return }
                    breadcrumbStore.save(stageID: card.id, text: breadcrumbDraft)
                    editingBreadcrumbStageID = nil
                    viewModel.endInlineRename()
                },
                onCancelBreadcrumb: {
                    guard !viewModel.hasActiveMarkedText else { return }
                    editingBreadcrumbStageID = nil
                    viewModel.endInlineRename()
                },
                onClearBreadcrumb: {
                    breadcrumbStore.clear(stageID: card.id)
                    if editingBreadcrumbStageID == card.id {
                        editingBreadcrumbStageID = nil
                        viewModel.endInlineRename()
                    }
                },
                onActivate: {
                    Task { @MainActor in
                        await viewModel.switchToStage(card.id)
                    }
                },
                onBeginRename: {
                    renamingStageID = card.id
                    renameDraft = card.name
                    viewModel.beginInlineRename()
                    focusedRenameStageID = card.id
                },
                onCommitRename: {
                    guard !viewModel.hasActiveMarkedText else { return }
                    let trimmed = renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        viewModel.renameStage(card.id, to: trimmed)
                    }
                    renamingStageID = nil
                    focusedRenameStageID = nil
                    viewModel.endInlineRename()
                },
                onCancelRename: {
                    guard !viewModel.hasActiveMarkedText else { return }
                    renamingStageID = nil
                    focusedRenameStageID = nil
                    viewModel.endInlineRename()
                },
                onSetMode: { mode in
                    viewModel.setStageMode(card.id, mode: mode)
                },
                onDelete: {
                    Task { @MainActor in
                        await viewModel.deleteStage(card.id)
                    }
                },
                onFocusWindow: { windowID in
                    Task { @MainActor in
                        await viewModel.focusWindow(windowID, inStage: card.id)
                    }
                },
                onCloseWindow: { windowID in
                    Task { @MainActor in
                        await viewModel.closeWindow(windowID)
                    }
                },
                allStages: viewModel.allStages,
                assignedStagesProvider: { windowID in
                    viewModel.assignedStageIDs(for: windowID)
                },
                isShownInAllStagesProvider: { windowID in
                    viewModel.isWindowShownInAllStages(windowID)
                },
                ineligibilityProvider: { windowID in
                    viewModel.stageSharingIneligibility(for: windowID)
                },
                onApplyWindowStages: { windowID, selectedStageIDs, showInAllStages in
                    let orderedIDs = viewModel.allStages
                        .map(\.id)
                        .filter { selectedStageIDs.contains($0) }
                    Task { @MainActor in
                        await viewModel.setWindowStages(windowID, stageIDs: orderedIDs, showInAllStages: showInAllStages)
                    }
                },
                onRemoveWindowFromStage: { windowID, stageID in
                    Task { @MainActor in
                        await viewModel.removeWindow(windowID, fromStage: stageID)
                    }
                },
                onWindowBehavior: { windowID in
                    viewModel.openWindowBehavior(for: windowID)
                },
                onBeginWindowDrag: { windowID in
                    viewModel.beginWindowDrag(windowID: windowID, sourceStageID: card.id)
                },
                onEndWindowDrag: { token in
                    viewModel.endWindowDrag(token: token)
                },
                onBeginStageDrag: {
                    viewModel.beginStageDrag(stageID: card.id)
                },
                onEndStageDrag: { token in
                    viewModel.endStageDrag(token: token)
                }
            )
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: StageCardSizePreferenceKey.self,
                        value: [card.id: proxy.size]
                    )
                }
            )
            .onDrop(
                of: [.utf8PlainText, .plainText],
                delegate: StageCardDropDelegate(
                    targetStageID: card.id,
                    isHorizontal: viewModel.isHorizontal,
                    targetExtent: targetExtent,
                    sourceExtent: sourceExtent,
                    viewModel: viewModel,
                    reduceMotion: reduceMotion,
                    targetedStageID: $targetedStageID
                )
            )
            .frame(width: viewModel.isHorizontal ? 248 : nil)
            .frame(maxHeight: viewModel.isHorizontal ? .infinity : nil, alignment: .top)
            .zIndex(viewModel.draggingStageID == card.id ? 0 : 1)
        }

        NewStageCardView(
            isDropTargeted: !viewModel.isDraggingStage && isNewStageDropTargeted,
            onCreateStage: {
                Task { @MainActor in
                    await viewModel.createStage()
                }
            }
        )
        .frame(width: viewModel.isHorizontal ? 160 : nil)
        .onDrop(
            of: [.utf8PlainText, .plainText],
            delegate: NewStageCardDropDelegate(
                viewModel: viewModel,
                reduceMotion: reduceMotion,
                isNewStageDropTargeted: $isNewStageDropTargeted
            )
        )
    }
}

private struct StageCardView: View {
    let card: StageCardViewModel
    let displayIndex: Int
    let isHorizontal: Bool
    let canDelete: Bool
    let canReorder: Bool
    let isDropTargeted: Bool
    let isOptionShareActive: Bool
    let isBeingDragged: Bool
    let isAnyStageDragging: Bool
    let insertionEdge: StagesBarInsertionEdge?
    let isRenaming: Bool
    @Binding var renameDraft: String
    var focusedRenameStageID: FocusState<StageID?>.Binding
    let breadcrumbNote: String?
    let isEditingBreadcrumb: Bool
    @Binding var breadcrumbDraft: String
    let breadcrumbFocusToken: Int
    let onBeginBreadcrumbEdit: () -> Void
    let onCommitBreadcrumb: () -> Void
    let onCancelBreadcrumb: () -> Void
    let onClearBreadcrumb: () -> Void

    let onActivate: () -> Void
    let onBeginRename: () -> Void
    let onCommitRename: () -> Void
    let onCancelRename: () -> Void
    let onSetMode: (DefaultWindowMode) -> Void
    let onDelete: () -> Void
    let onFocusWindow: (WindowID) -> Void
    let onCloseWindow: (WindowID) -> Void
    let allStages: [Stage]
    let assignedStagesProvider: (WindowID) -> Set<StageID>
    let isShownInAllStagesProvider: (WindowID) -> Bool
    let ineligibilityProvider: (WindowID) -> WindowStageSharingIneligibility?
    let onApplyWindowStages: (WindowID, Set<StageID>, Bool) -> Void
    let onRemoveWindowFromStage: (WindowID, StageID) -> Void
    let onWindowBehavior: (WindowID) -> Void
    let onBeginWindowDrag: (WindowID) -> UUID
    let onEndWindowDrag: (UUID) -> Void
    let onBeginStageDrag: () -> UUID
    let onEndStageDrag: (UUID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isCardHovered = false

    var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        let showOptionShareBadge = isDropTargeted && isOptionShareActive && !isAnyStageDragging
        let isHighlighted = !isBeingDragged && (card.isActive || isDropTargeted)
        let transition = ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)
        let reorderAnim = ObsidianTheme.reorderAnimation(reduceMotion: reduceMotion)
        let activeBeaconColor = card.isActive
            ? accent
            : ObsidianTheme.strongBorder(for: colorScheme)
        let slotBadgeText = "#\(displayIndex + 1)"
        let dragReorderTooltip = L10n.string("stagesbar.tooltip.drag_to_reorder", fallback: "Drag to reorder stage")
        VStack(alignment: .leading, spacing: isHorizontal ? 5 : 7) {
            HStack(spacing: 6) {
                if canReorder {
                    Image(systemName: "line.3.horizontal")
                        .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .medium))
                        .foregroundStyle(isBeingDragged ? accent : ObsidianTheme.secondaryText(for: colorScheme))
                        .opacity(isBeingDragged ? 1.0 : (isCardHovered ? 0.80 : 0.28))
                        .accessibilityLabel(dragReorderTooltip)
                        .compactHoverTooltip(dragReorderTooltip, placement: .top)
                }

                Circle()
                    .fill(card.isActive ? activeBeaconColor : Color.clear)
                    .overlay(
                        Circle()
                            .strokeBorder(activeBeaconColor, lineWidth: card.isActive ? 0 : 1.0)
                    )
                    .frame(width: 6, height: 6)

                if isRenaming {
                    TextField(
                        L10n.string("settings.stages.new_stage_placeholder", fallback: "Stage name"),
                        text: $renameDraft
                    )
                        .textFieldStyle(.roundedBorder)
                        .font(.subheadline.weight(.semibold))
                        .focused(focusedRenameStageID, equals: card.id)
                        .onSubmit(onCommitRename)
                        .onExitCommand(perform: onCancelRename)
                } else {
                    let stageTitle = Text(card.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                        .lineLimit(1)
                        .onTapGesture(count: 2) {
                            onBeginRename()
                        }
                    if let breadcrumbNote {
                        stageTitle.compactHoverTooltip(
                            String(
                                format: L10n.string("focus_intel.breadcrumb.tooltip_prefix_fmt"),
                                breadcrumbNote
                            ),
                            placement: isHorizontal ? .bottom : .trailing
                        )
                    } else {
                        stageTitle
                    }
                }

                Spacer(minLength: 4)

                Button {
                    onBeginBreadcrumbEdit()
                } label: {
                    Image(systemName: breadcrumbNote != nil ? "note.text" : "note.text.badge.plus")
                        .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .medium))
                        .foregroundStyle(
                            breadcrumbNote != nil
                                ? accent
                                : ObsidianTheme.secondaryText(for: colorScheme)
                        )
                        .frame(
                            width: ObsidianTheme.iconButtonMinHitSize,
                            height: ObsidianTheme.iconButtonMinHitSize
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .opacity((breadcrumbNote != nil || isCardHovered || isEditingBreadcrumb) && !isAnyStageDragging ? 1 : 0)
                .allowsHitTesting((breadcrumbNote != nil || isCardHovered || isEditingBreadcrumb) && !isAnyStageDragging)
                .accessibilityLabel(
                    breadcrumbNote.map {
                        String(format: L10n.string("focus_intel.breadcrumb.tooltip_prefix_fmt"), $0)
                    } ?? L10n.string("focus_intel.breadcrumb.edit_menu")
                )
                .compactHoverTooltip(
                    breadcrumbNote.map {
                        String(format: L10n.string("focus_intel.breadcrumb.tooltip_prefix_fmt"), $0)
                    } ?? L10n.string("focus_intel.breadcrumb.edit_menu"),
                    placement: .top
                )

                modeMenu

                GlassStatusBadge(
                    "\(card.appGroups.count)",
                    tone: card.isActive ? .info : .neutral,
                    compact: true
                )

                if canDelete {
                    Button {
                        onDelete()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.borderless)
                    .opacity(isCardHovered && !isAnyStageDragging ? 1 : 0)
                    .allowsHitTesting(isCardHovered && !isAnyStageDragging)
                    .compactHoverTooltip(
                        L10n.string("stagesbar.tooltip.delete_stage", fallback: "Delete Stage"),
                        placement: .top
                    )
                }
            }

            if isEditingBreadcrumb {
                VStack(alignment: .leading, spacing: 6) {
                    IMEMarkedTextSafeField(
                        text: $breadcrumbDraft,
                        placeholder: L10n.string("focus_intel.breadcrumb.placeholder"),
                        isDarkAppearance: colorScheme == .dark,
                        fontSize: 12,
                        focusRequestToken: breadcrumbFocusToken,
                        onSubmit: onCommitBreadcrumb,
                        onCancel: onCancelBreadcrumb
                    )
                    .frame(height: 28)

                    HStack(spacing: 6) {
                        Button {
                            onCommitBreadcrumb()
                        } label: {
                            Text(L10n.string("focus_intel.breadcrumb.save"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(ObsidianTheme.onPrimary(for: colorScheme))
                                .padding(.horizontal, 10)
                                .frame(minHeight: 34)
                                .background(
                                    RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                                        .fill(accent)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.string("focus_intel.breadcrumb.save"))

                        if breadcrumbNote != nil {
                            Button {
                                onClearBreadcrumb()
                            } label: {
                                Text(L10n.string("focus_intel.breadcrumb.clear_menu"))
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                                    .padding(.horizontal, 8)
                                    .frame(minHeight: 34)
                                    .background(
                                        RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                                            .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: 1)
                                    )
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.string("focus_intel.breadcrumb.clear_menu"))
                        }

                        Spacer(minLength: 2)

                        Button {
                            onCancelBreadcrumb()
                        } label: {
                            Text(L10n.string("focus_intel.breadcrumb.cancel"))
                                .font(.caption)
                                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                                .padding(.horizontal, 8)
                                .frame(minHeight: 34)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.string("focus_intel.breadcrumb.cancel"))
                    }
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                        .fill(ObsidianTheme.wellBackground(for: colorScheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                                .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: 1)
                        )
                )
                .contentShape(Rectangle())
                .onTapGesture {}
            }

            if card.windows.isEmpty {
                Text(L10n.string("stagesbar.empty_drop_hint", fallback: "Drop window here"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else {
                groupsContent(card.appGroups)
            }
        }
        .opacity(isBeingDragged ? 0.28 : 1.0)
        .glassCard(
            cornerRadius: ObsidianTheme.cardCornerRadius,
            padding: isHorizontal ? 8 : 10,
            tint: (showOptionShareBadge || isHighlighted)
                ? accent
                : nil,
            isSelected: isHighlighted,
            isInteractive: !isBeingDragged
        )
        .overlay {
            if isBeingDragged {
                let slotShape = RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                ZStack {
                    slotShape
                        .fill(accent.opacity(colorScheme == .dark ? 0.11 : 0.08))
                    slotShape
                        .strokeBorder(
                            accent.opacity(0.88),
                            style: StrokeStyle(lineWidth: ObsidianTheme.activeBorderWidth, dash: [6, 4])
                        )
                }
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topTrailing) {
            if isBeingDragged {
                Text(slotBadgeText)
                    .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(ObsidianTheme.onPrimary(for: colorScheme))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(accent, in: Capsule())
                    .padding(6)
                    .allowsHitTesting(false)
            } else if showOptionShareBadge {
                HStack(spacing: 4) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 12, weight: .bold))
                    Text(L10n.string("stagesbar.drop_share_badge"))
                        .font(.caption2.weight(.bold))
                }
                .foregroundStyle(ObsidianTheme.onPrimary(for: colorScheme))
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                    accent,
                    in: RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                )
                .padding(6)
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: insertionAlignment) {
            if let insertionEdge, !isBeingDragged {
                StageInsertionIndicatorBar(
                    isHorizontal: isHorizontal,
                    edge: insertionEdge,
                    accent: accent
                )
            }
        }
        .scaleEffect(isBeingDragged && !reduceMotion ? 0.975 : 1.0)
        .contentShape(RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous))
        .animation(transition, value: card.isActive)
        .animation(transition, value: isCardHovered)
        .animation(reorderAnim, value: isBeingDragged)
        .animation(transition, value: insertionEdge)
        .onHover { isCardHovered = $0 }
        .onTapGesture {
            guard !isEditingBreadcrumb && !isRenaming else { return }
            onActivate()
        }
        .contextMenu {
            Button(L10n.string("stagesbar.menu.switch_to_stage", fallback: "Switch to Stage"), action: onActivate)
            Button(L10n.string("stagesbar.menu.rename_stage", fallback: "Rename Stage"), action: onBeginRename)
            Button(L10n.string("focus_intel.breadcrumb.edit_menu"), action: onBeginBreadcrumbEdit)
            if breadcrumbNote != nil {
                Button(L10n.string("focus_intel.breadcrumb.clear_menu"), action: onClearBreadcrumb)
            }
            Menu(L10n.string("stagesbar.menu.layout_mode", fallback: "Layout Mode")) {
                ForEach(DefaultWindowMode.allCases, id: \.self) { mode in
                    Button {
                        onSetMode(mode)
                    } label: {
                        if mode == card.mode {
                            Label(modeTitle(mode), systemImage: "checkmark")
                        } else {
                            Text(modeTitle(mode))
                        }
                    }
                }
            }
            if canDelete {
                Divider()
                Button(L10n.string("stagesbar.menu.delete_stage", fallback: "Delete Stage"), role: .destructive, action: onDelete)
            }
        }
        .draggable(StagesBarStageReorderPayload(stageID: card.id)) {
            StageCardDragPreview(
                name: card.name,
                isActive: card.isActive,
                modeSymbol: modeSymbol(card.mode),
                appCount: card.appGroups.count,
                colorScheme: colorScheme,
                onBegin: onBeginStageDrag,
                onEnd: onEndStageDrag
            )
        }
    }

    private var insertionAlignment: Alignment {
        guard let insertionEdge else { return .top }
        if isHorizontal {
            return insertionEdge == .leading ? .leading : .trailing
        }
        return insertionEdge == .leading ? .top : .bottom
    }

    private var modeMenu: some View {
        Menu {
            ForEach(DefaultWindowMode.allCases, id: \.self) { mode in
                Button {
                    onSetMode(mode)
                } label: {
                    if mode == card.mode {
                        Label(modeTitle(mode), systemImage: "checkmark")
                    } else {
                        Text(modeTitle(mode))
                    }
                }
            }
        } label: {
            Image(systemName: modeSymbol(card.mode))
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
    }

    @ViewBuilder
    private func groupsContent(_ groups: [StageCardAppGroup]) -> some View {
        // Option B: centered compact 2x2 pure App Icon grid; >4 apps shows first 3 icons + "+X" overflow cell.
        let partition = StagesBarPreviewStyle.collagePartition(groups: groups)
        let cellSize: CGFloat = isHorizontal ? 34 : 40
        let gridSpacing: CGFloat = isHorizontal ? 5 : 6
        let columnCount = min(2, max(1, groups.count))
        let columns = Array(repeating: GridItem(.fixed(cellSize), spacing: gridSpacing), count: columnCount)
        LazyVGrid(columns: columns, spacing: gridSpacing) {
            ForEach(partition.visible) { group in
                StageAppTileView(
                    group: group,
                    stageID: card.id,
                    isHorizontal: isHorizontal,
                    cellSize: cellSize,
                    onFocusWindow: onFocusWindow,
                    onCloseWindow: onCloseWindow,
                    allStages: allStages,
                    assignedStagesProvider: assignedStagesProvider,
                    isShownInAllStagesProvider: isShownInAllStagesProvider,
                    ineligibilityProvider: ineligibilityProvider,
                    onApplyWindowStages: onApplyWindowStages,
                    onRemoveWindowFromStage: onRemoveWindowFromStage,
                    onWindowBehavior: onWindowBehavior,
                    onBeginWindowDrag: onBeginWindowDrag,
                    onEndWindowDrag: onEndWindowDrag
                )
            }
            if !partition.overflow.isEmpty {
                StageAppOverflowTileView(
                    cellSize: cellSize,
                    extraGroups: partition.overflow,
                    onFocusWindow: onFocusWindow
                )
            }
        }
        .fixedSize()
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, alignment: .center)
    }

    private func modeTitle(_ mode: DefaultWindowMode) -> String {
        switch mode {
        case .native:
            return L10n.string("mode.native", fallback: "macOS Native")
        case .bentoBox:
            return L10n.string("mode.bento_box", fallback: "TileGrid")
        case .tabbedLayout:
            return L10n.string("mode.tabstack", fallback: "TabStack")
        }
    }

    private func modeSymbol(_ mode: DefaultWindowMode) -> String {
        switch mode {
        case .native:
            return "square.stack.3d.up"
        case .bentoBox:
            return "rectangle.grid.2x2"
        case .tabbedLayout:
            return "rectangle.topthird.inset.filled"
        }
    }
}

private struct StageAppTileView: View {
    let group: StageCardAppGroup
    let stageID: StageID
    let isHorizontal: Bool
    let cellSize: CGFloat
    let onFocusWindow: (WindowID) -> Void
    let onCloseWindow: (WindowID) -> Void
    let allStages: [Stage]
    let assignedStagesProvider: (WindowID) -> Set<StageID>
    let isShownInAllStagesProvider: (WindowID) -> Bool
    let ineligibilityProvider: (WindowID) -> WindowStageSharingIneligibility?
    let onApplyWindowStages: (WindowID, Set<StageID>, Bool) -> Void
    let onRemoveWindowFromStage: (WindowID, StageID) -> Void
    let onWindowBehavior: (WindowID) -> Void
    let onBeginWindowDrag: (WindowID) -> UUID
    let onEndWindowDrag: (UUID) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isHovered = false
    @State private var stagesPickerWindowID: WindowID?

    var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        let cardShape = RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
        ZStack {
            cardShape
                .fill(
                    group.isFocused
                        ? accent.opacity(colorScheme == .dark ? 0.20 : 0.14)
                        : ObsidianTheme.wellBackground(for: colorScheme)
                )
            StageAppIconView(group: group, size: isHorizontal ? 22 : 26)
        }
        .frame(width: cellSize, height: cellSize)
        .overlay(alignment: .topLeading) {
            if group.sharedStageCount > 1 {
                Button {
                    stagesPickerWindowID = group.frontmostWindowID
                } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "square.on.square")
                            .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .semibold))
                        Text("\(group.sharedStageCount)")
                    }
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.onPrimary(for: colorScheme))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(accent, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.string("window_stages.shared_badge_tooltip"))
                .compactHoverTooltip(L10n.string("window_stages.shared_badge_tooltip"), placement: .top)
                .padding(2)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if group.windowCount > 1 {
                GlassStatusBadge("\(group.windowCount)", tone: .neutral, compact: true)
                    .padding(2)
            }
        }
        .overlay(
            cardShape.strokeBorder(
                group.isFocused
                    ? accent.opacity(0.65)
                    : (isHovered ? ObsidianTheme.border(for: colorScheme) : Color.clear),
                lineWidth: group.isFocused ? ObsidianTheme.activeBorderWidth : 1
            )
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .contain)
        .accessibilityLabel(group.displayName)
        .accessibilityAddTraits(.isButton)
        .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: isHovered)
        .onHover { isHovered = $0 }
        .compactHoverTooltip(group.displayName, placement: .top)
        .onTapGesture {
            onFocusWindow(group.frontmostWindowID)
        }
        .contextMenu {
            Button(L10n.string("window_behavior.menu_item", fallback: "Window Behavior…")) {
                onWindowBehavior(group.frontmostWindowID)
            }
            if allStages.count > 1 {
                Button(L10n.string("window_stages.menu_item")) {
                    stagesPickerWindowID = group.frontmostWindowID
                }
                if assignedStagesProvider(group.frontmostWindowID).count >= 2 {
                    Button(L10n.string("window_stages.remove_from_this_stage")) {
                        onRemoveWindowFromStage(group.frontmostWindowID, stageID)
                    }
                }
            }
            Button(L10n.string("stagesbar.tooltip.close_window", fallback: "Close Window"), role: .destructive) {
                onCloseWindow(group.frontmostWindowID)
            }
        }
        .popover(
            isPresented: Binding(
                get: { stagesPickerWindowID != nil },
                set: { if !$0 { stagesPickerWindowID = nil } }
            )
        ) {
            if let pickerWID = stagesPickerWindowID {
                WindowStagesPickerView(
                    windowTitle: group.displayName,
                    stages: allStages,
                    assignedStageIDs: assignedStagesProvider(pickerWID),
                    initialShowInAllStages: isShownInAllStagesProvider(pickerWID),
                    ineligibility: ineligibilityProvider(pickerWID),
                    onCancel: {
                        stagesPickerWindowID = nil
                    },
                    onApply: { selectedIDs, showInAll in
                        stagesPickerWindowID = nil
                        onApplyWindowStages(pickerWID, selectedIDs, showInAll)
                    }
                )
            }
        }
        .draggable(StagesBarDragPayload(windowID: group.frontmostWindowID, sourceStageID: stageID)) {
            WindowChipDragPreview(
                label: group.displayName,
                onBegin: {
                    onBeginWindowDrag(group.frontmostWindowID)
                },
                onEnd: onEndWindowDrag
            )
        }
    }
}

private struct StageAppOverflowTileView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let cellSize: CGFloat
    let extraGroups: [StageCardAppGroup]
    let onFocusWindow: (WindowID) -> Void
    @State private var isHovered = false
    @State private var isPopoverPresented = false

    var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        let cardShape = RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
        let overflowText = "+\(extraGroups.count)"
        let label = String(format: L10n.string("stagesbar.overflow.more_apps_fmt"), extraGroups.count)
        let tooltip = extraGroups.map(\.displayName).joined(separator: ", ")

        Button {
            isPopoverPresented.toggle()
        } label: {
            Text(overflowText)
                .font(.system(size: ObsidianTheme.hudLabelFontSize, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                .frame(width: cellSize, height: cellSize)
                .background(
                    cardShape.fill(
                        isHovered
                            ? accent.opacity(colorScheme == .dark ? 0.22 : 0.14)
                            : ObsidianTheme.wellBackground(for: colorScheme)
                    )
                )
                .overlay(
                    cardShape.strokeBorder(
                        isHovered ? accent.opacity(0.55) : ObsidianTheme.border(for: colorScheme),
                        lineWidth: 1
                    )
                )
                .contentShape(cardShape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(.isButton)
        .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: isHovered)
        .onHover { isHovered = $0 }
        .compactHoverTooltip(tooltip, placement: .top)
        .popover(isPresented: $isPopoverPresented) {
            VStack(alignment: .leading, spacing: 6) {
                Text(label)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))
                    .padding(.horizontal, 4)

                if extraGroups.count > 8 {
                    ScrollView(.vertical, showsIndicators: true) {
                        overflowRows
                    }
                    .frame(maxHeight: 280)
                } else {
                    overflowRows
                }
            }
            .padding(10)
            .frame(minWidth: 180, maxWidth: 240)
        }
    }

    private var overflowRows: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(extraGroups) { group in
                Button {
                    isPopoverPresented = false
                    onFocusWindow(group.frontmostWindowID)
                } label: {
                    HStack(spacing: 8) {
                        StageAppIconView(group: group, size: 16)
                        Text(group.displayName)
                            .font(.caption.weight(group.isFocused ? .semibold : .regular))
                            .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Spacer(minLength: 8)
                        if group.windowCount > 1 {
                            GlassStatusBadge("\(group.windowCount)", tone: .neutral, compact: true)
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(group.displayName)
            }
        }
    }
}

private struct StageAppIconView: View {
    let group: StageCardAppGroup
    let size: CGFloat

    var body: some View {
        if let appIcon = resolvedAppIcon(bundleIdentifier: group.bundleIdentifier) {
            Image(nsImage: appIcon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
        } else {
            Image(systemName: group.isMinimized ? "minus.rectangle" : "macwindow")
                .font(.system(size: size * 0.7))
                .foregroundStyle(group.isFocused ? .primary : .secondary)
                .frame(width: size, height: size)
        }
    }

    private func resolvedAppIcon(bundleIdentifier: String?) -> NSImage? {
        StagesBarAppIconCache.shared.icon(forBundleIdentifier: bundleIdentifier, pointSize: size)
    }
}

private struct StageCardDragPreview: View {
    let name: String
    let isActive: Bool
    let modeSymbol: String
    let appCount: Int
    let colorScheme: ColorScheme
    let onBegin: () -> UUID
    let onEnd: (UUID) -> Void

    @State private var dragToken: UUID?

    var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        let shape = RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
        let countText = "\(appCount)"
        HStack(spacing: 6) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .semibold))
                .foregroundStyle(accent)

            Circle()
                .fill(isActive ? accent : Color.clear)
                .overlay(
                    Circle()
                        .strokeBorder(
                            isActive ? accent : ObsidianTheme.strongBorder(for: colorScheme),
                            lineWidth: isActive ? 0 : 1.0
                        )
                )
                .frame(width: 6, height: 6)

            Text(name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 4)

            Image(systemName: modeSymbol)
                .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .medium))
                .foregroundStyle(ObsidianTheme.secondaryText(for: colorScheme))

            Text(countText)
                .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(isActive ? ObsidianTheme.accentText(for: colorScheme) : ObsidianTheme.secondaryText(for: colorScheme))
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(
                    (isActive ? accent.opacity(0.18) : ObsidianTheme.wellBackground(for: colorScheme)),
                    in: Capsule()
                )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(width: 196)
        .background(
            ZStack {
                shape.fill(ObsidianTheme.elevatedBackground(for: colorScheme).opacity(0.96))
                shape.strokeBorder(accent.opacity(0.88), lineWidth: ObsidianTheme.activeBorderWidth)
            }
        )
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.45 : 0.18),
            radius: 10,
            x: 0,
            y: 4
        )
        .padding(4)
        .onAppear {
            dragToken = onBegin()
        }
        .onDisappear {
            if let token = dragToken {
                dragToken = nil
                // Avoid ending stage drag when macOS tears down the offscreen drag-image snapshot view mid-drag.
                if (NSEvent.pressedMouseButtons & 1) == 0 {
                    onEnd(token)
                }
            }
        }
    }
}

private struct StageInsertionIndicatorBar: View {
    let isHorizontal: Bool
    let edge: StagesBarInsertionEdge
    let accent: Color

    var body: some View {
        let seamOffset = StagesBarStageReorderLogic.defaultCardSpacing * 0.5
        if isHorizontal {
            VStack(spacing: 0) {
                Circle()
                    .fill(accent)
                    .frame(width: 6, height: 6)
                Capsule()
                    .fill(accent)
                    .frame(width: 2.5)
                    .frame(maxHeight: .infinity)
                Circle()
                    .fill(accent)
                    .frame(width: 6, height: 6)
            }
            .padding(.vertical, 4)
            .shadow(color: accent.opacity(0.55), radius: 4, x: 0, y: 0)
            .offset(x: edge == .leading ? -seamOffset : seamOffset)
            .allowsHitTesting(false)
        } else {
            HStack(spacing: 0) {
                Circle()
                    .fill(accent)
                    .frame(width: 6, height: 6)
                Capsule()
                    .fill(accent)
                    .frame(height: 2.5)
                    .frame(maxWidth: .infinity)
                Circle()
                    .fill(accent)
                    .frame(width: 6, height: 6)
            }
            .padding(.horizontal, 4)
            .shadow(color: accent.opacity(0.55), radius: 4, x: 0, y: 0)
            .offset(y: edge == .leading ? -seamOffset : seamOffset)
            .allowsHitTesting(false)
        }
    }
}

private struct StageCardSizePreferenceKey: PreferenceKey {
    static let defaultValue: [StageID: CGSize] = [:]

    static func reduce(value: inout [StageID: CGSize], nextValue: () -> [StageID: CGSize]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private func loadStagesBarWireString(
    from info: DropInfo,
    onResolved: @escaping @MainActor (String) -> Void
) -> Bool {
    let providers = info.itemProviders(for: [.utf8PlainText, .plainText])
    guard let provider = providers.first(where: {
        $0.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
            || $0.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
    }) else {
        return false
    }
    let typeID = provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
        ? UTType.utf8PlainText.identifier
        : UTType.plainText.identifier
    provider.loadDataRepresentation(forTypeIdentifier: typeID) { data, _ in
        guard let data, let text = String(data: data, encoding: .utf8) else { return }
        Task { @MainActor in
            onResolved(text)
        }
    }
    return true
}

@MainActor
private struct StageCardDropDelegate: DropDelegate {
    let targetStageID: StageID
    let isHorizontal: Bool
    let targetExtent: CGFloat
    let sourceExtent: CGFloat?
    let viewModel: StagesBarViewModel
    let reduceMotion: Bool
    @Binding var targetedStageID: StageID?

    func validateDrop(info: DropInfo) -> Bool {
        viewModel.isDraggingStage
            || viewModel.isDraggingWindow
            || info.hasItemsConforming(to: [.utf8PlainText, .plainText])
    }

    func dropEntered(info: DropInfo) {
        handleHover(info: info)
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        handleHover(info: info)
        if viewModel.isDraggingStage {
            return DropProposal(operation: .move)
        }
        let optionShare = NSEvent.modifierFlags.contains(.option)
        return DropProposal(operation: optionShare ? .copy : .move)
    }

    func dropExited(info: DropInfo) {
        if viewModel.isDraggingStage {
            withAnimation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)) {
                viewModel.clearStageReorderEdgeHint(for: targetStageID)
            }
        } else if targetedStageID == targetStageID {
            targetedStageID = nil
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        targetedStageID = nil
        if viewModel.isDraggingStage {
            withAnimation(ObsidianTheme.reorderAnimation(reduceMotion: reduceMotion)) {
                _ = viewModel.commitStageReorderPreview(fallbackTargetID: targetStageID)
            }
            return true
        }
        let optionShare = NSEvent.modifierFlags.contains(.option)
        if let windowPayload = viewModel.draggingWindowPayload {
            Task { @MainActor in
                _ = await viewModel.handleDrop(windowPayload, ontoStage: targetStageID, optionShare: optionShare)
            }
            return true
        }
        let vm = viewModel
        let target = targetStageID
        let reduced = reduceMotion
        let accepted = loadStagesBarWireString(from: info) { raw in
            if let windowPayload = try? StagesBarDragPayload.fromWireString(raw) {
                Task { @MainActor in
                    _ = await vm.handleDrop(windowPayload, ontoStage: target, optionShare: optionShare)
                }
                return
            }
            if let stagePayload = try? StagesBarStageReorderPayload.fromWireString(raw) {
                withAnimation(ObsidianTheme.reorderAnimation(reduceMotion: reduced)) {
                    _ = vm.commitStageReorderPreview(
                        draggedStageID: stagePayload.stageID,
                        fallbackTargetID: target
                    )
                }
                return
            }
            vm.endWindowDrag(token: nil)
            vm.endStageDrag(token: nil)
        }
        if !accepted {
            viewModel.endWindowDrag(token: nil)
            viewModel.endStageDrag(token: nil)
        }
        return accepted
    }

    private func handleHover(info: DropInfo) {
        if viewModel.isDraggingStage {
            if targetedStageID != nil {
                targetedStageID = nil
            }
            let axisPos = isHorizontal ? info.location.x : info.location.y
            withAnimation(ObsidianTheme.reorderAnimation(reduceMotion: reduceMotion)) {
                _ = viewModel.updateStageReorderHover(
                    targetStageID: targetStageID,
                    axisPosition: axisPos,
                    targetExtent: targetExtent,
                    sourceExtent: sourceExtent
                )
            }
        } else if targetedStageID != targetStageID {
            targetedStageID = targetStageID
        }
    }
}

@MainActor
private struct StageStackGapDropDelegate: DropDelegate {
    let viewModel: StagesBarViewModel
    let reduceMotion: Bool

    func validateDrop(info: DropInfo) -> Bool {
        viewModel.isDraggingStage
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        viewModel.isDraggingStage ? DropProposal(operation: .move) : nil
    }

    func performDrop(info: DropInfo) -> Bool {
        guard viewModel.isDraggingStage else { return false }
        withAnimation(ObsidianTheme.reorderAnimation(reduceMotion: reduceMotion)) {
            _ = viewModel.commitStageReorderPreview(fallbackTargetID: nil)
        }
        return true
    }
}

@MainActor
private struct NewStageCardDropDelegate: DropDelegate {
    let viewModel: StagesBarViewModel
    let reduceMotion: Bool
    @Binding var isNewStageDropTargeted: Bool

    func validateDrop(info: DropInfo) -> Bool {
        viewModel.isDraggingStage
            || viewModel.isDraggingWindow
            || info.hasItemsConforming(to: [.utf8PlainText, .plainText])
    }

    func dropEntered(info: DropInfo) {
        handleHover()
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        handleHover()
        if viewModel.isDraggingStage {
            return DropProposal(operation: .move)
        }
        let optionShare = NSEvent.modifierFlags.contains(.option)
        return DropProposal(operation: optionShare ? .copy : .move)
    }

    func dropExited(info: DropInfo) {
        if isNewStageDropTargeted {
            isNewStageDropTargeted = false
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        isNewStageDropTargeted = false
        if viewModel.isDraggingStage {
            withAnimation(ObsidianTheme.reorderAnimation(reduceMotion: reduceMotion)) {
                _ = viewModel.previewMoveDraggedStageToEnd()
                _ = viewModel.commitStageReorderPreview(fallbackTargetID: nil)
            }
            return true
        }
        let optionShare = NSEvent.modifierFlags.contains(.option)
        if let windowPayload = viewModel.draggingWindowPayload {
            let vm = viewModel
            Task { @MainActor in
                if let created = await vm.createStage(switchToNewStage: false) {
                    _ = await vm.handleDrop(windowPayload, ontoStage: created.id, optionShare: optionShare)
                    await vm.switchToStage(created.id)
                } else {
                    vm.endWindowDrag(token: nil)
                }
            }
            return true
        }
        let vm = viewModel
        let accepted = loadStagesBarWireString(from: info) { raw in
            if let windowPayload = try? StagesBarDragPayload.fromWireString(raw) {
                Task { @MainActor in
                    if let created = await vm.createStage(switchToNewStage: false) {
                        _ = await vm.handleDrop(windowPayload, ontoStage: created.id, optionShare: optionShare)
                        await vm.switchToStage(created.id)
                    } else {
                        vm.endWindowDrag(token: nil)
                    }
                }
                return
            }
            vm.endWindowDrag(token: nil)
            vm.endStageDrag(token: nil)
        }
        if !accepted {
            viewModel.endWindowDrag(token: nil)
        }
        return accepted
    }

    private func handleHover() {
        if viewModel.isDraggingStage {
            if isNewStageDropTargeted {
                isNewStageDropTargeted = false
            }
            withAnimation(ObsidianTheme.reorderAnimation(reduceMotion: reduceMotion)) {
                _ = viewModel.previewMoveDraggedStageToEnd()
            }
        } else if !isNewStageDropTargeted {
            isNewStageDropTargeted = true
        }
    }
}

private struct WindowChipDragPreview: View {
    let label: String
    let onBegin: () -> UUID
    let onEnd: (UUID) -> Void

    @State private var dragToken: UUID?

    var body: some View {
        Label(label, systemImage: "macwindow")
            .padding(6)
            .onAppear {
                dragToken = onBegin()
            }
            .onDisappear {
                if let token = dragToken {
                    dragToken = nil
                    if (NSEvent.pressedMouseButtons & 1) == 0 {
                        onEnd(token)
                    }
                }
            }
    }
}
