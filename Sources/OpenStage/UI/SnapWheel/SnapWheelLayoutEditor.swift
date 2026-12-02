import AppKit
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import CoreGraphics
import Foundation
import Observation
import os
import SwiftUI

/// View model backing `SnapWheelLayoutEditorView` with draft editing, constraint validation,
/// live `SnapWheelView` preview, and atomic persistence to `snap-wheel.json`.
@MainActor
@Observable
public final class SnapWheelEditorViewModel {
    public private(set) var draft: SnapWheelConfiguration
    public private(set) var savedSnapshot: SnapWheelConfiguration
    public private(set) var validationErrors: [SnapWheelValidationError] = []
    public var selectedSectorID: UUID?
    public var previewSelection: SnapWheelSelectionState = .deadZone
    public private(set) var lastSaveErrorMessage: String?
    public private(set) var languageRevision: UInt64 = 0

    public var isDirty: Bool {
        draft != savedSnapshot
    }

    public var isValid: Bool {
        validationErrors.isEmpty
    }

    public var selectedSector: SnapWheelSector? {
        guard let selectedSectorID else { return nil }
        return draft.sectors.first(where: { $0.id == selectedSectorID })
    }

    public var availableBentoPresets: [BentoPreset] {
        presetStore?.allPresets() ?? TabbedLayoutPresetStore.builtInPresets
    }

    @ObservationIgnored
    public let configStore: SnapWheelConfigStore
    @ObservationIgnored
    public let presetStore: TabbedLayoutPresetStore?
    @ObservationIgnored
    public let symbolLoader: CustomSymbolLoader
    @ObservationIgnored
    private var previewTrajectory = SnapWheelTrajectoryGuard()

    public init(
        configStore: SnapWheelConfigStore,
        presetStore: TabbedLayoutPresetStore? = nil,
        symbolLoader: CustomSymbolLoader = CustomSymbolLoader()
    ) {
        self.configStore = configStore
        self.presetStore = presetStore
        self.symbolLoader = symbolLoader
        let current = configStore.configuration
        self.draft = current
        self.savedSnapshot = current
        self.selectedSectorID = current.sectors.first?.id
        _ = validate()
    }

    // MARK: - Sector CRUD

    @discardableResult
    public func addSector(
        label: String = "New Action",
        iconName: String? = nil,
        action: SnapWheelActionTarget = .snapZone(.maximize),
        subItems: [SnapWheelSector] = []
    ) -> SnapWheelSector {
        let sector = SnapWheelSector(
            id: UUID(),
            orderIndex: draft.sectors.count,
            label: label,
            iconName: iconName ?? action.defaultSymbolName,
            action: action,
            subItems: subItems
        )
        draft.sectors.append(sector)
        reindexSectors()
        selectedSectorID = sector.id
        _ = validate()
        return sector
    }

    public func removeSector(id: UUID) {
        draft.sectors.removeAll { $0.id == id }
        reindexSectors()
        if selectedSectorID == id {
            selectedSectorID = draft.sectors.first?.id
        }
        _ = validate()
    }

    public func moveSectors(fromOffsets: IndexSet, toOffset: Int) {
        draft.sectors.move(fromOffsets: fromOffsets, toOffset: toOffset)
        reindexSectors()
        _ = validate()
    }

    public func updateSector(
        id: UUID,
        label: String? = nil,
        iconName: String?? = nil,
        action: SnapWheelActionTarget? = nil
    ) {
        guard let idx = draft.sectors.firstIndex(where: { $0.id == id }) else { return }
        let previousAction = draft.sectors[idx].action
        if let label {
            draft.sectors[idx].label = label
        }
        if let iconName {
            draft.sectors[idx].iconName = iconName
        } else if let action {
            let currentIcon = draft.sectors[idx].iconName
            if currentIcon == nil || currentIcon?.isEmpty == true || currentIcon == previousAction.defaultSymbolName {
                draft.sectors[idx].iconName = action.defaultSymbolName
            }
        }
        if let action {
            draft.sectors[idx].action = action
        }
        _ = validate()
    }

    // MARK: - Outer Submenu CRUD

