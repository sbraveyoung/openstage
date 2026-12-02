import AppKit
import OpenStageCore
import OpenStagePersistence
import SwiftUI

public struct StagesBarView: View {
    @Bindable public var viewModel: StagesBarViewModel
    @Environment(\.colorScheme) private var colorScheme

    @State private var renamingStageID: StageID?
    @State private var renameDraft: String = ""
    @State private var targetedStageID: StageID?
    @State private var reorderTargetedStageID: StageID?
    @State private var isNewStageDropTargeted: Bool = false
    @State private var languageRevision: UInt64 = 0
    @FocusState private var focusedRenameStageID: StageID?

    public init(viewModel: StagesBarViewModel) {
        self.viewModel = viewModel
    }

    public init(controller: StagesBarController) {
        self.viewModel = controller.viewModel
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
                reorderTargetedStageID = nil
            }
        }
        .onChange(of: viewModel.isInlineRenameActive) { _, isActive in
            if !isActive && renamingStageID != nil {
                renamingStageID = nil
                focusedRenameStageID = nil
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

            HStack(spacing: 2) {
                previewStyleButton(
                    style: .list,
                    symbol: "list.bullet",
                    tooltip: L10n.string("stagesbar.tooltip.show_list", fallback: "Show App List")
                )
                previewStyleButton(
                    style: .thumbnails,
                    symbol: "square.grid.2x2",
                    tooltip: L10n.string("stagesbar.tooltip.show_thumbnails", fallback: "Show App Thumbnails")
                )
                previewStyleButton(
                    style: .collage,
                    symbol: "photo.on.rectangle.angled",
                    tooltip: L10n.string("stagesbar.tooltip.show_collage", fallback: "2×2 Collage Preview")
                )
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                    .fill(ObsidianTheme.wellBackground(for: colorScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                            .strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: ObsidianTheme.borderWidth)
                    )
            )
            .fixedSize()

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

    private func previewStyleButton(
        style: StagesBarPreviewStyle,
        symbol: String,
        tooltip: String
    ) -> some View {
        let isSelected = (viewModel.previewStyle == style)
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        return Button {
            viewModel.setPreviewStyle(style)
        } label: {
            Image(systemName: symbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(isSelected ? ObsidianTheme.accentText(for: colorScheme) : ObsidianTheme.secondaryText(for: colorScheme))
                .frame(width: 18, height: 17)
                .background(
                    RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                        .fill(isSelected ? accent.opacity(colorScheme == .dark ? 0.22 : 0.14) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .compactHoverTooltip(tooltip, placement: .bottom)
    }

    @ViewBuilder
    private var cardContainer: some View {
        if viewModel.isHorizontal {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    stageCards
                }
                .padding(.vertical, 2)
            }
        } else {
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 10) {
                    stageCards
                }
                .padding(.horizontal, 2)
            }
        }
    }

    @ViewBuilder
    private var stageCards: some View {
        ForEach(viewModel.cards) { card in
            StageCardView(
                card: card,
                isHorizontal: viewModel.isHorizontal,
                previewStyle: viewModel.previewStyle,
                thumbnails: viewModel.thumbnails,
                canDelete: viewModel.cards.count > 1,
                isDropTargeted: targetedStageID == card.id || viewModel.externalDropTargetedStageID == card.id,
                isOptionShareActive: viewModel.isOptionDragModifierActive,
                isStageReorderTargeted: reorderTargetedStageID == card.id,
                isRenaming: renamingStageID == card.id,
                renameDraft: $renameDraft,
                focusedRenameStageID: $focusedRenameStageID,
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
                    viewModel.beginStageDrag()
                },
                onEndStageDrag: { token in
                    viewModel.endStageDrag(token: token)
                },
                onDropStrings: { rawItems in
                    let optionShare = NSEvent.modifierFlags.contains(.option)
                    for raw in rawItems {
                        if let windowPayload = try? StagesBarDragPayload.fromWireString(raw) {
                            targetedStageID = nil
                            reorderTargetedStageID = nil
                            Task { @MainActor in
                                _ = await viewModel.handleDrop(windowPayload, ontoStage: card.id, optionShare: optionShare)
                            }
                            return true
                        }
                        if let stagePayload = try? StagesBarStageReorderPayload.fromWireString(raw) {
                            targetedStageID = nil
                            reorderTargetedStageID = nil
                            return viewModel.moveStage(stagePayload.stageID, ontoTarget: card.id)
                        }
                    }
                    viewModel.endWindowDrag(token: nil)
                    viewModel.endStageDrag(token: nil)
                    return false
                },
                onTargetChanged: { targeted in
                    if viewModel.isDraggingStage {
                        reorderTargetedStageID = targeted ? card.id : (reorderTargetedStageID == card.id ? nil : reorderTargetedStageID)
                    } else {
                        targetedStageID = targeted ? card.id : (targetedStageID == card.id ? nil : targetedStageID)
                    }
                }
            )
            .frame(width: viewModel.isHorizontal ? 248 : nil)
            .frame(maxHeight: viewModel.isHorizontal ? .infinity : nil, alignment: .top)
        }

        NewStageCardView(
            isDropTargeted: isNewStageDropTargeted,
            onCreateStage: {
                Task { @MainActor in
                    await viewModel.createStage()
                }
            }
        )
        .frame(width: viewModel.isHorizontal ? 160 : nil)
        .dropDestination(for: String.self, action: { items, _ in
            isNewStageDropTargeted = false
            let optionShare = NSEvent.modifierFlags.contains(.option)
            for raw in items {
                if let windowPayload = try? StagesBarDragPayload.fromWireString(raw) {
                    Task { @MainActor in
                        if let created = await viewModel.createStage(switchToNewStage: false) {
                            _ = await viewModel.handleDrop(windowPayload, ontoStage: created.id, optionShare: optionShare)
                            await viewModel.switchToStage(created.id)
                        } else {
                            viewModel.endWindowDrag(token: nil)
                        }
                    }
                    return true
                }
            }
            viewModel.endWindowDrag(token: nil)
            return false
        }, isTargeted: { targeted in
            isNewStageDropTargeted = targeted
        })
    }
}

