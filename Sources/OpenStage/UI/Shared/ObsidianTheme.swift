import AppKit
import SwiftUI

/// Style B ("Obsidian Pro HUD") centralized design tokens, contrast math, and machined SwiftUI chrome.
/// Pure Apple system frameworks only (`AppKit` + `SwiftUI`), Swift 6 `Sendable`-safe.
public enum ObsidianTheme: Sendable {
    // MARK: - Geometry & Motion Tokens

    public static let panelCornerRadius: CGFloat = 12.0
    public static let cardCornerRadius: CGFloat = 8.0
    public static let tabCornerRadius: CGFloat = 6.0
    public static let keycapCornerRadius: CGFloat = 4.0

    public static let hudTinyFontSize: CGFloat = 10.0
    public static let hudCaptionFontSize: CGFloat = 11.0
    public static let hudBodyFontSize: CGFloat = 12.0
    public static let hudLabelFontSize: CGFloat = 13.0
    public static let hudSubtitleFontSize: CGFloat = 15.0
    public static let hudTitleFontSize: CGFloat = 16.0
    public static let iconButtonMinHitSize: CGFloat = 24.0

    public static let borderWidth: CGFloat = 1.0
    public static let activeBorderWidth: CGFloat = 1.5
    public static let fastDuration: TimeInterval = 0.10

    // MARK: - Native Window Traffic Lights & Notification Indicator

    public static let trafficRed = Color(red: 1.0, green: 0.373, blue: 0.341)
    public static let trafficYellow = Color(red: 0.996, green: 0.737, blue: 0.180)
    public static let trafficGreen = Color(red: 0.157, green: 0.784, blue: 0.251)
    public static let notificationDotRed = Color(red: 1.0, green: 0.231, blue: 0.188)

    public static func transitionAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: fastDuration)
    }

    public static func reorderAnimation(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .spring(duration: 0.26, bounce: 0.14)
    }

    // MARK: - Surface Palette Tokens

    public static func panelBackground(for scheme: ColorScheme, opacity: Double? = nil) -> Color {
        if scheme == .dark {
            let alpha = min(max(0.0, opacity ?? 0.90), 1.0)
            return Color(red: 11.0 / 255.0, green: 15.0 / 255.0, blue: 25.0 / 255.0).opacity(alpha) // #0B0F19
        }
        let alpha = min(max(0.0, opacity ?? 0.92), 1.0)
        return Color(red: 241.0 / 255.0, green: 245.0 / 255.0, blue: 249.0 / 255.0).opacity(alpha) // #F1F5F9
    }

    public static func cardBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 19.0 / 255.0, green: 27.0 / 255.0, blue: 46.0 / 255.0) // #131B2E
            : Color.white // #FFFFFF
    }

    public static func elevatedBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 27.0 / 255.0, green: 37.0 / 255.0, blue: 60.0 / 255.0) // #1B253C
            : Color(red: 226.0 / 255.0, green: 232.0 / 255.0, blue: 240.0 / 255.0) // #E2E8F0
    }

    public static func wellBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 8.0 / 255.0, green: 11.0 / 255.0, blue: 18.0 / 255.0) // #080B12
            : Color(red: 226.0 / 255.0, green: 232.0 / 255.0, blue: 240.0 / 255.0) // #E2E8F0
    }

    public static func border(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 43.0 / 255.0, green: 57.0 / 255.0, blue: 84.0 / 255.0) // #2B3954
            : Color(red: 203.0 / 255.0, green: 213.0 / 255.0, blue: 225.0 / 255.0) // #CBD5E1
    }

    public static func strongBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 71.0 / 255.0, green: 85.0 / 255.0, blue: 105.0 / 255.0) // #475569
            : Color(red: 100.0 / 255.0, green: 116.0 / 255.0, blue: 139.0 / 255.0) // #64748B
    }

    public static func specularTop(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 148.0 / 255.0, green: 163.0 / 255.0, blue: 184.0 / 255.0).opacity(0.22)
            : Color.white.opacity(0.90)
    }

    // MARK: - Semantic & Accent Palette Tokens

    public static func primaryAccent(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 34.0 / 255.0, green: 197.0 / 255.0, blue: 94.0 / 255.0) // #22C55E
            : Color(red: 21.0 / 255.0, green: 128.0 / 255.0, blue: 61.0 / 255.0) // #15803D
    }

    public static func onPrimary(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 5.0 / 255.0, green: 46.0 / 255.0, blue: 22.0 / 255.0) // #052E16
            : Color.white // #FFFFFF
    }

    public static func accentText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 74.0 / 255.0, green: 222.0 / 255.0, blue: 128.0 / 255.0) // #4ADE80
            : Color(red: 21.0 / 255.0, green: 128.0 / 255.0, blue: 61.0 / 255.0) // #15803D
    }

    public static func secondaryAccent(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 56.0 / 255.0, green: 189.0 / 255.0, blue: 248.0 / 255.0) // #38BDF8
            : Color(red: 3.0 / 255.0, green: 105.0 / 255.0, blue: 161.0 / 255.0) // #0369A1
    }

    public static func warning(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 245.0 / 255.0, green: 158.0 / 255.0, blue: 11.0 / 255.0) // #F59E0B
            : Color(red: 180.0 / 255.0, green: 83.0 / 255.0, blue: 9.0 / 255.0) // #B45309
    }

    public static func destructive(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 239.0 / 255.0, green: 68.0 / 255.0, blue: 68.0 / 255.0) // #EF4444
            : Color(red: 220.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0) // #DC2626
    }

    public static func primaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 248.0 / 255.0, green: 250.0 / 255.0, blue: 252.0 / 255.0) // #F8FAFC
            : Color(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0) // #0F172A
    }

    public static func secondaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 148.0 / 255.0, green: 163.0 / 255.0, blue: 184.0 / 255.0) // #94A3B8
            : Color(red: 71.0 / 255.0, green: 85.0 / 255.0, blue: 105.0 / 255.0) // #475569
    }

    // MARK: - AppKit Dynamic Panel Tint

    public static var panelTintNSColor: NSColor {
        NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            if isDark {
                return NSColor(
                    srgbRed: 11.0 / 255.0,
                    green: 15.0 / 255.0,
                    blue: 25.0 / 255.0,
                    alpha: 0.78
                )
            }
            return NSColor(
                srgbRed: 241.0 / 255.0,
                green: 245.0 / 255.0,
                blue: 249.0 / 255.0,
                alpha: 0.75
            )
        }
    }

    // MARK: - WCAG 2.1 Contrast Verification Helper

    public static func wcagContrastRatio(
        r1: Double,
        g1: Double,
        b1: Double,
        r2: Double,
        g2: Double,
        b2: Double
    ) -> Double {
        func linearize(_ channel: Double) -> Double {
            let clamped = min(max(0.0, channel), 1.0)
            return clamped <= 0.03928 ? (clamped / 12.92) : pow((clamped + 0.055) / 1.055, 2.4)
        }
        func luminance(_ r: Double, _ g: Double, _ b: Double) -> Double {
            0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
        }
        let l1 = luminance(r1, g1, b1)
        let l2 = luminance(r2, g2, b2)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }
}

