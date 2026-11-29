@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import AppKit
import CoreGraphics
import Foundation
import os
import Testing

@Suite("M5 SnapWheel Polar Geometry, Trajectory Guard & Haptics")
struct SnapWheelGeometryAndTrajectoryTests {
    @Test("12-o'clock clockwise polar coordinates and inner sector hit-testing across N = 2...12")
    func polarHitTestingAcrossSectorCounts() {
        // Cardinal directions in AppKit local coordinates (+Y up)
        let top = SnapWheelGeometry.polarCoordinates(forLocalAppKitPoint: CGPoint(x: 0, y: 50))
        let right = SnapWheelGeometry.polarCoordinates(forLocalAppKitPoint: CGPoint(x: 50, y: 0))
        let bottom = SnapWheelGeometry.polarCoordinates(forLocalAppKitPoint: CGPoint(x: 0, y: -50))
        let left = SnapWheelGeometry.polarCoordinates(forLocalAppKitPoint: CGPoint(x: -50, y: 0))

        #expect(abs(top.angleRadians - 0.0) < 1e-6)
        #expect(abs(right.angleRadians - .pi / 2.0) < 1e-6)
        #expect(abs(bottom.angleRadians - .pi) < 1e-6)
        #expect(abs(left.angleRadians - 1.5 * .pi) < 1e-6)

        for count in 2...12 {
            for sectorIdx in 0..<count {
                let centerAngle = SnapWheelGeometry.sectorCenterAngle(index: sectorIdx, totalSectors: count)
                let resolved = SnapWheelGeometry.innerSectorIndex(angleRadians: centerAngle, sectorCount: count)
                #expect(resolved == sectorIdx)
            }
        }

        // Just before 12 o'clock (358 deg) still maps to sector 0 for 8 sectors
        let nearTopLeft = SnapWheelGeometry.normalizeAngle(-0.03)
        #expect(SnapWheelGeometry.innerSectorIndex(angleRadians: nearTopLeft, sectorCount: 8) == 0)
    }

    @Test("Outer submenu angular fan-out centers symmetrically around parent bisector")
    func outerSubmenuFanOutAlignment() {
        let parentCount = 8
        let subCount = 3
        let parentIndex = 2 // 3 o'clock (90 deg = pi/2)
        let parentCenter = SnapWheelGeometry.sectorCenterAngle(index: parentIndex, totalSectors: parentCount)

        let midRange = SnapWheelGeometry.outerSubItemAngleRange(
            parentIndex: parentIndex,
            parentCount: parentCount,
            subIndex: 1,
            subCount: subCount
        )
        #expect(abs(midRange.midAngle - parentCenter) < 1e-6)

        for subIdx in 0..<subCount {
            let range = SnapWheelGeometry.outerSubItemAngleRange(
                parentIndex: parentIndex,
                parentCount: parentCount,
                subIndex: subIdx,
                subCount: subCount
            )
            let hit = SnapWheelGeometry.outerSubItemIndex(
                angleRadians: range.midAngle,
                parentIndex: parentIndex,
                parentCount: parentCount,
                subCount: subCount
            )
            #expect(hit == subIdx)
        }
    }

    @Test("Rapid tangential sweep across inner sectors into outer ring does NOT misfire wrong submenu")
    func rapidSweepAntiMisfire() {
        let config = SnapWheelConfiguration.defaultPreset
        var guardState = SnapWheelTrajectoryGuard()

        // Start in dead zone
        #expect(
            guardState.update(localAppKitPoint: CGPoint(x: 0, y: 0), timestamp: 1.000, configuration: config)
                == .deadZone
        )

        // Enter sector 0 (12 o'clock) briefly, then whip tangentially across sector 1 into sector 2's outer ring in 16ms
        _ = guardState.update(localAppKitPoint: CGPoint(x: 0, y: 50), timestamp: 1.010, configuration: config)
        let sweepAcross1 = guardState.update(
            localAppKitPoint: CGPoint(x: 50, y: 50), // 45 deg (sector 1), r ~= 70.7
            timestamp: 1.018,
            configuration: config
        )
        #expect(sweepAcross1.activeSubIndex == nil)