private struct StageCardView: View {
    let card: StageCardViewModel
    let isHorizontal: Bool
    let previewStyle: StagesBarPreviewStyle
    let thumbnails: [WindowID: CGImage]
    let canDelete: Bool
    let isDropTargeted: Bool
    let isOptionShareActive: Bool
    let isStageReorderTargeted: Bool
    let isRenaming: Bool
    @Binding var renameDraft: String
    var focusedRenameStageID: FocusState<StageID?>.Binding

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
    let onDropStrings: ([String]) -> Bool
    let onTargetChanged: (Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isCardHovered = false

    var body: some View {
        let showOptionShareBadge = isDropTargeted && isOptionShareActive && !isStageReorderTargeted
        let isHighlighted = card.isActive || isDropTargeted || isStageReorderTargeted
        let transition = ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)
        let activeBeaconColor = card.isActive
            ? ObsidianTheme.primaryAccent(for: colorScheme)
            : ObsidianTheme.strongBorder(for: colorScheme)
        VStack(alignment: .leading, spacing: isHorizontal ? 5 : 7) {
            HStack(spacing: 6) {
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
                    Text(card.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: colorScheme))
                        .lineLimit(1)
                        .onTapGesture(count: 2) {
                            onBeginRename()
                        }
                }

                Spacer(minLength: 4)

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
                    .opacity(isCardHovered ? 1 : 0)
                    .allowsHitTesting(isCardHovered)
                    .compactHoverTooltip(
                        L10n.string("stagesbar.tooltip.delete_stage", fallback: "Delete Stage"),
                        placement: .top
                    )
                }
            }

            if card.windows.isEmpty {
                Text(L10n.string("stagesbar.empty_drop_hint", fallback: "Drop window here"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
            } else {
                let groups = card.appGroups
                if previewStyle != .collage && (isHorizontal || groups.count > 5) {
                    ScrollView(.vertical, showsIndicators: false) {
                        groupsContent(groups)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: isHorizontal ? .infinity : 220)
                } else {
                    groupsContent(groups)
                }
            }
        }
        .glassCard(
            cornerRadius: ObsidianTheme.cardCornerRadius,
            padding: isHorizontal ? 8 : 10,
            tint: (showOptionShareBadge || isHighlighted)
                ? ObsidianTheme.primaryAccent(for: colorScheme)
                : nil,
            isSelected: isHighlighted,
            isInteractive: true
        )
        .overlay(alignment: .topTrailing) {
            if showOptionShareBadge {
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
                    ObsidianTheme.primaryAccent(for: colorScheme),
                    in: RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                )
                .padding(6)
                .allowsHitTesting(false)
            }
        }
        .animation(transition, value: card.isActive)
        .animation(transition, value: isCardHovered)
        .onHover { isCardHovered = $0 }
        .onTapGesture(perform: onActivate)
        .contextMenu {
            Button(L10n.string("stagesbar.menu.switch_to_stage", fallback: "Switch to Stage"), action: onActivate)
            Button(L10n.string("stagesbar.menu.rename_stage", fallback: "Rename Stage"), action: onBeginRename)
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
                onBegin: onBeginStageDrag,
                onEnd: onEndStageDrag
            )
        }
        .dropDestination(for: String.self, action: { items, _ in
            onDropStrings(items)
        }, isTargeted: onTargetChanged)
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
        switch previewStyle {
        case .list:
            VStack(alignment: .leading, spacing: 6) {
                ForEach(groups) { group in
                    let groupWindows = card.windows.filter { group.windowIDs.contains($0.id) }
                    StageAppRowView(
                        group: group,
                        windows: groupWindows,
                        stageID: card.id,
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
            }
        case .thumbnails:
            LazyVGrid(columns: [GridItem(.adaptive(minimum: isHorizontal ? 84 : 94), spacing: 6)], spacing: 6) {
                ForEach(groups) { group in
                    StageAppTileView(
                        group: group,
                        stageID: card.id,
                        isHorizontal: isHorizontal,
                        thumbnail: thumbnails[group.frontmostWindowID],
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
            }
        case .collage:
            let partition = StagesBarPreviewStyle.collagePartition(groups: groups)
            let columns = [
                GridItem(.flexible(), spacing: 4),
                GridItem(.flexible(), spacing: 4)
            ]
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(partition.visible) { group in
                    StageAppCollageCell(
                        group: group,
                        stageID: card.id,
                        isHorizontal: isHorizontal,
                        thumbnail: thumbnails[group.frontmostWindowID],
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
                    StageAppCollageOverflowCell(
                        isHorizontal: isHorizontal,
                        extraGroups: partition.overflow,
                        onActivateStage: onActivate
                    )
                }
            }
        }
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

private struct StageAppRowView: View {
    let group: StageCardAppGroup
    let windows: [StageCardWindowItem]
    let stageID: StageID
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
    @State private var isExpanded = false
    @State private var stagesPickerWindowID: WindowID?

    var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                StageAppIconView(group: group, size: 20)

                Text(group.displayName)
                    .font(.caption.weight(group.isFocused ? .semibold : .medium))
                    .lineLimit(1)
                    .foregroundStyle(group.isFocused ? .primary : .secondary)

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
                        .foregroundStyle(ObsidianTheme.accentText(for: colorScheme))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string("window_stages.shared_badge_tooltip"))
                    .compactHoverTooltip(L10n.string("window_stages.shared_badge_tooltip"), placement: .top)
                }

                if group.windowCount > 1 {
                    Button {
                        withAnimation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)) {
                            isExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text("\(group.windowCount)")
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .bold))
                        }
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(group.displayName)
                }

                Spacer(minLength: 4)

                Button {
                    onCloseWindow(group.frontmostWindowID)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: ObsidianTheme.iconButtonMinHitSize, height: ObsidianTheme.iconButtonMinHitSize)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(isHovered ? 1 : 0)
                .allowsHitTesting(isHovered)
                .accessibilityLabel(L10n.string("stagesbar.tooltip.close_window", fallback: "Close Window"))
                .compactHoverTooltip(
                    L10n.string("stagesbar.tooltip.close_window", fallback: "Close Window"),
                    placement: .top
                )
            }

            if isExpanded && windows.count > 1 {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(windows) { win in
                        HStack(spacing: 6) {
                            Circle()
                                .fill(win.isFocused ? accent : Color.secondary.opacity(0.4))
                                .frame(width: 5, height: 5)
                            Text(win.title.isEmpty ? group.displayName : win.title)
                                .font(.caption2)
                                .foregroundStyle(win.isFocused ? .primary : .secondary)
                                .lineLimit(1)
                            if win.sharedStageCount > 1 {
                                Button {
                                    stagesPickerWindowID = win.id
                                } label: {
                                    HStack(spacing: 2) {
                                        Image(systemName: "square.on.square")
                                            .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .semibold))
                                        Text("\(win.sharedStageCount)")
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(ObsidianTheme.accentText(for: colorScheme))
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 1)
                                    .background(accent.opacity(0.14), in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(L10n.string("window_stages.shared_badge_tooltip"))
                                .compactHoverTooltip(
                                    L10n.string("window_stages.shared_badge_tooltip"),
                                    placement: .top
                                )
                            }
                            Spacer(minLength: 4)
                            Button {
                                onCloseWindow(win.id)
                            } label: {
                                Image(systemName: "xmark")
                                    .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .bold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: ObsidianTheme.iconButtonMinHitSize, height: ObsidianTheme.iconButtonMinHitSize)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.string("stagesbar.tooltip.close_window", fallback: "Close Window"))
                        }
                        .padding(.leading, 24)
                        .padding(.vertical, 2)
                        .contentShape(Rectangle())
                        .onTapGesture {
                            onFocusWindow(win.id)
                        }
                        .contextMenu {
                            Button(L10n.string("window_behavior.menu_item", fallback: "Window Behavior…")) {
                                onWindowBehavior(win.id)
                            }
                            if allStages.count > 1 {
                                Button(L10n.string("window_stages.menu_item")) {
                                    stagesPickerWindowID = win.id
                                }
                                if assignedStagesProvider(win.id).count >= 2 {
                                    Button(L10n.string("window_stages.remove_from_this_stage")) {
                                        onRemoveWindowFromStage(win.id, stageID)
                                    }
                                }
                            }
                            Button(L10n.string("stagesbar.tooltip.close_window", fallback: "Close Window"), role: .destructive) {
                                onCloseWindow(win.id)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                .fill(
                    group.isFocused
                        ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.18)
                        : (isHovered ? Color.primary.opacity(0.10) : Color.primary.opacity(0.06))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                .strokeBorder(
                    group.isFocused
                        ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.45)
                        : (isHovered ? Color.primary.opacity(0.14) : Color.clear),
                    lineWidth: 1
                )
        )
        .contentShape(Rectangle())
        .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: isHovered)
        .onHover { isHovered = $0 }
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
                let resolvedTitle = windows.first(where: { $0.id == pickerWID })?.title
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .nilIfEmpty ?? group.displayName
                WindowStagesPickerView(
                    windowTitle: resolvedTitle,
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

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private struct StageAppTileView: View {
    let group: StageCardAppGroup
    let stageID: StageID
    let isHorizontal: Bool
    let thumbnail: CGImage?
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
        VStack(spacing: 4) {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                if let cgImage = thumbnail {
                    Image(decorative: cgImage, scale: 1.0)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                } else {
                    StageAppIconView(group: group, size: 20)
                }
            }
            .frame(height: isHorizontal ? 44 : 52)
            .overlay(alignment: .topTrailing) {
                Button {
                    onCloseWindow(group.frontmostWindowID)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .bold))
                        .foregroundStyle(.secondary)
                        .frame(width: ObsidianTheme.iconButtonMinHitSize, height: ObsidianTheme.iconButtonMinHitSize)
                        .background(Color.primary.opacity(0.08), in: Circle())
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(isHovered ? 1 : 0)
                .allowsHitTesting(isHovered)
                .accessibilityLabel(L10n.string("stagesbar.tooltip.close_window", fallback: "Close Window"))
                .compactHoverTooltip(
                    L10n.string("stagesbar.tooltip.close_window", fallback: "Close Window"),
                    placement: .top
                )
                .padding(2)
            }
            .overlay(alignment: .bottomLeading) {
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
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.90), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.string("window_stages.shared_badge_tooltip"))
                    .compactHoverTooltip(L10n.string("window_stages.shared_badge_tooltip"), placement: .top)
                    .padding(3)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if group.windowCount > 1 {
                    GlassStatusBadge("\(group.windowCount)", tone: .neutral, compact: true)
                        .padding(3)
                }
            }

            HStack(spacing: 4) {
                StageAppIconView(group: group, size: 12)
                Text(group.displayName)
                    .font(.caption2.weight(group.isFocused ? .semibold : .regular))
                    .lineLimit(1)
                    .foregroundStyle(group.isFocused ? .primary : .secondary)
            }
        }
        .padding(4)
        .background(
            RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                .fill(
                    group.isFocused
                        ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.18)
                        : (isHovered ? Color.primary.opacity(0.10) : Color.primary.opacity(0.06))
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                .strokeBorder(
                    group.isFocused
                        ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.45)
                        : (isHovered ? Color.primary.opacity(0.14) : Color.clear),
                    lineWidth: 1
                )
        )
        .contentShape(Rectangle())
        .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: isHovered)
        .onHover { isHovered = $0 }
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
    let onBegin: () -> UUID
    let onEnd: (UUID) -> Void

    @State private var dragToken: UUID?

    var body: some View {
        Label(name, systemImage: "square.stack.3d.up")
            .padding(6)
            .onAppear {
                dragToken = onBegin()
            }
            .onDisappear {
                if let token = dragToken {
                    onEnd(token)
                    dragToken = nil
                }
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
                    onEnd(token)
                    dragToken = nil
                }
            }
    }
}

