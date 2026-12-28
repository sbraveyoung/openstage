@testable import OpenStagePersistence
@testable import OpenStageSystem
@testable import OpenStageUI
import CoreGraphics
import Foundation
import os
import Testing

@Suite("M5 WindowThumbnailProvider & ScreenCaptureKit Boundary")
struct WindowThumbnailProviderTests {
    @Test("Permission denied short-circuits with nil and clears cooldown immediately when permission becomes true")
    func permissionGateAndImmediateCooldownReset() async {
        let capture = FakeScreenCaptureProvider()
        let wid = WindowID(101)
        capture.setImage(M5TestImages.makeSolidCGImage(red: 255), for: wid)

        let permitted = OSAllocatedUnfairLock<Bool>(initialState: false)
        let clock = MutableClock()

        let provider = WindowThumbnailProvider(
            captureProvider: capture,
            permissionCheck: { permitted.withLock { $0 } },
            configuration: WindowThumbnailConfiguration(
                maxCacheEntries: 8,
                cacheTTL: 5.0,
                permissionDeniedCooldown: 30.0
            ),
            now: { clock.now }
        )

        let denied = await provider.captureThumbnail(windowID: wid, maxSize: CGSize(width: 240, height: 160))
        #expect(denied == nil)
        #expect(capture.captureCalls.isEmpty)

        // Grant permission before cooldown expires -> should clear cooldown immediately and capture.
        permitted.withLock { $0 = true }
        let granted = await provider.captureThumbnail(windowID: wid, maxSize: CGSize(width: 240, height: 160))
        #expect(granted != nil)
        #expect(capture.captureCalls.count == 1)
    }

    @Test("Capture errors (windowNotFound, permissionDenied, zero/invalid size) degrade gracefully to nil")
    func gracefulNilFallbackOnErrorsAndInvalidInputs() async {
        let capture = FakeScreenCaptureProvider()
        capture.setError(.windowNotFound(WindowID(404)), for: WindowID(404))
        capture.setError(.permissionDenied, for: WindowID(403))
        let clock = MutableClock()

        let provider = WindowThumbnailProvider(
            captureProvider: capture,
            permissionCheck: { true },
            configuration: WindowThumbnailConfiguration(permissionDeniedCooldown: 10.0),
            now: { clock.now }
        )

        #expect(await provider.captureThumbnail(windowID: WindowID(0), maxSize: CGSize(width: 100, height: 100)) == nil)
        #expect(await provider.captureThumbnail(windowID: WindowID(1), maxSize: CGSize(width: 0, height: 100)) == nil)
        #expect(await provider.captureThumbnail(windowID: WindowID(404), maxSize: CGSize(width: 120, height: 80)) == nil)
        #expect(await provider.captureThumbnail(windowID: WindowID(403), maxSize: CGSize(width: 120, height: 80)) == nil)

        // Within permissionDeniedCooldown, subsequent capture is suppressed without hitting captureProvider
        capture.setImage(M5TestImages.makeSolidCGImage(), for: WindowID(1))
        #expect(await provider.captureThumbnail(windowID: WindowID(1), maxSize: CGSize(width: 120, height: 80)) == nil)
        #expect(capture.captureCount(for: WindowID(1)) == 0)

        // After cooldown expires, capture succeeds
        clock.advance(by: 11.0)
        #expect(await provider.captureThumbnail(windowID: WindowID(1), maxSize: CGSize(width: 120, height: 80)) != nil)
        #expect(capture.captureCount(for: WindowID(1)) == 1)
    }

    @Test("TTL expiration and LRU eviction maintain bounded cache")
    func ttlAndLruEvictionBehavior() async {
        let capture = FakeScreenCaptureProvider()
        let w1 = WindowID(1)
        let w2 = WindowID(2)
        let w3 = WindowID(3)
        capture.setImage(M5TestImages.makeSolidCGImage(red: 10), for: w1)
        capture.setImage(M5TestImages.makeSolidCGImage(red: 20), for: w2)
        capture.setImage(M5TestImages.makeSolidCGImage(red: 30), for: w3)

        let clock = MutableClock()
        let provider = WindowThumbnailProvider(
            captureProvider: capture,
            permissionCheck: { true },
            configuration: WindowThumbnailConfiguration(maxCacheEntries: 2, cacheTTL: 2.0),
            now: { clock.now }
        )

        let size = CGSize(width: 160, height: 100)
        _ = await provider.captureThumbnail(windowID: w1, maxSize: size)
        _ = await provider.captureThumbnail(windowID: w2, maxSize: size)
        #expect(await provider.cachedEntryCount == 2)

        // Touch w1 within TTL so w2 becomes the least-recently-used entry
        clock.advance(by: 0.5)
        #expect(await provider.cachedThumbnail(windowID: w1, maxSize: size) != nil)
        #expect(capture.captureCalls.count == 2)

        // Capturing w3 should evict w2 (LRU), keeping w1 cached
        _ = await provider.captureThumbnail(windowID: w3, maxSize: size)
        #expect(await provider.cachedEntryCount == 2)
        #expect(await provider.cachedThumbnail(windowID: w1, maxSize: size) != nil)
        #expect(await provider.cachedThumbnail(windowID: w2, maxSize: size) == nil)

        // Advance past TTL -> w1 expires and triggers a fresh capture
        clock.advance(by: 3.0)
        #expect(await provider.cachedThumbnail(windowID: w1, maxSize: size) == nil)
        _ = await provider.captureThumbnail(windowID: w1, maxSize: size)
        #expect(capture.captureCount(for: w1) == 2)
    }

