import AppKit
import OpenStagePersistence
import CoreGraphics
import SwiftUI

@MainActor
private enum SwitcherAppIconCache {
    private static var iconByPath: [String: NSImage] = [:]
    private static var iconByBundleID: [String: NSImage] = [:]
    private static var missingBundleIDs: Set<String> = []

    static func icon(forFile path: String) -> NSImage {
        if let cached = iconByPath[path] {
            return cached
        }
        let image = NSWorkspace.shared.icon(forFile: path)
        if iconByPath.count > 256 {
            iconByPath.removeAll()
        }
        iconByPath[path] = image
        return image
    }

    static func icon(forBundleIdentifier bundleIdentifier: String?) -> NSImage? {
        guard let bundleIdentifier, !bundleIdentifier.isEmpty else { return nil }
        if let cached = iconByBundleID[bundleIdentifier] {
            return cached
        }
        if missingBundleIDs.contains(bundleIdentifier) {
            return nil
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleIdentifier) else {
            missingBundleIDs.insert(bundleIdentifier)
            return nil
        }
        let image = icon(forFile: url.path)
        if iconByBundleID.count > 256 {
            iconByBundleID.removeAll()
        }
        iconByBundleID[bundleIdentifier] = image
        return image
    }
}

/// Glass Window Switcher UI supporting Grid & List layouts, Stage grouping, live SCK thumbnails
/// (with graceful app-icon placeholder fallback), highlighted fuzzy search, and quick close.
public struct SwitcherView: View {
    @Bindable public var viewModel: SwitcherViewModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @FocusState private var isSearchFieldFocused: Bool
    @State private var isSearchTextFieldMounted: Bool = false
    @State private var languageRevision: UInt64 = 0
    @Namespace private var selectionNamespace

    public init(viewModel: SwitcherViewModel) {
        self.viewModel = viewModel
    }

    private var adaptivePanelOpacity: Double {
        let clamped = min(max(0.0, viewModel.backgroundTint), 1.0)
        let base = colorScheme == .dark ? 0.86 : 0.90
        return min(0.98, base + clamped * 0.12)
    }

    private var footerOverlayTint: Color {
        ObsidianTheme.primaryAccent(for: colorScheme)
    }

