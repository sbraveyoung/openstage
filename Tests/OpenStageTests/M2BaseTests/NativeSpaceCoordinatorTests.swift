@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import os
import Testing

@Suite("M2Base NativeSpaceCoordinator")
struct NativeSpaceCoordinatorTests {
    @Test("NativeSpaceCoordinator excludes native fullscreen windows and pauses relayout on fullscreen displays")
    func nativeFullScreenIsolation() {
        let fake = FakeSkyLightBridge(
            managedDisplays: [
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: "DISP-MAIN",
                    currentSpaceID: 40,
                    spaces: [
                        SkyLightSpaceDescriptor(spaceID: 1, type: .user),
                        SkyLightSpaceDescriptor(spaceID: 40, type: .fullscreen)
                    ]
                ),
                ManagedDisplaySpacesSnapshot(
                    displayIdentifier: "DISP-EXT",
                    currentSpaceID: 2,
                    spaces: [
                        SkyLightSpaceDescriptor(spaceID: 2, type: .user)
                    ]
                )
            ]
        )
        let normalWin = WindowID(10)
        let fsSpaceWin = WindowID(20)
        let axFlaggedFSWin = WindowID(30)
        fake.configure { state in
            state.windowSpaces[normalWin] = [2]
            state.windowSpaces[fsSpaceWin] = [40]
            state.windowSpaces[axFlaggedFSWin] = [2]
        }

        let coordinator = NativeSpaceCoordinator(spaceBridge: WindowSpaceBridge(bridge: fake))

        #expect(coordinator.isNativeFullScreenSpace(40) == true)
        #expect(coordinator.isNativeFullScreenSpace(1) == false)
        #expect(coordinator.isWindowInNativeFullScreen(windowID: fsSpaceWin) == true)
        #expect(coordinator.isWindowInNativeFullScreen(windowID: normalWin) == false)

        #expect(coordinator.isDisplayInNativeFullScreen(displayIdentifier: "DISP-MAIN") == true)
        #expect(coordinator.isDisplayInNativeFullScreen(displayIdentifier: "DISP-EXT") == false)
        #expect(coordinator.shouldPauseRelayout(forDisplayIdentifier: "DISP-MAIN") == true)
        #expect(coordinator.shouldPauseRelayout(forDisplayIdentifier: "DISP-EXT") == false)
        #expect(coordinator.isRelayoutPaused == true)