        let sweepIntoOuter2 = guardState.update(
            localAppKitPoint: CGPoint(x: 110, y: 0), // 90 deg (sector 2), r = 110
            timestamp: 1.026,
            configuration: config
        )
        // Must NOT lock sector 0 or sector 1's submenu while sweeping rapidly!
        if case .outerSubmenu = sweepIntoOuter2 {
            Issue.record("Rapid sweep should not lock outer submenu immediately: \(sweepIntoOuter2)")
        }
        #expect(sweepIntoOuter2.activeInnerIndex == 2)
    }

    @Test("Radial intent or inner-ring dwell locks outer submenu, and outer-ring parent lock + hysteresis hold steady")
    func dwellRadialIntentAndOuterParentLockHysteresis() {
        let config = SnapWheelConfiguration.defaultPreset
        var guardState = SnapWheelTrajectoryGuard()

        // 1. Enter sector 6 (9 o'clock = Left) in inner ring and dwell >= 90ms
        let s1 = guardState.update(localAppKitPoint: CGPoint(x: -50, y: 0), timestamp: 10.000, configuration: config)
        #expect(s1 == .innerSector(index: 6, enteredAt: 10.000, submenuArmed: false))

        let s2 = guardState.update(localAppKitPoint: CGPoint(x: -52, y: 0), timestamp: 10.100, configuration: config)
        #expect(s2 == .innerSector(index: 6, enteredAt: 10.000, submenuArmed: true))

        // 2. Push outward into outer ring -> locks parentIndex == 6
        let outerLocked = guardState.update(localAppKitPoint: CGPoint(x: -115, y: 0), timestamp: 10.120, configuration: config)
        guard case let .outerSubmenu(parentIndex, _, _) = outerLocked else {
            Issue.record("Expected outerSubmenu lock after dwell, got \(outerLocked)")
            return
        }
        #expect(parentIndex == 6)

        // 3. Sweep 120 degrees clockwise while in outer ring -> parentIndex stays locked to 6!
        let sweptOuter = guardState.update(localAppKitPoint: CGPoint(x: 0, y: 120), timestamp: 10.180, configuration: config)
        guard case let .outerSubmenu(lockedParentAfterSweep, _, _) = sweptOuter else {
            Issue.record("Expected parent lock to persist in outer ring, got \(sweptOuter)")
            return
        }
        #expect(lockedParentAfterSweep == 6)

        // 4. Small inward jitter within hysteresis band (`innerRingRadius - ringHysteresisWidth` = 72 - 6 = 66) stays locked
        let jittered = guardState.update(localAppKitPoint: CGPoint(x: -69, y: 0), timestamp: 10.220, configuration: config)
        guard case let .outerSubmenu(lockedAfterJitter, _, _) = jittered else {
            Issue.record("Expected hysteresis band to keep outerSubmenu locked, got \(jittered)")
            return
        }
        #expect(lockedAfterJitter == 6)

        // 5. Retract deeper inward below hysteresis band -> unlocks submenu back to innerSector
        let retracted = guardState.update(localAppKitPoint: CGPoint(x: -50, y: 0), timestamp: 10.260, configuration: config)
        #expect(retracted.activeSubIndex == nil)
        #expect(retracted.activeInnerIndex == 6)

        // 6. Direct radial-intent push from inner sector without waiting full dwell also unlocks outer submenu when velocity is calm
        var radialGuard = SnapWheelTrajectoryGuard()
        _ = radialGuard.update(localAppKitPoint: CGPoint(x: 0, y: 40), timestamp: 20.000, configuration: config)
        let radialPush = radialGuard.update(localAppKitPoint: CGPoint(x: 0, y: 95), timestamp: 20.040, configuration: config)
        #expect(radialPush.activeInnerIndex == 0)
        #expect(radialPush.activeSubIndex != nil)
    }

    @Test("SnapWheelHapticTicker debounces rapid crossings, distinguishes outer lock, and respects enableHaptics")
    @MainActor
    func hapticTickerDebouncingAndToggle() {
        let performer = FakeHapticFeedbackPerformer()
        let currentTime = OSAllocatedUnfairLock<TimeInterval>(initialState: 1.0)
        let ticker = SnapWheelHapticTicker(
            performer: performer,
            enableHaptics: true,
            debounceInterval: 0.025,
            now: { currentTime.withLock { $0 } }
        )

        // Initial deadZone produces no tick
        #expect(ticker.update(selection: .deadZone) == nil)
        #expect(performer.events.isEmpty)

        // Enter sector 0 -> .alignment
        #expect(ticker.update(selection: .innerSector(index: 0, enteredAt: 1.0, submenuArmed: false)) == .alignment)

        // Rapid cross within 10ms (< 25ms debounce) -> suppressed
        currentTime.withLock { $0 += 0.010 }
        #expect(ticker.update(selection: .innerSector(index: 1, enteredAt: 1.01, submenuArmed: false)) == nil)

        // Cross after debounce -> .alignment
        currentTime.withLock { $0 += 0.030 }
        #expect(ticker.update(selection: .innerSector(index: 2, enteredAt: 1.04, submenuArmed: false)) == .alignment)

        // Lock outer submenu -> .levelChange
        currentTime.withLock { $0 += 0.030 }
        #expect(ticker.update(selection: .outerSubmenu(parentIndex: 2, subIndex: 1, lockedAt: 1.07)) == .levelChange)

        // Commit -> .generic
        #expect(ticker.triggerCommit() == .generic)
        #expect(performer.patterns == [.alignment, .alignment, .levelChange, .generic])

        // Disabled haptics emits nothing
        performer.clear()
        ticker.enableHaptics = false
        currentTime.withLock { $0 += 0.1 }
        #expect(ticker.update(selection: .innerSector(index: 3, enteredAt: 1.2, submenuArmed: false)) == nil)
        #expect(ticker.triggerCommit() == nil)
        #expect(performer.events.isEmpty)
    }

    @Test("Non-finite coordinates, angles, timestamps, and non-monotonic dt do not trap or corrupt trajectory state")
    func nonFiniteGuardsAndNonMonotonicTimestampSafety() {
        #expect(SnapWheelGeometry.innerSectorIndex(angleRadians: .nan, sectorCount: 8) == 0)
        #expect(SnapWheelGeometry.innerSectorIndex(angleRadians: .infinity, sectorCount: 8) == 0)
        #expect(SnapWheelGeometry.outerSubItemIndex(
            angleRadians: .nan,
            parentIndex: 0,
            parentCount: 8,
            subCount: 3
        ) == nil)
        #expect(SnapWheelGeometry.outerSubItemIndex(
            angleRadians: .nan,
            parentIndex: 0,
            parentCount: 8,
            subCount: 1
        ) == nil)

        let config = SnapWheelConfiguration.defaultPreset
        var guardState = SnapWheelTrajectoryGuard()

        // Seed valid inner-sector sample
        let valid1 = guardState.update(
            localAppKitPoint: CGPoint(x: 0, y: 50),
            timestamp: 10.0,
            configuration: config
        )
        #expect(valid1.activeInnerIndex == 0)

        // NaN / infinite inputs return .deadZone cleanly without trapping or corrupting prior angular velocity
        #expect(guardState.update(
            localAppKitPoint: CGPoint(x: CGFloat.nan, y: CGFloat.nan),
            timestamp: 10.05,
            configuration: config
        ) == .deadZone)
        #expect(guardState.update(
            localAppKitPoint: CGPoint(x: CGFloat.infinity, y: 0),
            timestamp: 10.06,
            configuration: config
        ) == .deadZone)
        #expect(guardState.update(
            localAppKitPoint: CGPoint(x: 0, y: 50),
            timestamp: .nan,
            configuration: config
        ) == .deadZone)

        // Non-monotonic timestamp does not spike smoothedAngularVelocity
        _ = guardState.update(localAppKitPoint: CGPoint(x: 50, y: 0), timestamp: 10.2, configuration: config)
        let prevVelocity = guardState.smoothedAngularVelocity
        _ = guardState.update(localAppKitPoint: CGPoint(x: 0, y: -50), timestamp: 10.1, configuration: config)
        #expect(guardState.smoothedAngularVelocity == prevVelocity)
    }
}