    public var body: some View {
        let _ = languageRevision
        VStack(spacing: 12) {
            headerToolbar

            if !viewModel.hasScreenRecordingPermission {
                permissionFallbackBanner
            }

            if viewModel.flattenedItems.isEmpty && viewModel.appResults.isEmpty {
                emptyStateView
            } else if viewModel.layoutMode == .listPreview {
                let selectedItem = viewModel.selectedItemKey.flatMap { key in
                    viewModel.flattenedItems.first(where: { $0.selectionKey == key })
                } ?? viewModel.flattenedItems.first(where: { $0.windowID == viewModel.selectedWindowID })
                HStack(spacing: 12) {
                    windowCollectionView
                        .frame(minWidth: 250, idealWidth: 280, maxWidth: 310)
                    Divider()
                        .opacity(0.4)
                    SwitcherListPreviewPane(
                        selectedItem: selectedItem,
                        thumbnail: selectedItem.flatMap { viewModel.thumbnails[$0.windowID] },
                        browserTabsState: viewModel.selectedBrowserTabsState,
                        onCommit: { viewModel.commitSelection() },
                        onBringToActiveStage: { viewModel.bringSelectedWindowToActiveStage() },
                        onCloseWindow: {
                            if let wid = selectedItem?.windowID {
                                viewModel.closeWindow(wid)
                            }
                        },
                        onActivateBrowserTab: { tab in
                            viewModel.activateBrowserTab(tab)
                        },
                        onOpenAutomationSettings: {
                            viewModel.openAutomationSettings()
                        }
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                windowCollectionView
            }

            footerBar
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(footerOverlayTint)
        .obsidianPanelChrome(cornerRadius: ObsidianTheme.panelCornerRadius, opacity: adaptivePanelOpacity)
        .onContinuousHover { phase in
            if case .active = phase {
                viewModel.controller?.handlePointerMoved(globalAppKitPoint: NSEvent.mouseLocation)
            }
        }
        .onAppear {
            if viewModel.isInteractiveMode {
                focusSearchFieldAndMoveCaretToEndIfNeeded()
            }
        }
        .onChange(of: viewModel.searchFocusGeneration) { _, _ in
            if viewModel.isInteractiveMode {
                focusSearchFieldAndMoveCaretToEndIfNeeded()
            }
        }
        .onChange(of: viewModel.isInteractiveMode) { _, isInteractive in
            if isInteractive {
                focusSearchFieldAndMoveCaretToEndIfNeeded()
            } else {
                isSearchTextFieldMounted = false
                if isSearchFieldFocused {
                    isSearchFieldFocused = false
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: L10n.languageDidChangeNotification)) { _ in
            languageRevision &+= 1
        }
    }

    @ViewBuilder
    private var footerBar: some View {
        let selectedItem = viewModel.selectedItemKey.flatMap { key in
            viewModel.flattenedItems.first(where: { $0.selectionKey == key })
        } ?? viewModel.flattenedItems.first(where: { $0.windowID == viewModel.selectedWindowID })
        let canBring = selectedItem.map { !$0.isInActiveStage } ?? false
        SwitcherFooterView(
            isKeepOpenPinned: viewModel.isKeepOpenPinned,
            canBringToActiveStage: canBring,
            showsOptionKeepOpenHint: viewModel.showsOptionKeepOpenHint,
            onBringToActiveStage: { viewModel.bringSelectedWindowToActiveStage() },
            onToggleKeepOpen: { viewModel.toggleKeepOpenPinned() }
        )
        .clipShape(RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous))
    }

    private var headerToolbar: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                if viewModel.isInteractiveMode {
                    TextField(
                        L10n.string("switcher.search_placeholder"),
                        text: Binding(
                            get: { viewModel.searchQuery },
                            set: { viewModel.setSearchQuery($0) }
                        )
                    )
                    .textFieldStyle(.plain)
                    .focused($isSearchFieldFocused)
                    .onAppear {
                        isSearchTextFieldMounted = true
                        DispatchQueue.main.async {
                            guard viewModel.isInteractiveMode, isSearchTextFieldMounted else { return }
                            focusSearchFieldAndMoveCaretToEndIfNeeded()
                        }
                    }
                    .onDisappear {
                        isSearchTextFieldMounted = false
                    }
                    .onChange(of: isSearchFieldFocused) { _, focused in
                        if focused {
                            collapseSearchFieldSelectAllIfNeeded(moveAnyCaretToEnd: false)
                        }
                    }
                } else {
                    Text(L10n.string("switcher.search_placeholder"))
                        .foregroundStyle(Color(nsColor: .placeholderTextColor))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if !viewModel.searchQuery.isEmpty {
                    Button {
                        viewModel.setSearchQuery("")
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .compactHoverTooltip(
                        L10n.string("switcher.action.clear_search", fallback: "Clear Search"),
                        placement: .bottom
                    )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                    .fill(ObsidianTheme.wellBackground(for: colorScheme))
                    .overlay(
                        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                            .strokeBorder(
                                (viewModel.isInteractiveMode && isSearchFieldFocused)
                                    ? ObsidianTheme.primaryAccent(for: colorScheme)
                                    : ObsidianTheme.border(for: colorScheme),
                                lineWidth: (viewModel.isInteractiveMode && isSearchFieldFocused) ? 1.25 : ObsidianTheme.borderWidth
                            )
                    )
            )
            .contentShape(Rectangle())
            .simultaneousGesture(
                TapGesture().onEnded {
                    guard !viewModel.isInteractiveMode || (!isSearchFieldFocused && resolvedSearchTextView() == nil) else {
                        return
                    }
                    if !viewModel.isInteractiveMode {
                        viewModel.activateInteractiveSearch()
                    }
                    focusSearchFieldAndMoveCaretToEndIfNeeded()
                }
            )

            Picker(
                L10n.string("settings.switcher.layout_mode", fallback: "Layout Mode"),
                selection: Binding(
                    get: { viewModel.layoutMode },
                    set: { viewModel.setLayoutMode($0) }
                )
            ) {
                Image(systemName: "square.grid.2x2").tag(SwitcherLayoutMode.grid)
                Image(systemName: "list.bullet").tag(SwitcherLayoutMode.list)
                Image(systemName: "sidebar.right").tag(SwitcherLayoutMode.listPreview)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(width: 84)
            .compactHoverTooltip(
                L10n.string("settings.switcher.layout_mode", fallback: "Layout Mode"),
                placement: .bottom
            )

            Picker(
                L10n.string("settings.switcher.grouping_mode", fallback: "Grouping"),
                selection: Binding(
                    get: { viewModel.groupingMode },
                    set: { viewModel.setGroupingMode($0) }
                )
            ) {
                Text(L10n.string("switcher.group.stages", fallback: "Stage")).tag(SwitcherGroupingMode.byStage)
                Text(L10n.string("switcher.group.apps", fallback: "App")).tag(SwitcherGroupingMode.byApp)
                Text(L10n.string("switcher.group.displays", fallback: "Display")).tag(SwitcherGroupingMode.byDisplay)
                Text(L10n.string("switcher.group.all", fallback: "All")).tag(SwitcherGroupingMode.ungrouped)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .frame(minWidth: 210)
            .fixedSize()
            .compactHoverTooltip(
                L10n.string("switcher.grouping.tooltip", fallback: "Grouping (⌘⌥G)"),
                placement: .bottom
            )

            Menu {
                ForEach(SwitcherSortOrder.allCases, id: \.self) { order in
                    Button {
                        viewModel.setSortOrder(order)
                    } label: {
                        HStack {
                            Text(sortOrderLabel(order))
                            if viewModel.sortOrder == order {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "arrow.up.arrow.down.circle")
                    .font(.system(size: ObsidianTheme.hudTitleFontSize))
            }
            .menuStyle(.borderlessButton)
            .frame(width: 28, height: 28)
            .accessibilityLabel(L10n.string("settings.switcher.sort_order", fallback: "Sort Order"))
            .compactHoverTooltip(
                L10n.string("settings.switcher.sort_order", fallback: "Sort Order"),
                placement: .bottom
            )
        }
    }

    private var permissionFallbackBanner: some View {
        GlassBanner(
            tone: .warning,
            iconName: "eye.slash",
            message: L10n.string("switcher.screen_recording_banner"),
            cornerRadius: 10
        ) {
            Button(L10n.string("onboarding.action.grant")) {
                viewModel.requestScreenRecordingPermission()
            }
            .controlSize(.small)
            .buttonStyle(.borderedProminent)
        }
    }

    private var emptyStateView: some View {
        VStack(spacing: 8) {
            Image(systemName: "macwindow.on.rectangle")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text(
                viewModel.searchQuery.isEmpty
                    ? L10n.string("switcher.empty.no_windows", fallback: "No open windows")
                    : String(
                        format: L10n.string("switcher.empty.no_matches_format", fallback: "No windows matching “%@”"),
                        viewModel.searchQuery
                    )
            )
                .font(.headline)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var windowCollectionView: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(viewModel.groups) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            if viewModel.groupingMode != .ungrouped {
                                stageGroupHeader(group)
                            }

                            if viewModel.layoutMode == .grid {
                                let columns = Array(
                                    repeating: GridItem(.flexible(minimum: 150, maximum: 260), spacing: 12),
                                    count: max(1, viewModel.gridColumns)
                                )
                                LazyVGrid(columns: columns, spacing: 12) {
                                    ForEach(group.items) { item in
                                        SwitcherGridCardView(
                                            item: item,
                                            thumbnail: viewModel.thumbnails[item.windowID],
                                            isSelected: viewModel.selectedItemKey == item.selectionKey,
                                            selectionNamespace: selectionNamespace,
                                            onHoverSelect: {
                                                viewModel.controller?.handlePointerMoved(globalAppKitPoint: NSEvent.mouseLocation)
                                                viewModel.selectItemFromHover(item.selectionKey)
                                            },
                                            onSelectAndCommit: {
                                                viewModel.selectItem(item.selectionKey)
                                                viewModel.commitSelection()
                                            },
                                            onClose: {
                                                viewModel.closeWindow(item.windowID)
                                            }
                                        )
                                        .id(item.selectionKey)
                                    }
                                }
                            } else {
                                LazyVStack(spacing: 6) {
                                    ForEach(group.items) { item in
                                        SwitcherListRowView(
                                            item: item,
                                            thumbnail: viewModel.thumbnails[item.windowID],
                                            isSelected: viewModel.selectedItemKey == item.selectionKey,
                                            selectionNamespace: selectionNamespace,
                                            onHoverSelect: {
                                                viewModel.controller?.handlePointerMoved(globalAppKitPoint: NSEvent.mouseLocation)
                                                viewModel.selectItemFromHover(item.selectionKey)
                                            },
                                            onSelectAndCommit: {
                                                viewModel.selectItem(item.selectionKey)
                                                viewModel.commitSelection()
                                            },
                                            onClose: {
                                                viewModel.closeWindow(item.windowID)
                                            }
                                        )
                                        .id(item.selectionKey)
                                    }
                                }
                            }
                        }
                    }

                    if !viewModel.appResults.isEmpty {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                let targetStageTitle = viewModel.activeStageName.isEmpty
                                    ? L10n.string("switcher.unassigned_stage", fallback: "Stage")
                                    : viewModel.activeStageName
                                Text(
                                    String(
                                        format: L10n.string("switcher.section.open_in_stage_format", fallback: "Open in %@"),
                                        targetStageTitle
                                    )
                                )
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                Spacer()
                                GlassStatusBadge("\(viewModel.appResults.count)", tone: .neutral, compact: true)
                            }
                            .padding(.horizontal, 4)

                            LazyVStack(spacing: 6) {
                                ForEach(viewModel.appResults) { app in
                                    SwitcherAppRowView(
                                        app: app,
                                        isSelected: viewModel.selectedAppBundleID == app.bundleIdentifier,
                                        selectionNamespace: selectionNamespace,
                                        onHoverSelect: {
                                            viewModel.controller?.handlePointerMoved(globalAppKitPoint: NSEvent.mouseLocation)
                                            viewModel.selectAppFromHover(app.bundleIdentifier)
                                        },
                                        onSelectAndLaunch: {
                                            viewModel.selectApp(app.bundleIdentifier)
                                            viewModel.launchApp(app.bundleIdentifier)
                                        }
                                    )
                                    .id("app:\(app.bundleIdentifier)")
                                }
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
                .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: viewModel.selectedItemKey)
                .animation(ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion), value: viewModel.selectedAppBundleID)
            }
            .scrollIndicators(.automatic)
            .onChange(of: viewModel.keyboardSelectionGeneration) { _, _ in
                let scrollAnimation = ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)
                if let key = viewModel.selectedItemKey {
                    withAnimation(scrollAnimation) {
                        proxy.scrollTo(key, anchor: .center)
                    }
                } else if let appID = viewModel.selectedAppBundleID {
                    withAnimation(scrollAnimation) {
                        proxy.scrollTo("app:\(appID)", anchor: .center)
                    }
                }
            }
        }
    }

    private func stageGroupHeader(_ group: SwitcherStageGroup) -> some View {
        HStack(spacing: 6) {
            Text(group.stageName)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            if group.isActiveStage && viewModel.groupingMode == .byStage {
                GlassStatusBadge(
                    L10n.string("settings.stages.active_badge", fallback: "Active"),
                    tone: .info,
                    compact: true
                )
            }
            Spacer()
            Text("\(group.items.count)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 4)
    }

    private func resolvedSearchTextView() -> NSTextView? {
        if let panelTextView = viewModel.activeSearchTextView {
            return panelTextView
        }
        if let switcherPanel = NSApp?.keyWindow as? SwitcherPanel,
           switcherPanel.allowsKeyFocus,
           let keyTextView = switcherPanel.firstResponder as? NSTextView,
           keyTextView.window === switcherPanel {
            return keyTextView
        }
        return nil
    }

    private func focusSearchFieldAndMoveCaretToEndIfNeeded() {
        guard viewModel.isInteractiveMode else { return }
        if isSearchTextFieldMounted && !isSearchFieldFocused {
            isSearchFieldFocused = true
        }
        _ = viewModel.ensureSearchTextFieldFirstResponder()
        collapseSearchFieldSelectAllIfNeeded(moveAnyCaretToEnd: true)
        scheduleFocusRetryIfNeeded(remainingAttempts: 8, generation: viewModel.searchFocusGeneration)
    }

    private func scheduleFocusRetryIfNeeded(remainingAttempts: Int, generation: UInt64) {
        guard remainingAttempts > 0,
              viewModel.isShowing,
              viewModel.isInteractiveMode,
              isSearchTextFieldMounted,
              viewModel.searchFocusGeneration == generation,
              resolvedSearchTextView() == nil else {
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(15)) {
            guard viewModel.isShowing,
                  viewModel.isInteractiveMode,
                  isSearchTextFieldMounted,
                  viewModel.searchFocusGeneration == generation else {
                return
            }
            if !isSearchFieldFocused {
                isSearchFieldFocused = true
            }
            _ = viewModel.ensureSearchTextFieldFirstResponder()
            if resolvedSearchTextView() != nil {
                collapseSearchFieldSelectAllIfNeeded(moveAnyCaretToEnd: true)
            } else {
                scheduleFocusRetryIfNeeded(remainingAttempts: remainingAttempts - 1, generation: generation)
            }
        }
    }

    private func collapseSearchFieldSelectAllIfNeeded(moveAnyCaretToEnd: Bool) {
        let querySnapshot = viewModel.searchQuery
        guard !querySnapshot.isEmpty else { return }
        if let immediateTextView = resolvedSearchTextView() {
            SwitcherController.collapseSelectAllIfNeeded(
                in: immediateTextView,
                moveAnyCaretToEnd: moveAnyCaretToEnd
            )
        }
        DispatchQueue.main.async {
            guard viewModel.isInteractiveMode,
                  let textView = resolvedSearchTextView() else {
                return
            }
            SwitcherController.collapseSelectAllIfNeeded(
                in: textView,
                moveAnyCaretToEnd: moveAnyCaretToEnd
            )
        }
    }

    private func sortOrderLabel(_ order: SwitcherSortOrder) -> String {
        switch order {
        case .mru:
            return L10n.string("settings.switcher.sort.mru", fallback: "Most Recently Used")
        case .stageOrder:
            return L10n.string("settings.switcher.sort.stage_order", fallback: "Stage Order")
        case .appName:
            return L10n.string("settings.switcher.sort.app_name", fallback: "App Name")
        case .windowTitle:
            return L10n.string("settings.switcher.sort.window_title", fallback: "Window Title")
        }
    }
}

private struct SwitcherSelectableChromeModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let cornerRadius: CGFloat
    let isSelected: Bool
    let isHovered: Bool
    let idleFillOpacity: Double
    let hoverFillOpacity: Double
    let idleBorderOpacity: Double
    let hoverBorderOpacity: Double
    let selectedBorderWidth: CGFloat
    let selectedShadowOpacity: Double
    let selectedShadowRadius: CGFloat
    let hoverShadowRadius: CGFloat
    let idleShadowOpacity: Double
    let idleShadowRadius: CGFloat
    let applyHoverScale: Bool
    let selectionNamespace: Namespace.ID

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        let baseFill = isHovered
            ? ObsidianTheme.elevatedBackground(for: colorScheme)
            : ObsidianTheme.cardBackground(for: colorScheme)
        let baseBorder = isHovered
            ? ObsidianTheme.strongBorder(for: colorScheme)
            : ObsidianTheme.border(for: colorScheme)
        let shadowColor: Color = isSelected
            ? accent.opacity(selectedShadowOpacity)
            : Color.black.opacity(isHovered ? 0.18 : idleShadowOpacity)
        let shadowRadius: CGFloat = isSelected
            ? min(selectedShadowRadius, 5)
            : (isHovered ? min(hoverShadowRadius, 3) : idleShadowRadius)
        let shadowY: CGFloat = (isSelected || isHovered) ? 1 : (idleShadowRadius > 0 ? 1 : 0)
        let scaleValue: CGFloat = (applyHoverScale && !reduceMotion)
            ? (isSelected ? 1.01 : (isHovered ? 1.005 : 1.0))
            : 1.0
        let transition = ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)

        return content
            .background(shape.fill(baseFill))
            .background(selectionFillLayer(shape: shape, accent: accent))
            .overlay(shape.strokeBorder(baseBorder, lineWidth: ObsidianTheme.borderWidth))
            .overlay(selectionBorderLayer(shape: shape, accent: accent))
            .shadow(color: shadowColor, radius: shadowRadius, x: 0, y: shadowY)
            .scaleEffect(scaleValue)
            .contentShape(shape)
            .animation(transition, value: isHovered)
            .animation(transition, value: isSelected)
    }

    @ViewBuilder
    private func selectionFillLayer(shape: RoundedRectangle, accent: Color) -> some View {
        if isSelected {
            shape
                .fill(accent.opacity(colorScheme == .dark ? 0.18 : 0.12))
                .matchedGeometryEffect(id: "switcherSelectionFill", in: selectionNamespace)
        }
    }

    @ViewBuilder
    private func selectionBorderLayer(shape: RoundedRectangle, accent: Color) -> some View {
        if isSelected {
            shape
                .strokeBorder(accent, lineWidth: selectedBorderWidth)
                .matchedGeometryEffect(id: "switcherSelectionBorder", in: selectionNamespace)
        }
    }
}

private struct SwitcherGridCardView: View {
    let item: SwitcherWindowItem
    let thumbnail: CGImage?
    let isSelected: Bool
    let selectionNamespace: Namespace.ID
    let onHoverSelect: () -> Void
    let onSelectAndCommit: () -> Void
    let onClose: () -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                SwitcherThumbnailView(item: item, thumbnail: thumbnail, iconSize: 34)
                    .frame(height: 108)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous))