private struct StageAppCollageCell: View {
    let group: StageCardAppGroup
    let stageID: StageID
    let isHorizontal: Bool
    let thumbnail: CGImage?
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
        let cellHeight: CGFloat = isHorizontal ? 38 : 44
        let badgeIconSize: CGFloat = 10
        ZStack {
            RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                .fill(Color.primary.opacity(0.08))
            if let cgImage = thumbnail {
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous))
            } else {
                StageAppIconView(group: group, size: isHorizontal ? 18 : 20)
            }
        }
        .frame(height: cellHeight)
        .clipShape(RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            HStack(spacing: 2.5) {
                StageAppIconView(group: group, size: badgeIconSize)
                Text(group.displayName)
                    .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: group.isFocused ? .semibold : .medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 1.5)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(3)
        }
        .overlay(alignment: .topTrailing) {
            Button {
                onCloseWindow(group.frontmostWindowID)
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .bold))
                    .foregroundStyle(.secondary)
                    .frame(width: ObsidianTheme.iconButtonMinHitSize, height: ObsidianTheme.iconButtonMinHitSize)
                    .background(.ultraThinMaterial, in: Circle())
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .opacity(isHovered ? 1 : 0)
            .allowsHitTesting(isHovered)
            .accessibilityLabel(L10n.string("stagesbar.tooltip.close_window", fallback: "Close Window"))
            .compactHoverTooltip(
                L10n.string("stagesbar.tooltip.close_window", fallback: "Close Window"),
                placement: .top
            )
            .padding(2)
        }
        .overlay(
            RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                .strokeBorder(
                    group.isFocused
                        ? accent.opacity(0.70)
                        : (isHovered ? Color.primary.opacity(0.22) : Color.primary.opacity(0.10)),
                    lineWidth: group.isFocused ? ObsidianTheme.activeBorderWidth : 0.75
                )
        )
        .contentShape(Rectangle())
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