    @Test("Concurrent requests for the same window/bucket deduplicate into one capture call")
    func inFlightRequestDeduplication() async {
        let capture = FakeScreenCaptureProvider()
        let wid = WindowID(77)
        capture.setImage(M5TestImages.makeSolidCGImage(green: 255), for: wid)
        capture.setHoldCaptures(true)

        let provider = WindowThumbnailProvider(
            captureProvider: capture,
            permissionCheck: { true }
        )

        let size = CGSize(width: 300, height: 200)
        async let first = provider.captureThumbnail(windowID: wid, maxSize: size)
        async let second = provider.captureThumbnail(windowID: wid, maxSize: size)
        async let third = provider.captureThumbnail(windowID: wid, maxSize: size)

        await capture.waitUntilCaptureCount(1)
        capture.releaseAllCaptures()

        let (img1, img2, img3) = await (first, second, third)
        #expect(img1 != nil)
        #expect(img2 != nil)
        #expect(img3 != nil)
        #expect(capture.captureCount(for: wid) == 1)
    }

    @Test("Per-window and global invalidation prevent stale in-flight captures from populating cache")
    func invalidationGenerationGuardDiscardsStaleInFlightResults() async {
        let capture = FakeScreenCaptureProvider()
        let wid1 = WindowID(11)
        let wid2 = WindowID(22)
        capture.setImage(M5TestImages.makeSolidCGImage(blue: 200), for: wid1)
        capture.setImage(M5TestImages.makeSolidCGImage(blue: 220), for: wid2)
        capture.setHoldCaptures(true)

        let provider = WindowThumbnailProvider(
            captureProvider: capture,
            permissionCheck: { true }
        )

        let size = CGSize(width: 200, height: 150)
        async let stale1 = provider.captureThumbnail(windowID: wid1, maxSize: size)
        await capture.waitUntilCaptureCount(1)

        // Invalidate wid1 while capture is in-flight
        await provider.invalidate(windowID: wid1)
        capture.releaseAllCaptures()

        let result1 = await stale1
        #expect(result1 == nil)
        #expect(await provider.cachedThumbnail(windowID: wid1, maxSize: size) == nil)

        // Now test invalidateAll() with in-flight capture on wid2
        capture.setHoldCaptures(true)
        async let stale2 = provider.captureThumbnail(windowID: wid2, maxSize: size)
        await capture.waitUntilCaptureCount(2)
        await provider.invalidateAll()
        capture.releaseAllCaptures()

        let result2 = await stale2
        #expect(result2 == nil)
        #expect(await provider.cachedThumbnail(windowID: wid2, maxSize: size) == nil)
    }

    @Test("WindowThumbnailProvider bridges seamlessly to StagesBarThumbnailProviding")
    func stagesBarThumbnailProvidingBridge() async {
        let capture = FakeScreenCaptureProvider()
        let wid = WindowID(88)
        capture.setImage(M5TestImages.makeSolidCGImage(), for: wid)

        let provider = WindowThumbnailProvider(
            captureProvider: capture,
            permissionCheck: { true }
        )
        let stagesBarProvider: any StagesBarThumbnailProviding = provider

        let image = await stagesBarProvider.thumbnail(for: wid, maxSize: CGSize(width: 96, height: 64))
        #expect(image != nil)
        #expect(capture.captureCount(for: wid) == 1)
    }

    @Test("Large finite maxSize (1e30, greatestFiniteMagnitude) clamps cleanly without Int overflow")
    func oversizedMaxSizeClamping() async {
        let capture = FakeScreenCaptureProvider()
        let wid1 = WindowID(901)
        let wid2 = WindowID(902)
        capture.setImage(M5TestImages.makeSolidCGImage(), for: wid1)
        capture.setImage(M5TestImages.makeSolidCGImage(), for: wid2)

        let provider = WindowThumbnailProvider(
            captureProvider: capture,
            permissionCheck: { true }
        )

        let img1 = await provider.captureThumbnail(
            windowID: wid1,
            maxSize: CGSize(width: 1e30, height: 1e30)
        )
        let img2 = await provider.captureThumbnail(
            windowID: wid2,
            maxSize: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        )

        #expect(img1 != nil)
        #expect(img2 != nil)
        #expect(capture.captureCalls.count == 2)
        #expect(capture.captureCalls[0].pixelSize == CGSize(width: 16384, height: 16384))
        #expect(capture.captureCalls[1].pixelSize == CGSize(width: 16384, height: 16384))
    }

