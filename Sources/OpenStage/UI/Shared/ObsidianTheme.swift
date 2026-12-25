import AppKit
import OpenStagePersistence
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
            : Color(red: 22.0 / 255.0, green: 101.0 / 255.0, blue: 52.0 / 255.0) // #166534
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

    public static func warningBadgeText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 251.0 / 255.0, green: 191.0 / 255.0, blue: 36.0 / 255.0) // #FBBF24
            : Color(red: 120.0 / 255.0, green: 53.0 / 255.0, blue: 15.0 / 255.0) // #78350F (>= 6.5:1 on light tinted pills)
    }

    public static func destructive(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 239.0 / 255.0, green: 68.0 / 255.0, blue: 68.0 / 255.0) // #EF4444
            : Color(red: 185.0 / 255.0, green: 28.0 / 255.0, blue: 28.0 / 255.0) // #B91C1C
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

    // MARK: - Circadian & Daily Rhythm Tokens (WCAG >= 4.5:1 Verified)

    public static func circadianWarmTint(for scheme: ColorScheme) -> Color {
        _ = scheme
        return Color(red: 255.0 / 255.0, green: 147.0 / 255.0, blue: 41.0 / 255.0) // ~2200K warm amber
    }

    public static var circadianWarmTintNSColor: NSColor {
        NSColor(srgbRed: 255.0 / 255.0, green: 147.0 / 255.0, blue: 41.0 / 255.0, alpha: 1.0)
    }

    public static func sleepCurtainBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 14.0 / 255.0, green: 12.0 / 255.0, blue: 10.0 / 255.0) // #0E0C0A
            : Color(red: 247.0 / 255.0, green: 242.0 / 255.0, blue: 232.0 / 255.0) // #F7F2E8
    }

    public static func sleepCurtainCardBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 28.0 / 255.0, green: 23.0 / 255.0, blue: 19.0 / 255.0) // #1C1713
            : Color(red: 255.0 / 255.0, green: 252.0 / 255.0, blue: 246.0 / 255.0) // #FFFCF6
    }

    public static func sleepCurtainPrimaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 241.0 / 255.0, green: 235.0 / 255.0, blue: 224.0 / 255.0) // #F1EBE0
            : Color(red: 36.0 / 255.0, green: 28.0 / 255.0, blue: 22.0 / 255.0) // #241C16
    }

    public static func sleepCurtainSecondaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 196.0 / 255.0, green: 182.0 / 255.0, blue: 162.0 / 255.0) // #C4B6A2
            : Color(red: 92.0 / 255.0, green: 76.0 / 255.0, blue: 58.0 / 255.0) // #5C4C3A
    }

    public static func sleepCalmAccent(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 230.0 / 255.0, green: 168.0 / 255.0, blue: 92.0 / 255.0) // #E6A85C
            : Color(red: 146.0 / 255.0, green: 84.0 / 255.0, blue: 22.0 / 255.0) // #925416
    }

    public static func onSleepCalmAccent(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? sleepCurtainBackground(for: .dark) // #0E0C0A on #E6A85C (~9.0:1)
            : Color.white // #FFFFFF on #925416 (~6.0:1)
    }

    public static func cbtiAmberAccent(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 242.0 / 255.0, green: 158.0 / 255.0, blue: 76.0 / 255.0) // #F29E4C
            : Color(red: 154.0 / 255.0, green: 68.0 / 255.0, blue: 12.0 / 255.0) // #9A440C
    }

    public static func onCBTIAmberAccent(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? sleepCurtainBackground(for: .dark) // #0E0C0A on #F29E4C (~9.1:1)
            : Color.white // #FFFFFF on #9A440C (~6.5:1)
    }

    public static func sleepCalmAccentButtonContrast(for scheme: ColorScheme) -> Double {
        if scheme == .dark {
            return wcagContrastRatio(
                r1: 14.0 / 255.0, g1: 12.0 / 255.0, b1: 10.0 / 255.0,
                r2: 230.0 / 255.0, g2: 168.0 / 255.0, b2: 92.0 / 255.0
            )
        }
        return wcagContrastRatio(
            r1: 1.0, g1: 1.0, b1: 1.0,
            r2: 146.0 / 255.0, g2: 84.0 / 255.0, b2: 22.0 / 255.0
        )
    }

    public static func cbtiAmberAccentButtonContrast(for scheme: ColorScheme) -> Double {
        if scheme == .dark {
            return wcagContrastRatio(
                r1: 14.0 / 255.0, g1: 12.0 / 255.0, b1: 10.0 / 255.0,
                r2: 242.0 / 255.0, g2: 158.0 / 255.0, b2: 76.0 / 255.0
            )
        }
        return wcagContrastRatio(
            r1: 1.0, g1: 1.0, b1: 1.0,
            r2: 154.0 / 255.0, g2: 68.0 / 255.0, b2: 12.0 / 255.0
        )
    }

    public static func cbtiSurfaceBackground(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 36.0 / 255.0, green: 24.0 / 255.0, blue: 14.0 / 255.0) // #24180E
            : Color(red: 254.0 / 255.0, green: 243.0 / 255.0, blue: 224.0 / 255.0) // #FEF3E0
    }

    public static func circadianSleepDarkContrast() -> Double {
        wcagContrastRatio(
            r1: 241.0 / 255.0, g1: 235.0 / 255.0, b1: 224.0 / 255.0,
            r2: 14.0 / 255.0, g2: 12.0 / 255.0, b2: 10.0 / 255.0
        )
    }

    public static func circadianSleepLightContrast() -> Double {
        wcagContrastRatio(
            r1: 36.0 / 255.0, g1: 28.0 / 255.0, b1: 22.0 / 255.0,
            r2: 247.0 / 255.0, g2: 242.0 / 255.0, b2: 232.0 / 255.0
        )
    }

    public static func sleepAmbientGlow(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 230.0 / 255.0, green: 142.0 / 255.0, blue: 62.0 / 255.0).opacity(0.24)
            : Color(red: 217.0 / 255.0, green: 138.0 / 255.0, blue: 58.0 / 255.0).opacity(0.18)
    }

    public static func exerciseAmbientGlow(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 34.0 / 255.0, green: 197.0 / 255.0, blue: 142.0 / 255.0).opacity(0.22)
            : Color(red: 16.0 / 255.0, green: 148.0 / 255.0, blue: 102.0 / 255.0).opacity(0.15)
    }

    public static func breakAmbientGlow(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 218.0 / 255.0, green: 174.0 / 255.0, blue: 94.0 / 255.0).opacity(0.20)
            : Color(red: 186.0 / 255.0, green: 132.0 / 255.0, blue: 48.0 / 255.0).opacity(0.14)
    }

    public static func eyeCareBorderColor(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 245.0 / 255.0, green: 186.0 / 255.0, blue: 92.0 / 255.0)
            : Color(red: 180.0 / 255.0, green: 112.0 / 255.0, blue: 24.0 / 255.0)
    }

    public static func overlaySubtleSurface(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 255.0 / 255.0, green: 244.0 / 255.0, blue: 224.0 / 255.0).opacity(0.06)
            : Color(red: 36.0 / 255.0, green: 28.0 / 255.0, blue: 22.0 / 255.0).opacity(0.05)
    }

    public static func overlaySubtleBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 255.0 / 255.0, green: 236.0 / 255.0, blue: 204.0 / 255.0).opacity(0.16)
            : Color(red: 36.0 / 255.0, green: 28.0 / 255.0, blue: 22.0 / 255.0).opacity(0.14)
    }

    // MARK: - Editorial Curtain Sanctuary Tokens (V2.1)

    public enum CurtainAtmosphereTone: Sendable {
        case sleep
        case exercise
        case warmBreak
    }

    public static func curtainDeepBase(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 10.0 / 255.0, green: 11.0 / 255.0, blue: 15.0 / 255.0) // #0A0B0F
            : Color(red: 246.0 / 255.0, green: 242.0 / 255.0, blue: 234.0 / 255.0) // #F6F2EA
    }

    public static func curtainAtmosphereTop(for scheme: ColorScheme, tone: CurtainAtmosphereTone) -> Color {
        switch (scheme, tone) {
        case (.dark, .sleep):
            return Color(red: 62.0 / 255.0, green: 36.0 / 255.0, blue: 18.0 / 255.0).opacity(0.56)
        case (.light, .sleep):
            return Color(red: 242.0 / 255.0, green: 223.0 / 255.0, blue: 194.0 / 255.0).opacity(0.62)
        case (.dark, .exercise):
            return Color(red: 13.0 / 255.0, green: 52.0 / 255.0, blue: 44.0 / 255.0).opacity(0.56)
        case (.light, .exercise):
            return Color(red: 211.0 / 255.0, green: 239.0 / 255.0, blue: 229.0 / 255.0).opacity(0.62)
        case (.dark, .warmBreak):
            return Color(red: 54.0 / 255.0, green: 38.0 / 255.0, blue: 20.0 / 255.0).opacity(0.52)
        case (.light, .warmBreak):
            return Color(red: 242.0 / 255.0, green: 228.0 / 255.0, blue: 206.0 / 255.0).opacity(0.58)
        @unknown default:
            return Color(red: 62.0 / 255.0, green: 36.0 / 255.0, blue: 18.0 / 255.0).opacity(0.52)
        }
    }

    public static func curtainHorizonGlow(for scheme: ColorScheme, tone: CurtainAtmosphereTone) -> Color {
        switch (scheme, tone) {
        case (.dark, .sleep):
            return Color(red: 230.0 / 255.0, green: 148.0 / 255.0, blue: 72.0 / 255.0).opacity(0.18)
        case (.light, .sleep):
            return Color(red: 217.0 / 255.0, green: 146.0 / 255.0, blue: 64.0 / 255.0).opacity(0.16)
        case (.dark, .exercise):
            return Color(red: 34.0 / 255.0, green: 197.0 / 255.0, blue: 142.0 / 255.0).opacity(0.18)
        case (.light, .exercise):
            return Color(red: 16.0 / 255.0, green: 148.0 / 255.0, blue: 102.0 / 255.0).opacity(0.14)
        case (.dark, .warmBreak):
            return Color(red: 224.0 / 255.0, green: 174.0 / 255.0, blue: 92.0 / 255.0).opacity(0.16)
        case (.light, .warmBreak):
            return Color(red: 186.0 / 255.0, green: 132.0 / 255.0, blue: 48.0 / 255.0).opacity(0.13)
        @unknown default:
            return Color(red: 230.0 / 255.0, green: 148.0 / 255.0, blue: 72.0 / 255.0).opacity(0.16)
        }
    }

    public static func curtainGlassDockFill(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color.white.opacity(0.065)
            : Color(red: 28.0 / 255.0, green: 22.0 / 255.0, blue: 16.0 / 255.0).opacity(0.055)
    }

    public static func curtainGlassDockBorder(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 255.0 / 255.0, green: 241.0 / 255.0, blue: 218.0 / 255.0).opacity(0.14)
            : Color(red: 36.0 / 255.0, green: 28.0 / 255.0, blue: 22.0 / 255.0).opacity(0.14)
    }

    public static func curtainInputCapsuleFill(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 7.0 / 255.0, green: 7.0 / 255.0, blue: 9.0 / 255.0).opacity(0.58)
            : Color.white.opacity(0.78)
    }

    public static func curtainHairlineTrack(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 255.0 / 255.0, green: 244.0 / 255.0, blue: 226.0 / 255.0).opacity(0.12)
            : Color(red: 36.0 / 255.0, green: 28.0 / 255.0, blue: 22.0 / 255.0).opacity(0.12)
    }

    public static func sleepCurtainPrimaryNSColor(isDark: Bool) -> NSColor {
        if isDark {
            return NSColor(srgbRed: 241.0 / 255.0, green: 235.0 / 255.0, blue: 224.0 / 255.0, alpha: 1.0)
        }
        return NSColor(srgbRed: 36.0 / 255.0, green: 28.0 / 255.0, blue: 22.0 / 255.0, alpha: 1.0)
    }

    public static func curtainPrimaryOnDeepBaseContrast(for scheme: ColorScheme) -> Double {
        if scheme == .dark {
            return wcagContrastRatio(
                r1: 241.0 / 255.0, g1: 235.0 / 255.0, b1: 224.0 / 255.0,
                r2: 10.0 / 255.0, g2: 11.0 / 255.0, b2: 15.0 / 255.0
            )
        }
        return wcagContrastRatio(
            r1: 36.0 / 255.0, g1: 28.0 / 255.0, b1: 22.0 / 255.0,
            r2: 246.0 / 255.0, g2: 242.0 / 255.0, b2: 234.0 / 255.0
        )
    }

    // MARK: - Feature 005 Wave 3: Visual Spotlight & 4 WCAG-Verified Curtain Theme Palettes

    public static var visualSpotlightScrimNSColor: NSColor {
        NSColor(srgbRed: 7.0 / 255.0, green: 10.0 / 255.0, blue: 18.0 / 255.0, alpha: 1.0)
    }

    public static func visualSpotlightScrim(for scheme: ColorScheme, opacity: Double) -> Color {
        let clamped = FocusIntelligenceConfigurationRecord.clampSpotlightOpacity(opacity)
        if scheme == .dark {
            return Color(red: 7.0 / 255.0, green: 10.0 / 255.0, blue: 18.0 / 255.0).opacity(clamped)
        }
        return Color(red: 15.0 / 255.0, green: 23.0 / 255.0, blue: 42.0 / 255.0).opacity(clamped)
    }

    public struct SRGBTriple: Sendable, Equatable {
        public let r: Double
        public let g: Double
        public let b: Double

        public init(_ r255: Double, _ g255: Double, _ b255: Double) {
            self.r = r255 / 255.0
            self.g = g255 / 255.0
            self.b = b255 / 255.0
        }

        public init(unitR: Double, unitG: Double, unitB: Double) {
            self.r = unitR
            self.g = unitG
            self.b = unitB
        }

        public var color: Color {
            Color(red: r, green: g, blue: b)
        }

        public var nsColor: NSColor {
            NSColor(srgbRed: r, green: g, blue: b, alpha: 1.0)
        }

        public func composited(alpha: Double, over background: SRGBTriple) -> SRGBTriple {
            let a = min(max(0.0, alpha), 1.0)
            return SRGBTriple(
                unitR: a * r + (1.0 - a) * background.r,
                unitG: a * g + (1.0 - a) * background.g,
                unitB: a * b + (1.0 - a) * background.b
            )
        }
    }

    public struct CurtainThemeContrastAudit: Sendable, Equatable {
        public let primaryOnDeepBase: Double
        public let secondaryOnDeepBase: Double
        public let onAccentOnAccent: Double
    }

    private struct CurtainThemePaletteSpec: Sendable {
        let deepBase: SRGBTriple
        let primaryText: SRGBTriple
        let secondaryText: SRGBTriple
        let accent: SRGBTriple
        let onAccent: SRGBTriple
        let accentText: SRGBTriple
        let sleepTop: (SRGBTriple, Double)
        let sleepGlow: (SRGBTriple, Double)
        let exerciseTop: (SRGBTriple, Double)
        let exerciseGlow: (SRGBTriple, Double)
        let warmBreakTop: (SRGBTriple, Double)
        let warmBreakGlow: (SRGBTriple, Double)
    }

    private static func curtainPaletteSpec(for scheme: ColorScheme, theme: CurtainThemeID) -> CurtainThemePaletteSpec {
        let isDark = (scheme == .dark)
        switch (theme, isDark) {
        case (.nocturnalAmber, true):
            return CurtainThemePaletteSpec(
                deepBase: SRGBTriple(10, 11, 15),
                primaryText: SRGBTriple(241, 235, 224),
                secondaryText: SRGBTriple(196, 182, 162),
                accent: SRGBTriple(230, 168, 92),
                onAccent: SRGBTriple(14, 12, 10),
                accentText: SRGBTriple(242, 186, 110),
                sleepTop: (SRGBTriple(62, 36, 18), 0.56),
                sleepGlow: (SRGBTriple(230, 148, 72), 0.18),
                exerciseTop: (SRGBTriple(13, 52, 44), 0.56),
                exerciseGlow: (SRGBTriple(34, 197, 142), 0.18),
                warmBreakTop: (SRGBTriple(54, 38, 20), 0.52),
                warmBreakGlow: (SRGBTriple(224, 174, 92), 0.16)
            )
        case (.nocturnalAmber, false):
            return CurtainThemePaletteSpec(
                deepBase: SRGBTriple(246, 242, 234),
                primaryText: SRGBTriple(36, 28, 22),
                secondaryText: SRGBTriple(92, 76, 58),
                accent: SRGBTriple(146, 84, 22),
                onAccent: SRGBTriple(255, 255, 255),
                accentText: SRGBTriple(117, 58, 10),
                sleepTop: (SRGBTriple(242, 223, 194), 0.54),
                sleepGlow: (SRGBTriple(217, 146, 64), 0.14),
                exerciseTop: (SRGBTriple(211, 239, 229), 0.54),
                exerciseGlow: (SRGBTriple(16, 148, 102), 0.12),
                warmBreakTop: (SRGBTriple(242, 228, 206), 0.52),
                warmBreakGlow: (SRGBTriple(186, 132, 48), 0.12)
            )

        case (.alpineAurora, true):
            return CurtainThemePaletteSpec(
                deepBase: SRGBTriple(7, 18, 17),
                primaryText: SRGBTriple(232, 246, 242),
                secondaryText: SRGBTriple(164, 199, 190),
                accent: SRGBTriple(52, 211, 153),
                onAccent: SRGBTriple(5, 35, 26),
                accentText: SRGBTriple(110, 231, 183),
                sleepTop: (SRGBTriple(14, 59, 51), 0.54),
                sleepGlow: (SRGBTriple(44, 200, 150), 0.16),
                exerciseTop: (SRGBTriple(16, 68, 56), 0.56),
                exerciseGlow: (SRGBTriple(52, 211, 153), 0.18),
                warmBreakTop: (SRGBTriple(20, 56, 52), 0.50),
                warmBreakGlow: (SRGBTriple(74, 204, 168), 0.15)
            )
        case (.alpineAurora, false):
            return CurtainThemePaletteSpec(
                deepBase: SRGBTriple(238, 246, 243),
                primaryText: SRGBTriple(17, 40, 34),
                secondaryText: SRGBTriple(53, 89, 80),
                accent: SRGBTriple(14, 111, 82),
                onAccent: SRGBTriple(255, 255, 255),
                accentText: SRGBTriple(9, 82, 59),
                sleepTop: (SRGBTriple(203, 232, 222), 0.52),
                sleepGlow: (SRGBTriple(16, 148, 102), 0.12),
                exerciseTop: (SRGBTriple(196, 234, 220), 0.54),
                exerciseGlow: (SRGBTriple(20, 156, 110), 0.13),
                warmBreakTop: (SRGBTriple(212, 235, 227), 0.50),
                warmBreakGlow: (SRGBTriple(26, 142, 106), 0.12)
            )

        case (.frostMist, true):
            return CurtainThemePaletteSpec(
                deepBase: SRGBTriple(10, 17, 26),
                primaryText: SRGBTriple(237, 244, 250),
                secondaryText: SRGBTriple(169, 192, 214),
                accent: SRGBTriple(96, 184, 240),
                onAccent: SRGBTriple(7, 26, 43),
                accentText: SRGBTriple(138, 208, 250),
                sleepTop: (SRGBTriple(22, 44, 70), 0.54),
                sleepGlow: (SRGBTriple(86, 180, 233), 0.16),
                exerciseTop: (SRGBTriple(18, 52, 72), 0.56),
                exerciseGlow: (SRGBTriple(72, 194, 224), 0.16),
                warmBreakTop: (SRGBTriple(26, 46, 68), 0.50),
                warmBreakGlow: (SRGBTriple(108, 182, 232), 0.15)
            )
        case (.frostMist, false):
            return CurtainThemePaletteSpec(
                deepBase: SRGBTriple(239, 244, 249),
                primaryText: SRGBTriple(18, 33, 51),
                secondaryText: SRGBTriple(58, 81, 107),
                accent: SRGBTriple(18, 92, 148),
                onAccent: SRGBTriple(255, 255, 255),
                accentText: SRGBTriple(12, 69, 112),
                sleepTop: (SRGBTriple(210, 227, 244), 0.52),
                sleepGlow: (SRGBTriple(43, 123, 185), 0.12),
                exerciseTop: (SRGBTriple(204, 230, 242), 0.54),
                exerciseGlow: (SRGBTriple(32, 132, 176), 0.12),
                warmBreakTop: (SRGBTriple(216, 230, 244), 0.50),
                warmBreakGlow: (SRGBTriple(52, 128, 184), 0.12)
            )

        case (.deepIndigo, true):
            return CurtainThemePaletteSpec(
                deepBase: SRGBTriple(12, 11, 26),
                primaryText: SRGBTriple(240, 239, 252),
                secondaryText: SRGBTriple(183, 179, 218),
                accent: SRGBTriple(165, 153, 255),
                onAccent: SRGBTriple(17, 13, 46),
                accentText: SRGBTriple(196, 188, 255),
                sleepTop: (SRGBTriple(35, 30, 79), 0.54),
                sleepGlow: (SRGBTriple(139, 124, 246), 0.16),
                exerciseTop: (SRGBTriple(30, 38, 84), 0.56),
                exerciseGlow: (SRGBTriple(124, 140, 248), 0.16),
                warmBreakTop: (SRGBTriple(42, 32, 76), 0.50),
                warmBreakGlow: (SRGBTriple(154, 132, 242), 0.15)
            )
        case (.deepIndigo, false):
            return CurtainThemePaletteSpec(
                deepBase: SRGBTriple(242, 241, 250),
                primaryText: SRGBTriple(26, 23, 56),
                secondaryText: SRGBTriple(72, 67, 112),
                accent: SRGBTriple(67, 56, 168),
                onAccent: SRGBTriple(255, 255, 255),
                accentText: SRGBTriple(49, 38, 133),
                sleepTop: (SRGBTriple(220, 217, 244), 0.52),
                sleepGlow: (SRGBTriple(91, 79, 207), 0.12),
                exerciseTop: (SRGBTriple(215, 221, 246), 0.54),
                exerciseGlow: (SRGBTriple(79, 98, 204), 0.12),
                warmBreakTop: (SRGBTriple(224, 219, 244), 0.50),
                warmBreakGlow: (SRGBTriple(102, 86, 202), 0.12)
            )
        }
    }

    public static func curtainDeepBase(for scheme: ColorScheme, theme: CurtainThemeID) -> Color {
        curtainPaletteSpec(for: scheme, theme: theme).deepBase.color
    }

    public static func curtainAtmosphereTop(
        for scheme: ColorScheme,
        theme: CurtainThemeID,
        tone: CurtainAtmosphereTone
    ) -> Color {
        let spec = curtainPaletteSpec(for: scheme, theme: theme)
        let pair: (SRGBTriple, Double) = {
            switch tone {
            case .sleep: return spec.sleepTop
            case .exercise: return spec.exerciseTop
            case .warmBreak: return spec.warmBreakTop
            }
        }()
        return pair.0.color.opacity(pair.1)
    }

    public static func curtainHorizonGlow(
        for scheme: ColorScheme,
        theme: CurtainThemeID,
        tone: CurtainAtmosphereTone
    ) -> Color {
        let spec = curtainPaletteSpec(for: scheme, theme: theme)
        let pair: (SRGBTriple, Double) = {
            switch tone {
            case .sleep: return spec.sleepGlow
            case .exercise: return spec.exerciseGlow
            case .warmBreak: return spec.warmBreakGlow
            }
        }()
        return pair.0.color.opacity(pair.1)
    }

    public static func curtainPrimaryText(for scheme: ColorScheme, theme: CurtainThemeID) -> Color {
        curtainPaletteSpec(for: scheme, theme: theme).primaryText.color
    }

    public static func curtainSecondaryText(for scheme: ColorScheme, theme: CurtainThemeID) -> Color {
        curtainPaletteSpec(for: scheme, theme: theme).secondaryText.color
    }

    public static func curtainAccent(for scheme: ColorScheme, theme: CurtainThemeID) -> Color {
        curtainPaletteSpec(for: scheme, theme: theme).accent.color
    }

    public static func curtainOnAccent(for scheme: ColorScheme, theme: CurtainThemeID) -> Color {
        curtainPaletteSpec(for: scheme, theme: theme).onAccent.color
    }

    public static func curtainAccentText(for scheme: ColorScheme, theme: CurtainThemeID) -> Color {
        curtainPaletteSpec(for: scheme, theme: theme).accentText.color
    }

    public static func curtainPrimaryNSColor(isDark: Bool, theme: CurtainThemeID) -> NSColor {
        curtainPaletteSpec(for: isDark ? .dark : .light, theme: theme).primaryText.nsColor
    }

    public static func curtainThemeContrastAudit(
        for scheme: ColorScheme,
        theme: CurtainThemeID
    ) -> CurtainThemeContrastAudit {
        let spec = curtainPaletteSpec(for: scheme, theme: theme)
        let primary = wcagContrastRatio(
            r1: spec.primaryText.r, g1: spec.primaryText.g, b1: spec.primaryText.b,
            r2: spec.deepBase.r, g2: spec.deepBase.g, b2: spec.deepBase.b
        )
        let secondary = wcagContrastRatio(
            r1: spec.secondaryText.r, g1: spec.secondaryText.g, b1: spec.secondaryText.b,
            r2: spec.deepBase.r, g2: spec.deepBase.g, b2: spec.deepBase.b
        )
        let onAccent = wcagContrastRatio(
            r1: spec.onAccent.r, g1: spec.onAccent.g, b1: spec.onAccent.b,
            r2: spec.accent.r, g2: spec.accent.g, b2: spec.accent.b
        )
        return CurtainThemeContrastAudit(
            primaryOnDeepBase: primary,
            secondaryOnDeepBase: secondary,
            onAccentOnAccent: onAccent
        )
    }

    public static func curtainAccentTextOnGlowPeakContrast(
        for scheme: ColorScheme,
        theme: CurtainThemeID,
        tone: CurtainAtmosphereTone
    ) -> Double {
        let spec = curtainPaletteSpec(for: scheme, theme: theme)
        let topPair: (SRGBTriple, Double)
        let glowPair: (SRGBTriple, Double)
        switch tone {
        case .sleep:
            topPair = spec.sleepTop
            glowPair = spec.sleepGlow
        case .exercise:
            topPair = spec.exerciseTop
            glowPair = spec.exerciseGlow
        case .warmBreak:
            topPair = spec.warmBreakTop
            glowPair = spec.warmBreakGlow
        }
        let afterTop = topPair.0.composited(alpha: topPair.1, over: spec.deepBase)
        let glowPeak = glowPair.0.composited(alpha: glowPair.1, over: afterTop)
        return wcagContrastRatio(
            r1: spec.accentText.r, g1: spec.accentText.g, b1: spec.accentText.b,
            r2: glowPeak.r, g2: glowPeak.g, b2: glowPeak.b
        )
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
