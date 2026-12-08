import AppKit
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import Observation
import SwiftUI

@MainActor
private enum SnapDeckAppIconCache {
    private static let maxCachedIcons = 64
    private static let maxMissingEntries = 128
    private static var icons: [String: NSImage] = [:]
    private static var order: [String] = []
    private static var missingBundleIDs: Set<String> = []

    static func icon(for bundleIdentifier: String?) -> NSImage? {
        guard let raw = bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        if let cached = icons[raw] {
            return cached
        }
        if missingBundleIDs.contains(raw) {
            return nil
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: raw) else {
            if missingBundleIDs.count >= maxMissingEntries {
                missingBundleIDs.removeAll(keepingCapacity: true)
            }
            missingBundleIDs.insert(raw)
            return nil
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        if icons.count >= maxCachedIcons, !order.isEmpty {
            let evicted = order.removeFirst()
            icons.removeValue(forKey: evicted)
        }
        icons[raw] = icon
        order.append(raw)
        return icon
    }
}

/// Splits a `ShortcutKeyCombo` into individual keycap tokens (`["⌃", "⌥", "←"]`) for keycap badges (#15).
public enum SnapWheelCapsuleKeycaps: Sendable {
    public static func tokens(
        for combo: ShortcutKeyCombo,
        translator: any KeyCodeTranslating = LiveUCKeyTranslator()
    ) -> [String] {
        var result: [String] = []
        if combo.modifiers.contains(.function) { result.append("fn") }
        if combo.modifiers.contains(.control) { result.append("⌃") }
        if combo.modifiers.contains(.option) { result.append("⌥") }
        if combo.modifiers.contains(.shift) { result.append("⇧") }
        if combo.modifiers.contains(.command) { result.append("⌘") }

        let keyOnly = ShortcutKeyCombo(keyCode: combo.keyCode, modifiers: [])
        let keyLabel = translator.displayString(for: keyOnly).trimmingCharacters(in: .whitespacesAndNewlines)
        if !keyLabel.isEmpty {
            result.append(keyLabel)
        }
        return result
    }
}

/// View model bridging `SnapWheelView` (rectangular `SnapDeck` UI) to `SnapWheelController`
/// via a weak reference so `LiquidGlassPanel` -> `NSHostingView` -> `SnapWheelView` never retains the controller.
@MainActor
@Observable
public final class SnapWheelViewModel {
    public internal(set) var configuration: SnapWheelConfiguration
    public internal(set) var selectionState: SnapWheelSelectionState = .deadZone
    public internal(set) var hoveredLocalPoint: CGPoint?
    public internal(set) var targetWindowInfo: SnapDeckTargetWindowInfo?
    public internal(set) var activeDeckSubmenuParent: SnapDeckSubmenuParent?
    public internal(set) var pinnedDeckSubmenuParent: SnapDeckSubmenuParent?

    @ObservationIgnored
    internal weak var controller: SnapWheelController?
    @ObservationIgnored
    public var shortcutLookup: ((SnapWheelActionTarget) -> ShortcutKeyCombo?)?

    public init(
        configuration: SnapWheelConfiguration = .defaultPreset,
        controller: SnapWheelController? = nil
    ) {
        self.configuration = configuration
        self.controller = controller
    }

    public func handleLocalPointerMoved(_ point: CGPoint) {
        hoveredLocalPoint = point
        controller?.handlePointerMoved(localAppKitPoint: point)
    }

    public func handleDeckHover(
        at deckLocalPoint: CGPoint,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        if let controller {
            controller.handleDeckLocalPointerMoved(deckLocalPoint: deckLocalPoint, timestamp: timestamp)
            return
        }
        let hit = SnapDeckLayoutGeometry.hitTest(
            deckLocalPoint: deckLocalPoint,
            configuration: configuration,
            activeSubmenuParent: activeDeckSubmenuParent
        )
        applyStandaloneHit(hit, timestamp: timestamp)
    }

    public func selectDeckState(
        _ nextState: SnapWheelSelectionState,
        stickySubmenuParent: SnapDeckSubmenuParent?
    ) {
        if let controller {
            controller.selectDeckState(nextState, stickySubmenuParent: stickySubmenuParent)
        } else {
            selectionState = nextState
            activeDeckSubmenuParent = stickySubmenuParent
        }
    }

    public func commitDeckState(_ nextState: SnapWheelSelectionState) {
        if let controller {
            controller.commitDeckState(nextState)
        } else {
            selectionState = nextState
        }
    }

    public func commitSelection() {
        Task { @MainActor [weak controller] in
            _ = await controller?.commitSelection()
        }
    }

    public func dismiss() {
        controller?.dismiss()
    }