    @discardableResult
    public func addSubItem(
        toSectorID sectorID: UUID,
        label: String = "Sub Action",
        iconName: String? = nil,
        action: SnapWheelActionTarget = .snapZone(.center)
    ) -> SnapWheelSector? {
        guard let idx = draft.sectors.firstIndex(where: { $0.id == sectorID }) else { return nil }
        let sub = SnapWheelSector(
            id: UUID(),
            orderIndex: draft.sectors[idx].subItems.count,
            label: label,
            iconName: iconName ?? action.defaultSymbolName,
            action: action,
            subItems: []
        )
        draft.sectors[idx].subItems.append(sub)
        reindexSubItems(at: idx)
        _ = validate()
        return sub
    }

    public func removeSubItem(sectorID: UUID, subItemID: UUID) {
        guard let idx = draft.sectors.firstIndex(where: { $0.id == sectorID }) else { return }
        draft.sectors[idx].subItems.removeAll { $0.id == subItemID }
        reindexSubItems(at: idx)
        _ = validate()
    }

    public func moveSubItems(inSectorID sectorID: UUID, fromOffsets: IndexSet, toOffset: Int) {
        guard let idx = draft.sectors.firstIndex(where: { $0.id == sectorID }) else { return }
        draft.sectors[idx].subItems.move(fromOffsets: fromOffsets, toOffset: toOffset)
        reindexSubItems(at: idx)
        _ = validate()
    }

    public func updateSubItem(
        sectorID: UUID,
        subItemID: UUID,
        label: String? = nil,
        iconName: String?? = nil,
        action: SnapWheelActionTarget? = nil
    ) {
        guard let sectorIdx = draft.sectors.firstIndex(where: { $0.id == sectorID }),
              let subIdx = draft.sectors[sectorIdx].subItems.firstIndex(where: { $0.id == subItemID }) else {
            return
        }
        let previousAction = draft.sectors[sectorIdx].subItems[subIdx].action
        if let label {
            draft.sectors[sectorIdx].subItems[subIdx].label = label
        }
        if let iconName {
            draft.sectors[sectorIdx].subItems[subIdx].iconName = iconName
        } else if let action {
            let currentIcon = draft.sectors[sectorIdx].subItems[subIdx].iconName
            if currentIcon == nil || currentIcon?.isEmpty == true || currentIcon == previousAction.defaultSymbolName {
                draft.sectors[sectorIdx].subItems[subIdx].iconName = action.defaultSymbolName
            }
        }
        if let action {
            draft.sectors[sectorIdx].subItems[subIdx].action = action
        }
        _ = validate()
    }

    // MARK: - Ring & Behavior Parameters

    public func setRadii(deadZone: CGFloat? = nil, inner: CGFloat? = nil, outer: CGFloat? = nil) {
        if let deadZone { draft.deadZoneRadius = deadZone }
        if let inner { draft.innerRingRadius = inner }
        if let outer { draft.outerRingRadius = outer }
        _ = validate()
    }

    public func setAntiMisfireDwell(_ milliseconds: Int) {
        draft.antiMisfireDwellMilliseconds = milliseconds
        _ = validate()
    }

    public func setEnableHaptics(_ enabled: Bool) {
        draft.enableHaptics = enabled
    }

    public func setTriggerShortcut(_ shortcut: String?) {
        draft.triggerShortcut = shortcut
    }

    // MARK: - Preview

    public func updatePreviewHover(
        localAppKitPoint: CGPoint,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        previewSelection = previewTrajectory.update(
            localAppKitPoint: localAppKitPoint,
            timestamp: timestamp,
            configuration: draft
        )
    }

    public func updatePreviewDeckHover(
        deckLocalPoint: CGPoint,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        let hit = SnapDeckLayoutGeometry.hitTest(
            deckLocalPoint: deckLocalPoint,
            configuration: draft,
            activeSubmenuParent: {
                switch previewSelection {
                case let .innerSector(idx, _, armed) where armed:
                    return .inner(idx)
                case let .outerSubmenu(p, _, _):
                    return .inner(p)
                case let .outerRing(idx, _, armed) where armed:
                    return .outer(idx)
                case let .outerRingSubmenu(p, _, _):
                    return .outer(p)
                default:
                    return nil
                }
            }()
        )
        switch hit {
        case .closeButton, .cancelCenter, .background:
            previewSelection = .deadZone
        case .drawerBridge:
            break
        case let .innerTile(idx):
            guard draft.sectors.indices.contains(idx) else { return }
            let hasSub = !draft.sectors[idx].subItems.isEmpty
            previewSelection = .innerSector(index: idx, enteredAt: timestamp, submenuArmed: hasSub)
        case let .outerTile(idx):
            guard draft.outerSectors.indices.contains(idx) else { return }
            let hasSub = !draft.outerSectors[idx].subItems.isEmpty
            previewSelection = .outerRing(index: idx, enteredAt: timestamp, submenuArmed: hasSub)
        case let .submenuItem(parent, subIdx):
            switch parent {
            case let .inner(parentIdx):
                previewSelection = .outerSubmenu(parentIndex: parentIdx, subIndex: subIdx, lockedAt: timestamp)
            case let .outer(parentIdx):
                previewSelection = .outerRingSubmenu(parentIndex: parentIdx, subIndex: subIdx, lockedAt: timestamp)
            }
        }
    }