private struct StageAppCollageOverflowCell: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isHorizontal: Bool
    let extraGroups: [StageCardAppGroup]
    let onActivateStage: () -> Void
    @State private var isHovered = false

    var body: some View {
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        let overflowLabel = "+\(extraGroups.count)"
        VStack(spacing: 3) {
            Text(overflowLabel)
                .font(.system(size: ObsidianTheme.hudLabelFontSize, weight: .bold, design: .rounded))
                .foregroundStyle(.primary)

            HStack(spacing: -3) {
                ForEach(extraGroups.prefix(3)) { group in
                    StageAppIconView(group: group, size: 11)
                        .background(Circle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.65)))
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: isHorizontal ? 38 : 44)
        .background(
            RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                .fill(isHovered ? accent.opacity(0.16) : Color.primary.opacity(0.08))
        )
        .overlay(
            RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                .strokeBorder(
                    isHovered ? accent.opacity(0.45) : Color.primary.opacity(0.12),
                    lineWidth: 0.75
                )
        )
        .contentShape(Rectangle())
        .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: isHovered)
        .onHover { isHovered = $0 }
        .compactHoverTooltip(extraGroups.map(\.displayName).joined(separator: ", "), placement: .top)
        .onTapGesture(perform: onActivateStage)
    }
}
