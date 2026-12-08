@testable import OpenStageLayout
@testable import OpenStagePersistence
@testable import OpenStageSystem
import CoreGraphics
import Foundation
import os
import Testing

@Suite("M3 AnimationWriteMailbox, TileAnimator, AnimationWindowWriter & LayoutUndoStack")
struct AnimationMailboxAndWriterTests {
    @Test("Red Line 5: Single-slot AnimationWriteMailbox overwrites 60 bursts with zero frame backlog while writer is blocked")
    func mailboxSingleSlotOverwriteUnderBurst() async {
        let mailbox = AnimationWriteMailbox()
        let applier = GatedWindowFrameApplier()
        let writer = AnimationWindowWriter(mailbox: mailbox, windowApplier: applier)

        applier.setBatchGateEnabled(true)
        await writer.start()

        // First batch enters `applyBatchFrames` and blocks on the gate.
        let initialFrame = CGRect(x: 10, y: 10, width: 400, height: 300)
        mailbox.publish([WindowFrameMutation(windowID: WindowID(1), frame: initialFrame, animated: true)])
        await applier.waitUntilBatchEntered()

        // While writer is blocked on batch 1, publish 60 burst frames.
        for step in 1...60 {
            let frame = CGRect(x: CGFloat(100 + step), y: 50, width: 800, height: 600)
            mailbox.publish([WindowFrameMutation(windowID: WindowID(1), frame: frame, animated: true)])
        }

        let metricsDuringBackpressure = mailbox.metrics
        #expect(metricsDuringBackpressure.totalPublished == 61)
        #expect(metricsDuringBackpressure.deliveredCount == 1)
        #expect(metricsDuringBackpressure.overwrittenCount == 59)
        #expect(metricsDuringBackpressure.hasPending == true)

        let pendingSnapshot = mailbox.pendingBatchSnapshot()
        #expect(pendingSnapshot?.mutations.first?.frame == CGRect(x: 160, y: 50, width: 800, height: 600))

        // Unblock gate and disable gating so writer drains the single pending newest batch.
        applier.setBatchGateEnabled(false)
        for _ in 0..<400 where await writer.stats().batchesProcessed < 2 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(await writer.stats().batchesProcessed == 2)

        let finalMetrics = mailbox.metrics
        #expect(finalMetrics.deliveredCount == 2)
        #expect(finalMetrics.hasPending == false)
        #expect(applier.appliedBatches.count == 2)
        #expect(applier.latestFramesByWindow[WindowID(1)] == CGRect(x: 160, y: 50, width: 800, height: 600))

        await writer.stop()
        #expect(await writer.isRunning == false)
    }

    @Test("TileAnimator step(dt:) converges deterministically onto target frames")
    func tileAnimatorSpringConvergence() {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let animator = TileAnimator(
            configuration: SpringConfiguration(stiffness: 360, dampingRatio: 0.9, convergenceThreshold: 0.5),
            mailbox: mailbox,
            enableDisplayLink: false
        )

        let w1 = WindowID(7)
        let start = CGRect(x: 0, y: 0, width: 400, height: 300)
        let target = CGRect(x: 400, y: 200, width: 800, height: 600)

        let started = animator.setTargets([w1: target], currentFrames: [w1: start], animated: true)
        #expect(started == true)
        #expect(animator.isAnimating == true)

        var lastBatch: [WindowFrameMutation] = []
        var ticks = 0
        while animator.isAnimating && ticks < 240 {
            lastBatch = animator.step(dt: 1.0 / 60.0)
            ticks += 1
        }

        #expect(!animator.isAnimating)
        #expect(ticks > 2 && ticks < 180)
        #expect(lastBatch.first?.frame == target)
        #expect(mailbox.metrics.totalPublished == UInt64(ticks))
    }

    @Test("Red Line 4: Exposure and native Space pauses block TileAnimator and drop pending writer batches")
    func redLine4ExposureAndSpaceGating() async {
        let exposure = FakeDesktopExposureProvider(initialState: .missionControl)
        let skyBridge = FakeSkyLightBridge()
        let spaceBridge = WindowSpaceBridge(bridge: skyBridge)
        let spaceCoordinator = NativeSpaceCoordinator(spaceBridge: spaceBridge)
        let mailbox = AnimationWriteMailbox()
        let applier = GatedWindowFrameApplier()

        let animator = TileAnimator(
            mailbox: mailbox,
            nativeSpaceCoordinator: spaceCoordinator,
            exposureProvider: exposure,
            enableDisplayLink: false
        )
        let writer = AnimationWindowWriter(
            mailbox: mailbox,
            windowApplier: applier,
            nativeSpaceCoordinator: spaceCoordinator,
            exposureProvider: exposure
        )

        // Animator suppresses targets while Mission Control is active
        let accepted = animator.setTargets(
            [WindowID(1): CGRect(x: 0, y: 0, width: 500, height: 500)],
            currentFrames: [WindowID(1): CGRect(x: 100, y: 100, width: 500, height: 500)],
            animated: true
        )
        #expect(accepted == false)
        #expect(animator.isAnimating == false)

        // Writer drops batches published while Mission Control / space transition is active
        await writer.start()
        mailbox.publish([WindowFrameMutation(windowID: WindowID(1), frame: CGRect(x: 0, y: 0, width: 500, height: 500), animated: false)])
        for _ in 0..<400 where await writer.stats().batchesDroppedForPause < 1 {
            try? await Task.sleep(for: .milliseconds(5))
        }

        var stats = await writer.stats()
        #expect(stats.batchesDroppedForPause == 1)
        #expect(stats.batchesProcessed == 0)
        #expect(applier.appliedBatches.isEmpty)

        // Clear exposure, enter native space transition -> still paused
        exposure.setActiveState(.none)
        spaceCoordinator.beginNativeSpaceTransition()
        mailbox.publish([WindowFrameMutation(windowID: WindowID(1), frame: CGRect(x: 0, y: 0, width: 500, height: 500), animated: false)])
        for _ in 0..<400 where await writer.stats().batchesDroppedForPause < 2 {
            try? await Task.sleep(for: .milliseconds(5))
        }

        stats = await writer.stats()
        #expect(stats.batchesDroppedForPause == 2)
        #expect(applier.appliedBatches.isEmpty)

        // End space transition -> writes succeed
        spaceCoordinator.endNativeSpaceTransition()
        // Note: endNativeSpaceTransition starts a 0.35s cooldown; test with fresh coordinator having 0 cooldown for deterministic pass
        let immediateSpaceCoordinator = NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0)
        await writer.stop()