// MARK: - Machined Keycap Badge

/// Monospace keyboard shortcut / technical badge styled with Obsidian `4pt` corners and `1pt` slate border.
public struct ObsidianKeycapBadge: View {
    @Environment(\.colorScheme) private var colorScheme

    public var text: String
    public var highlighted: Bool

    public init(_ text: String, highlighted: Bool = false) {
        self.text = text
        self.highlighted = highlighted
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: ObsidianTheme.keycapCornerRadius, style: .continuous)
        let accent = ObsidianTheme.primaryAccent(for: colorScheme)
        let fg = highlighted ? ObsidianTheme.accentText(for: colorScheme) : ObsidianTheme.primaryText(for: colorScheme)
        let fill = highlighted
            ? accent.opacity(colorScheme == .dark ? 0.22 : 0.14)
            : ObsidianTheme.cardBackground(for: colorScheme)
        let stroke = highlighted ? accent.opacity(0.70) : ObsidianTheme.border(for: colorScheme)

        Text(text)
            .font(.system(size: ObsidianTheme.hudCaptionFontSize, weight: .semibold, design: .monospaced))
            .monospacedDigit()
            .foregroundStyle(fg)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                ZStack {
                    shape.fill(fill)
                    shape.strokeBorder(stroke, lineWidth: ObsidianTheme.borderWidth)
                }
            )
            .shadow(
                color: Color.black.opacity(colorScheme == .dark ? 0.35 : 0.08),
                radius: 1,
                x: 0,
                y: 1
            )
    }
}

// MARK: - Obsidian Panel Chrome Modifier

/// Renders the Style B Obsidian command-HUD pod fill, crisp `1pt` border, and `0.5pt` top sheen
/// without adding a second `SystemGlassView` instance inside a `LiquidGlassPanel`.
public struct ObsidianPanelChromeModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    public var cornerRadius: CGFloat
    public var opacity: Double?

    public init(cornerRadius: CGFloat = ObsidianTheme.panelCornerRadius, opacity: Double? = nil) {
        self.cornerRadius = cornerRadius
        self.opacity = opacity
    }

    public func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .background(
                ZStack {
                    shape.fill(ObsidianTheme.panelBackground(for: colorScheme, opacity: opacity))
                    shape
                        .strokeBorder(ObsidianTheme.specularTop(for: colorScheme), lineWidth: 0.5)
                        .padding(0.5)
                    shape.strokeBorder(ObsidianTheme.border(for: colorScheme), lineWidth: ObsidianTheme.borderWidth)
                }
                .allowsHitTesting(false)
            )
    }
}

public extension View {
    func obsidianPanelChrome(
        cornerRadius: CGFloat = ObsidianTheme.panelCornerRadius,
        opacity: Double? = nil
    ) -> some View {
        modifier(ObsidianPanelChromeModifier(cornerRadius: cornerRadius, opacity: opacity))
    }
}
