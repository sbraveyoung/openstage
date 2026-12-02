import AppKit
@testable import OpenStageUI
import SwiftUI
import Testing

@Suite("Obsidian Pro HUD Theme Tokens & Primitives")
struct ObsidianThemeTests {
    @Test("Geometry and motion constants match Obsidian Pro HUD spec")
    func geometryAndMotionConstants() {
        #expect(ObsidianTheme.panelCornerRadius == 12.0)
        #expect(ObsidianTheme.cardCornerRadius == 8.0)
        #expect(ObsidianTheme.tabCornerRadius == 6.0)
        #expect(ObsidianTheme.keycapCornerRadius == 4.0)
        #expect(ObsidianTheme.borderWidth == 1.0)
        #expect(ObsidianTheme.activeBorderWidth == 1.5)
        #expect(ObsidianTheme.fastDuration == 0.10)
        #expect(ObsidianTheme.transitionAnimation(reduceMotion: true) == nil)
        #expect(ObsidianTheme.transitionAnimation(reduceMotion: false) != nil)
    }

    @Test("WCAG 2.1 contrast meets >= 4.5:1 across all Obsidian Dark and Light pairs")
    func wcagContrastCompliance() {
        typealias RGB = (r: Double, g: Double, b: Double)
        func ratio(_ a: RGB, _ b: RGB) -> Double {
            ObsidianTheme.wcagContrastRatio(r1: a.r, g1: a.g, b1: a.b, r2: b.r, g2: b.g, b2: b.b)
        }

        // Dark mode palette
        let dPanel: RGB = (11 / 255.0, 15 / 255.0, 25 / 255.0)
        let dCard: RGB = (19 / 255.0, 27 / 255.0, 46 / 255.0)
        let dWell: RGB = (8 / 255.0, 11 / 255.0, 18 / 255.0)
        let dPrimaryText: RGB = (248 / 255.0, 250 / 255.0, 252 / 255.0)
        let dSecondaryText: RGB = (148 / 255.0, 163 / 255.0, 184 / 255.0)
        let dPrimary: RGB = (34 / 255.0, 197 / 255.0, 94 / 255.0)
        let dOnPrimary: RGB = (5 / 255.0, 46 / 255.0, 22 / 255.0)
        let dAccentText: RGB = (74 / 255.0, 222 / 255.0, 128 / 255.0)

        for surface in [dPanel, dCard, dWell] {
            #expect(ratio(dPrimaryText, surface) >= 4.5)
            #expect(ratio(dSecondaryText, surface) >= 4.5)
        }
        #expect(ratio(dOnPrimary, dPrimary) >= 4.5)
        #expect(ratio(dAccentText, dCard) >= 4.5)

        // Light mode palette
        let lPanel: RGB = (241 / 255.0, 245 / 255.0, 249 / 255.0)
        let lCard: RGB = (1.0, 1.0, 1.0)
        let lWell: RGB = (226 / 255.0, 232 / 255.0, 240 / 255.0)
        let lPrimaryText: RGB = (15 / 255.0, 23 / 255.0, 42 / 255.0)
        let lSecondaryText: RGB = (71 / 255.0, 85 / 255.0, 105 / 255.0)
        let lPrimary: RGB = (21 / 255.0, 128 / 255.0, 61 / 255.0)
        let lOnPrimary: RGB = (1.0, 1.0, 1.0)
        let lAccentText: RGB = (21 / 255.0, 128 / 255.0, 61 / 255.0)

        for surface in [lPanel, lCard, lWell] {
            #expect(ratio(lPrimaryText, surface) >= 4.5)
            #expect(ratio(lSecondaryText, surface) >= 4.5)
        }
        #expect(ratio(lOnPrimary, lPrimary) >= 4.5)
        #expect(ratio(lAccentText, lCard) >= 4.5)
    }

    @Test("Dynamic AppKit panelTintNSColor resolves distinct Dark Aqua and Aqua appearances")
    @MainActor
    func panelTintNSColorResolution() {
        let tint = ObsidianTheme.panelTintNSColor
        guard let darkApp = NSAppearance(named: .darkAqua),
              let lightApp = NSAppearance(named: .aqua) else {
            Issue.record("Failed to resolve system NSAppearance names")
            return
        }

        var darkRed: CGFloat = 0
        var lightRed: CGFloat = 0

        darkApp.performAsCurrentDrawingAppearance {
            if let srgb = tint.usingColorSpace(.sRGB) {
                darkRed = srgb.redComponent
            }
        }
        lightApp.performAsCurrentDrawingAppearance {
            if let srgb = tint.usingColorSpace(.sRGB) {
                lightRed = srgb.redComponent
            }
        }

        #expect(darkRed < 0.10)
        #expect(lightRed > 0.85)
    }

    @Test("Obsidian UI primitives render non-zero layout bounds in both dark and light schemes")
    @MainActor
    func swiftUIPrimitivesRenderSmokeTest() {
        for scheme in [ColorScheme.dark, ColorScheme.light] {
            let content = VStack(alignment: .leading, spacing: 8) {
                ObsidianKeycapBadge("⌘Tab", highlighted: true)
                GlassStatusBadge("TileGrid", tone: .info, compact: true)
                GlassBanner(tone: .warning, message: "Obsidian HUD Check")
                GlassCard(isSelected: true, isInteractive: true) {
                    Text("Stage 1")
                }
            }
            .padding(12)
            .obsidianPanelChrome()
            .environment(\.colorScheme, scheme)

            let hosting = NSHostingView(rootView: content)
            let size = hosting.fittingSize
            #expect(size.width > 50)
            #expect(size.height > 50)
        }
    }
}
