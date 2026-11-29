@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Testing

@Suite("M3 SnapEngine, Modes & LayoutGeometry")
struct SnapAndModeTests {
    @Test("All 17 SnapZone cases map 1:1 with ShortcutAction")
    func snapZoneBijectiveShortcutMapping() {
        #expect(SnapZone.allCases.count == 17)
        let snapActions = ShortcutAction.allCases.filter { $0.category == .snap }
        #expect(snapActions.count == 17)

        var mappedZones = Set<SnapZone>()
        for action in snapActions {
            let zone = SnapZone(shortcutAction: action)
            #expect(zone != nil)
            if let zone {
                #expect(zone.shortcutAction == action)
                mappedZones.insert(zone)
            }
        }
        #expect(mappedZones.count == 17)
        #expect(SnapZone(shortcutAction: .retileStage) == nil)
    }

    @Test("Gap-aware 16-zone frames respect outerInsets and innerGap without overlap")
    func gapAware16ZoneFrames() {
        let spacing = DisplaySpacingRule(
            outerInsets: DisplayEdgeInsets(top: 10, left: 12, bottom: 10, right: 12),
            innerGap: 8
        )
        let monitor = M3TestFixtures.makeMonitor(
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1055),
            primaryDisplayHeight: 1080,
            spacingRule: spacing
        )
        // CG visible: x=0, y=25, w=1920, h=1055. SafeArea: x=12, y=35, w=1896, h=1035.
        let safe = monitor.safeAreaFrame
        #expect(safe == CGRect(x: 12, y: 35, width: 1896, height: 1035))

        let engine = SnapEngine()

        let leftHalf = engine.targetFrame(for: .leftHalf, in: monitor)
        let rightHalf = engine.targetFrame(for: .rightHalf, in: monitor)
        #expect(leftHalf.minX == safe.minX)
        #expect(rightHalf.maxX == safe.maxX)
        #expect(abs((rightHalf.minX - leftHalf.maxX) - 8) <= 0.5)
        #expect(!leftHalf.intersects(rightHalf))

        let topHalf = engine.targetFrame(for: .topHalf, in: monitor)
        let bottomHalf = engine.targetFrame(for: .bottomHalf, in: monitor)
        #expect(topHalf.minY == safe.minY)
        #expect(bottomHalf.maxY == safe.maxY)
        #expect(abs((bottomHalf.minY - topHalf.maxY) - 8) <= 0.5)

        let tl = engine.targetFrame(for: .topLeftQuarter, in: monitor)
        let tr = engine.targetFrame(for: .topRightQuarter, in: monitor)
        let bl = engine.targetFrame(for: .bottomLeftQuarter, in: monitor)
        let br = engine.targetFrame(for: .bottomRightQuarter, in: monitor)
        #expect(!tl.intersects(tr))
        #expect(!tl.intersects(bl))
        #expect(!tr.intersects(br))
        #expect(!bl.intersects(br))

        let t1 = engine.targetFrame(for: .leftThird, in: monitor)
        let t2 = engine.targetFrame(for: .centerThird, in: monitor)
        let t3 = engine.targetFrame(for: .rightThird, in: monitor)
        #expect(abs((t2.minX - t1.maxX) - 8) <= 1.0)
        #expect(abs((t3.minX - t2.maxX) - 8) <= 1.0)
        #expect(t3.maxX == safe.maxX)

        let twoThirdsL = engine.targetFrame(for: .leftTwoThirds, in: monitor)
        let twoThirdsR = engine.targetFrame(for: .rightTwoThirds, in: monitor)
        #expect(twoThirdsL.minX == safe.minX)
        #expect(twoThirdsL.width > t1.width * 1.9)
        #expect(twoThirdsR.maxX == safe.maxX)
        #expect(twoThirdsR.width > t3.width * 1.9)

        let maxFrame = engine.targetFrame(for: .maximize, in: monitor)
        #expect(maxFrame == safe)