        let mailbox2 = AnimationWriteMailbox()
        let writer2 = AnimationWindowWriter(
            mailbox: mailbox2,
            windowApplier: applier,
            nativeSpaceCoordinator: immediateSpaceCoordinator,
            exposureProvider: exposure
        )
        await writer2.start()
        let expectedRect = CGRect(x: 50, y: 50, width: 600, height: 400)
        mailbox2.publish([WindowFrameMutation(windowID: WindowID(1), frame: expectedRect, animated: false)])
        for _ in 0..<400 where await writer2.stats().batchesProcessed < 1 {
            try? await Task.sleep(for: .milliseconds(5))
        }

        let stats2 = await writer2.stats()
        #expect(stats2.batchesProcessed == 1)
        #expect(applier.latestFramesByWindow[WindowID(1)] == expectedRect)
        await writer2.stop()
    }

    @Test("LayoutUndoStack supports bounded multi-step undo/redo and stage-scoped clearing")
    func undoRedoStackBehavior() {
        let stack = LayoutUndoStack(maxDepth: 3)
        let stageA = StageID()
        let stageB = StageID()

        func makeSnap(stage: StageID, x: CGFloat, reason: String) -> LayoutSnapshot {
            LayoutSnapshot(
                stageID: stage,
                mode: .native,
                reason: reason,
                windowFrames: [WindowID(1): CGRect(x: x, y: 0, width: 500, height: 500)]
            )
        }

        stack.push(makeSnap(stage: stageA, x: 10, reason: "s1"))
        stack.push(makeSnap(stage: stageA, x: 20, reason: "s2"))
        stack.push(makeSnap(stage: stageA, x: 30, reason: "s3"))
        stack.push(makeSnap(stage: stageA, x: 40, reason: "s4")) // evicts s1 due to maxDepth=3

        #expect(stack.undoCount == 3)
        #expect(stack.canUndo)
        #expect(!stack.canRedo)

        let currentAt50 = makeSnap(stage: stageA, x: 50, reason: "current")
        let u1 = stack.popUndo(current: currentAt50)
        #expect(u1?.reason == "s4")
        #expect(stack.redoCount == 1)

        let u2 = stack.popUndo(current: u1!)
        #expect(u2?.reason == "s3")
        let u3 = stack.popUndo(current: u2!)
        #expect(u3?.reason == "s2")
        #expect(stack.popUndo(current: u3!) == nil) // s1 was evicted

        // Redo back forward
        let r1 = stack.popRedo(current: u3!)
        #expect(r1?.reason == "s3")

        // New push clears redo stack
        stack.push(makeSnap(stage: stageB, x: 99, reason: "b1"))
        #expect(!stack.canRedo)

        stack.clear(stageID: stageA)
        #expect(stack.undoCount == 1)
        #expect(stack.peekUndo()?.stageID == stageB)
    }

    @Test("TileAnimator with CVDisplayLink enabled supports start and immediate deinit without cancelAll")
    func tileAnimatorDisplayLinkStartAndImmediateDeinit() {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        for cycle in 0..<10 {
            var animator: TileAnimator? = TileAnimator(
                configuration: SpringConfiguration(stiffness: 320, dampingRatio: 0.88),
                mailbox: mailbox,
                enableDisplayLink: true
            )
            let w = WindowID(UInt32(500 + cycle))
            let accepted = animator?.setTargets(
                [w: CGRect(x: 100, y: 100, width: 600, height: 400)],
                currentFrames: [w: CGRect(x: 0, y: 0, width: 400, height: 300)],
                animated: true
            )
            #expect(accepted == true)
            // Drop last strong reference without calling cancelAll() to exercise deinit CVDisplayLink teardown.
            animator = nil
        }
    }

    @Test("AnimationWindowWriter handles overlapping stop() and start() without clobbering isRunning or running dual consumers")
    func writerOverlappingStopAndStartRace() async {
        let mailbox = AnimationWriteMailbox()
        let applier = GatedWindowFrameApplier()
        let writer = AnimationWindowWriter(mailbox: mailbox, windowApplier: applier)

        applier.setBatchGateEnabled(true)
        await writer.start()
        #expect(await writer.isRunning == true)

        let batch1Frame = CGRect(x: 10, y: 20, width: 400, height: 300)
        mailbox.publish([WindowFrameMutation(windowID: WindowID(1), frame: batch1Frame, animated: false)])
        await applier.waitUntilBatchEntered()

        // Start stop() concurrently while batch 1 is blocked inside applyBatchFrames.
        let stopTask = Task {
            await writer.stop()
        }
        // Wait until stopTask has entered actor stop() (clearing consumerTask -> isRunning == false)
        // and suspended at `await task.value` before invoking start().
        for _ in 0..<400 where await writer.isRunning {
            try? await Task.sleep(for: .milliseconds(1))
        }
        #expect(await writer.isRunning == false)

        // Call start() while stopTask is still suspended awaiting old task completion.
        await writer.start()
        #expect(await writer.isRunning == true)

        // Publish batch 2 for the newly started writer session.
        let batch2Frame = CGRect(x: 50, y: 60, width: 700, height: 500)
        mailbox.publish([WindowFrameMutation(windowID: WindowID(1), frame: batch2Frame, animated: false)])

        // Release gate so task 1 finishes cleanly; new consumer must remain running and process batch 2 alone.
        applier.setBatchGateEnabled(false)
        await stopTask.value

        #expect(await writer.isRunning == true)
        for _ in 0..<400 where applier.appliedBatches.count < 2 || mailbox.metrics.hasPending {
            try? await Task.sleep(for: .milliseconds(5))
        }

        #expect(await writer.isRunning == true)
        #expect(applier.appliedBatches.count == 2)
        #expect(applier.maxInFlightBatchCount == 1)
        #expect(applier.latestFramesByWindow[WindowID(1)] == batch2Frame)

        await writer.stop()
        #expect(await writer.isRunning == false)
    }

    @Test("TileAnimator concurrent cancelAll and immediate retarget during active CVDisplayLink step(dt:) do not ABBA deadlock")
    func tileAnimatorConcurrentCancelDuringActiveDisplayLinkStep() {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        for useImmediateSetTargets in [false, true] {
            let mailbox = AnimationWriteMailbox()
            let exposure = BlockingDesktopExposureProvider(initialState: .none)
            let animator = TileAnimator(
                configuration: SpringConfiguration(stiffness: 320, dampingRatio: 0.88),
                mailbox: mailbox,
                exposureProvider: exposure,
                enableDisplayLink: true
            )

            exposure.armNextCallbackGate(excludingCurrentThread: true)
            let windowID = WindowID(useImmediateSetTargets ? 702 : 701)
            let accepted = animator.setTargets(
                [windowID: CGRect(x: 500, y: 300, width: 800, height: 600)],
                currentFrames: [windowID: CGRect(x: 0, y: 0, width: 400, height: 300)],
                animated: true
            )
            #expect(accepted == true)

            let driverFinished = DispatchSemaphore(value: 0)
            let usingFallbackDriver = !animator.isDisplayLinkRunning
            if usingFallbackDriver {
                // Headless / sandboxed environments without WindowServer CGDisplay access fail
                // CVDisplayLinkCreateWithActiveCGDisplays; drive step(dt:) on a worker thread so
                // the same BlockingDesktopExposureProvider gate exercises concurrent cancellation.
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = animator.step(dt: 1.0 / 60.0)
                    driverFinished.signal()
                }
            }

            let entered = exposure.waitForCallbackEntry(timeout: 5.0)
            #expect(entered == true)
            defer { exposure.releaseCallbackGate() }

            let cancelFinished = DispatchSemaphore(value: 0)
            DispatchQueue.global(qos: .userInitiated).async {
                if useImmediateSetTargets {
                    animator.setTargets(
                        [windowID: CGRect(x: 600, y: 350, width: 800, height: 600)],
                        animated: false
                    )
                } else {
                    animator.cancelAll()
                }
                cancelFinished.signal()
            }

            // Allow the cancel thread to enter stopDisplayLink() and reach CVDisplayLinkStop(link)
            // before unblocking the callback thread so the ABBA lock order is directly exercised.
            Thread.sleep(forTimeInterval: 0.05)
            exposure.releaseCallbackGate()

            let completed = cancelFinished.wait(timeout: .now() + 3.0)
            #expect(completed == .success)
            if usingFallbackDriver {
                #expect(driverFinished.wait(timeout: .now() + 3.0) == .success)
            }
            #expect(animator.isAnimating == false)
            #expect(animator.isDisplayLinkRunning == false)
        }

        // Verify repeated start / cancel / deinit cycles with real CVDisplayLink enabled.
        let cycleMailbox = AnimationWriteMailbox()
        for cycle in 0..<15 {
            var animator: TileAnimator? = TileAnimator(
                configuration: SpringConfiguration(stiffness: 320, dampingRatio: 0.88),
                mailbox: cycleMailbox,
                enableDisplayLink: true
            )
            let wid = WindowID(UInt32(800 + cycle))
            let started = animator?.setTargets(
                [wid: CGRect(x: 300, y: 200, width: 700, height: 500)],
                currentFrames: [wid: CGRect(x: 10, y: 10, width: 400, height: 300)],
                animated: true
            )
            #expect(started == true)
            Thread.sleep(forTimeInterval: 0.005)
            animator?.cancelAll()
            #expect(animator?.isDisplayLinkRunning == false)
            animator = nil
        }
    }

    @Test("TileAnimator drops last reference during active CVDisplayLink callback without deadlocking deinit")
    func tileAnimatorDeinitOnCallbackThreadDoesNotDeadlock() {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let exposure = BlockingDesktopExposureProvider(initialState: .none)

        var animator: TileAnimator? = TileAnimator(
            configuration: SpringConfiguration(stiffness: 320, dampingRatio: 0.88),
            mailbox: mailbox,
            exposureProvider: exposure,
            enableDisplayLink: true
        )
        weak var weakAnimator: TileAnimator?
        weakAnimator = animator

        exposure.armNextCallbackGate(excludingCurrentThread: true)
        let windowID = WindowID(703)
        let accepted = animator?.setTargets(
            [windowID: CGRect(x: 400, y: 200, width: 700, height: 500)],
            currentFrames: [windowID: CGRect(x: 0, y: 0, width: 400, height: 300)],
            animated: true
        )
        #expect(accepted == true)

        if animator?.isDisplayLinkRunning != true {
            DispatchQueue.global(qos: .userInitiated).async { [weak weakAnimator] in
                _ = weakAnimator?.step(dt: 1.0 / 60.0)
            }
        }

        let entered = exposure.waitForCallbackEntry(timeout: 5.0)
        #expect(entered == true)
        defer { exposure.releaseCallbackGate() }

        // Drop the caller's last strong reference while the callback thread holds the sole remaining reference.
        animator = nil
        #expect(weakAnimator != nil)

        // Unblock callback thread; TileAnimator.deinit must run safely on CoreVideo's callback thread
        // while isCurrentThreadInCallback() is still true.
        exposure.releaseCallbackGate()

        for _ in 0..<100 where weakAnimator != nil {
            Thread.sleep(forTimeInterval: 0.01)
        }
        #expect(weakAnimator == nil)
    }

    @Test("AnimationWriteMailbox tracks lastDeliveredGeneration monotonically across direct, queued, close, and reopen")
    func mailboxLastDeliveredGenerationMonotonicity() async {
        let mailbox = AnimationWriteMailbox()
        let w1 = WindowID(901)
        let f1 = CGRect(x: 10, y: 10, width: 300, height: 200)
        let f2 = CGRect(x: 20, y: 20, width: 300, height: 200)
        let f3 = CGRect(x: 30, y: 30, width: 300, height: 200)
        let f4 = CGRect(x: 40, y: 40, width: 300, height: 200)
        let f5 = CGRect(x: 50, y: 50, width: 300, height: 200)
        let f6 = CGRect(x: 60, y: 60, width: 300, height: 200)

        #expect(mailbox.lastDeliveredGeneration == 0)

        let g1 = mailbox.publish([WindowFrameMutation(windowID: w1, frame: f1, animated: true)])
        let g2 = mailbox.publish([WindowFrameMutation(windowID: w1, frame: f2, animated: true)])
        let g3 = mailbox.publish([WindowFrameMutation(windowID: w1, frame: f3, animated: true)])
        #expect(g1 == 1)
        #expect(g2 == 2)
        #expect(g3 == 3)
        #expect(mailbox.lastDeliveredGeneration == 0)
        #expect(mailbox.metrics.overwrittenCount == 2)

        let batch3 = await mailbox.takeNextBatch()
        #expect(batch3?.generation == 3)
        #expect(mailbox.lastDeliveredGeneration == 3)

        // Direct waiter handoff path in publish(_:).
        let waiterTask = Task {
            await mailbox.takeNextBatch()
        }
        // Yield until waiterTask suspends on mailbox waiter.
        for _ in 0..<50 {
            await Task.yield()
        }
        let g4 = mailbox.publish([WindowFrameMutation(windowID: w1, frame: f4, animated: true)])
        #expect(g4 == 4)
        let batch4 = await waiterTask.value
        #expect(batch4?.generation == 4)
        #expect(mailbox.lastDeliveredGeneration == 4)

        // close() discards pending gen 5 without advancing lastDeliveredGeneration.
        let g5 = mailbox.publish([WindowFrameMutation(windowID: w1, frame: f5, animated: true)])
        #expect(g5 == 5)
        mailbox.close()
        #expect(mailbox.lastDeliveredGeneration == 4)
        #expect(mailbox.publish([WindowFrameMutation(windowID: w1, frame: f6, animated: true)]) == nil)

        // reopen() preserves lastDeliveredGeneration and advances on next delivery.
        mailbox.reopen()
        #expect(mailbox.lastDeliveredGeneration == 4)
        let g6 = mailbox.publish([WindowFrameMutation(windowID: w1, frame: f6, animated: true)])
        #expect(g6 == 6)
        let batch6 = await mailbox.takeNextBatch()
        #expect(batch6?.generation == 6)
        #expect(mailbox.lastDeliveredGeneration == 6)
    }

    @Test("TileAnimator retains early-converged windows across mailbox overwrites until writer drains")
    func tileAnimatorRetainsEarlyConvergedWindowAcrossMailboxOverwrites() async {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let applier = GatedWindowFrameApplier()
        let writer = AnimationWindowWriter(mailbox: mailbox, windowApplier: applier)
        let animator = TileAnimator(
            configuration: SpringConfiguration(stiffness: 320, dampingRatio: 0.90, convergenceThreshold: 0.5),
            mailbox: mailbox,
            enableDisplayLink: false
        )

        // Block writer inside a priming batch so all synchronous animator steps overwrite in mailbox.
        applier.setBatchGateEnabled(true)
        await writer.start()
        let primingID = WindowID(910)
        mailbox.publish([WindowFrameMutation(windowID: primingID, frame: CGRect(x: 0, y: 0, width: 100, height: 100), animated: false)])
        await applier.waitUntilBatchEntered()

        let w1 = WindowID(911)
        let w2 = WindowID(912)
        let target1 = CGRect(x: 100, y: 100, width: 500, height: 400)
        let start2 = CGRect(x: 0, y: 0, width: 300, height: 300)
        let target2 = CGRect(x: 600, y: 200, width: 800, height: 600)

        let started = animator.setTargets(
            [w1: target1, w2: target2],
            currentFrames: [w1: target1, w2: start2],
            animated: true
        )
        #expect(started == true)

        var batches: [[WindowFrameMutation]] = []
        var ticks = 0
        while animator.isAnimating && ticks < 240 {
            let emitted = animator.step(dt: 1.0 / 60.0)
            batches.append(emitted)
            ticks += 1
        }

        #expect(!animator.isAnimating)
        #expect(ticks > 2)
        #expect(mailbox.metrics.overwrittenCount > 0)

        // Every intermediate tick and final tick retained w1's exact targetRect while mailbox stayed blocked.
        for batch in batches {
            let w1Mutation = batch.first { $0.windowID == w1 }
            #expect(w1Mutation?.frame == target1)
        }
        let lastBatch = batches.last ?? []
        #expect(lastBatch.count == 2)
        #expect(lastBatch.first { $0.windowID == w2 }?.frame == target2)

        // Unblock writer and wait for drain.
        applier.setBatchGateEnabled(false)
        await waitUntilDrained(mailbox: mailbox, writer: writer)

        #expect(applier.latestFramesByWindow[w1] == target1)
        #expect(applier.latestFramesByWindow[w2] == target2)

        await writer.stop()
    }

    @Test("TileAnimator prunes early-converged window once AnimationWriteMailbox consumes its batch")
    func tileAnimatorPrunesConvergedWindowOnceMailboxConsumesBatch() async {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let applier = GatedWindowFrameApplier()
        let writer = AnimationWindowWriter(mailbox: mailbox, windowApplier: applier)
        let animator = TileAnimator(
            configuration: SpringConfiguration(stiffness: 320, dampingRatio: 0.90, convergenceThreshold: 0.5),
            mailbox: mailbox,
            enableDisplayLink: false
        )

        await writer.start()

        let w1 = WindowID(921)
        let w2 = WindowID(922)
        let target1 = CGRect(x: 50, y: 50, width: 400, height: 300)
        let start2 = CGRect(x: 0, y: 0, width: 300, height: 300)
        let target2 = CGRect(x: 700, y: 300, width: 900, height: 600)

        let started = animator.setTargets(
            [w1: target1, w2: target2],
            currentFrames: [w1: target1, w2: start2],
            animated: true
        )
        #expect(started == true)

        // Step 1: w1 converges immediately while w2 keeps animating.
        let step1 = animator.step(dt: 1.0 / 60.0)
        #expect(step1.map(\.windowID) == [w1, w2])
        #expect(animator.isAnimating == true)
        let g1 = mailbox.metrics.totalPublished

        // Wait until writer consumes generation g1 from mailbox.
        for _ in 0..<400 where mailbox.lastDeliveredGeneration < g1 {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(mailbox.lastDeliveredGeneration >= g1)

        // Step 2: w1 must be pruned and NOT re-emitted now that g1 was consumed.
        let step2 = animator.step(dt: 1.0 / 60.0)
        #expect(step2.map(\.windowID) == [w2])

        var remainingTicks = 0
        while animator.isAnimating && remainingTicks < 240 {
            _ = animator.step(dt: 1.0 / 60.0)
            remainingTicks += 1
        }
        #expect(!animator.isAnimating)

        await waitUntilDrained(mailbox: mailbox, writer: writer)

        #expect(applier.latestFramesByWindow[w1] == target1)
        #expect(applier.latestFramesByWindow[w2] == target2)

        await writer.stop()
    }

    @Test("TileAnimator preserves exact target frame when Terminal grid tolerance triggers early convergence")
    func tileAnimatorEarlyTerminalGridConvergencePreservesExactTargetFrame() async {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let skyBridge = FakeSkyLightBridge()
        let spaceBridge = WindowSpaceBridge(bridge: skyBridge)
        let spaceCoordinator = NativeSpaceCoordinator(spaceBridge: spaceBridge, transitionCooldownSeconds: 0)
        let mailbox = AnimationWriteMailbox()
        let applier = GatedWindowFrameApplier()
        let writer = AnimationWindowWriter(
            mailbox: mailbox,
            windowApplier: applier,
            nativeSpaceCoordinator: spaceCoordinator
        )
        let animator = TileAnimator(
            configuration: SpringConfiguration(stiffness: 320, dampingRatio: 0.88, convergenceThreshold: 0.5),
            mailbox: mailbox,
            nativeSpaceCoordinator: spaceCoordinator,
            enableDisplayLink: false
        )

        applier.setBatchGateEnabled(true)
        await writer.start()
        mailbox.publish([WindowFrameMutation(windowID: WindowID(930), frame: CGRect(x: 0, y: 0, width: 100, height: 100), animated: false)])
        await applier.waitUntilBatchEntered()

        let wTerm = WindowID(931)
        let wEditor = WindowID(932)
        let targetTerm = CGRect(x: 100, y: 100, width: 600, height: 500)
        // Start Terminal 2px in origin and 20px in width away so Terminal's 24x32 grid tolerance converges on step 1
        // while TextEdit (400px away, 2px tolerance) takes many more steps.
        let startTerm = CGRect(x: 102, y: 101, width: 580, height: 480)
        let targetEditor = CGRect(x: 720, y: 100, width: 900, height: 700)
        let startEditor = CGRect(x: 200, y: 100, width: 400, height: 400)

        let started = animator.setTargets(
            [wTerm: targetTerm, wEditor: targetEditor],
            currentFrames: [wTerm: startTerm, wEditor: startEditor],
            bundleIDs: [wTerm: "com.apple.Terminal", wEditor: "com.apple.TextEdit"],
            animated: true
        )
        #expect(started == true)

        // Confirm Terminal hits early convergence on step 1 while Editor remains active.
        let firstBatch = animator.step(dt: 1.0 / 60.0)
        #expect(firstBatch.first { $0.windowID == wTerm }?.frame == targetTerm)
        #expect(animator.activeWindowIDs == Set([wEditor]))

        var steps = 1
        while animator.isAnimating && steps < 240 {
            _ = animator.step(dt: 1.0 / 60.0)
            steps += 1
        }
        #expect(!animator.isAnimating)
        #expect(steps > 5)

        applier.setBatchGateEnabled(false)
        await waitUntilDrained(mailbox: mailbox, writer: writer)

        // Exact targetRect preserved (0pt error) despite early Terminal grid-tolerance convergence and mailbox overwrites.
        #expect(applier.latestFramesByWindow[wTerm] == targetTerm)
        #expect(applier.latestFramesByWindow[wEditor] == targetEditor)

        await writer.stop()
    }

    @Test("TileAnimator setTargets supersede, removal, immediate write, and cancelAll drop pendingConverged frames")
    func tileAnimatorSupersedeAndCancelDropPendingConvergedFrames() async {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let applier = GatedWindowFrameApplier()
        let writer = AnimationWindowWriter(mailbox: mailbox, windowApplier: applier)
        let animator = TileAnimator(
            configuration: SpringConfiguration(stiffness: 320, dampingRatio: 0.90, convergenceThreshold: 0.5),
            mailbox: mailbox,
            enableDisplayLink: false
        )

        let w1 = WindowID(941)
        let w2 = WindowID(942)
        let w3 = WindowID(943)

        let target1Old = CGRect(x: 50, y: 50, width: 400, height: 300)
        let start2 = CGRect(x: 0, y: 0, width: 300, height: 300)
        let target2 = CGRect(x: 500, y: 200, width: 700, height: 500)

        // 1. Removal path: w1 converges on step 1 while w2 animates; then setTargets omits w1.
        applier.setBatchGateEnabled(true)
        await writer.start()
        mailbox.publish([WindowFrameMutation(windowID: WindowID(940), frame: CGRect(x: 0, y: 0, width: 80, height: 80), animated: false)])
        await applier.waitUntilBatchEntered()

        #expect(animator.setTargets([w1: target1Old, w2: target2], currentFrames: [w1: target1Old, w2: start2], animated: true))
        let preRemovalStep = animator.step(dt: 1.0 / 60.0)
        #expect(preRemovalStep.contains { $0.windowID == w1 })
        #expect(animator.activeWindowIDs == Set([w2]))

        let target2New = CGRect(x: 550, y: 250, width: 720, height: 520)
        let target3 = CGRect(x: 900, y: 100, width: 500, height: 600)
        let start3 = CGRect(x: 800, y: 50, width: 400, height: 500)
        #expect(animator.setTargets([w2: target2New, w3: target3], currentFrames: [w2: start2, w3: start3], animated: true))

        var ticks = 0
        while animator.isAnimating && ticks < 240 {
            let emitted = animator.step(dt: 1.0 / 60.0)
            #expect(emitted.contains { $0.windowID == w1 } == false)
            ticks += 1
        }
        #expect(!animator.isAnimating)

        applier.setBatchGateEnabled(false)
        await waitUntilDrained(mailbox: mailbox, writer: writer)
        #expect(applier.latestFramesByWindow[w1] == nil)
        #expect(applier.latestFramesByWindow[w2] == target2New)
        #expect(applier.latestFramesByWindow[w3] == target3)

        // 2. Retarget path: w1 converges to target1Old on step 1, then retargeted to target1New.
        applier.setBatchGateEnabled(true)
        mailbox.publish([WindowFrameMutation(windowID: WindowID(940), frame: CGRect(x: 0, y: 0, width: 80, height: 80), animated: false)])
        await applier.waitUntilBatchEntered()

        #expect(animator.setTargets([w1: target1Old, w2: target2], currentFrames: [w1: target1Old, w2: start2], animated: true))
        _ = animator.step(dt: 1.0 / 60.0)
        #expect(animator.activeWindowIDs == Set([w2]))

        let target1New = CGRect(x: 180, y: 140, width: 460, height: 340)
        #expect(animator.setTargets([w1: target1New, w2: target2New], currentFrames: [w1: target1Old, w2: start2], animated: true))

        ticks = 0
        while animator.isAnimating && ticks < 240 {
            let emitted = animator.step(dt: 1.0 / 60.0)
            #expect(Set(emitted.map(\.windowID)).count == emitted.count)
            ticks += 1
        }
        #expect(!animator.isAnimating)

        applier.setBatchGateEnabled(false)
        await waitUntilDrained(mailbox: mailbox, writer: writer)
        #expect(applier.latestFramesByWindow[w1] == target1New)
        #expect(applier.latestFramesByWindow[w2] == target2New)

        // 3. cancelAll() and animated: false paths immediately clear pendingConverged.
        applier.setBatchGateEnabled(true)
        mailbox.publish([WindowFrameMutation(windowID: WindowID(940), frame: CGRect(x: 0, y: 0, width: 80, height: 80), animated: false)])
        await applier.waitUntilBatchEntered()

        #expect(animator.setTargets([w1: target1Old, w2: target2], currentFrames: [w1: target1Old, w2: start2], animated: true))
        _ = animator.step(dt: 1.0 / 60.0)
        animator.cancelAll()
        #expect(animator.isAnimating == false)
        #expect(animator.step(dt: 1.0 / 60.0).isEmpty)

        #expect(animator.setTargets([w1: target1Old, w2: target2], currentFrames: [w1: target1Old, w2: start2], animated: true))
        _ = animator.step(dt: 1.0 / 60.0)
        let target2Imm = CGRect(x: 610, y: 210, width: 650, height: 450)
        #expect(animator.setTargets([w2: target2Imm], animated: false))
        #expect(animator.isAnimating == false)
        #expect(animator.step(dt: 1.0 / 60.0).isEmpty)
        #expect(mailbox.pendingBatchSnapshot()?.mutations == [WindowFrameMutation(windowID: w2, frame: target2Imm, animated: false)])

        applier.setBatchGateEnabled(false)
        await writer.stop()
    }

    @Test("TileAnimator concurrent step(dt:) vs setTargets(animated: false) never overwrites immediate frame in writer")
    func tileAnimatorConcurrentStepVsImmediateSetTargetsNeverOverwritesWriterFinalFrame() async {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        final class DelayedRaceWindowFrameApplier: WindowFrameApplying, @unchecked Sendable {
            private let lock = OSAllocatedUnfairLock<[WindowID: CGRect]>(initialState: [:])
            private let delayMicroseconds: UInt64

            init(delayMicroseconds: UInt64 = 200) {
                self.delayMicroseconds = delayMicroseconds
            }

            func latestFramesSnapshot() -> [WindowID: CGRect] {
                lock.withLock { $0 }
            }

            func applyFrame(_ frame: CGRect, to windowID: WindowID, animated: Bool) async throws -> AXMutationResult {
                lock.withLock { $0[windowID] = frame }
                return AXMutationResult(
                    windowID: windowID,
                    pid: 1,
                    requestedFrame: frame,
                    appliedFrame: frame,
                    succeeded: true,
                    durationNanoseconds: 500
                )
            }

            func applyBatchFrames(_ mutations: [WindowFrameMutation]) async throws -> [AXMutationResult] {
                if delayMicroseconds > 0 {
                    try? await Task.sleep(for: .microseconds(delayMicroseconds))
                }
                lock.withLock { frames in
                    for mutation in mutations {
                        frames[mutation.windowID] = mutation.frame
                    }
                }
                return mutations.map { mutation in
                    AXMutationResult(
                        windowID: mutation.windowID,
                        pid: mutation.pid ?? 1,
                        requestedFrame: mutation.frame,
                        appliedFrame: mutation.frame,
                        succeeded: true,
                        durationNanoseconds: 500
                    )
                }
            }

            func raiseWindow(_ windowID: WindowID) async throws {}
            func focusWindow(_ windowID: WindowID) async throws {}
            func closeWindow(_ windowID: WindowID) async throws {}
        }

        let mailbox = AnimationWriteMailbox()
        let applier = DelayedRaceWindowFrameApplier(delayMicroseconds: 200)
        let writer = AnimationWindowWriter(mailbox: mailbox, windowApplier: applier)
        let animator = TileAnimator(
            configuration: SpringConfiguration(stiffness: 320, dampingRatio: 0.90, convergenceThreshold: 0.5),
            mailbox: mailbox,
            enableDisplayLink: false
        )

        await writer.start()

        let wTarget = WindowID(950)
        let siblingIDs = (1...24).map { WindowID(UInt32(950 + $0)) }
        let startRect = CGRect(x: 20, y: 11, width: 211, height: 207)
        let animTargetRect = CGRect(x: 1200, y: 800, width: 600, height: 500)

        var baseStarts: [WindowID: CGRect] = [wTarget: startRect]
        var baseTargets: [WindowID: CGRect] = [wTarget: animTargetRect]
        for (idx, wid) in siblingIDs.enumerated() {
            baseStarts[wid] = CGRect(x: CGFloat(idx * 10), y: 20, width: 300, height: 300)
            baseTargets[wid] = CGRect(x: CGFloat(500 + idx * 10), y: 400, width: 700, height: 500)
        }

        for trial in 0..<250 {
            let immRect = CGRect(x: CGFloat(777 + (trial % 40)), y: 777, width: 777, height: 777)
            #expect(animator.setTargets(baseTargets, currentFrames: baseStarts, animated: true))

            let arrivedCount = OSAllocatedUnfairLock(initialState: 0)
            let doneGroup = DispatchGroup()

            doneGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                arrivedCount.withLock { $0 += 1 }
                while arrivedCount.withLock({ $0 < 2 }) {}
                _ = animator.step(dt: 1.0 / 60.0)
                doneGroup.leave()
            }

            doneGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                arrivedCount.withLock { $0 += 1 }
                while arrivedCount.withLock({ $0 < 2 }) {}
                for _ in 0..<(trial % 4) {
                    _ = arrivedCount.withLock { $0 }
                }
                animator.setTargets([wTarget: immRect], animated: false)
                doneGroup.leave()
            }

            await withCheckedContinuation { continuation in
                doneGroup.notify(queue: .global(qos: .userInitiated)) {
                    continuation.resume()
                }
            }

            #expect(animator.isAnimating == false)
            await waitUntilDrained(mailbox: mailbox, writer: writer)
            #expect(applier.latestFramesSnapshot()[wTarget] == immRect)
        }

        await writer.stop()
    }

    @Test("TileAnimator concurrent step(dt:) vs cancelAll() never publishes after cancelAll() returns")
    func tileAnimatorConcurrentStepVsCancelAllNeverPublishesAfterCancel() async {
        OpenStageMotionPreferences.setOverrideForTesting(false)
        defer { OpenStageMotionPreferences.setOverrideForTesting(nil) }

        let mailbox = AnimationWriteMailbox()
        let animator = TileAnimator(
            configuration: SpringConfiguration(stiffness: 320, dampingRatio: 0.90, convergenceThreshold: 0.5),
            mailbox: mailbox,
            enableDisplayLink: false
        )

        let windowIDs = (0..<24).map { WindowID(UInt32(980 + $0)) }
        var starts: [WindowID: CGRect] = [:]
        var targets: [WindowID: CGRect] = [:]
        for (idx, wid) in windowIDs.enumerated() {
            starts[wid] = CGRect(x: CGFloat(idx * 10), y: 10, width: 300, height: 300)
            targets[wid] = CGRect(x: CGFloat(600 + idx * 10), y: 300, width: 700, height: 500)
        }

        for trial in 0..<250 {
            #expect(animator.setTargets(targets, currentFrames: starts, animated: true))

            let arrivedCount = OSAllocatedUnfairLock(initialState: 0)
            let publishedAtCancel = OSAllocatedUnfairLock<UInt64>(initialState: 0)
            let doneGroup = DispatchGroup()

            doneGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                arrivedCount.withLock { $0 += 1 }
                while arrivedCount.withLock({ $0 < 2 }) {}
                _ = animator.step(dt: 1.0 / 60.0)
                doneGroup.leave()
            }

            doneGroup.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                arrivedCount.withLock { $0 += 1 }
                while arrivedCount.withLock({ $0 < 2 }) {}
                for _ in 0..<(trial % 4) {
                    _ = arrivedCount.withLock { $0 }
                }
                animator.cancelAll()
                let countAtCancel = mailbox.metrics.totalPublished
                publishedAtCancel.withLock { $0 = countAtCancel }
                doneGroup.leave()
            }

            await withCheckedContinuation { continuation in
                doneGroup.notify(queue: .global(qos: .userInitiated)) {
                    continuation.resume()
                }
            }

            let countAfter = mailbox.metrics.totalPublished
            let countAtCancel = publishedAtCancel.withLock { $0 }
            #expect(countAfter == countAtCancel)
            #expect(animator.isAnimating == false)
        }
    }

    private func waitUntilDrained(mailbox: AnimationWriteMailbox, writer: AnimationWindowWriter) async {
        let targetGeneration = mailbox.metrics.totalPublished
        for _ in 0..<2000 {
            let stats = await writer.stats()
            let metrics = mailbox.metrics
            if !metrics.hasPending,
               let applied = stats.lastAppliedGeneration,
               applied >= targetGeneration {
                return
            }
            try? await Task.sleep(for: .milliseconds(1))
        }
        let finalStats = await writer.stats()
        let finalMetrics = mailbox.metrics
        #expect(!finalMetrics.hasPending)
        #expect((finalStats.lastAppliedGeneration ?? 0) >= targetGeneration)
    }
}
