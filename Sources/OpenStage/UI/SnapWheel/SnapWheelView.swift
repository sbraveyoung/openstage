import AppKit
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import Observation
import SwiftUI

/// Splits a `ShortcutKeyCombo` into individual keycap tokens (`["⌃", "⌥", "←"]`) for the SnapWheel capsule (#15).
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

/// View model bridging `SnapWheelView` to `SnapWheelController` via a weak reference
/// so `LiquidGlassPanel` -> `NSHostingView` -> `SnapWheelView` never retains the controller.
@MainActor
@Observable
public final class SnapWheelViewModel {
    public internal(set) var configuration: SnapWheelConfiguration
    public internal(set) var selectionState: SnapWheelSelectionState = .deadZone
    public internal(set) var hoveredLocalPoint: CGPoint?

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

    public func commitSelection() {
        Task { @MainActor [weak controller] in
            _ = await controller?.commitSelection()
        }
    }

    public func dismiss() {
        controller?.dismiss()
    }
}

/// Annular sector `Shape` centered in its bounding rect using 12-o'clock clockwise angles.
private struct SnapWheelAnnularSectorShape: Shape {
    let innerRadius: CGFloat
    let outerRadius: CGFloat
    let startAngleRadians: Double
    let endAngleRadians: Double

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY)
        let swiftUIStart = Angle.radians(startAngleRadians - .pi / 2.0)
        let swiftUIEnd = Angle.radians(endAngleRadians - .pi / 2.0)

        var path = Path()
        path.addArc(
            center: center,
            radius: outerRadius,
            startAngle: swiftUIStart,
            endAngle: swiftUIEnd,
            clockwise: false
        )
        path.addArc(
            center: center,
            radius: innerRadius,
            startAngle: swiftUIEnd,
            endAngle: swiftUIStart,
            clockwise: true
        )
        path.closeSubpath()
        return path
    }
}

/// Multi-ring radial glass SnapWheel view with inner sectors, outer submenu fan-out, and center cancel zone.
public struct SnapWheelView: View {
    @Environment(\.openStageForceVisualEffectFallback) private var envForceVisualEffectFallback
    @State private var languageRevision: UInt64 = 0

    public let configuration: SnapWheelConfiguration
    public let selectionState: SnapWheelSelectionState
    public let symbolLoader: CustomSymbolLoader
    private let viewModel: SnapWheelViewModel?
    internal let shortcutLookup: ((SnapWheelActionTarget) -> ShortcutKeyCombo?)?
    internal let onHoverLocalPoint: ((CGPoint) -> Void)?
    internal let onSelectSector: ((SnapWheelSelectionState) -> Void)?

    public static let wheelPadding: CGFloat = 32.0