        let records = [
            WindowIdentityRecord(windowID: normalWin, pid: 1, bundleIdentifier: "com.apple.Safari"),
            WindowIdentityRecord(windowID: fsSpaceWin, pid: 2, bundleIdentifier: "com.apple.Preview"),
            WindowIdentityRecord(windowID: axFlaggedFSWin, pid: 3, bundleIdentifier: "com.apple.Photos", isNativeFullScreen: true)
        ]
        let eligible = coordinator.filterStageEligibleWindows(records)
        #expect(eligible.map(\.windowID) == [normalWin])
    }

    @Test("NativeSpaceCoordinator pauses relayout during explicit space transition and cooldown window")
    func spaceTransitionCooldownGating() {
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1000))
        let observer = FakeNativeSpaceObserver()
        let fake = FakeSkyLightBridge()
        let coordinator = NativeSpaceCoordinator(
            spaceBridge: WindowSpaceBridge(bridge: fake),
            transitionCooldownSeconds: 0.35,
            observer: observer,
            now: { clock.withLock { $0 } }
        )
        coordinator.startObserving()

        #expect(coordinator.isRelayoutPaused == false)

        observer.triggerSpaceChange()
        #expect(coordinator.isSpaceTransitionActive == true)
        #expect(coordinator.isRelayoutPaused == true)

        clock.withLock { $0 = $0.addingTimeInterval(0.20) }
        #expect(coordinator.isSpaceTransitionActive == true)

        clock.withLock { $0 = $0.addingTimeInterval(0.25) }
        #expect(coordinator.isSpaceTransitionActive == false)
        #expect(coordinator.isRelayoutPaused == false)

        coordinator.beginNativeSpaceTransition()
        clock.withLock { $0 = $0.addingTimeInterval(10.0) }
        #expect(coordinator.isSpaceTransitionActive == true)
        coordinator.endNativeSpaceTransition()
        #expect(coordinator.isSpaceTransitionActive == true)
        clock.withLock { $0 = $0.addingTimeInterval(0.5) }
        #expect(coordinator.isSpaceTransitionActive == false)

        coordinator.stopObserving()
    }

    @Test("TerminalGridQuantizationPolicy tolerates cell-quantized terminal sizing and memoizes convergence")
    func terminalCharacterGridQuantization() {
        let fake = FakeSkyLightBridge()
        let coordinator = NativeSpaceCoordinator(spaceBridge: WindowSpaceBridge(bridge: fake))

        let target = CGRect(x: 100, y: 100, width: 800, height: 600)
        let quantized = CGRect(x: 100, y: 100, width: 791, height: 584)
        let wayOff = CGRect(x: 100, y: 100, width: 750, height: 550)
        let termID = WindowID(808)

        #expect(coordinator.isFrameConverged(
            actual: quantized,
            expected: target,
            bundleIdentifier: "com.apple.Terminal",
            windowID: termID
        ) == true)
        #expect(coordinator.isFrameConverged(
            actual: quantized,
            expected: target,
            bundleIdentifier: "com.mitchellh.ghostty"
        ) == true)
        #expect(coordinator.isFrameConverged(
            actual: quantized,
            expected: target,
            bundleIdentifier: "com.googlecode.iterm2"
        ) == true)

        // Memoized pair stays converged on subsequent passes.
        #expect(coordinator.isFrameConverged(
            actual: quantized,
            expected: target,
            bundleIdentifier: "com.apple.Terminal",
            windowID: termID
        ) == true)

        // Non-terminal app with same cell shrink is NOT converged; within standard 2pt tolerance IS converged.
        #expect(coordinator.isFrameConverged(
            actual: quantized,
            expected: target,
            bundleIdentifier: "com.apple.Safari"
        ) == false)
        #expect(coordinator.isFrameConverged(
            actual: CGRect(x: 101, y: 100, width: 799, height: 599),
            expected: target,
            bundleIdentifier: "com.apple.Safari"
        ) == true)
        #expect(coordinator.isFrameConverged(
            actual: wayOff,
            expected: target,
            bundleIdentifier: "com.apple.Terminal"
        ) == false)

        // Custom cell size tightens or loosens tolerance as requested, and clearConvergenceCache invalidates memoization.
        #expect(coordinator.isFrameConverged(
            actual: quantized,
            expected: target,
            bundleIdentifier: "com.apple.Terminal",
            cellSize: CGSize(width: 8, height: 12)
        ) == false)
        #expect(coordinator.isFrameConverged(
            actual: wayOff,
            expected: target,
            bundleIdentifier: "com.apple.Terminal",
            cellSize: CGSize(width: 60, height: 60)
        ) == true)

        coordinator.clearConvergenceCache(for: termID)
        #expect(coordinator.isFrameConverged(
            actual: wayOff,
            expected: target,
            bundleIdentifier: "com.apple.Terminal",
            windowID: termID
        ) == false)
    }

    @Test("NativeSpaceCoordinator convergence cache honors tighter cellSize and standardOriginTolerance")
    func convergenceCacheHonorsTighterCellSizeAndOriginTolerance() {
        let fake = FakeSkyLightBridge()
        let spaceBridge = WindowSpaceBridge(bridge: fake)

        // 1. Tighter subsequent custom cellSize must NOT reuse looser memoized default 24x32 hit.
        let coordinator = NativeSpaceCoordinator(spaceBridge: spaceBridge)
        let target = CGRect(x: 100, y: 100, width: 800, height: 600)
        let quantized = CGRect(x: 100, y: 100, width: 791, height: 584) // delta 9x16
        let termID = WindowID(909)

        #expect(coordinator.isFrameConverged(
            actual: quantized,
            expected: target,
            bundleIdentifier: "com.apple.Terminal",
            windowID: termID,
            cellSize: nil
        ) == true)
        #expect(coordinator.isFrameConverged(
            actual: quantized,
            expected: target,
            bundleIdentifier: "com.apple.Terminal",
            windowID: termID,
            cellSize: CGSize(width: 8, height: 12)
        ) == false)
        #expect(coordinator.isFrameConverged(
            actual: quantized,
            expected: target,
            bundleIdentifier: "com.apple.Terminal",
            windowID: nil,
            cellSize: CGSize(width: 8, height: 12)
        ) == false)

        // 2. Origin shift exceeding standardOriginTolerance must NOT falsely hit cache even when standardSizeTolerance is large.
        let strictOriginPolicy = TerminalGridQuantizationPolicy(
            standardOriginTolerance: 0.5,
            standardSizeTolerance: 10.0
        )
        let originCoordinator = NativeSpaceCoordinator(
            spaceBridge: spaceBridge,
            quantizationPolicy: strictOriginPolicy
        )
        let exact = CGRect(x: 200, y: 200, width: 800, height: 600)
        let shiftedOrigin = CGRect(x: 205, y: 200, width: 800, height: 600)
        let safariID = WindowID(77)

        #expect(originCoordinator.isFrameConverged(
            actual: exact,
            expected: exact,
            bundleIdentifier: "com.apple.Safari",
            windowID: safariID
        ) == true)
        #expect(originCoordinator.isFrameConverged(
            actual: shiftedOrigin,
            expected: exact,
            bundleIdentifier: "com.apple.Safari",
            windowID: safariID
        ) == false)
        #expect(originCoordinator.isFrameConverged(
            actual: shiftedOrigin,
            expected: exact,
            bundleIdentifier: "com.apple.Safari",
            windowID: nil
        ) == false)
    }
}
