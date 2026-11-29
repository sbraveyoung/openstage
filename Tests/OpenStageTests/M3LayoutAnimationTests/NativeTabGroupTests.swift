@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import Testing

@Suite("M3 NativeTabGroupController")
struct NativeTabGroupTests {
    @Test("Create, switch, cycle, reorder, remove, and dissolve when fewer than 2 windows remain")
    func groupLifecycleAndDissolve() throws {
        let controller = NativeTabGroupController()
        let frame = CGRect(x: 100, y: 80, width: 900, height: 700)

        #expect(throws: NativeTabGroupError.insufficientWindows) {
            try controller.createGroup(windowIDs: [WindowID(10)], frame: frame, displayStableKey: "MAIN")
        }

        let group = try controller.createGroup(
            windowIDs: [WindowID(10), WindowID(20), WindowID(30)],
            frame: frame,
            displayStableKey: "MAIN"
        )
        #expect(group.windowIDs == [WindowID(10), WindowID(20), WindowID(30)])
        #expect(group.activeWindowID == WindowID(10))

        // Already grouped rejection
        #expect(throws: NativeTabGroupError.windowAlreadyGrouped(WindowID(10))) {
            try controller.createGroup(windowIDs: [WindowID(10), WindowID(40)], frame: frame, displayStableKey: "MAIN")
        }

        // Switch & cycle
        let switched = try controller.switchTab(to: WindowID(20), inGroup: group.id)
        #expect(switched.activeWindowID == WindowID(20))

        let cycledNext = try controller.cycleTab(next: true, inGroup: group.id)
        #expect(cycledNext.activeWindowID == WindowID(30))

        let cycledPrev = try controller.cycleTab(next: false, inGroup: group.id)
        #expect(cycledPrev.activeWindowID == WindowID(20))

        // Reorder
        let reordered = try controller.reorderTab(WindowID(30), toIndex: 0, inGroup: group.id)
        #expect(reordered.windowIDs == [WindowID(30), WindowID(10), WindowID(20)])

        // Close active tab (20) -> 2 remain, active shifts cleanly
        let closeOutcome = controller.handleWindowClosed(WindowID(20))
        if case let .updatedGroup(updated) = closeOutcome {
            #expect(updated.windowIDs == [WindowID(30), WindowID(10)])
            #expect(updated.activeWindowID == WindowID(10))
        } else {
            Issue.record("Expected updatedGroup when 2 windows remain")
        }

        // Removing 1 more dissolves group
        let dissolveOutcome = try controller.removeWindow(WindowID(30))
        if case let .dissolved(groupID, remaining) = dissolveOutcome {
            #expect(groupID == group.id)
            #expect(remaining == WindowID(10))
        } else {
            Issue.record("Expected group to dissolve when fewer than 2 windows remain")
        }
        #expect(controller.allGroups().isEmpty)
        #expect(!controller.isWindowGrouped(WindowID(10)))
    }

    @Test("Merge groups, detach tab, and sync frames via WindowFrameApplying")
    func mergeDetachAndApplyFrames() async throws {
        let controller = NativeTabGroupController()
        let applier = GatedWindowFrameApplier()

        let frameA = CGRect(x: 40, y: 40, width: 800, height: 600)
        let frameB = CGRect(x: 900, y: 40, width: 700, height: 600)
        let groupA = try controller.createGroup(windowIDs: [WindowID(1), WindowID(2)], frame: frameA, displayStableKey: "D1")
        let groupB = try controller.createGroup(windowIDs: [WindowID(3), WindowID(4)], frame: frameB, displayStableKey: "D1")

        let merged = try controller.mergeGroups(sourceID: groupB.id, into: groupA.id, activateMergedFirst: true)
        #expect(merged.windowIDs == [WindowID(1), WindowID(2), WindowID(3), WindowID(4)])
        #expect(merged.activeWindowID == WindowID(3))
        #expect(merged.frame == frameA)
        #expect(controller.group(id: groupB.id) == nil)
        #expect(controller.allGroups().count == 1)

        // Sync group frame through WindowFrameApplying
        let updatedFrame = CGRect(x: 80, y: 60, width: 1000, height: 750)
        let syncResult = try await controller.applyGroupFrame(groupA.id, to: updatedFrame, using: applier)
        #expect(syncResult.mutations.count == 4)
        #expect(applier.latestFramesByWindow[WindowID(1)] == updatedFrame)
        #expect(applier.latestFramesByWindow[WindowID(4)] == updatedFrame)
        #expect(applier.raisedWindows.last == WindowID(3))
        #expect(applier.focusedWindows.last == WindowID(3))

        // Activate tab 2
        _ = try await controller.activateTab(WindowID(2), inGroup: groupA.id, using: applier)
        #expect(applier.focusedWindows.last == WindowID(2))

        // Detach tab 4 to floating frame
        let detachFrame = CGRect(x: 300, y: 200, width: 500, height: 400)
        let detached = try await controller.detachWindow(WindowID(4), newFrame: detachFrame, using: applier)
        #expect(detached.detachedWindowID == WindowID(4))
        #expect(applier.latestFramesByWindow[WindowID(4)] == detachFrame)
        #expect(controller.group(id: groupA.id)?.windowIDs == [WindowID(1), WindowID(2), WindowID(3)])
    }

    @Test("init(initialGroups:) deduplicates group IDs and overlapping WindowIDs to maintain 1:1 index invariant")
    func initInitialGroupsDeduplicatesOverlaps() {
        let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let g1ID = UUID()
        let g2ID = UUID()
        let g3ID = UUID()

        let g1 = NativeTabGroup(id: g1ID, displayStableKey: "MAIN", frame: frame, windowIDs: [WindowID(30), WindowID(31)])
        // Overlaps WindowID(31) -> only WindowID(32) left (< 2 windows), so g2 must be skipped
        let g2 = NativeTabGroup(id: g2ID, displayStableKey: "MAIN", frame: frame, windowIDs: [WindowID(31), WindowID(32)])
        // Duplicate group ID g1ID -> must be skipped
        let g1Dup = NativeTabGroup(id: g1ID, displayStableKey: "MAIN", frame: frame, windowIDs: [WindowID(40), WindowID(41)])
        // Partially overlapping WindowID(30), but still has 2 unique windows [33, 34] and active shifts cleanly
        let g3 = NativeTabGroup(id: g3ID, displayStableKey: "MAIN", frame: frame, windowIDs: [WindowID(30), WindowID(33), WindowID(34)], activeWindowID: WindowID(30))

        let controller = NativeTabGroupController(initialGroups: [g1, g2, g1Dup, g3])
        #expect(controller.allGroups().count == 2)
        #expect(controller.group(containing: WindowID(30))?.id == g1ID)
        #expect(controller.group(containing: WindowID(31))?.id == g1ID)
        #expect(controller.group(containing: WindowID(32)) == nil)
        #expect(controller.group(containing: WindowID(40)) == nil)
        #expect(controller.group(containing: WindowID(33))?.id == g3ID)
        #expect(controller.group(containing: WindowID(34))?.id == g3ID)
        #expect(controller.group(id: g3ID)?.windowIDs == [WindowID(33), WindowID(34)])
        #expect(controller.group(id: g3ID)?.activeWindowID == WindowID(33))
    }
}
