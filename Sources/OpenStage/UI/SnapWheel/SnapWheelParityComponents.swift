import AppKit
import CoreGraphics
import Foundation
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import SwiftUI

// MARK: - Multi-Trigger Recorder Model (P2-2)

public enum SnapWheelTriggerSourceKind: String, Codable, Sendable, CaseIterable, Hashable {
    case middleMouse
    case rightMouseWithModifiers
    case extraMouseButton
    case keyboardShortcut
}

/// Configurable SnapWheel trigger rule supporting title-bar-only gating, activation delay,
/// and default-click blocking in `CGEventTap` (P2-2).
public struct SnapWheelTriggerSpec: Codable, Sendable, Equatable, Identifiable, Hashable {
    public var id: UUID
    public var kind: SnapWheelTriggerSourceKind
    public var buttonNumber: Int
    public var modifiers: ShortcutModifiers
    public var keyCode: UInt16?
    public var titleBarOnly: Bool
    public var activationDelayMs: Int
    public var blockDefaultClick: Bool
    public var isEnabled: Bool

    public init(
        id: UUID = UUID(),
        kind: SnapWheelTriggerSourceKind = .middleMouse,
        buttonNumber: Int = 2,
        modifiers: ShortcutModifiers = [],
        keyCode: UInt16? = nil,
        titleBarOnly: Bool = false,
        activationDelayMs: Int = 0,
        blockDefaultClick: Bool = true,
        isEnabled: Bool = true
    ) {
        self.id = id
        self.kind = kind
        self.buttonNumber = buttonNumber
        self.modifiers = modifiers.canonicalized
        self.keyCode = keyCode
        self.titleBarOnly = titleBarOnly
        self.activationDelayMs = max(0, min(1000, activationDelayMs))
        self.blockDefaultClick = blockDefaultClick
        self.isEnabled = isEnabled
    }

    public func matches(snapshot: EventTapEventSnapshot) -> Bool {
        guard isEnabled else { return false }
        switch kind {
        case .middleMouse:
            return snapshot.kind == .otherMouseDown
                && snapshot.buttonNumber == 2
                && (modifiers.isEmpty || snapshot.modifiers.isSuperset(of: modifiers))
        case .rightMouseWithModifiers:
            return snapshot.kind == .rightMouseDown
                && !modifiers.isEmpty
                && snapshot.modifiers.isSuperset(of: modifiers)
        case .extraMouseButton:
            return snapshot.kind == .otherMouseDown
                && snapshot.buttonNumber == buttonNumber
                && (modifiers.isEmpty || snapshot.modifiers.isSuperset(of: modifiers))
        case .keyboardShortcut:
            guard let keyCode else { return false }
            return snapshot.kind == .keyDown
                && snapshot.keyCode == keyCode
                && snapshot.modifiers == modifiers
        }
    }
}

// MARK: - Custom HEX Ring Colors & SpecularArcEdge (P2-2)

public struct SnapWheelCustomPalette: Codable, Sendable, Equatable {
    public var innerRingHex: String
    public var outerRingHex: String
    public var accentHighlightHex: String

    public init(
        innerRingHex: String = "#1F2937",
        outerRingHex: String = "#111827",
        accentHighlightHex: String = "#3B82F6"
    ) {
        self.innerRingHex = innerRingHex
        self.outerRingHex = outerRingHex
        self.accentHighlightHex = accentHighlightHex
    }

    public static func color(fromHex hex: String, fallback: Color = .accentColor) -> Color {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        guard cleaned.count == 6 || cleaned.count == 8,
              let value = UInt64(cleaned, radix: 16) else {
            return fallback
        }
        if cleaned.count == 6 {
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            return Color(red: r, green: g, blue: b)
        } else {
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            return Color(red: r, green: g, blue: b, opacity: a)
        }
    }
}

/// Crisp specular highlight arc drawn along the outer edge of an active SnapWheel sector/pill.
public struct SpecularArcEdgeShape: Shape {
    public let startAngle: Angle
    public let endAngle: Angle
    public let radius: CGFloat

    public init(startAngle: Angle, endAngle: Angle, radius: CGFloat) {
        self.startAngle = startAngle
        self.endAngle = endAngle
        self.radius = radius
    }

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addArc(
            center: CGPoint(x: rect.midX, y: rect.midY),
            radius: max(1, radius),
            startAngle: startAngle,
            endAngle: endAngle,
            clockwise: false
        )
        return path
    }
}

// MARK: - Fixed Outer Bounds & Cursor-Under Window Hit-Test (P2-2)

public enum SnapWheelFixedBoundsLayout: Sendable {
    /// Computes the fixed outer diameter encompassing both inner ring and outer submenu ring
    /// so the SnapWheel panel never resizes or jitters when entering/leaving submenus.
    public static func fixedOuterDiameter(
        baseRingRadius: CGFloat,
        submenuBandWidth: CGFloat,
        padding: CGFloat = 28
    ) -> CGFloat {
        let totalRadius = max(60, baseRingRadius) + max(0, submenuBandWidth) + max(8, padding)
        return (totalRadius * 2.0).rounded(.up)
    }

    /// Resolves the window directly underneath `cgPoint` using `WindowHitTesting` so SnapWheel
    /// targets the hovered window rather than only the focused window.
    public static func targetWindowUnderCursor(
        atCGPoint cgPoint: CGPoint,
        hitTester: any WindowHitTesting,
        fallbackWindowID: WindowID?
    ) -> WindowID? {
        if let candidate = hitTester.windowCandidate(at: cgPoint), candidate.windowID > 0 {
            return WindowID(candidate.windowID)
        }
        return fallbackWindowID
    }
}