    public func resetPreviewSelection() {
        previewTrajectory.reset()
        previewSelection = .deadZone
    }

    // MARK: - Validation, Save, Revert, Reset

    @discardableResult
    public func validate() -> Bool {
        validationErrors = draft.validate()
        return validationErrors.isEmpty
    }

    public func save() throws {
        lastSaveErrorMessage = nil
        guard validate() else {
            let error = SnapWheelStoreError.validationFailed(validationErrors)
            lastSaveErrorMessage = error.localizedDescription
            throw error
        }
        try configStore.update(draft, persist: true)
        savedSnapshot = draft
    }

    public func revert() {
        draft = savedSnapshot
        lastSaveErrorMessage = nil
        if let selectedSectorID, !draft.sectors.contains(where: { $0.id == selectedSectorID }) {
            self.selectedSectorID = draft.sectors.first?.id
        } else if self.selectedSectorID == nil {
            self.selectedSectorID = draft.sectors.first?.id
        }
        resetPreviewSelection()
        _ = validate()
    }

    public func resetToDefaults(persist: Bool = false) throws {
        draft = .defaultPreset
        selectedSectorID = draft.sectors.first?.id
        resetPreviewSelection()
        _ = validate()
        if persist {
            try save()
        }
    }

    private func reindexSectors() {
        for index in draft.sectors.indices {
            draft.sectors[index].orderIndex = index
        }
    }

    private func reindexSubItems(at sectorIndex: Int) {
        guard draft.sectors.indices.contains(sectorIndex) else { return }
        for index in draft.sectors[sectorIndex].subItems.indices {
            draft.sectors[sectorIndex].subItems[index].orderIndex = index
        }
    }

    public func refreshLocalization() {
        languageRevision &+= 1
    }
}