    private func applyStandaloneHit(_ hit: SnapDeckHitResult, timestamp: TimeInterval) {
        switch hit {
        case .closeButton, .cancelCenter, .background:
            selectionState = .deadZone
            if case .cancelCenter = hit {
                activeDeckSubmenuParent = nil
            }
        case .drawerBridge:
            break
        case let .innerTile(idx):
            guard configuration.sectors.indices.contains(idx) else { return }
            let hasSub = !configuration.sectors[idx].subItems.isEmpty
            selectionState = .innerSector(index: idx, enteredAt: timestamp, submenuArmed: hasSub)
            activeDeckSubmenuParent = hasSub ? .inner(idx) : nil
        case let .outerTile(idx):
            guard configuration.outerSectors.indices.contains(idx) else { return }
            let hasSub = !configuration.outerSectors[idx].subItems.isEmpty
            selectionState = .outerRing(index: idx, enteredAt: timestamp, submenuArmed: hasSub)
            activeDeckSubmenuParent = hasSub ? .outer(idx) : nil
        case let .submenuItem(parent, subIdx):
            switch parent {
            case let .inner(parentIdx):
                selectionState = .outerSubmenu(parentIndex: parentIdx, subIndex: subIdx, lockedAt: timestamp)
            case let .outer(parentIdx):
                selectionState = .outerRingSubmenu(parentIndex: parentIdx, subIndex: subIdx, lockedAt: timestamp)
            }
            activeDeckSubmenuParent = parent
        }
    }
}

/// Geometry descriptor for legacy caption capsule placement APIs.
public struct SnapWheelCapsulePlacement: Sendable, Equatable {
    public let centerY: CGFloat
    public let maxWidth: CGFloat
    public let isTopAnchored: Bool
    public let chordWidthAtCapsuleEdge: CGFloat
}

/// Rectangular screen-matrix liquid glass SnapDeck (`快捷面板`) view with live target header,
/// 3×3 spatial snap grid, 2×4 quick action dock, and inline fixed-height submenu drawer.
public struct SnapWheelView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openStageForceVisualEffectFallback) private var envForceVisualEffectFallback
    @State private var languageRevision: UInt64 = 0
    @State private var standaloneSubmenuParent: SnapDeckSubmenuParent?

    public let configuration: SnapWheelConfiguration
    public let selectionState: SnapWheelSelectionState
    public let symbolLoader: CustomSymbolLoader
    public let showsEmbeddedCapsule: Bool
    private let viewModel: SnapWheelViewModel?
    internal let shortcutLookup: ((SnapWheelActionTarget) -> ShortcutKeyCombo?)?
    internal let onHoverLocalPoint: ((CGPoint) -> Void)?
    internal let onSelectSector: ((SnapWheelSelectionState) -> Void)?

    public static let wheelPadding: CGFloat = 32.0
    public typealias SnapWheelCapsulePlacement = OpenStageUI.SnapWheelCapsulePlacement

    public init(
        viewModel: SnapWheelViewModel,
        symbolLoader: CustomSymbolLoader = CustomSymbolLoader(),
        showsEmbeddedCapsule: Bool = true
    ) {
        self.viewModel = viewModel
        self.configuration = viewModel.configuration
        self.selectionState = viewModel.selectionState
        self.symbolLoader = symbolLoader
        self.showsEmbeddedCapsule = showsEmbeddedCapsule
        self.shortcutLookup = viewModel.shortcutLookup
        if viewModel.controller != nil {
            self.onHoverLocalPoint = nil
            self.onSelectSector = nil
        } else {
            self.onHoverLocalPoint = { point in
                viewModel.handleLocalPointerMoved(point)
            }
            self.onSelectSector = { _ in
                viewModel.commitSelection()
            }
        }
    }

    public init(
        configuration: SnapWheelConfiguration,
        selectionState: SnapWheelSelectionState,
        symbolLoader: CustomSymbolLoader = CustomSymbolLoader(),
        showsEmbeddedCapsule: Bool = true,
        shortcutLookup: ((SnapWheelActionTarget) -> ShortcutKeyCombo?)? = nil,
        onHoverLocalPoint: ((CGPoint) -> Void)? = nil,
        onSelectSector: ((SnapWheelSelectionState) -> Void)? = nil
    ) {
        self.viewModel = nil
        self.configuration = configuration
        self.selectionState = selectionState
        self.symbolLoader = symbolLoader
        self.showsEmbeddedCapsule = showsEmbeddedCapsule
        self.shortcutLookup = shortcutLookup
        self.onHoverLocalPoint = onHoverLocalPoint
        self.onSelectSector = onSelectSector
    }

    private var activeConfig: SnapWheelConfiguration {
        viewModel?.configuration ?? configuration
    }

    private var activeSelection: SnapWheelSelectionState {
        viewModel?.selectionState ?? selectionState
    }

    private var effectiveSubmenuParent: SnapDeckSubmenuParent? {
        if let vmParent = viewModel?.activeDeckSubmenuParent {
            return vmParent
        }
        switch activeSelection {
        case let .innerSector(idx, _, armed) where armed:
            if activeConfig.sectors.indices.contains(idx), !activeConfig.sectors[idx].subItems.isEmpty {
                return .inner(idx)
            }
        case let .outerSubmenu(parentIdx, _, _):
            if activeConfig.sectors.indices.contains(parentIdx), !activeConfig.sectors[parentIdx].subItems.isEmpty {
                return .inner(parentIdx)
            }
        case let .outerRing(idx, _, armed) where armed:
            if activeConfig.outerSectors.indices.contains(idx), !activeConfig.outerSectors[idx].subItems.isEmpty {
                return .outer(idx)
            }
        case let .outerRingSubmenu(parentIdx, _, _):
            if activeConfig.outerSectors.indices.contains(parentIdx), !activeConfig.outerSectors[parentIdx].subItems.isEmpty {
                return .outer(parentIdx)
            }
        default:
            break
        }
        return standaloneSubmenuParent
    }

    private var language: AppLanguage? {
        L10n.activeLanguageOverride
    }

    private var accentColor: Color {
        if let palette = activeConfig.customPalette {
            return SnapWheelCustomPalette.color(fromHex: palette.accentHighlightHex, fallback: ObsidianTheme.primaryAccent(for: colorScheme))
        }
        return ObsidianTheme.primaryAccent(for: colorScheme)
    }

    private var accentLabelColor: Color {
        if activeConfig.customPalette != nil {
            return accentColor
        }
        return ObsidianTheme.accentText(for: colorScheme)
    }

    private var obsidianRimGradient: LinearGradient {
        LinearGradient(
            colors: [
                ObsidianTheme.strongBorder(for: colorScheme),
                ObsidianTheme.border(for: colorScheme)
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    public var body: some View {
        let _ = languageRevision
        let config = activeConfig
        let selection = activeSelection
        let submenuParent = effectiveSubmenuParent
        let layout = SnapDeckLayoutGeometry.layout(for: config, activeSubmenuParent: submenuParent)
        let isClassic = config.stylePreset == .classic
        let isHostedLive = viewModel?.controller != nil
        let deckSize = layout.deckSize

        ZStack(alignment: .topLeading) {
            backdropLayer(isClassic: isClassic, isHostedLive: isHostedLive, size: deckSize)

            targetWindowHeader(layout: layout, isClassic: isClassic)

            screenMatrixGrid(layout: layout, config: config, selection: selection, isClassic: isClassic)

            if layout.actionDockRect != nil {
                actionDockGrid(layout: layout, config: config, selection: selection, isClassic: isClassic)
            }

            bottomDrawer(layout: layout, config: config, selection: selection, submenuParent: submenuParent, isClassic: isClassic)
        }
        .frame(width: deckSize.width, height: deckSize.height)
        .clipShape(RoundedRectangle(cornerRadius: SnapDeckLayoutGeometry.cornerRadius, style: .continuous))
        .modifier(
            SnapDeckPointerModifier(
                deckSize: deckSize,
                isInteractiveStandalone: !isHostedLive && (onHoverLocalPoint != nil || onSelectSector != nil || viewModel != nil),
                onHoverDeckLocal: { deckPoint in
                    if let vm = viewModel {
                        vm.handleDeckHover(at: deckPoint)
                    } else if let onHoverLocalPoint {
                        // Map top-left deck coords into legacy center-origin AppKit coords when caller expects polar hover.
                        let legacyPoint = CGPoint(
                            x: deckPoint.x - deckSize.width * 0.5,
                            y: deckSize.height * 0.5 - deckPoint.y
                        )
                        onHoverLocalPoint(legacyPoint)
                    }
                },
                onTapDeckLocal: { deckPoint in
                    let hit = SnapDeckLayoutGeometry.hitTest(
                        deckLocalPoint: deckPoint,
                        configuration: config,
                        activeSubmenuParent: submenuParent
                    )
                    handleStandaloneTap(hit: hit, config: config)
                }
            )
        )
        .onReceive(NotificationCenter.default.publisher(for: L10n.languageDidChangeNotification)) { _ in
            languageRevision &+= 1
        }
    }

    @ViewBuilder
    private func backdropLayer(isClassic: Bool, isHostedLive: Bool, size: CGSize) -> some View {
        let shape = RoundedRectangle(cornerRadius: SnapDeckLayoutGeometry.cornerRadius, style: .continuous)
        let surfaceScheme: ColorScheme = isClassic ? .dark : colorScheme
        if isClassic {
            shape
                .fill(ObsidianTheme.panelBackground(for: .dark, opacity: 0.94))
                .overlay(shape.strokeBorder(ObsidianTheme.border(for: .dark), lineWidth: ObsidianTheme.borderWidth))
                .frame(width: size.width, height: size.height)
        } else if !isHostedLive {
            SystemGlassBackground(
                style: .hud,
                cornerRadius: SnapDeckLayoutGeometry.cornerRadius,
                tintColor: ObsidianTheme.panelTintNSColor,
                forceVisualEffectFallback: envForceVisualEffectFallback
            )
            .clipShape(shape)
            .overlay(shape.fill(ObsidianTheme.panelBackground(for: surfaceScheme, opacity: 0.92)).allowsHitTesting(false))
            .overlay(
                shape
                    .strokeBorder(ObsidianTheme.specularTop(for: surfaceScheme), lineWidth: 0.5)
                    .padding(0.5)
                    .allowsHitTesting(false)
            )
            .overlay(shape.strokeBorder(obsidianRimGradient, lineWidth: ObsidianTheme.borderWidth).allowsHitTesting(false))
            .frame(width: size.width, height: size.height)
        } else {
            shape
                .fill(ObsidianTheme.panelBackground(for: surfaceScheme, opacity: 0.92))
                .overlay(
                    shape
                        .strokeBorder(ObsidianTheme.specularTop(for: surfaceScheme), lineWidth: 0.5)
                        .padding(0.5)
                )
                .overlay(shape.strokeBorder(obsidianRimGradient, lineWidth: ObsidianTheme.borderWidth))
                .allowsHitTesting(false)
                .frame(width: size.width, height: size.height)
        }
    }

    @ViewBuilder
    private func targetWindowHeader(layout: SnapDeckComputedLayout, isClassic: Bool) -> some View {
        let surfaceScheme: ColorScheme = isClassic ? .dark : colorScheme
        let info = viewModel?.targetWindowInfo
        let appIcon = resolvedAppIcon(bundleIdentifier: info?.bundleIdentifier)
        let titleText: String = {
            if let info, !info.appName.isEmpty {
                return info.appName
            }
            return L10n.string("snapdeck.header.no_window", language: language, fallback: "No Active Window")
        }()
        let subtitleText: String = {
            guard let info else { return "" }
            let trimmedTitle = info.windowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmedTitle.isEmpty || trimmedTitle == info.appName {
                return ""
            }
            return trimmedTitle
        }()
        let rect = layout.headerRect

        HStack(spacing: 8) {
            if let appIcon {
                Image(nsImage: appIcon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 20, height: 20)
                    .clipShape(RoundedRectangle(cornerRadius: 4.5, style: .continuous))
            } else {
                Image(systemName: "macwindow")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ObsidianTheme.secondaryText(for: surfaceScheme))
                    .frame(width: 20, height: 20)
            }

            HStack(spacing: 6) {
                Text(L10n.string("snapdeck.header.target_prefix", language: language, fallback: "Target"))
                    .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .semibold, design: .monospaced))
                    .foregroundStyle(ObsidianTheme.secondaryText(for: surfaceScheme))

                Text(titleText)
                    .font(.system(size: ObsidianTheme.hudLabelFontSize, weight: .semibold))
                    .foregroundStyle(ObsidianTheme.primaryText(for: surfaceScheme))
                    .lineLimit(1)

                if !subtitleText.isEmpty {
                    Text(subtitleText)
                        .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .regular))
                        .foregroundStyle(ObsidianTheme.secondaryText(for: surfaceScheme))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if let stageName = info?.stageName, !stageName.isEmpty {
                    Text(stageName)
                        .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .semibold, design: .monospaced))
                        .foregroundStyle(accentLabelColor)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                                .fill(accentColor.opacity(surfaceScheme == .dark ? 0.16 : 0.12))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                                .strokeBorder(accentColor.opacity(0.45), lineWidth: ObsidianTheme.borderWidth)
                        )
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            Text(L10n.string("snapdeck.header.esc_hint", language: language, fallback: "Esc"))
                .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .semibold, design: .monospaced))
                .foregroundStyle(ObsidianTheme.secondaryText(for: surfaceScheme))
                .padding(.horizontal, 6)
                .padding(.vertical, 2.5)
                .background(
                    RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                        .fill(ObsidianTheme.wellBackground(for: surfaceScheme))
                        .overlay(
                            RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                                .strokeBorder(ObsidianTheme.border(for: surfaceScheme), lineWidth: ObsidianTheme.borderWidth)
                        )
                )

            Button {
                viewModel?.dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .semibold))
                    .foregroundStyle(ObsidianTheme.primaryText(for: surfaceScheme))
                    .frame(width: ObsidianTheme.iconButtonMinHitSize, height: ObsidianTheme.iconButtonMinHitSize)
                    .background(
                        RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                            .fill(ObsidianTheme.elevatedBackground(for: surfaceScheme))
                            .overlay(
                                RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
                                    .strokeBorder(ObsidianTheme.border(for: surfaceScheme), lineWidth: ObsidianTheme.borderWidth)
                            )
                    )
            }
            .buttonStyle(.plain)
            .compactHoverTooltip(L10n.string("snapdeck.header.close", language: language, fallback: "Close SnapDeck"), placement: .bottom)
        }
        .padding(.horizontal, 10)
        .frame(width: rect.width, height: rect.height)
        .background(
            RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                .fill(ObsidianTheme.cardBackground(for: surfaceScheme))
                .overlay(
                    RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                        .strokeBorder(ObsidianTheme.border(for: surfaceScheme), lineWidth: ObsidianTheme.borderWidth)
                )
        )
        .position(x: rect.midX, y: rect.midY)
    }

    @ViewBuilder
    private func screenMatrixGrid(
        layout: SnapDeckComputedLayout,
        config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState,
        isClassic: Bool
    ) -> some View {
        let bezelRect = layout.screenGridRect
        let surfaceScheme: ColorScheme = isClassic ? .dark : colorScheme

        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius + 2, style: .continuous)
            .fill(ObsidianTheme.wellBackground(for: surfaceScheme))
            .overlay(
                RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius + 2, style: .continuous)
                    .strokeBorder(ObsidianTheme.border(for: surfaceScheme), lineWidth: ObsidianTheme.borderWidth)
            )
            .frame(width: bezelRect.width, height: bezelRect.height)
            .position(x: bezelRect.midX, y: bezelRect.midY)

        ForEach(Array(config.sectors.enumerated()), id: \.element.id) { index, sector in
            if let tileRect = layout.innerTileRects[index] {
                let isSelected = isInnerTileSelected(index: index, selection: selection)
                let tileState = SnapWheelSelectionState.innerSector(
                    index: index,
                    enteredAt: 0,
                    submenuArmed: !sector.subItems.isEmpty
                )
                deckActionTile(
                    sector: sector,
                    rect: tileRect,
                    isSelected: isSelected,
                    isPinned: viewModel?.pinnedDeckSubmenuParent == .inner(index),
                    isClassic: isClassic,
                    compactStyle: config.sectors.count > 8,
                    onHover: {
                        if let viewModel {
                            viewModel.selectDeckState(
                                tileState,
                                stickySubmenuParent: sector.subItems.isEmpty ? nil : .inner(index)
                            )
                        } else {
                            standaloneSubmenuParent = sector.subItems.isEmpty ? nil : .inner(index)
                        }
                    },
                    onClick: {
                        if let viewModel {
                            viewModel.commitDeckState(tileState)
                        } else {
                            handleStandaloneTap(hit: .innerTile(index), config: config)
                        }
                    }
                )
            }
        }

        let centerRect = layout.centerCancelRect
        let isCenterActive = selection.isDeadZone
        Button {
            if let viewModel {
                viewModel.dismiss()
            } else {
                handleStandaloneTap(hit: .cancelCenter, config: config)
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: isCenterActive ? "xmark.circle.fill" : "xmark.circle")
                    .font(.system(size: ObsidianTheme.hudLabelFontSize, weight: .medium))
                Text(L10n.string("snapdeck.grid.cancel_center", language: language, fallback: "Cancel"))
                    .font(.system(size: ObsidianTheme.hudBodyFontSize, weight: .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(isCenterActive ? ObsidianTheme.primaryText(for: surfaceScheme) : ObsidianTheme.secondaryText(for: surfaceScheme))
            .frame(width: centerRect.width, height: centerRect.height)
            .background(
                RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                    .fill(isCenterActive ? ObsidianTheme.elevatedBackground(for: surfaceScheme) : ObsidianTheme.cardBackground(for: surfaceScheme).opacity(0.65))
                    .overlay(
                        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                            .strokeBorder(
                                isCenterActive ? ObsidianTheme.strongBorder(for: surfaceScheme) : ObsidianTheme.border(for: surfaceScheme),
                                lineWidth: ObsidianTheme.borderWidth
                            )
                    )
            )
        }
        .buttonStyle(.plain)
        .position(x: centerRect.midX, y: centerRect.midY)
    }

    @ViewBuilder
    private func actionDockGrid(
        layout: SnapDeckComputedLayout,
        config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState,
        isClassic: Bool
    ) -> some View {
        ForEach(Array(config.outerSectors.enumerated()), id: \.element.id) { index, sector in
            if let cardRect = layout.outerTileRects[index] {
                let isSelected = isOuterCardSelected(index: index, selection: selection)
                let cardState = SnapWheelSelectionState.outerRing(
                    index: index,
                    enteredAt: 0,
                    submenuArmed: !sector.subItems.isEmpty
                )
                deckActionTile(
                    sector: sector,
                    rect: cardRect,
                    isSelected: isSelected,
                    isPinned: viewModel?.pinnedDeckSubmenuParent == .outer(index),
                    isClassic: isClassic,
                    compactStyle: true,
                    onHover: {
                        if let viewModel {
                            viewModel.selectDeckState(
                                cardState,
                                stickySubmenuParent: sector.subItems.isEmpty ? nil : .outer(index)
                            )
                        } else {
                            standaloneSubmenuParent = sector.subItems.isEmpty ? nil : .outer(index)
                        }
                    },
                    onClick: {
                        if let viewModel {
                            viewModel.commitDeckState(cardState)
                        } else {
                            handleStandaloneTap(hit: .outerTile(index), config: config)
                        }
                    }
                )
            }
        }
    }

    @ViewBuilder
    private func deckActionTile(
        sector: SnapWheelSector,
        rect: CGRect,
        isSelected: Bool,
        isPinned: Bool,
        isClassic: Bool,
        compactStyle: Bool,
        onHover: @escaping () -> Void,
        onClick: @escaping () -> Void
    ) -> some View {
        let surfaceScheme: ColorScheme = isClassic ? .dark : colorScheme
        let transition = ObsidianTheme.transitionAnimation(reduceMotion: reduceMotion)
        let cardBase = ObsidianTheme.cardBackground(for: surfaceScheme)
        let baseFill: Color = {
            if isSelected {
                return accentColor.opacity(surfaceScheme == .dark ? 0.22 : 0.14)
            }
            if isPinned {
                return accentColor.opacity(surfaceScheme == .dark ? 0.14 : 0.09)
            }
            return cardBase
        }()
        let borderColor: Color = {
            if isSelected {
                return accentColor
            }
            if isPinned {
                return accentColor.opacity(0.65)
            }
            return ObsidianTheme.border(for: surfaceScheme)
        }()
        let textOpacity: Double = sector.isEnabled ? 1.0 : 0.42
        let tileShape = RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)

        Button(action: onClick) {
            HStack(spacing: compactStyle ? 6 : 8) {
                Self.symbolView(
                    for: sector,
                    symbolLoader: symbolLoader,
                    pointSize: compactStyle ? 13 : 15
                )
                .foregroundStyle((isSelected ? accentLabelColor : ObsidianTheme.primaryText(for: surfaceScheme)).opacity(textOpacity))
                .frame(width: compactStyle ? 18 : 20, height: compactStyle ? 18 : 20)

                Text(sector.localizedLabel())
                    .font(.system(size: compactStyle ? ObsidianTheme.hudCaptionFontSize : ObsidianTheme.hudBodyFontSize, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(ObsidianTheme.primaryText(for: surfaceScheme).opacity(textOpacity))
                    .lineLimit(1)
                    .minimumScaleFactor(0.82)
                    .truncationMode(.tail)

                Spacer(minLength: 2)

                if !sector.subItems.isEmpty {
                    Image(systemName: isPinned ? "chevron.down.circle.fill" : "chevron.down")
                        .font(.system(size: isPinned ? ObsidianTheme.hudCaptionFontSize : ObsidianTheme.hudTinyFontSize, weight: .semibold))
                        .foregroundStyle((isSelected || isPinned) ? accentLabelColor : ObsidianTheme.secondaryText(for: surfaceScheme))
                }
            }
            .padding(.horizontal, compactStyle ? 8 : 10)
            .frame(width: rect.width, height: rect.height)
            .background(
                ZStack {
                    tileShape.fill(cardBase)
                    if isSelected || isPinned {
                        tileShape.fill(baseFill)
                    }
                    tileShape.strokeBorder(borderColor, lineWidth: isSelected ? 1.25 : ObsidianTheme.borderWidth)
                }
            )
            .animation(transition, value: isSelected)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(sector.localizedLabel())
        .onHover { hovering in
            if hovering && viewModel?.controller == nil {
                onHover()
            }
        }
        .position(x: rect.midX, y: rect.midY)
    }

    @ViewBuilder
    private func bottomDrawer(
        layout: SnapDeckComputedLayout,
        config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState,
        submenuParent: SnapDeckSubmenuParent?,
        isClassic: Bool
    ) -> some View {
        let drawerRect = layout.submenuDrawerRect
        let surfaceScheme: ColorScheme = isClassic ? .dark : colorScheme
        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius + 2, style: .continuous)
            .fill(ObsidianTheme.wellBackground(for: surfaceScheme))
            .overlay(
                RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius + 2, style: .continuous)
                    .strokeBorder(ObsidianTheme.border(for: surfaceScheme), lineWidth: ObsidianTheme.borderWidth)
            )
            .frame(width: drawerRect.width, height: drawerRect.height)
            .position(x: drawerRect.midX, y: drawerRect.midY)

        if let submenuParent,
           let parentSector = submenuParent.parentSector(in: config),
           !parentSector.subItems.isEmpty {
            submenuHeaderView(
                parent: parentSector,
                headerRect: layout.submenuHeaderRect,
                isClassic: isClassic
            )
            let subItems = parentSector.subItems
            let compactSub = subItems.count > 8
            ForEach(Array(subItems.enumerated()), id: \.element.id) { subIdx, subSector in
                if let subRect = layout.submenuItemRects[subIdx] {
                    let subState: SnapWheelSelectionState = {
                        switch submenuParent {
                        case let .inner(parentIdx):
                            return .outerSubmenu(parentIndex: parentIdx, subIndex: subIdx, lockedAt: 0)
                        case let .outer(parentIdx):
                            return .outerRingSubmenu(parentIndex: parentIdx, subIndex: subIdx, lockedAt: 0)
                        }
                    }()
                    let isSubSelected = isSubmenuItemSelected(
                        parent: submenuParent,
                        subIndex: subIdx,
                        selection: selection
                    )
                    submenuPillTile(
                        sector: subSector,
                        rect: subRect,
                        isSelected: isSubSelected,
                        isClassic: isClassic,
                        compact: compactSub,
                        shortcutLookup: viewModel?.shortcutLookup ?? shortcutLookup,
                        onHover: {
                            if let viewModel {
                                viewModel.selectDeckState(subState, stickySubmenuParent: submenuParent)
                            }
                        },
                        onClick: {
                            if let viewModel {
                                viewModel.commitDeckState(subState)
                            } else {
                                handleStandaloneTap(hit: .submenuItem(parent: submenuParent, subIndex: subIdx), config: config)
                            }
                        }
                    )
                }
            }
        } else {
            idleOrHoveredSummaryView(
                drawerRect: drawerRect,
                config: config,
                selection: selection,
                isClassic: isClassic
            )
        }
    }

    @ViewBuilder
    private func submenuHeaderView(
        parent: SnapWheelSector,
        headerRect: CGRect,
        isClassic: Bool
    ) -> some View {
        let surfaceScheme: ColorScheme = isClassic ? .dark : colorScheme
        HStack(spacing: 6) {
            Self.symbolView(for: parent, symbolLoader: symbolLoader, pointSize: 12)
                .foregroundStyle(accentLabelColor)
            Text(parent.localizedLabel())
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(ObsidianTheme.primaryText(for: surfaceScheme))
                .lineLimit(1)
            Image(systemName: "chevron.right")
                .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .semibold))
                .foregroundStyle(ObsidianTheme.secondaryText(for: surfaceScheme))
            Text(L10n.string("snapdeck.drawer.submenu_hint", language: language, fallback: "Submenu"))
                .font(.system(size: 11, weight: .regular))
                .foregroundStyle(ObsidianTheme.secondaryText(for: surfaceScheme))
                .lineLimit(1)
            Spacer(minLength: 4)
        }
        .frame(width: headerRect.width, height: headerRect.height)
        .position(x: headerRect.midX, y: headerRect.midY)
    }

    @ViewBuilder
    private func submenuPillTile(
        sector: SnapWheelSector,
        rect: CGRect,
        isSelected: Bool,
        isClassic: Bool,
        compact: Bool,
        shortcutLookup: ((SnapWheelActionTarget) -> ShortcutKeyCombo?)?,
        onHover: @escaping () -> Void,
        onClick: @escaping () -> Void
    ) -> some View {
        let surfaceScheme: ColorScheme = isClassic ? .dark : colorScheme
        let pillShape = RoundedRectangle(cornerRadius: ObsidianTheme.tabCornerRadius, style: .continuous)
        let cardBase = ObsidianTheme.cardBackground(for: surfaceScheme)
        let tokens: [String] = {
            guard !compact,
                  sector.isEnabled,
                  let combo = shortcutLookup?(sector.action) else {
                return []
            }
            return SnapWheelCapsuleKeycaps.tokens(for: combo)
        }()

        Button(action: onClick) {
            HStack(spacing: 5) {
                Self.symbolView(for: sector, symbolLoader: symbolLoader, pointSize: compact ? 11 : 12.5)
                    .foregroundStyle((isSelected ? accentLabelColor : ObsidianTheme.primaryText(for: surfaceScheme)).opacity(sector.isEnabled ? 1.0 : 0.42))
                    .frame(width: 15, height: 15)

                Text(sector.localizedLabel())
                    .font(.system(size: compact ? ObsidianTheme.hudCaptionFontSize : ObsidianTheme.hudBodyFontSize, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(ObsidianTheme.primaryText(for: surfaceScheme).opacity(sector.isEnabled ? 1.0 : 0.42))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .truncationMode(.tail)

                Spacer(minLength: 2)

                if !tokens.isEmpty && rect.width >= 115 {
                    Text(tokens.joined())
                        .font(.system(size: ObsidianTheme.hudTinyFontSize, weight: .semibold, design: .monospaced))
                        .foregroundStyle(ObsidianTheme.secondaryText(for: surfaceScheme))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 7)
            .frame(width: rect.width, height: rect.height)
            .background(
                ZStack {
                    pillShape.fill(cardBase)
                    if isSelected {
                        pillShape.fill(accentColor.opacity(surfaceScheme == .dark ? 0.22 : 0.14))
                    }
                    pillShape.strokeBorder(
                        isSelected ? accentColor : ObsidianTheme.border(for: surfaceScheme),
                        lineWidth: isSelected ? 1.2 : ObsidianTheme.borderWidth
                    )
                }
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(sector.localizedLabel())
        .onHover { hovering in
            if hovering && viewModel?.controller == nil {
                onHover()
            }
        }
        .position(x: rect.midX, y: rect.midY)
    }

    @ViewBuilder
    private func idleOrHoveredSummaryView(
        drawerRect: CGRect,
        config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState,
        isClassic: Bool
    ) -> some View {
        let surfaceScheme: ColorScheme = isClassic ? .dark : colorScheme
        let hovered = Self.activeSelectedSector(config: config, selection: selection)
        let effectiveShortcutLookup = viewModel?.shortcutLookup ?? shortcutLookup
        let keycapTokens: [String] = {
            guard let hovered,
                  hovered.isEnabled,
                  let combo = effectiveShortcutLookup?(hovered.action) else {
                return []
            }
            return SnapWheelCapsuleKeycaps.tokens(for: combo)
        }()

        HStack(spacing: 12) {
            if let hovered {
                Self.symbolView(for: hovered, symbolLoader: symbolLoader, pointSize: 18)
                    .foregroundStyle(hovered.isEnabled ? accentLabelColor : ObsidianTheme.secondaryText(for: surfaceScheme))
                    .frame(width: 34, height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                            .fill(accentColor.opacity(surfaceScheme == .dark ? 0.16 : 0.12))
                            .overlay(
                                RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                    .strokeBorder(accentColor.opacity(0.40), lineWidth: ObsidianTheme.borderWidth)
                            )
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(hovered.localizedLabel())
                        .font(.system(size: ObsidianTheme.hudLabelFontSize, weight: .semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: surfaceScheme).opacity(hovered.isEnabled ? 1.0 : 0.52))
                        .lineLimit(1)

                    if let reason = hovered.disabledReason, !reason.isEmpty, !hovered.isEnabled {
                        Text(reason)
                            .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .regular))
                            .foregroundStyle(ObsidianTheme.secondaryText(for: surfaceScheme))
                            .lineLimit(2)
                    } else {
                        Text(L10n.string("snapdeck.drawer.idle_subtitle", language: language, fallback: "Move pointer over ▾ cards to expand options · Click outside or press Esc to close"))
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(ObsidianTheme.secondaryText(for: surfaceScheme))
                            .lineLimit(1)
                    }
                }
            } else {
                Image(systemName: "rectangle.grid.3x2")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(accentLabelColor)
                    .frame(width: 34, height: 34)
                    .background(
                        RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                            .fill(ObsidianTheme.cardBackground(for: surfaceScheme))
                            .overlay(
                                RoundedRectangle(cornerRadius: ObsidianTheme.cardCornerRadius, style: .continuous)
                                    .strokeBorder(ObsidianTheme.border(for: surfaceScheme), lineWidth: ObsidianTheme.borderWidth)
                            )
                    )

                VStack(alignment: .leading, spacing: 3) {
                    Text(L10n.string("snapdeck.drawer.idle_title", language: language, fallback: "Select a screen tile or command card"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(ObsidianTheme.primaryText(for: surfaceScheme))
                        .lineLimit(1)
                    Text(L10n.string("snapdeck.drawer.idle_subtitle", language: language, fallback: "Move pointer over ▾ cards to expand options · Click outside or press Esc to close"))
                        .font(.system(size: 11, weight: .regular))
                        .foregroundStyle(ObsidianTheme.secondaryText(for: surfaceScheme))
                        .lineLimit(2)
                }
            }

            Spacer(minLength: 8)

            if !keycapTokens.isEmpty {
                HStack(spacing: 3) {
                    ForEach(Array(keycapTokens.enumerated()), id: \.offset) { _, token in
                        Text(token)
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(ObsidianTheme.primaryText(for: surfaceScheme))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(
                                RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                                    .fill(ObsidianTheme.cardBackground(for: surfaceScheme))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
                                    .strokeBorder(ObsidianTheme.border(for: surfaceScheme), lineWidth: ObsidianTheme.borderWidth)
                            )
                    }
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(width: drawerRect.width, height: drawerRect.height)
        .position(x: drawerRect.midX, y: drawerRect.midY)
    }

    private func handleStandaloneTap(hit: SnapDeckHitResult, config: SnapWheelConfiguration) {
        switch hit {
        case .closeButton, .cancelCenter:
            standaloneSubmenuParent = nil
            onSelectSector?(.deadZone)
        case let .innerTile(idx):
            guard config.sectors.indices.contains(idx) else { return }
            let sector = config.sectors[idx]
            let hasSub = !sector.subItems.isEmpty
            if sector.action == .submenuOnly && hasSub {
                standaloneSubmenuParent = .inner(idx)
            } else {
                onSelectSector?(.innerSector(index: idx, enteredAt: 0, submenuArmed: hasSub))
            }
        case let .outerTile(idx):
            guard config.outerSectors.indices.contains(idx) else { return }
            let sector = config.outerSectors[idx]
            let hasSub = !sector.subItems.isEmpty
            if sector.action == .submenuOnly && hasSub {
                standaloneSubmenuParent = .outer(idx)
            } else {
                onSelectSector?(.outerRing(index: idx, enteredAt: 0, submenuArmed: hasSub))
            }
        case let .submenuItem(parent, subIdx):
            switch parent {
            case let .inner(parentIdx):
                onSelectSector?(.outerSubmenu(parentIndex: parentIdx, subIndex: subIdx, lockedAt: 0))
            case let .outer(parentIdx):
                onSelectSector?(.outerRingSubmenu(parentIndex: parentIdx, subIndex: subIdx, lockedAt: 0))
            }
        case .drawerBridge, .background:
            break
        }
    }

    private func isInnerTileSelected(index: Int, selection: SnapWheelSelectionState) -> Bool {
        switch selection {
        case let .innerSector(idx, _, _), let .outerSubmenu(idx, _, _):
            return idx == index
        default:
            return false
        }
    }

    private func isOuterCardSelected(index: Int, selection: SnapWheelSelectionState) -> Bool {
        switch selection {
        case let .outerRing(idx, _, _), let .outerRingSubmenu(idx, _, _):
            return idx == index
        default:
            return false
        }
    }

    private func isSubmenuItemSelected(
        parent: SnapDeckSubmenuParent,
        subIndex: Int,
        selection: SnapWheelSelectionState
    ) -> Bool {
        switch (parent, selection) {
        case let (.inner(p), .outerSubmenu(selP, selSub, _)):
            return p == selP && selSub == subIndex
        case let (.outer(p), .outerRingSubmenu(selP, selSub, _)):
            return p == selP && selSub == subIndex
        default:
            return false
        }
    }

    private func resolvedAppIcon(bundleIdentifier: String?) -> NSImage? {
        SnapDeckAppIconCache.icon(for: bundleIdentifier)
    }

    /// Preserved capsule placement metric helper for layout compatibility tests.
    public static func capsulePlacement(
        for config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState,
        hasDisabledReason: Bool = false
    ) -> SnapWheelCapsulePlacement {
        let padding = wheelPadding * 0.5
        let submenuBand = config.outerSectors.isEmpty
            ? max(0, config.outerRingRadius - config.innerRingRadius)
            : config.submenuBandWidth
        let diameter = SnapWheelFixedBoundsLayout.fixedOuterDiameter(
            baseRingRadius: config.baseRingRadius,
            submenuBandWidth: submenuBand,
            padding: padding
        )
        let radius = diameter / 2.0
        let centerY = radius
        let center = CGPoint(x: radius, y: radius)
        let capsuleHalfHeight: CGFloat = hasDisabledReason ? 20.0 : 15.0

        let expandedSubmenuWedge: (startAngle: Double, endAngle: Double, innerRadius: CGFloat, outerRadius: CGFloat)? = {
            let outerParentIndex: Int? = {
                switch selection {
                case let .outerRing(idx, _, armed) where armed:
                    return config.outerSectors.indices.contains(idx) && !config.outerSectors[idx].subItems.isEmpty ? idx : nil
                case let .outerRingSubmenu(parentIdx, _, _):
                    return config.outerSectors.indices.contains(parentIdx) && !config.outerSectors[parentIdx].subItems.isEmpty ? parentIdx : nil
                default:
                    return nil
                }
            }()
            if let parentIndex = outerParentIndex {
                let range = SnapWheelGeometry.sectorAngleRange(
                    index: parentIndex,
                    totalSectors: config.outerSectors.count
                )
                return (
                    range.startAngle,
                    range.endAngle,
                    config.outerRingRadius + 4.0,
                    config.outerRingRadius + config.submenuBandWidth
                )
            }
            let innerParentIndex: Int? = {
                guard config.outerSectors.isEmpty else { return nil }
                switch selection {
                case let .innerSector(idx, _, armed) where armed:
                    return config.sectors.indices.contains(idx) && !config.sectors[idx].subItems.isEmpty ? idx : nil
                case let .outerSubmenu(parentIdx, _, _):
                    return config.sectors.indices.contains(parentIdx) && !config.sectors[parentIdx].subItems.isEmpty ? parentIdx : nil
                default:
                    return nil
                }
            }()
            if let parentIndex = innerParentIndex {
                let range = SnapWheelGeometry.sectorAngleRange(
                    index: parentIndex,
                    totalSectors: config.sectors.count
                )
                return (
                    range.startAngle,
                    range.endAngle,
                    config.innerRingRadius + 4.0,
                    config.outerRingRadius
                )
            }
            return nil
        }()

        let bottomCapsuleY = min(diameter - 22.0, centerY + config.baseRingRadius + 22.0)
        let bottomDy = abs(bottomCapsuleY - centerY) + capsuleHalfHeight
        let bottomRawChord = 2.0 * sqrt(max(0.0, radius * radius - bottomDy * bottomDy))
        let bottomSafeChord = max(min(120.0, max(0.0, bottomRawChord - 8.0)), bottomRawChord - 24.0)
        let bottomMaxWidth = min(266.0, bottomSafeChord)
        let bottomCapsuleRect = CGRect(
            x: center.x - bottomMaxWidth / 2.0,
            y: bottomCapsuleY - capsuleHalfHeight,
            width: bottomMaxWidth,
            height: capsuleHalfHeight * 2.0
        )

        let isTopAnchored: Bool = {
            guard let wedge = expandedSubmenuWedge else { return false }
            return annularSectorIntersectsRect(
                center: center,
                innerRadius: wedge.innerRadius,
                outerRadius: wedge.outerRadius,
                startAngle: wedge.startAngle,
                endAngle: wedge.endAngle,
                rect: bottomCapsuleRect
            )
        }()

        let capsuleY = isTopAnchored
            ? max(22.0, centerY - config.baseRingRadius - 22.0)
            : bottomCapsuleY

        let dy = abs(capsuleY - centerY) + capsuleHalfHeight
        let rawChord = 2.0 * sqrt(max(0.0, radius * radius - dy * dy))
        let safeChordWidth = max(min(120.0, max(0.0, rawChord - 8.0)), rawChord - 24.0)
        let maxWidth = min(266.0, safeChordWidth)

        return SnapWheelCapsulePlacement(
            centerY: capsuleY,
            maxWidth: maxWidth,
            isTopAnchored: isTopAnchored,
            chordWidthAtCapsuleEdge: rawChord
        )
    }

    private static func annularSectorIntersectsRect(
        center: CGPoint,
        innerRadius: CGFloat,
        outerRadius: CGFloat,
        startAngle: Double,
        endAngle: Double,
        rect: CGRect
    ) -> Bool {
        guard outerRadius >= innerRadius, !rect.isNull, !rect.isEmpty else { return false }

        let clampedX = min(max(center.x, rect.minX), rect.maxX)
        let clampedY = min(max(center.y, rect.minY), rect.maxY)
        if hypot(clampedX - center.x, clampedY - center.y) > outerRadius + 1e-6 {
            return false
        }

        let corners = [
            CGPoint(x: rect.minX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.minX, y: rect.maxY),
            CGPoint(x: rect.maxX, y: rect.maxY)
        ]
        let maxCornerDist = corners.map { hypot($0.x - center.x, $0.y - center.y) }.max() ?? 0
        if maxCornerDist < innerRadius - 1e-6 {
            return false
        }

        let midAngle = (startAngle + endAngle) * 0.5
        let halfSpan = (endAngle - startAngle) * 0.5
        func angleInSector(_ theta: Double) -> Bool {
            abs(SnapWheelGeometry.normalizeSignedAngle(theta - midAngle)) <= halfSpan + 1e-6
        }
        func pointInSector(_ point: CGPoint) -> Bool {
            let dx = Double(point.x - center.x)
            let dy = Double(point.y - center.y)
            let r = hypot(dx, dy)
            guard r >= Double(innerRadius) - 1e-6 && r <= Double(outerRadius) + 1e-6 else { return false }
            let theta = SnapWheelGeometry.normalizeAngle(atan2(dx, -dy))
            return angleInSector(theta)
        }
        func pointOnRadius(_ r: CGFloat, angle: Double) -> CGPoint {
            let swiftUIAngle = angle - .pi / 2.0
            return CGPoint(
                x: center.x + r * CGFloat(cos(swiftUIAngle)),
                y: center.y + r * CGFloat(sin(swiftUIAngle))
            )
        }

        if corners.contains(where: pointInSector) {
            return true
        }
        let sampleAngles: [Double] = [startAngle, endAngle, 0.0, .pi * 0.5, .pi, .pi * 1.5]
        for angle in sampleAngles where angleInSector(angle) {
            if rect.contains(pointOnRadius(innerRadius, angle: angle))
                || rect.contains(pointOnRadius(outerRadius, angle: angle)) {
                return true
            }
        }
        if segmentIntersectsRect(
            pointOnRadius(innerRadius, angle: startAngle),
            pointOnRadius(outerRadius, angle: startAngle),
            rect
        ) || segmentIntersectsRect(
            pointOnRadius(innerRadius, angle: endAngle),
            pointOnRadius(outerRadius, angle: endAngle),
            rect
        ) {
            return true
        }

        for r in [innerRadius, outerRadius] {
            let radiusDouble = Double(r)
            for y in [rect.minY, rect.maxY] {
                let dy = Double(y - center.y)
                if abs(dy) <= radiusDouble {
                    let dx = sqrt(max(0.0, radiusDouble * radiusDouble - dy * dy))
                    for x in [center.x - CGFloat(dx), center.x + CGFloat(dx)] {
                        if x >= rect.minX - 1e-6 && x <= rect.maxX + 1e-6 && pointInSector(CGPoint(x: x, y: y)) {
                            return true
                        }
                    }
                }
            }
            for x in [rect.minX, rect.maxX] {
                let dx = Double(x - center.x)
                if abs(dx) <= radiusDouble {
                    let dy = sqrt(max(0.0, radiusDouble * radiusDouble - dx * dx))
                    for y in [center.y - CGFloat(dy), center.y + CGFloat(dy)] {
                        if y >= rect.minY - 1e-6 && y <= rect.maxY + 1e-6 && pointInSector(CGPoint(x: x, y: y)) {
                            return true
                        }
                    }
                }
            }
        }
        return false
    }

    private static func segmentIntersectsRect(_ p0: CGPoint, _ p1: CGPoint, _ rect: CGRect) -> Bool {
        var t0: CGFloat = 0.0
        var t1: CGFloat = 1.0
        let dx = p1.x - p0.x
        let dy = p1.y - p0.y
        let checks: [(CGFloat, CGFloat)] = [
            (-dx, p0.x - rect.minX),
            (dx, rect.maxX - p0.x),
            (-dy, p0.y - rect.minY),
            (dy, rect.maxY - p0.y)
        ]
        for (p, q) in checks {
            if abs(p) < 1e-9 {
                if q < 0 { return false }
            } else {
                let ratio = q / p
                if p < 0 {
                    t0 = max(t0, ratio)
                } else {
                    t1 = min(t1, ratio)
                }
                if t0 > t1 { return false }
            }
        }
        return true
    }

    internal static func activeSelectedSector(
        config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState
    ) -> SnapWheelSector? {
        switch selection {
        case .deadZone:
            return nil
        case let .innerSector(index, _, _):
            guard config.sectors.indices.contains(index) else { return nil }
            return config.sectors[index]
        case let .outerSubmenu(parentIndex, subIndex, _):
            guard config.sectors.indices.contains(parentIndex) else { return nil }
            let parent = config.sectors[parentIndex]
            if let subIndex, parent.subItems.indices.contains(subIndex) {
                return parent.subItems[subIndex]
            }
            return parent
        case let .outerRing(index, _, _):
            guard config.outerSectors.indices.contains(index) else { return nil }
            return config.outerSectors[index]
        case let .outerRingSubmenu(parentIndex, subIndex, _):
            guard config.outerSectors.indices.contains(parentIndex) else { return nil }
            let parent = config.outerSectors[parentIndex]
            if let subIndex, parent.subItems.indices.contains(subIndex) {
                return parent.subItems[subIndex]
            }
            return parent
        }
    }

    @ViewBuilder
    internal static func symbolView(
        for sector: SnapWheelSector,
        symbolLoader: CustomSymbolLoader,
        pointSize: CGFloat
    ) -> some View {
        if let nsImage = symbolLoader.loadSymbol(
            named: sector.effectiveSymbolName,
            fallbackSystemSymbol: resolvedFallbackSymbol(for: sector),
            accessibilityDescription: sector.localizedLabel(),
            pointSize: pointSize
        ) {
            Image(nsImage: nsImage)
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: pointSize + 2, height: pointSize + 2)
        } else {
            Image(systemName: resolvedFallbackSymbol(for: sector))
                .font(.system(size: pointSize, weight: .regular))
        }
    }

    internal static func resolvedFallbackSymbol(for sector: SnapWheelSector) -> String {
        if let name = sector.iconName, !name.isEmpty,
           NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil {
            return name
        }
        return sector.action.defaultSymbolName
    }
}

private struct SnapDeckPointerModifier: ViewModifier {
    let deckSize: CGSize
    let isInteractiveStandalone: Bool
    let onHoverDeckLocal: (CGPoint) -> Void
    let onTapDeckLocal: (CGPoint) -> Void

    @State private var lastLocation: CGPoint?

    @ViewBuilder
    func body(content: Content) -> some View {
        if isInteractiveStandalone {
            content
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(loc):
                        lastLocation = loc
                        onHoverDeckLocal(loc)
                    case .ended:
                        lastLocation = nil
                    }
                }
                .onTapGesture {
                    if let lastLocation {
                        onTapDeckLocal(lastLocation)
                    } else {
                        onTapDeckLocal(CGPoint(x: deckSize.width * 0.5, y: deckSize.height * 0.5))
                    }
                }
        } else {
            content
        }
    }
}

/// Detached or embedded real-time SnapDeck action description and shortcut keycap pill.
public struct SnapWheelActionCapsuleView: View {
    @State private var languageRevision: UInt64 = 0

    private let viewModel: SnapWheelViewModel?
    public let configuration: SnapWheelConfiguration
    public let selectionState: SnapWheelSelectionState
    public let shortcutLookup: ((SnapWheelActionTarget) -> ShortcutKeyCombo?)?
    public let symbolLoader: CustomSymbolLoader
    public let maxWidth: CGFloat?

    public init(
        viewModel: SnapWheelViewModel,
        symbolLoader: CustomSymbolLoader = CustomSymbolLoader(),
        maxWidth: CGFloat? = nil
    ) {
        self.viewModel = viewModel
        self.configuration = viewModel.configuration
        self.selectionState = viewModel.selectionState
        self.shortcutLookup = viewModel.shortcutLookup
        self.symbolLoader = symbolLoader
        self.maxWidth = maxWidth
    }

    public init(
        configuration: SnapWheelConfiguration,
        selectionState: SnapWheelSelectionState,
        shortcutLookup: ((SnapWheelActionTarget) -> ShortcutKeyCombo?)? = nil,
        symbolLoader: CustomSymbolLoader = CustomSymbolLoader(),
        maxWidth: CGFloat? = 280
    ) {
        self.viewModel = nil
        self.configuration = configuration
        self.selectionState = selectionState
        self.shortcutLookup = shortcutLookup
        self.symbolLoader = symbolLoader
        self.maxWidth = maxWidth
    }

    public var body: some View {
        let _ = languageRevision
        let config = viewModel?.configuration ?? configuration
        let selection = viewModel?.selectionState ?? selectionState
        let effectiveShortcutLookup = viewModel?.shortcutLookup ?? shortcutLookup
        let sector = SnapWheelView.activeSelectedSector(config: config, selection: selection)
        let title = resolvedTitle(for: sector)
        let symbolName = sector?.effectiveSymbolName ?? "xmark.circle"
        let disabledReason: String? = (sector?.isEnabled == false) ? sector?.disabledReason : nil
        let keycapTokens = resolvedKeycapTokens(for: sector, lookup: effectiveShortcutLookup)
        let isCompactWidth = (maxWidth ?? 280) < 200.0
        let fillOpacity: Double = config.stylePreset == .classic ? 0.68 : 0.46

        capsuleRow(
            sector: sector,
            title: title,
            symbolName: symbolName,
            disabledReason: disabledReason,
            keycapTokens: keycapTokens,
            isCompactWidth: isCompactWidth
        )
        .padding(.horizontal, isCompactWidth ? 10 : 14)
        .padding(.vertical, 7)
        .background(capsuleBackground(fillOpacity: fillOpacity))
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.26), lineWidth: 0.75)
        )
        .frame(maxWidth: maxWidth)
        .allowsHitTesting(false)
        .onReceive(NotificationCenter.default.publisher(for: L10n.languageDidChangeNotification)) { _ in
            languageRevision &+= 1
        }
    }

    private func resolvedTitle(for sector: SnapWheelSector?) -> String {
        if let sector {
            return sector.localizedLabel()
        }
        return L10n.string(
            "snapwheel.capsule.cancel",
            language: L10n.activeLanguageOverride,
            fallback: "Cancel"
        )
    }

    private func resolvedKeycapTokens(
        for sector: SnapWheelSector?,
        lookup: ((SnapWheelActionTarget) -> ShortcutKeyCombo?)?
    ) -> [String] {
        guard let sector,
              sector.isEnabled,
              let combo = lookup?(sector.action) else {
            return []
        }
        return SnapWheelCapsuleKeycaps.tokens(for: combo)
    }

    @ViewBuilder
    private func capsuleRow(
        sector: SnapWheelSector?,
        title: String,
        symbolName: String,
        disabledReason: String?,
        keycapTokens: [String],
        isCompactWidth: Bool
    ) -> some View {
        HStack(spacing: isCompactWidth ? 5 : 7) {
            capsuleIcon(sector: sector, symbolName: symbolName)
            capsuleTitleColumn(
                title: title,
                isEnabled: sector?.isEnabled ?? true,
                disabledReason: disabledReason
            )
            if !keycapTokens.isEmpty {
                capsuleKeycapsRow(tokens: keycapTokens)
            }
        }
    }

    @ViewBuilder
    private func capsuleIcon(sector: SnapWheelSector?, symbolName: String) -> some View {
        if let sector {
            SnapWheelView.symbolView(for: sector, symbolLoader: symbolLoader, pointSize: 14)
                .foregroundStyle(Color.white.opacity(sector.isEnabled ? 0.95 : 0.48))
        } else {
            Image(systemName: symbolName)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(Color.white.opacity(0.72))
        }
    }

    private func capsuleTitleColumn(
        title: String,
        isEnabled: Bool,
        disabledReason: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(.system(size: ObsidianTheme.hudLabelFontSize, weight: .semibold))
                .foregroundStyle(Color.white.opacity(isEnabled ? 0.96 : 0.56))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .truncationMode(.tail)
            if let disabledReason, !disabledReason.isEmpty {
                Text(disabledReason)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.68))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .truncationMode(.tail)
            }
        }
    }

    private func capsuleKeycapsRow(tokens: [String]) -> some View {
        HStack(spacing: 3) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { _, token in
                Text(token)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(Color.white.opacity(0.16))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.5)
                    )
            }
        }
    }

    private func capsuleBackground(fillOpacity: Double) -> some View {
        Capsule(style: .continuous)
            .fill(.regularMaterial)
            .overlay(
                Capsule(style: .continuous)
                    .fill(Color.black.opacity(fillOpacity))
            )
    }
}