                if item.needsAttention {
                    GlassStatusBadge(
                        L10n.string("switcher.badge.needs_attention", fallback: "Needs attention"),
                        tone: .warning,
                        compact: true
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(6)
                }

                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.9), .black.opacity(0.45))
                }
                .buttonStyle(.plain)
                .opacity(isHovered || isSelected ? 1 : 0)
                .allowsHitTesting(isHovered || isSelected)
                .compactHoverTooltip(
                    L10n.string("stagesbar.tooltip.close_window", fallback: "Close Window"),
                    placement: .top
                )
                .padding(6)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(FuzzyMatcher.highlightedAttributedString(item.appName, matchedIndices: item.matchedAppIndices))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)

                Text(FuzzyMatcher.highlightedAttributedString(item.displayTitle, matchedIndices: item.matchedTitleIndices))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(8)
        .modifier(
            SwitcherSelectableChromeModifier(
                cornerRadius: ObsidianTheme.cardCornerRadius,
                isSelected: isSelected,
                isHovered: isHovered,
                idleFillOpacity: 0.06,
                hoverFillOpacity: 0.10,
                idleBorderOpacity: 0.12,
                hoverBorderOpacity: 0.22,
                selectedBorderWidth: ObsidianTheme.activeBorderWidth,
                selectedShadowOpacity: 0.28,
                selectedShadowRadius: 5,
                hoverShadowRadius: 3,
                idleShadowOpacity: 0.05,
                idleShadowRadius: 2,
                applyHoverScale: true,
                selectionNamespace: selectionNamespace
            )
        )
        .onHover { hovering in
            isHovered = hovering
            if hovering { onHoverSelect() }
        }
        .onTapGesture(perform: onSelectAndCommit)
    }
}