/// Visual SwiftUI editor for configuring SnapWheel sectors, outer submenus, radii, and haptics.
public struct SnapWheelLayoutEditorView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable public var viewModel: SnapWheelEditorViewModel

    public init(viewModel: SnapWheelEditorViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        let _ = viewModel.languageRevision
        HSplitView {
            leftConfigurationPane
                .frame(minWidth: 320, idealWidth: 380)

            rightPreviewAndDetailPane
                .frame(minWidth: 380, idealWidth: 460)
        }
        .scrollIndicators(.never)
        .padding(16)
        .frame(minWidth: 740, minHeight: 520)
        .onReceive(NotificationCenter.default.publisher(for: L10n.languageDidChangeNotification)) { _ in
            viewModel.refreshLocalization()
        }
    }

    private var leftConfigurationPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(
                    String(
                        format: L10n.string("snapwheel.editor.sectors_header_format", fallback: "SnapDeck Tiles (%d/%d)"),
                        viewModel.draft.sectors.count,
                        SnapWheelConfiguration.maxSectorCount
                    )
                )
                    .font(.headline)
                Spacer()
                Button {
                    _ = viewModel.addSector(label: L10n.string("snapwheel.editor.new_action", fallback: "New Action"))
                } label: {
                    Label(L10n.string("common.add", fallback: "Add"), systemImage: "plus")
                }
                .disabled(viewModel.draft.sectors.count >= SnapWheelConfiguration.maxSectorCount)
            }

            List(selection: Binding(
                get: { viewModel.selectedSectorID },
                set: { viewModel.selectedSectorID = $0 }
            )) {
                ForEach(viewModel.draft.sectors) { sector in
                    HStack(spacing: 8) {
                        SnapWheelView.symbolView(
                            for: sector,
                            symbolLoader: viewModel.symbolLoader,
                            pointSize: 15
                        )
                        .frame(width: 18, height: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(
                                sector.label.isEmpty
                                    ? L10n.string("snapwheel.editor.untitled", fallback: "Untitled")
                                    : sector.localizedLabel()
                            )
                                .font(.body.weight(.medium))
                            Text(
                                String(
                                    format: L10n.string("snapwheel.editor.sector_subtitle_format", fallback: "%@ • %d sub-items"),
                                    L10n.localizedTitle(for: sector.action),
                                    sector.subItems.count
                                )
                            )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(role: .destructive) {
                            viewModel.removeSector(id: sector.id)
                        } label: {
                            Image(systemName: "trash")
                                .frame(
                                    minWidth: ObsidianTheme.iconButtonMinHitSize,
                                    minHeight: ObsidianTheme.iconButtonMinHitSize
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(L10n.string("common.delete", fallback: "Delete"))
                        .disabled(viewModel.draft.sectors.count <= SnapWheelConfiguration.minSectorCount)
                    }
                    .tag(sector.id)
                }
                .onMove { source, destination in
                    viewModel.moveSectors(fromOffsets: source, toOffset: destination)
                }
            }
            .listStyle(.bordered)
            .frame(minHeight: 200)

            GroupBox(L10n.string("snapwheel.editor.wheel_tuning", fallback: "Wheel Tuning")) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(
                        L10n.string("snapwheel.editor.haptic_ticks", fallback: "Haptic Ticks"),
                        isOn: Binding(
                            get: { viewModel.draft.enableHaptics },
                            set: { viewModel.setEnableHaptics($0) }
                        )
                    )

                    HStack {
                        Text(
                            String(
                                format: L10n.string("snapwheel.editor.inner_radius_format", fallback: "Inner Radius: %dpt"),
                                Int(viewModel.draft.innerRingRadius)
                            )
                        )
                        Slider(
                            value: Binding(
                                get: { Double(viewModel.draft.innerRingRadius) },
                                set: { viewModel.setRadii(inner: CGFloat($0)) }
                            ),
                            in: 48...130
                        )
                    }

                    HStack {
                        Text(
                            String(
                                format: L10n.string("snapwheel.editor.outer_radius_format", fallback: "Outer Radius: %dpt"),
                                Int(viewModel.draft.outerRingRadius)
                            )
                        )
                        Slider(
                            value: Binding(
                                get: { Double(viewModel.draft.outerRingRadius) },
                                set: { viewModel.setRadii(outer: CGFloat($0)) }
                            ),
                            in: 110...240
                        )
                    }

                    HStack {
                        Text(
                            String(
                                format: L10n.string("snapwheel.editor.dwell_format", fallback: "Anti-Misfire Dwell: %dms"),
                                viewModel.draft.antiMisfireDwellMilliseconds
                            )
                        )
                        Slider(
                            value: Binding(
                                get: { Double(viewModel.draft.antiMisfireDwellMilliseconds) },
                                set: { viewModel.setAntiMisfireDwell(Int($0.rounded())) }
                            ),
                            in: 0...300
                        )
                    }
                }
                .padding(6)
            }

            if !viewModel.validationErrors.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(viewModel.validationErrors.enumerated()), id: \.offset) { _, error in
                        Text(error.localizedDescription)
                            .font(.caption)
                            .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
                    }
                }
                .padding(8)
                .background(
                    ObsidianTheme.destructive(for: colorScheme).opacity(0.1),
                    in: RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius)
                )
            }

            if let saveError = viewModel.lastSaveErrorMessage, !saveError.isEmpty {
                Text(saveError)
                    .font(.caption)
                    .foregroundStyle(ObsidianTheme.destructive(for: colorScheme))
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        ObsidianTheme.destructive(for: colorScheme).opacity(0.1),
                        in: RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius)
                    )
            }

            HStack {
                Button(L10n.string("snapwheel.editor.reset_defaults", fallback: "Reset Defaults")) {
                    try? viewModel.resetToDefaults(persist: false)
                }
                Spacer()
                Button(L10n.string("snapwheel.editor.revert", fallback: "Revert")) {
                    viewModel.revert()
                }
                .disabled(!viewModel.isDirty)

                Button(L10n.string("common.save", fallback: "Save")) {
                    try? viewModel.save()
                }
                .buttonStyle(.borderedProminent)
                .disabled(!viewModel.isValid || !viewModel.isDirty)
            }
        }
    }

    private var rightPreviewAndDetailPane: some View {
        VStack(spacing: 14) {
            GroupBox(L10n.string("snapwheel.editor.live_preview", fallback: "Live Preview")) {
                let deckSize = SnapDeckLayoutGeometry.deckSize(for: viewModel.draft)
                let previewScale: CGFloat = 0.64
                SnapWheelView(
                    configuration: viewModel.draft,
                    selectionState: viewModel.previewSelection,
                    symbolLoader: viewModel.symbolLoader,
                    onHoverLocalPoint: { point in
                        let deckPoint = CGPoint(
                            x: point.x + deckSize.width * 0.5,
                            y: deckSize.height * 0.5 - point.y
                        )
                        viewModel.updatePreviewDeckHover(deckLocalPoint: deckPoint)
                    },
                    onSelectSector: { newState in
                        viewModel.previewSelection = newState
                        if let idx = newState.activeInnerIndex,
                           viewModel.draft.sectors.indices.contains(idx) {
                            viewModel.selectedSectorID = viewModel.draft.sectors[idx].id
                        }
                    }
                )
                .scaleEffect(previewScale)
                .frame(
                    width: deckSize.width * previewScale,
                    height: deckSize.height * previewScale
                )
                .frame(maxWidth: .infinity)
                .padding(8)
            }

            if let sector = viewModel.selectedSector {
                sectorDetailEditor(sector: sector)
            } else {
                Text(L10n.string("snapwheel.editor.select_sector_hint", fallback: "Select a sector to customize its action and outer submenu."))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    @ViewBuilder
    private func sectorDetailEditor(sector: SnapWheelSector) -> some View {
        GroupBox(
            String(
                format: L10n.string("snapwheel.editor.sector_details_format", fallback: "Sector Details: %@"),
                sector.localizedLabel()
            )
        ) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text(L10n.string("snapwheel.editor.label", fallback: "Label"))
                        .frame(width: 60, alignment: .leading)
                    TextField(
                        L10n.string("snapwheel.editor.sector_label_placeholder", fallback: "Sector Label"),
                        text: Binding(
                            get: { sector.label },
                            set: { viewModel.updateSector(id: sector.id, label: $0) }
                        )
                    )
                }

                HStack {
                    Text(L10n.string("snapwheel.editor.action", fallback: "Action"))
                        .frame(width: 60, alignment: .leading)
                    actionPicker(
                        current: sector.action,
                        allowSubmenuOnly: true,
                        onSelect: { newAction in
                            viewModel.updateSector(id: sector.id, action: newAction)
                        }
                    )
                }

                Divider()

                HStack {
                    Text(
                        String(
                            format: L10n.string("snapwheel.editor.outer_subitems_format", fallback: "Outer Sub-Items (%d/%d)"),
                            sector.subItems.count,
                            SnapWheelConfiguration.maxSubItemCount
                        )
                    )
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    Button {
                        _ = viewModel.addSubItem(
                            toSectorID: sector.id,
                            label: L10n.string("snapwheel.editor.sub_action", fallback: "Sub Action")
                        )
                    } label: {
                        Label(L10n.string("snapwheel.editor.add_subitem", fallback: "Add Sub-Item"), systemImage: "plus")
                    }
                    .disabled(sector.subItems.count >= SnapWheelConfiguration.maxSubItemCount)
                }

                List {
                    ForEach(sector.subItems) { sub in
                        HStack {
                            TextField(
                                L10n.string("snapwheel.editor.label", fallback: "Label"),
                                text: Binding(
                                    get: { sub.label },
                                    set: {
                                        viewModel.updateSubItem(
                                            sectorID: sector.id,
                                            subItemID: sub.id,
                                            label: $0
                                        )
                                    }
                                )
                            )
                            actionPicker(
                                current: sub.action,
                                allowSubmenuOnly: false,
                                onSelect: { newAction in
                                    viewModel.updateSubItem(
                                        sectorID: sector.id,
                                        subItemID: sub.id,
                                        action: newAction
                                    )
                                }
                            )
                            Button(role: .destructive) {
                                viewModel.removeSubItem(sectorID: sector.id, subItemID: sub.id)
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .onMove { source, destination in
                        viewModel.moveSubItems(
                            inSectorID: sector.id,
                            fromOffsets: source,
                            toOffset: destination
                        )
                    }
                }
                .listStyle(.bordered)
                .frame(minHeight: 110)
            }
            .padding(6)
        }
    }

    @ViewBuilder
    private func actionPicker(
        current: SnapWheelActionTarget,
        allowSubmenuOnly: Bool,
        onSelect: @escaping (SnapWheelActionTarget) -> Void
    ) -> some View {
        Menu {
            if allowSubmenuOnly {
                Button(L10n.string("snapwheel.editor.submenu_only", fallback: "Submenu Only")) {
                    onSelect(.submenuOnly)
                }
                Divider()
            }

            Menu(L10n.string("snapwheel.editor.snap_zones_menu", fallback: "Snap Zones (17)")) {
                ForEach(SnapZone.allCases, id: \.self) { zone in
                    Button(L10n.localizedTitle(for: zone)) {
                        onSelect(.snapZone(zone))
                    }
                }
            }

            Button(L10n.localizedTitle(for: .toggleNativeFullscreen)) {
                onSelect(.toggleNativeFullscreen)
            }

            Menu(L10n.string("snapwheel.editor.bento_presets_menu", fallback: "Grid Presets")) {
                ForEach(viewModel.availableBentoPresets) { preset in
                    let localized = L10n.localizedPresetName(id: preset.id, fallbackName: preset.name)
                    Button(localized) {
                        onSelect(.bentoPreset(presetID: preset.id, label: preset.name))
                    }
                }
            }

            Menu(L10n.string("snapwheel.editor.shortcut_actions_menu", fallback: "Shortcut Actions (68)")) {
                ForEach(ShortcutActionCategory.allCases, id: \.self) { category in
                    Menu(L10n.string("shortcut.category.\(category.rawValue)", fallback: category.rawValue)) {
                        ForEach(
                            ShortcutAction.allCases.filter { $0.category == category },
                            id: \.self
                        ) { action in
                            Button(L10n.localizedTitle(for: action)) {
                                onSelect(.shortcut(action))
                            }
                        }
                    }
                }
            }
        } label: {
            Text(L10n.localizedTitle(for: current))
        }
    }
}

private struct SnapWheelEditorPanelBox: @unchecked Sendable {
    let panel: LiquidGlassPanel
}

private struct SnapWheelEditorObserverBox: @unchecked Sendable {
    let observer: NSObjectProtocol
}

private final class SnapWheelEditorTeardownResources: @unchecked Sendable {
    private struct State: Sendable {
        var panel: SnapWheelEditorPanelBox?
        var languageObserver: SnapWheelEditorObserverBox?
        var windowWillCloseObserver: SnapWheelEditorObserverBox?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setPanel(_ panel: LiquidGlassPanel?) {
        lock.withLock { $0.panel = panel.map(SnapWheelEditorPanelBox.init(panel:)) }
    }

    func setLanguageObserver(_ observer: NSObjectProtocol?) -> SnapWheelEditorObserverBox? {
        let wrapped = observer.map(SnapWheelEditorObserverBox.init(observer:))
        return lock.withLock { state in
            let prev = state.languageObserver
            state.languageObserver = wrapped
            return prev
        }
    }

    func setWindowWillCloseObserver(_ observer: NSObjectProtocol?) -> SnapWheelEditorObserverBox? {
        let wrapped = observer.map(SnapWheelEditorObserverBox.init(observer:))
        return lock.withLock { state in
            let prev = state.windowWillCloseObserver
            state.windowWillCloseObserver = wrapped
            return prev
        }
    }

    func takeAll() -> (
        panel: SnapWheelEditorPanelBox?,
        languageObserver: SnapWheelEditorObserverBox?,
        windowWillCloseObserver: SnapWheelEditorObserverBox?
    ) {
        lock.withLock { state in
            let current = (state.panel, state.languageObserver, state.windowWillCloseObserver)
            state = State()
            return current
        }
    }
}

/// Optional panel presenter for displaying `SnapWheelLayoutEditorView` from menu bar or settings.
@MainActor
public final class SnapWheelLayoutEditorPresenter {
    public private(set) var activePanel: LiquidGlassPanel?
    private var activeHostingView: NSHostingView<AnyView>?
    private let forceVisualEffectFallback: Bool
    private let orderPanelsOnScreen: Bool
    private let resources = SnapWheelEditorTeardownResources()

    public init(
        forceVisualEffectFallback: Bool = false,
        orderPanelsOnScreen: Bool = true
    ) {
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.orderPanelsOnScreen = orderPanelsOnScreen
    }

    deinit {
        let taken = resources.takeAll()
        if let observer = taken.languageObserver?.observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let closeObserver = taken.windowWillCloseObserver?.observer {
            NotificationCenter.default.removeObserver(closeObserver)
        }
        if let boxed = taken.panel {
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    boxed.panel.detachContentAndClose()
                    activePanel = nil
                    activeHostingView = nil
                }
            } else {
                Task { @MainActor in
                    boxed.panel.detachContentAndClose()
                }
            }
        }
    }

    @discardableResult
    public func present(viewModel: SnapWheelEditorViewModel) -> LiquidGlassPanel {
        viewModel.refreshLocalization()
        let rootContent = AnyView(
            SnapWheelLayoutEditorView(viewModel: viewModel)
                .environment(\.openStageForceVisualEffectFallback, forceVisualEffectFallback)
        )
        if let existing = activePanel {
            existing.level = .normal
            existing.collectionBehavior = [.moveToActiveSpace]
            existing.title = L10n.string("snapwheel.editor.title", fallback: "SnapDeck Layout Editor")
            if let hosting = activeHostingView {
                hosting.rootView = rootContent
            } else {
                let hostingView = NSHostingView(rootView: rootContent)
                hostingView.sizingOptions = []
                existing.setGlassContent(hostingView)
                activeHostingView = hostingView
            }
            if orderPanelsOnScreen {
                existing.makeKeyAndOrderFront(nil)
            }
            return existing
        }

        let panel = LiquidGlassPanel(
            contentRect: NSRect(x: 200, y: 200, width: 820, height: 580),
            styleMask: [.titled, .closable, .resizable],
            cornerRadius: 14,
            glassStyle: .regular,
            forceVisualEffectFallback: forceVisualEffectFallback
        )
        panel.isReleasedWhenClosed = false
        panel.level = .normal
        panel.collectionBehavior = [.moveToActiveSpace]
        panel.title = L10n.string("snapwheel.editor.title", fallback: "SnapDeck Layout Editor")
        let hostingView = NSHostingView(rootView: rootContent)
        hostingView.sizingOptions = []
        panel.setGlassContent(hostingView)
        panel.center()
        activePanel = panel
        activeHostingView = hostingView
        resources.setPanel(panel)
        let observer = NotificationCenter.default.addObserver(
            forName: L10n.languageDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self, weak viewModel] _ in
            Task { @MainActor [weak self, weak viewModel] in
                self?.activePanel?.title = L10n.string("snapwheel.editor.title", fallback: "SnapDeck Layout Editor")
                viewModel?.refreshLocalization()
            }
        }
        if let stale = resources.setLanguageObserver(observer) {
            NotificationCenter.default.removeObserver(stale.observer)
        }
        let closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.activePanel = nil
                self.activeHostingView = nil
                self.resources.setPanel(nil)
                if let oldClose = self.resources.setWindowWillCloseObserver(nil) {
                    NotificationCenter.default.removeObserver(oldClose.observer)
                }
            }
        }
        if let staleClose = resources.setWindowWillCloseObserver(closeObserver) {
            NotificationCenter.default.removeObserver(staleClose.observer)
        }
        if orderPanelsOnScreen {
            panel.makeKeyAndOrderFront(nil)
        }
        return panel
    }

    public func close() {
        let taken = resources.takeAll()
        if let observer = taken.languageObserver?.observer {
            NotificationCenter.default.removeObserver(observer)
        }
        if let closeObserver = taken.windowWillCloseObserver?.observer {
            NotificationCenter.default.removeObserver(closeObserver)
        }
        if let panel = activePanel ?? taken.panel?.panel {
            activePanel = nil
            activeHostingView = nil
            panel.detachContentAndClose()
        } else {
            activePanel = nil
            activeHostingView = nil
        }
    }
}