    @Test("Cancelling captureThumbnail unblocks promptly with nil while preserving shared in-flight capture for other waiters")
    func promptCancellationAndSharedWaiterIsolation() async {
        // 1. Even with a provider that ignores Task cancellation, cancelling the caller unblocks immediately.
        let wid1 = WindowID(911)
        let nonCancellable = NonCancellableHeldCaptureProvider(image: M5TestImages.makeSolidCGImage(red: 120))
        let provider1 = WindowThumbnailProvider(
            captureProvider: nonCancellable,
            permissionCheck: { true }
        )

        let cancelledTask = Task {
            await provider1.captureThumbnail(windowID: wid1, maxSize: CGSize(width: 200, height: 120))
        }
        await nonCancellable.waitUntilStarted()
        cancelledTask.cancel()
        let cancelledResult = await cancelledTask.value
        #expect(cancelledResult == nil)
        #expect(await provider1.inFlightCount == 0)
        nonCancellable.releaseAll()

        // 2. With two concurrent callers sharing an in-flight capture, cancelling only caller A
        //    unblocks caller A immediately while caller B still receives the captured thumbnail.
        let capture = FakeScreenCaptureProvider()
        let wid2 = WindowID(912)
        capture.setImage(M5TestImages.makeSolidCGImage(green: 200), for: wid2)
        capture.setHoldCaptures(true)
        let provider2 = WindowThumbnailProvider(
            captureProvider: capture,
            permissionCheck: { true }
        )
        let size = CGSize(width: 240, height: 160)

        let callerA = Task {
            await provider2.captureThumbnail(windowID: wid2, maxSize: size)
        }
        await capture.waitUntilCaptureCount(1)

        let callerB = Task {
            await provider2.captureThumbnail(windowID: wid2, maxSize: size)
        }
        while await provider2.totalInFlightWaiterCount < 2 {
            await Task.yield()
        }

        callerA.cancel()
        let resultA = await callerA.value
        #expect(resultA == nil)
        #expect(await provider2.inFlightCount == 1)

        capture.releaseAllCaptures()
        let resultB = await callerB.value
        #expect(resultB != nil)
        #expect(capture.captureCount(for: wid2) == 1)
    }

    @Test("Pre-cancelled and mid-hop cancelled single-caller captureThumbnail never leaks orphaned inFlight entries")
    func singleCallerPreAndMidHopCancellationNeverOrphansInFlight() async {
        // 1. Pre-cancelled task short-circuits cleanly without starting a capture or leaking inFlight.
        let preCancelCapture = CancellationTrackingCaptureProvider(image: M5TestImages.makeSolidCGImage(red: 100))
        let preCancelProvider = WindowThumbnailProvider(
            captureProvider: preCancelCapture,
            permissionCheck: { true }
        )
        let preCancelled = Task<CGImage?, Never> {
            withUnsafeCurrentTask { current in
                current?.cancel()
            }
            return await preCancelProvider.captureThumbnail(
                windowID: WindowID(920),
                maxSize: CGSize(width: 200, height: 120)
            )
        }
        #expect(await preCancelled.value == nil)
        #expect(await preCancelProvider.inFlightCount == 0)
        #expect(await preCancelProvider.totalInFlightWaiterCount == 0)
        #expect(preCancelCapture.startedCount == 0)
        #expect(preCancelCapture.cancelledCount == 0)

        // 2. 250-iteration timing stress across immediate, yield, double-yield, and concurrent background cancel races.
        let capture = CancellationTrackingCaptureProvider(image: M5TestImages.makeSolidCGImage(blue: 180))
        let provider = WindowThumbnailProvider(
            captureProvider: capture,
            permissionCheck: { true }
        )
        let size = CGSize(width: 240, height: 150)

        for i in 0..<250 {
            let wid = WindowID(UInt32(1000 + (i % 16)))
            let caller = Task {
                await provider.captureThumbnail(windowID: wid, maxSize: size)
            }

            switch i % 4 {
            case 0:
                caller.cancel()
            case 1:
                await Task.yield()
                caller.cancel()
            case 2:
                await Task.yield()
                await Task.yield()
                caller.cancel()
            default:
                DispatchQueue.global(qos: .userInitiated).async {
                    caller.cancel()
                }
            }

            let result = await caller.value
            #expect(result == nil)
            #expect(await provider.inFlightCount == 0)
            #expect(await provider.totalInFlightWaiterCount == 0)
        }

        await capture.waitUntilAllCapturesFinish()
        let drainDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while ContinuousClock.now < drainDeadline {
            let snap = capture.countsSnapshot
            if snap.active == 0 && snap.cancelled == snap.started {
                break
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
        let finalCounts = capture.countsSnapshot
        #expect(finalCounts.cancelled == finalCounts.started)
    }
}