        let almostFrame = engine.targetFrame(for: .almostMaximize, in: monitor)
        let centerFrame = engine.targetFrame(for: .center, in: monitor)
        #expect(safe.contains(almostFrame))
        #expect(safe.contains(centerFrame))
        #expect(almostFrame.width > centerFrame.width)
        #expect(abs(centerFrame.midX - safe.midX) <= 1.0)
        #expect(abs(centerFrame.midY - safe.midY) <= 1.0)
    }

    @Test("Cursor-hit zone resolution handles corners, edges, and Shift/Option modifier overrides")
    func cursorHitZoneResolution() {
        let monitor = M3TestFixtures.makeMonitor(
            appKitFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            appKitVisibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            primaryDisplayHeight: 1080
        )
        let engine = SnapEngine()

        // Corners
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 8, y: 8), in: monitor) == .topLeftQuarter)
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 1912, y: 8), in: monitor) == .topRightQuarter)
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 8, y: 1072), in: monitor) == .bottomLeftQuarter)
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 1912, y: 1072), in: monitor) == .bottomRightQuarter)

        // Top edge + Option
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 960, y: 5), in: monitor) == .maximize)
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 960, y: 5), in: monitor, modifiers: .option) == .almostMaximize)

        // Left / Right edges + Shift / Option
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 5, y: 540), in: monitor) == .leftHalf)
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 5, y: 540), in: monitor, modifiers: .shift) == .leftThird)
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 5, y: 540), in: monitor, modifiers: .option) == .leftTwoThirds)

        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 1915, y: 540), in: monitor) == .rightHalf)
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 1915, y: 540), in: monitor, modifiers: .shift) == .rightThird)
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 1915, y: 540), in: monitor, modifiers: .option) == .rightTwoThirds)

        // Bottom edge + Shift (middle third -> centerThird) / Option (center)
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 960, y: 1075), in: monitor) == .bottomHalf)
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 960, y: 1075), in: monitor, modifiers: .shift) == .centerThird)
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 960, y: 1075), in: monitor, modifiers: .option) == .center)

        // Interior & outside bounds
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: 960, y: 540), in: monitor) == nil)
        #expect(engine.resolveZone(atCGPoint: CGPoint(x: -10, y: 500), in: monitor) == nil)
    }

    @Test("DefaultWindowMode cycling and LayoutModePolicy precedence work deterministically")
    func defaultWindowModeAndPolicy() {
        #expect(DefaultWindowMode.native.nextMode == .bentoBox)
        #expect(DefaultWindowMode.bentoBox.nextMode == .tabbedLayout)
        #expect(DefaultWindowMode.tabbedLayout.nextMode == .native)

        #expect(DefaultWindowMode(shortcutAction: .setModeNative) == .native)
        #expect(DefaultWindowMode(shortcutAction: .setModeBentoBox) == .bentoBox)
        #expect(DefaultWindowMode(shortcutAction: .setModeTabbedLayout) == .tabbedLayout)
        #expect(DefaultWindowMode(shortcutAction: .snapCenter) == nil)

        let policy = LayoutModePolicy(
            defaultMode: .native,
            displayModeOverrides: ["EXT-1": .bentoBox]
        )
        #expect(policy.resolveMode(stageMode: .tabbedLayout, displayStableKey: "EXT-1") == .bentoBox)
        #expect(policy.resolveMode(stageMode: .tabbedLayout, displayStableKey: "BUILTIN") == .tabbedLayout)
        #expect(policy.resolveMode(stageMode: nil, displayStableKey: "BUILTIN") == .native)
    }

    @Test("LayoutGeometry splitRect and primaryDisplayHeight behave cleanly")
    func layoutGeometryHelpers() {
        let rect = CGRect(x: 100, y: 50, width: 1010, height: 600)
        let (first, second, divider) = LayoutGeometry.splitRect(rect, axis: .horizontal, ratio: 0.5, gap: 10, dividerThickness: 12)
        #expect(first == CGRect(x: 100, y: 50, width: 500, height: 600))
        #expect(second == CGRect(x: 610, y: 50, width: 500, height: 600))
        #expect(divider.width == 12)
        #expect(abs(divider.midX - 605) <= 0.1)

        let main = M3TestFixtures.makeMonitor(displayID: 1, index: 1, appKitFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440), appKitVisibleFrame: CGRect(x: 0, y: 0, width: 2560, height: 1415), primaryDisplayHeight: 1440, isMain: true)
        let side = M3TestFixtures.makeMonitor(displayID: 2, index: 2, appKitFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1080), appKitVisibleFrame: CGRect(x: 2560, y: 0, width: 1920, height: 1055), primaryDisplayHeight: 1440, isMain: false)
        #expect(LayoutGeometry.primaryDisplayHeight(from: [side, main]) == 1440)
    }

    @Test("LayoutGeometry splitRect guards non-finite ratios and clamps effectiveGap when span < gap")
    func layoutGeometryNonFiniteAndSmallSpanSafety() {
        let base = CGRect(x: 100, y: 50, width: 1000, height: 800)
        for badRatio in [CGFloat.nan, .infinity, -.infinity] {
            let (first, second, divider) = LayoutGeometry.splitRect(
                base,
                axis: .horizontal,
                ratio: badRatio,
                gap: 10,
                dividerThickness: 12
            )
            #expect(first.minX.isFinite && first.width.isFinite && first.width > 0)
            #expect(second.minX.isFinite && second.width.isFinite && second.width > 0)
            #expect(divider.minX.isFinite && divider.width.isFinite)
            #expect(first.width == 495)
            #expect(second.width == 495)
        }

        // Narrower than gap (horizontal): second.minX and second.maxX must never exceed rect.maxX
        let narrow = CGRect(x: 100, y: 50, width: 4, height: 500)
        let (hFirst, hSecond, _) = LayoutGeometry.splitRect(narrow, axis: .horizontal, ratio: 0.5, gap: 10)
        #expect(hFirst == CGRect(x: 100, y: 50, width: 0, height: 500))
        #expect(hSecond.minX <= narrow.maxX)
        #expect(hSecond.maxX <= narrow.maxX)
        #expect(hSecond == CGRect(x: 104, y: 50, width: 0, height: 500))

        // Shorter than gap (vertical): second.minY and second.maxY must never exceed rect.maxY
        let short = CGRect(x: 20, y: 30, width: 500, height: 6)
        let (vFirst, vSecond, _) = LayoutGeometry.splitRect(short, axis: .vertical, ratio: 0.5, gap: 12)
        #expect(vFirst == CGRect(x: 20, y: 30, width: 500, height: 0))
        #expect(vSecond.minY <= short.maxY)
        #expect(vSecond.maxY <= short.maxY)
        #expect(vSecond == CGRect(x: 20, y: 36, width: 500, height: 0))

        // Sub-1pt fractional usable span never overflows rect.maxX
        let tiny = CGRect(x: 10, y: 10, width: 0.6, height: 100)
        let (tFirst, tSecond, _) = LayoutGeometry.splitRect(tiny, axis: .horizontal, ratio: 0.9, gap: 0)
        #expect(tFirst.maxX <= tiny.maxX)
        #expect(tSecond.maxX <= tiny.maxX)
    }
}