    public init(
        viewModel: SnapWheelViewModel,
        symbolLoader: CustomSymbolLoader = CustomSymbolLoader()
    ) {
        self.viewModel = viewModel
        self.configuration = viewModel.configuration
        self.selectionState = viewModel.selectionState
        self.symbolLoader = symbolLoader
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
        shortcutLookup: ((SnapWheelActionTarget) -> ShortcutKeyCombo?)? = nil,
        onHoverLocalPoint: ((CGPoint) -> Void)? = nil,
        onSelectSector: ((SnapWheelSelectionState) -> Void)? = nil
    ) {
        self.viewModel = nil
        self.configuration = configuration
        self.selectionState = selectionState
        self.symbolLoader = symbolLoader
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

    private var totalDiameter: CGFloat {
        let config = activeConfig
        return SnapWheelFixedBoundsLayout.fixedOuterDiameter(
            baseRingRadius: config.baseRingRadius,
            submenuBandWidth: config.outerSectors.isEmpty ? max(0, config.outerRingRadius - config.innerRingRadius) : config.submenuBandWidth,
            padding: Self.wheelPadding * 0.5
        )
    }

    private func resolvedAccentColor(for config: SnapWheelConfiguration) -> Color {
        if let palette = config.customPalette {
            return SnapWheelCustomPalette.color(fromHex: palette.accentHighlightHex, fallback: .accentColor)
        }
        return .accentColor
    }

    private func resolvedInnerFill(for config: SnapWheelConfiguration, isClassic: Bool) -> Color {
        if let palette = config.customPalette {
            return SnapWheelCustomPalette.color(fromHex: palette.innerRingHex, fallback: .black).opacity(isClassic ? 0.85 : 0.45)
        }
        return isClassic ? Color.white.opacity(0.08) : Color.white.opacity(0.08)
    }

    private func resolvedOuterFill(for config: SnapWheelConfiguration, isClassic: Bool) -> Color {
        if let palette = config.customPalette {
            return SnapWheelCustomPalette.color(fromHex: palette.outerRingHex, fallback: .black).opacity(isClassic ? 0.88 : 0.50)
        }
        return isClassic ? Color.white.opacity(0.06) : Color.white.opacity(0.05)
    }

    public var body: some View {
        let _ = languageRevision
        let config = activeConfig
        let selection = activeSelection
        let isHostedLive = (viewModel?.controller != nil)
        let isSubmenuExpanded = selection.isSubmenuExpanded(for: config)
        let diameter = totalDiameter
        let baseBackdropDiameter = config.baseRingRadius * 2.0 + 16.0
        let center = CGPoint(x: diameter / 2.0, y: diameter / 2.0)

        let isClassic = config.stylePreset == .classic

        ZStack {
            // Circular backdrop:
            // - Classic: obsidian disc sized tightly to the base wheel
            // - Glass standalone (e.g., Layout Editor): single SystemGlassBackground sized to base wheel
            // - Glass live hosted inside LiquidGlassPanel: no nested SystemGlassBackground (panel owns single root glass)
            Group {
                if isClassic {
                    Circle()
                        .fill(Color.black.opacity(0.84))
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.24), lineWidth: 1)
                        )
                        .frame(width: baseBackdropDiameter, height: baseBackdropDiameter)
                } else if !isHostedLive {
                    SystemGlassBackground(
                        style: .hud,
                        cornerRadius: baseBackdropDiameter / 2.0,
                        forceVisualEffectFallback: envForceVisualEffectFallback
                    )
                    .clipShape(Circle())
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                    )
                    .frame(width: baseBackdropDiameter, height: baseBackdropDiameter)
                } else {
                    let ringOutlineDiameter = isSubmenuExpanded ? max(baseBackdropDiameter, diameter - 16.0) : baseBackdropDiameter
                    Circle()
                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                        .frame(width: ringOutlineDiameter, height: ringOutlineDiameter)
                }
            }

            // Inner ring sectors
            innerSectorsLayer(config: config, selection: selection, center: center)

            // Crisp divider between inner and outer rings
            if !config.outerSectors.isEmpty {
                Circle()
                    .stroke(Color.white.opacity(isClassic ? 0.20 : 0.16), lineWidth: 0.75)
                    .frame(
                        width: (config.innerRingRadius + 1.5) * 2.0,
                        height: (config.innerRingRadius + 1.5) * 2.0
                    )

                outerRingLayer(config: config, selection: selection, center: center)
                if let parentIndex = Self.activeOuterRingSubmenuParent(config: config, selection: selection) {
                    Circle()
                        .stroke(Color.white.opacity(isClassic ? 0.22 : 0.18), lineWidth: 0.75)
                        .frame(
                            width: (config.outerRingRadius + 2.0) * 2.0,
                            height: (config.outerRingRadius + 2.0) * 2.0
                        )
                    outerRingSubmenuLayer(
                        config: config,
                        parentIndex: parentIndex,
                        selection: selection,
                        center: center
                    )
                    .transition(.scale(scale: 0.90).combined(with: .opacity))
                }
            }

            // Outer ring submenu wedges (single-ring mode when a sector with subItems is active)
            if config.outerSectors.isEmpty,
               let parentIndex = Self.activeSubmenuParentIndex(config: config, selection: selection) {
                outerSubmenuLayer(
                    config: config,
                    parentIndex: parentIndex,
                    selection: selection,
                    center: center
                )
                .transition(.scale(scale: 0.90).combined(with: .opacity))
            }

            // Center dead-zone cancel hub
            centerHub(config: config, selection: selection)

            // Bottom floating real-time action description & shortcut keycap capsule (#15)
            bottomActionCapsule(config: config, selection: selection, diameter: diameter, center: center)
                .zIndex(20)
        }
        .frame(width: diameter, height: diameter)
        .animation(.easeOut(duration: 0.14), value: selection)
        .animation(
            .spring(response: 0.22, dampingFraction: 0.84),
            value: Self.activeOuterRingSubmenuParent(config: config, selection: selection)
        )
        .animation(
            .spring(response: 0.22, dampingFraction: 0.84),
            value: Self.activeSubmenuParentIndex(config: config, selection: selection)
        )
        .contentShape(Circle())
        .modifier(
            SnapWheelConditionalPointerModifier(
                center: center,
                isEnabled: viewModel?.controller == nil && onHoverLocalPoint != nil,
                onHoverLocalPoint: onHoverLocalPoint,
                onSelectSector: (viewModel?.controller == nil) ? onSelectSector : nil,
                activeSelection: activeSelection
            )
        )
        .onReceive(NotificationCenter.default.publisher(for: L10n.languageDidChangeNotification)) { _ in
            languageRevision &+= 1
        }
    }

    @ViewBuilder
    private func innerSectorsLayer(
        config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState,
        center: CGPoint
    ) -> some View {
        let sectors = config.sectors
        let count = sectors.count
        let innerR = config.deadZoneRadius
        let outerR = config.innerRingRadius
        let midR = (innerR + outerR) / 2.0

        let isClassic = config.stylePreset == .classic

        ZStack {
            ForEach(Array(sectors.enumerated()), id: \.element.id) { index, sector in
                let range = SnapWheelGeometry.sectorAngleRange(index: index, totalSectors: count)
                let midAngle = SnapWheelGeometry.sectorCenterAngle(index: index, totalSectors: count)
                let isSelected = selection.activeInnerIndex == index
                let isOuterActive = selection.activeSubIndex != nil && isSelected
                let isArmed: Bool = {
                    if case let .innerSector(idx, _, armed) = selection, idx == index {
                        return armed
                    }
                    return false
                }()

                let accent = resolvedAccentColor(for: config)
                let highlightActive = isSelected && sector.isEnabled
                SnapWheelAnnularSectorShape(
                    innerRadius: innerR,
                    outerRadius: outerR,
                    startAngleRadians: range.startAngle + 0.012,
                    endAngleRadians: range.endAngle - 0.012
                )
                .fill(
                    highlightActive
                        ? accent.opacity(isOuterActive ? 0.30 : (isClassic ? 0.65 : 0.45))
                        : (isSelected && !sector.isEnabled
                            ? Color.white.opacity(0.10)
                            : resolvedInnerFill(for: config, isClassic: isClassic))
                )
                .overlay(
                    SnapWheelAnnularSectorShape(
                        innerRadius: innerR,
                        outerRadius: outerR,
                        startAngleRadians: range.startAngle + 0.012,
                        endAngleRadians: range.endAngle - 0.012
                    )
                    .stroke(
                        highlightActive ? accent.opacity(0.92) : Color.white.opacity(isClassic ? 0.20 : 0.14),
                        lineWidth: highlightActive ? 1.5 : 0.75
                    )
                )
                .overlay {
                    if highlightActive {
                        SpecularArcEdgeShape(
                            startAngle: .radians(range.startAngle + 0.02 - .pi / 2.0),
                            endAngle: .radians(range.endAngle - 0.02 - .pi / 2.0),
                            radius: outerR - 1.0
                        )
                        .stroke(Color.white.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    }
                }

                // Minimal pure-white linear glyph centered in the inner wedge (#15)
                let iconPos = pointOnCircle(center: center, radius: midR, angleRadians: midAngle)
                sectorBadge(sector: sector, isSelected: highlightActive, isArmed: isArmed, isClassic: isClassic)
                    .foregroundStyle(Color.white.opacity(sector.isEnabled ? 1.0 : 0.36))
                    .position(iconPos)
            }
        }
    }

    @ViewBuilder
    private func outerRingLayer(
        config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState,
        center: CGPoint
    ) -> some View {
        let sectors = config.outerSectors
        let count = sectors.count
        let innerR = config.innerRingRadius + 3.0
        let outerR = config.outerRingRadius
        let midR = (innerR + outerR) / 2.0

        let isClassic = config.stylePreset == .classic

        ZStack {
            ForEach(Array(sectors.enumerated()), id: \.element.id) { index, sector in
                let range = SnapWheelGeometry.sectorAngleRange(index: index, totalSectors: count)
                let midAngle = SnapWheelGeometry.sectorCenterAngle(index: index, totalSectors: count)
                let isSelected = selection.activeOuterRingIndex == index
                let isArmed: Bool = {
                    if case let .outerRing(idx, _, armed) = selection, idx == index {
                        return armed
                    }
                    return false
                }()

                let accent = resolvedAccentColor(for: config)
                let highlightActive = isSelected && sector.isEnabled
                SnapWheelAnnularSectorShape(
                    innerRadius: innerR,
                    outerRadius: outerR,
                    startAngleRadians: range.startAngle + 0.012,
                    endAngleRadians: range.endAngle - 0.012
                )
                .fill(
                    highlightActive
                        ? accent.opacity(isClassic ? 0.65 : 0.45)
                        : (isSelected && !sector.isEnabled
                            ? Color.white.opacity(0.10)
                            : resolvedOuterFill(for: config, isClassic: isClassic))
                )
                .overlay(
                    SnapWheelAnnularSectorShape(
                        innerRadius: innerR,
                        outerRadius: outerR,
                        startAngleRadians: range.startAngle + 0.012,
                        endAngleRadians: range.endAngle - 0.012
                    )
                    .stroke(
                        highlightActive ? accent.opacity(0.92) : Color.white.opacity(isClassic ? 0.20 : 0.14),
                        lineWidth: highlightActive ? 1.5 : 0.75
                    )
                )
                .overlay {
                    if highlightActive {
                        SpecularArcEdgeShape(
                            startAngle: .radians(range.startAngle + 0.02 - .pi / 2.0),
                            endAngle: .radians(range.endAngle - 0.02 - .pi / 2.0),
                            radius: outerR - 1.0
                        )
                        .stroke(Color.white.opacity(0.65), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    }
                }

                let iconPos = pointOnCircle(center: center, radius: midR, angleRadians: midAngle)
                VStack(spacing: 2) {
                    sectorBadge(sector: sector, isSelected: highlightActive, isArmed: isArmed, isClassic: isClassic)
                    Text(sector.localizedLabel())
                        .font(.system(size: 8, weight: highlightActive ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: 58)
                }
                .foregroundStyle(Color.white.opacity(sector.isEnabled ? 1.0 : 0.36))
                .position(iconPos)
            }
        }
    }

    @ViewBuilder
    private func outerRingSubmenuLayer(
        config: SnapWheelConfiguration,
        parentIndex: Int,
        selection: SnapWheelSelectionState,
        center: CGPoint
    ) -> some View {
        let parent = config.outerSectors[parentIndex]
        let subItems = parent.subItems
        let innerR = config.outerRingRadius + 4.0
        let outerR = config.outerRingRadius + config.submenuBandWidth
        let midR = (innerR + outerR) / 2.0

        let isClassic = config.stylePreset == .classic

        ZStack {
            ForEach(Array(subItems.enumerated()), id: \.element.id) { subIndex, subItem in
                let range = SnapWheelGeometry.outerSubItemAngleRange(
                    parentIndex: parentIndex,
                    parentCount: config.outerSectors.count,
                    subIndex: subIndex,
                    subCount: subItems.count
                )
                let isSubSelected = selection.activeSubIndex == subIndex
                let highlightActive = isSubSelected && subItem.isEnabled
                let accent = resolvedAccentColor(for: config)

                SnapWheelAnnularSectorShape(
                    innerRadius: innerR,
                    outerRadius: outerR,
                    startAngleRadians: range.startAngle + 0.012,
                    endAngleRadians: range.endAngle - 0.012
                )
                .fill(
                    highlightActive
                        ? accent.opacity(isClassic ? 0.76 : 0.58)
                        : (isClassic ? Color.black.opacity(0.78) : Color.white.opacity(0.10))
                )
                .overlay(
                    SnapWheelAnnularSectorShape(
                        innerRadius: innerR,
                        outerRadius: outerR,
                        startAngleRadians: range.startAngle + 0.012,
                        endAngleRadians: range.endAngle - 0.012
                    )
                    .stroke(
                        highlightActive ? Color.white.opacity(0.9) : Color.white.opacity(isClassic ? 0.25 : 0.18),
                        lineWidth: highlightActive ? 1.75 : 0.75
                    )
                )

                let pos = pointOnCircle(center: center, radius: midR, angleRadians: range.midAngle)
                VStack(spacing: 1) {
                    symbolImage(for: subItem, pointSize: 11)
                    Text(subItem.localizedLabel())
                        .font(.system(size: 8, weight: highlightActive ? .semibold : .regular))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .foregroundStyle(Color.white.opacity(subItem.isEnabled ? 1.0 : 0.36))
                .frame(maxWidth: 52)
                .position(pos)
            }
        }
    }

    private static func activeOuterRingSubmenuParent(
        config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState
    ) -> Int? {
        switch selection {
        case let .outerRing(index, _, armed):
            guard armed, config.outerSectors.indices.contains(index), !config.outerSectors[index].subItems.isEmpty else {
                return nil
            }
            return index
        case let .outerRingSubmenu(parentIndex, _, _):
            guard config.outerSectors.indices.contains(parentIndex), !config.outerSectors[parentIndex].subItems.isEmpty else {
                return nil
            }
            return parentIndex
        default:
            return nil
        }
    }

    @ViewBuilder
    private func outerSubmenuLayer(
        config: SnapWheelConfiguration,
        parentIndex: Int,
        selection: SnapWheelSelectionState,
        center: CGPoint
    ) -> some View {
        let parent = config.sectors[parentIndex]
        let subItems = parent.subItems
        let innerR = config.innerRingRadius + 4.0
        let outerR = config.outerRingRadius
        let midR = (innerR + outerR) / 2.0

        ZStack {
            ForEach(Array(subItems.enumerated()), id: \.element.id) { subIndex, subItem in
                let range = SnapWheelGeometry.outerSubItemAngleRange(
                    parentIndex: parentIndex,
                    parentCount: config.sectors.count,
                    subIndex: subIndex,
                    subCount: subItems.count
                )
                let isSubSelected = selection.activeSubIndex == subIndex
                let highlightActive = isSubSelected && subItem.isEnabled

                SnapWheelAnnularSectorShape(
                    innerRadius: innerR,
                    outerRadius: outerR,
                    startAngleRadians: range.startAngle + 0.012,
                    endAngleRadians: range.endAngle - 0.012
                )
                .fill(
                    highlightActive
                        ? resolvedAccentColor(for: config).opacity(0.58)
                        : Color.white.opacity(0.10)
                )
                .overlay(
                    SnapWheelAnnularSectorShape(
                        innerRadius: innerR,
                        outerRadius: outerR,
                        startAngleRadians: range.startAngle + 0.012,
                        endAngleRadians: range.endAngle - 0.012
                    )
                    .stroke(
                        highlightActive ? Color.white.opacity(0.9) : Color.white.opacity(0.20),
                        lineWidth: highlightActive ? 1.75 : 0.75
                    )
                )

                let pos = pointOnCircle(center: center, radius: midR, angleRadians: range.midAngle)
                VStack(spacing: 2) {
                    symbolImage(for: subItem, pointSize: 13)
                    Text(subItem.localizedLabel())
                        .font(.system(size: 10, weight: highlightActive ? .semibold : .medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .foregroundStyle(Color.white.opacity(subItem.isEnabled ? 1.0 : 0.36))
                .frame(maxWidth: 64)
                .position(pos)
            }
        }
    }

    @ViewBuilder
    private func centerHub(
        config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState
    ) -> some View {
        let radius = max(16, config.deadZoneRadius - 3)
        let isCancel = selection.isDeadZone
        let isClassic = config.stylePreset == .classic

        ZStack {
            Circle()
                .fill(
                    isCancel
                        ? (isClassic ? Color.white.opacity(0.16) : Color.white.opacity(0.14))
                        : resolvedAccentColor(for: config).opacity(isClassic ? 0.35 : 0.26)
                )
                .overlay(
                    Circle()
                        .strokeBorder(Color.white.opacity(isClassic ? 0.32 : 0.24), lineWidth: 1)
                )
            Image(systemName: isCancel ? "xmark" : "scope")
                .font(.system(size: 12, weight: .regular))
                .foregroundStyle(Color.white)
        }
        .frame(width: radius * 2, height: radius * 2)
    }

    public struct SnapWheelCapsulePlacement: Sendable, Equatable {
        public let centerY: CGFloat
        public let maxWidth: CGFloat
        public let isTopAnchored: Bool
        public let chordWidthAtCapsuleEdge: CGFloat
    }

    public static func capsulePlacement(
        for config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState,
        hasDisabledReason: Bool = false
    ) -> SnapWheelCapsulePlacement {
        let bandWidth = config.outerSectors.isEmpty
            ? max(0, config.outerRingRadius - config.innerRingRadius)
            : config.submenuBandWidth
        let diameter = SnapWheelFixedBoundsLayout.fixedOuterDiameter(
            baseRingRadius: config.baseRingRadius,
            submenuBandWidth: bandWidth,
            padding: wheelPadding * 0.5
        )
        let radius = diameter / 2.0
        let center = CGPoint(x: radius, y: radius)
        let centerY = radius

        let expandedSubmenuWedge: (startAngle: Double, endAngle: Double, innerRadius: CGFloat, outerRadius: CGFloat)? = {
            if let parentIndex = activeOuterRingSubmenuParent(config: config, selection: selection) {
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
            if config.outerSectors.isEmpty,
               let parentIndex = Self.activeSubmenuParentIndex(config: config, selection: selection) {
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

        let capsuleHalfHeight: CGFloat = hasDisabledReason ? 20.0 : 15.0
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

        // 1. Any rect corner inside the annular sector.
        if corners.contains(where: pointInSector) {
            return true
        }

        // 2. Any sector corner or cardinal point along the arcs inside the rect.
        let sampleAngles: [Double] = [startAngle, endAngle, 0.0, .pi * 0.5, .pi, .pi * 1.5]
        for angle in sampleAngles where angleInSector(angle) {
            if rect.contains(pointOnRadius(innerRadius, angle: angle))
                || rect.contains(pointOnRadius(outerRadius, angle: angle)) {
                return true
            }
        }

        // 3. Either radial boundary segment intersects the rect.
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

        // 4. Inner or outer arc intersects any edge of the rect.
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

    @ViewBuilder
    private func bottomActionCapsule(
        config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState,
        diameter: CGFloat,
        center: CGPoint
    ) -> some View {
        let sector = activeSelectedSector(config: config, selection: selection)
        let title: String = {
            if let sector {
                return sector.localizedLabel()
            }
            return L10n.string("snapwheel.capsule.cancel", fallback: "Cancel")
        }()
        let symbolName: String = sector?.effectiveSymbolName ?? "xmark.circle"
        let disabledReason: String? = (sector?.isEnabled == false) ? sector?.disabledReason : nil
        let effectiveShortcutLookup = viewModel?.shortcutLookup ?? shortcutLookup
        let keycapTokens: [String] = {
            guard let sector,
                  sector.isEnabled,
                  let combo = effectiveShortcutLookup?(sector.action) else {
                return []
            }
            return SnapWheelCapsuleKeycaps.tokens(for: combo)
        }()
        let placement = Self.capsulePlacement(
            for: config,
            selection: selection,
            hasDisabledReason: disabledReason.map { !$0.isEmpty } ?? false
        )
        let isCompactWidth = placement.maxWidth < 200.0

        HStack(spacing: isCompactWidth ? 4 : 6) {
            if let sector {
                symbolImage(for: sector, pointSize: 11)
                    .foregroundStyle(Color.white.opacity(sector.isEnabled ? 0.95 : 0.48))
            } else {
                Image(systemName: symbolName)
                    .font(.system(size: 11, weight: .regular))
                    .foregroundStyle(Color.white.opacity(0.72))
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color.white.opacity((sector?.isEnabled ?? true) ? 0.96 : 0.56))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .truncationMode(.tail)
                if let disabledReason, !disabledReason.isEmpty {
                    Text(disabledReason)
                        .font(.system(size: 9.5, weight: .regular))
                        .foregroundStyle(Color.white.opacity(0.68))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .truncationMode(.tail)
                }
            }

            if !keycapTokens.isEmpty {
                HStack(spacing: 2.5) {
                    ForEach(Array(keycapTokens.enumerated()), id: \.offset) { _, token in
                        Text(token)
                            .font(.system(size: 10, weight: .medium, design: .rounded))
                            .foregroundStyle(Color.white.opacity(0.92))
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1.5)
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
        }
        .padding(.horizontal, isCompactWidth ? 8 : 11)
        .padding(.vertical, 5.5)
        .background(
            Capsule(style: .continuous)
                .fill(.regularMaterial)
                .overlay(
                    Capsule(style: .continuous)
                        .fill(Color.black.opacity(config.stylePreset == .classic ? 0.56 : 0.34))
                )
        )
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(Color.white.opacity(0.24), lineWidth: 0.75)
        )
        .frame(maxWidth: placement.maxWidth)
        .position(x: center.x, y: placement.centerY)
        .allowsHitTesting(false)
    }

    private func activeSelectedSector(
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
    private func sectorBadge(
        sector: SnapWheelSector,
        isSelected: Bool,
        isArmed: Bool = false,
        isClassic: Bool
    ) -> some View {
        VStack(spacing: 1) {
            symbolImage(for: sector, pointSize: 13)
            if !sector.subItems.isEmpty {
                Circle()
                    .fill(
                        isArmed
                            ? Color.accentColor
                            : ((isSelected || isClassic) ? Color.white : Color.white.opacity(0.72))
                    )
                    .frame(width: isArmed ? 5 : 4, height: isArmed ? 5 : 4)
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(isArmed ? 0.9 : 0), lineWidth: 0.75)
                    )
            }
        }
        .foregroundStyle(Color.white.opacity(sector.isEnabled ? 1.0 : 0.36))
    }

    @ViewBuilder
    private func symbolImage(for sector: SnapWheelSector, pointSize: CGFloat) -> some View {
        if let nsImage = symbolLoader.loadSymbol(
            named: sector.effectiveSymbolName,
            fallbackSystemSymbol: Self.resolvedFallbackSymbol(for: sector),
            accessibilityDescription: sector.localizedLabel(),
            pointSize: pointSize
        ) {
            Image(nsImage: nsImage)
                .renderingMode(.template)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: pointSize + 2, height: pointSize + 2)
        } else {
            Image(systemName: Self.resolvedFallbackSymbol(for: sector))
                .font(.system(size: pointSize, weight: .regular))
        }
    }

    /// Prefers the sector's own SF Symbol name (used by the two-ring preset) before the generic action glyph.
    private static func resolvedFallbackSymbol(for sector: SnapWheelSector) -> String {
        if let name = sector.iconName, !name.isEmpty,
           NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil {
            return name
        }
        return sector.action.defaultSymbolName
    }

    private static func activeSubmenuParentIndex(
        config: SnapWheelConfiguration,
        selection: SnapWheelSelectionState
    ) -> Int? {
        switch selection {
        case .deadZone:
            return nil
        case let .innerSector(index, _, armed):
            guard armed, config.sectors.indices.contains(index), !config.sectors[index].subItems.isEmpty else {
                return nil
            }
            return index
        case let .outerSubmenu(parentIndex, _, _):
            guard config.sectors.indices.contains(parentIndex), !config.sectors[parentIndex].subItems.isEmpty else {
                return nil
            }
            return parentIndex
        case .outerRing, .outerRingSubmenu:
            return nil
        }
    }

    private func pointOnCircle(center: CGPoint, radius: CGFloat, angleRadians: Double) -> CGPoint {
        let swiftUIAngle = angleRadians - .pi / 2.0
        return CGPoint(
            x: center.x + radius * CGFloat(cos(swiftUIAngle)),
            y: center.y + radius * CGFloat(sin(swiftUIAngle))
        )
    }
}

private struct SnapWheelConditionalPointerModifier: ViewModifier {
    let center: CGPoint
    let isEnabled: Bool
    let onHoverLocalPoint: ((CGPoint) -> Void)?
    let onSelectSector: ((SnapWheelSelectionState) -> Void)?
    let activeSelection: SnapWheelSelectionState

    @ViewBuilder
    func body(content: Content) -> some View {
        if isEnabled {
            content
                .onContinuousHover { phase in
                    switch phase {
                    case let .active(swiftUILocation):
                        let localAppKit = CGPoint(
                            x: swiftUILocation.x - center.x,
                            y: center.y - swiftUILocation.y
                        )
                        onHoverLocalPoint?(localAppKit)
                    case .ended:
                        break
                    }
                }
                .onTapGesture {
                    onSelectSector?(activeSelection)
                }
        } else {
            content
        }
    }
}