private struct SwitcherListRowView: View {
    let item: SwitcherWindowItem
    let thumbnail: CGImage?
    let isSelected: Bool
    let selectionNamespace: Namespace.ID
    let onHoverSelect: () -> Void
    let onSelectAndCommit: () -> Void
    let onClose: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            SwitcherThumbnailView(item: item, thumbnail: thumbnail, iconSize: 24)
                .frame(width: 56, height: 38)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(FuzzyMatcher.highlightedAttributedString(item.appName, matchedIndices: item.matchedAppIndices))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)

                    if item.needsAttention {
                        GlassStatusBadge(
                            L10n.string("switcher.badge.needs_attention", fallback: "Needs attention"),
                            tone: .warning,
                            compact: true
                        )
                    }
                    if item.isMinimized {
                        GlassStatusBadge(
                            L10n.string("switcher.badge.minimized", fallback: "Minimized"),
                            tone: .neutral,
                            compact: true
                        )
                    }
                    if item.isFullscreen {
                        GlassStatusBadge(
                            L10n.string("switcher.badge.fullscreen", fallback: "Full Screen"),
                            tone: .info,
                            compact: true
                        )
                    }
                }

                Text(FuzzyMatcher.highlightedAttributedString(item.displayTitle, matchedIndices: item.matchedTitleIndices))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            GlassStatusBadge(item.stageName, tone: item.isInActiveStage ? .info : .neutral, compact: true)

            Button {
                onClose()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .opacity(isHovered || isSelected ? 1 : 0)
            .allowsHitTesting(isHovered || isSelected)
            .compactHoverTooltip(
                L10n.string("stagesbar.tooltip.close_window", fallback: "Close Window"),
                placement: .top
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .modifier(
            SwitcherSelectableChromeModifier(
                cornerRadius: ObsidianTheme.tabCornerRadius,
                isSelected: isSelected,
                isHovered: isHovered,
                idleFillOpacity: 0.05,
                hoverFillOpacity: 0.09,
                idleBorderOpacity: 0.10,
                hoverBorderOpacity: 0.20,
                selectedBorderWidth: ObsidianTheme.activeBorderWidth,
                selectedShadowOpacity: 0.24,
                selectedShadowRadius: 5,
                hoverShadowRadius: 0,
                idleShadowOpacity: 0,
                idleShadowRadius: 0,
                applyHoverScale: false,
                selectionNamespace: selectionNamespace
            )
        )
        .onHover { hovering in
            isHovered = hovering
            if hovering { onHoverSelect() }
        }
        .onTapGesture(perform: onSelectAndCommit)
    }
}

private struct SwitcherAppRowView: View {
    @Environment(\.colorScheme) private var colorScheme
    let app: SwitcherAppItem
    let isSelected: Bool
    let selectionNamespace: Namespace.ID
    let onHoverSelect: () -> Void
    let onSelectAndLaunch: () -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            Image(nsImage: SwitcherAppIconCache.icon(forFile: app.bundleURL.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(FuzzyMatcher.highlightedAttributedString(app.name, matchedIndices: app.matchedNameIndices))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(app.bundleIdentifier)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Label(
                L10n.string("switcher.action.launch", fallback: "Launch"),
                systemImage: "arrow.up.forward.app"
            )
                .font(.caption2.weight(.semibold).monospaced())
                .foregroundStyle(isSelected ? ObsidianTheme.accentText(for: colorScheme) : ObsidianTheme.secondaryText(for: colorScheme))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(
                    RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                        .fill(isSelected ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(colorScheme == .dark ? 0.18 : 0.12) : ObsidianTheme.wellBackground(for: colorScheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                                .strokeBorder(isSelected ? ObsidianTheme.primaryAccent(for: colorScheme).opacity(0.65) : ObsidianTheme.border(for: colorScheme), lineWidth: ObsidianTheme.borderWidth)
                        )
                )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .modifier(
            SwitcherSelectableChromeModifier(
                cornerRadius: ObsidianTheme.tabCornerRadius,
                isSelected: isSelected,
                isHovered: isHovered,
                idleFillOpacity: 0.05,
                hoverFillOpacity: 0.09,
                idleBorderOpacity: 0.10,
                hoverBorderOpacity: 0.20,
                selectedBorderWidth: ObsidianTheme.activeBorderWidth,
                selectedShadowOpacity: 0.24,
                selectedShadowRadius: 5,
                hoverShadowRadius: 0,
                idleShadowOpacity: 0,
                idleShadowRadius: 0,
                applyHoverScale: false,
                selectionNamespace: selectionNamespace
            )
        )
        .onHover { hovering in
            isHovered = hovering
            if hovering { onHoverSelect() }
        }
        .onTapGesture(perform: onSelectAndLaunch)
    }
}

private struct SwitcherThumbnailView: View {
    let item: SwitcherWindowItem
    let thumbnail: CGImage?
    let iconSize: CGFloat

    var body: some View {
        if let cgImage = thumbnail {
            ZStack {
                Color.black.opacity(0.16)
                Image(decorative: cgImage, scale: 1.0)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5)
                    )
                    .shadow(color: Color.black.opacity(0.28), radius: 4, x: 0, y: 2)
                    .padding(4)
            }
        } else {
            ZStack {
                LinearGradient(
                    colors: [Color.secondary.opacity(0.22), Color.secondary.opacity(0.10)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                if let appIcon = resolvedAppIcon(bundleIdentifier: item.bundleIdentifier) {
                    Image(nsImage: appIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(width: iconSize, height: iconSize)
                } else {
                    Text(String(item.appName.prefix(2)).uppercased())
                        .font(.system(size: max(12, iconSize * 0.44), weight: .bold, design: .rounded))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func resolvedAppIcon(bundleIdentifier: String?) -> NSImage? {
        SwitcherAppIconCache.icon(forBundleIdentifier: bundleIdentifier)
    }
}
