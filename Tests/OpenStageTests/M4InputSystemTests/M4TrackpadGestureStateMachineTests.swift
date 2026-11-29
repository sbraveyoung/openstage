@testable import OpenStageSystem
import CoreGraphics
import Foundation
import os
import Testing

@Suite("M4 Trackpad Gestures, ABI & TipTap Anti-Misfire")
struct M4TrackpadGestureStateMachineTests {
    @Test("TrackpadGesture defines exactly 38 unique cases")
    func trackpadGestureHas38UniqueCases() {
        let all = TrackpadGesture.allCases
        #expect(all.count == 38)
        #expect(Set(all.map(\.rawValue)).count == 38)
        for gesture in all {
            #expect(!gesture.displayTitle.isEmpty)
            #expect((1...5).contains(gesture.requiredFingerCount))
        }
    }

    @Test("MTTouchRaw matches verified 96-byte arm64 MultitouchSupport ABI offsets")
    func mtTouchRawABIOffsets() {
        #expect(MemoryLayout<MTTouchRaw>.stride == 96)
        #expect(MemoryLayout<MTTouchRaw>.offset(of: \.frame) == 0)
        #expect(MemoryLayout<MTTouchRaw>.offset(of: \.timestamp) == 8)
        #expect(MemoryLayout<MTTouchRaw>.offset(of: \.identifier) == 16)
        #expect(MemoryLayout<MTTouchRaw>.offset(of: \.state) == 20)
        #expect(MemoryLayout<MTTouchRaw>.offset(of: \.normalized) == 32)
        #expect(MemoryLayout<MTTouchRaw>.offset(of: \.size) == 48)
        #expect(MemoryLayout<MTTouchRaw>.offset(of: \.angle) == 56)
        #expect(MemoryLayout<MTTouchRaw>.offset(of: \.majorAxis) == 60)
        #expect(MemoryLayout<MTTouchRaw>.offset(of: \.minorAxis) == 64)
        #expect(MemoryLayout<MTTouchRaw>.offset(of: \.absolute) == 68)
        #expect(MemoryLayout<MTTouchRaw>.offset(of: \.zDensity) == 92)
    }

    @Test("RawTrackpadGestureMonitor recognizes all 38 TrackpadGesture cases deterministically")
    func recognizesAll38TrackpadGestures() throws {
        let provider = FakeMultitouchFrameProvider()
        let dispatcher = RecordingActionDispatcher()
        let bindings = TrackpadGesture.allCases.map {
            TrackpadGestureBinding(gesture: $0, action: .showSnapWheel, isEnabled: true)
        }
        let monitor = RawTrackpadGestureMonitor(
            frameProvider: provider,
            actionDispatcher: dispatcher,
            bindings: bindings
        )
        try monitor.start()

        var time: TimeInterval = 10.0
        func advance(_ dt: TimeInterval = 0.05) -> TimeInterval {
            time += dt
            return time
        }
        func liftAll() {
            provider.emit(MultitouchFrame(timestamp: advance(0.05), contacts: []))
            time += 0.35 // clear cooldown
        }
        func touch(_ id: Int32, _ x: CGFloat, _ y: CGFloat, phase: MultitouchContactPhase = .touching) -> MultitouchContact {
            MultitouchContact(id: id, phase: phase, normalizedPosition: CGPoint(x: x, y: y))
        }

        var recognized: Set<TrackpadGesture> = []
        let tokenLock = RecordingBox()
        monitor.setGestureObserver { gesture in
            tokenLock.append(gesture)
        }

        // 1. Multi-finger swipes (2/3/4 fingers x 4 directions = 12)
        for fingerCount in [2, 3, 4] {
            let directions: [(CGFloat, CGFloat, TrackpadGesture)] = [
                (-0.25, 0, fingerCount == 2 ? .twoFingerSwipeLeft : (fingerCount == 3 ? .threeFingerSwipeLeft : .fourFingerSwipeLeft)),
                (0.25, 0, fingerCount == 2 ? .twoFingerSwipeRight : (fingerCount == 3 ? .threeFingerSwipeRight : .fourFingerSwipeRight)),
                (0, 0.25, fingerCount == 2 ? .twoFingerSwipeUp : (fingerCount == 3 ? .threeFingerSwipeUp : .fourFingerSwipeUp)),
                (0, -0.25, fingerCount == 2 ? .twoFingerSwipeDown : (fingerCount == 3 ? .threeFingerSwipeDown : .fourFingerSwipeDown))
            ]
            for (dx, dy, expected) in directions {
                let starts = (0..<fingerCount).map { i in
                    touch(Int32(i + 1), 0.35 + CGFloat(i) * 0.08, 0.50, phase: .makeTouch)
                }
                let ends = (0..<fingerCount).map { i in
                    touch(Int32(i + 1), 0.35 + CGFloat(i) * 0.08 + dx, 0.50 + dy, phase: .touching)
                }
                provider.emit(MultitouchFrame(timestamp: advance(0.01), contacts: starts))
                provider.emit(MultitouchFrame(timestamp: advance(0.06), contacts: ends))
                #expect(tokenLock.last == expected)
                recognized.insert(expected)
                liftAll()
            }
        }

        // 2. Multi-finger taps (2/3/4/5 = 4)
        for (fingerCount, expected) in [(2, TrackpadGesture.twoFingerTap), (3, .threeFingerTap), (4, .fourFingerTap), (5, .fiveFingerTap)] {
            let contacts = (0..<fingerCount).map { i in
                touch(Int32(i + 1), 0.20 + CGFloat(i) * 0.12, 0.50, phase: .makeTouch)
            }
            provider.emit(MultitouchFrame(timestamp: advance(0.01), contacts: contacts))
            provider.emit(MultitouchFrame(timestamp: advance(0.08), contacts: []))
            #expect(tokenLock.last == expected)
            recognized.insert(expected)
            time += 0.35
        }

        // 3. Multi-finger clicks (2/3/4/5 = 4)
        for (fingerCount, expected) in [(2, TrackpadGesture.twoFingerClick), (3, .threeFingerClick), (4, .fourFingerClick), (5, .fiveFingerClick)] {
            let contacts = (0..<fingerCount).map { i in
                touch(Int32(i + 1), 0.20 + CGFloat(i) * 0.12, 0.50, phase: .touching)
            }
            provider.emit(MultitouchFrame(timestamp: advance(0.01), contacts: contacts, isForceClick: false))
            provider.emit(MultitouchFrame(timestamp: advance(0.03), contacts: contacts, isForceClick: true))
            #expect(tokenLock.last == expected)
            recognized.insert(expected)
            liftAll()
        }

        // 4. Pinches (3/4/5 x in/out = 6)
        for (fingerCount, pinchIn, pinchOut) in [
            (3, TrackpadGesture.threeFingerPinchIn, TrackpadGesture.threeFingerPinchOut),
            (4, .fourFingerPinchIn, .fourFingerPinchOut),
            (5, .fiveFingerPinchIn, .fiveFingerPinchOut)
        ] {
            func emitPinch(startRadius: CGFloat, endRadius: CGFloat, expected: TrackpadGesture) {
                let startContacts = (0..<fingerCount).map { i -> MultitouchContact in
                    let angle = (2 * .pi / CGFloat(fingerCount)) * CGFloat(i)
                    return touch(Int32(i + 1), 0.5 + cos(angle) * startRadius, 0.5 + sin(angle) * startRadius, phase: .makeTouch)
                }
                let endContacts = (0..<fingerCount).map { i -> MultitouchContact in
                    let angle = (2 * .pi / CGFloat(fingerCount)) * CGFloat(i)
                    return touch(Int32(i + 1), 0.5 + cos(angle) * endRadius, 0.5 + sin(angle) * endRadius, phase: .touching)
                }
                provider.emit(MultitouchFrame(timestamp: advance(0.01), contacts: startContacts))
                provider.emit(MultitouchFrame(timestamp: advance(0.06), contacts: endContacts))
                #expect(tokenLock.last == expected)
                recognized.insert(expected)
                liftAll()
            }
            emitPinch(startRadius: 0.30, endRadius: 0.12, expected: pinchIn)
            emitPinch(startRadius: 0.12, endRadius: 0.30, expected: pinchOut)
        }

        // 5. Rotations (2)
        for (deltaAngle, expected) in [(CGFloat(0.65), TrackpadGesture.rotateLeft), (CGFloat(-0.65), .rotateRight)] {
            let p0 = touch(1, 0.35, 0.50, phase: .makeTouch)
            let p1 = touch(2, 0.65, 0.50, phase: .makeTouch)
            provider.emit(MultitouchFrame(timestamp: advance(0.01), contacts: [p0, p1]))

            let r: CGFloat = 0.15
            let mid = CGPoint(x: 0.50, y: 0.50)
            let q0 = touch(1, mid.x - cos(deltaAngle) * r, mid.y - sin(deltaAngle) * r)
            let q1 = touch(2, mid.x + cos(deltaAngle) * r, mid.y + sin(deltaAngle) * r)
            provider.emit(MultitouchFrame(timestamp: advance(0.06), contacts: [q0, q1]))
            #expect(tokenLock.last == expected)
            recognized.insert(expected)
            liftAll()
        }

        // 6. Edge Swipes (4)
        let edgeCases: [(CGPoint, CGPoint, TrackpadGesture)] = [
            (CGPoint(x: 0.02, y: 0.50), CGPoint(x: 0.30, y: 0.50), .edgeSwipeLeft),
            (CGPoint(x: 0.98, y: 0.50), CGPoint(x: 0.70, y: 0.50), .edgeSwipeRight),
            (CGPoint(x: 0.50, y: 0.98), CGPoint(x: 0.50, y: 0.70), .edgeSwipeTop),
            (CGPoint(x: 0.50, y: 0.02), CGPoint(x: 0.50, y: 0.30), .edgeSwipeBottom)
        ]
        for (start, end, expected) in edgeCases {
            provider.emit(MultitouchFrame(timestamp: advance(0.01), contacts: [touch(1, start.x, start.y, phase: .makeTouch)]))
            provider.emit(MultitouchFrame(timestamp: advance(0.06), contacts: [touch(1, end.x, end.y, phase: .touching)]))
            #expect(tokenLock.last == expected)
            recognized.insert(expected)
            liftAll()
        }

        // 7. TipTap (6)
        let tipTapCases: [([CGFloat], CGFloat, TrackpadGesture)] = [
            ([0.50], 0.30, .tipTapLeft),
            ([0.50], 0.70, .tipTapRight),
            ([0.30, 0.70], 0.50, .tipTapMiddle),
            ([0.50, 0.70], 0.30, .tipTapTwoFingerLeft),
            ([0.30, 0.50], 0.70, .tipTapTwoFingerRight),
            ([0.25, 0.50, 0.75], 0.42, .tipTapThreeFingerMiddle)
        ]
        for (baseXs, tapX, expected) in tipTapCases {
            let basesMake = baseXs.enumerated().map { idx, x in
                touch(Int32(idx + 1), x, 0.50, phase: .makeTouch)
            }
            let basesHold = baseXs.enumerated().map { idx, x in
                touch(Int32(idx + 1), x, 0.50, phase: .touching)
            }
            let tapID: Int32 = 99
            let tapDown = touch(tapID, tapX, 0.55, phase: .makeTouch)
            let tapUp = touch(tapID, tapX, 0.55, phase: .breakTouch)

            provider.emit(MultitouchFrame(timestamp: advance(0.01), contacts: basesMake))
            // Dwell >= 90ms
            provider.emit(MultitouchFrame(timestamp: advance(0.12), contacts: basesHold + [tapDown]))
            // Tap duration 60ms
            provider.emit(MultitouchFrame(timestamp: advance(0.06), contacts: basesHold + [tapUp]))
            #expect(tokenLock.last == expected)
            recognized.insert(expected)
            liftAll()
        }

        #expect(recognized == Set(TrackpadGesture.allCases))
        #expect(dispatcher.dispatchedActions.count == 38)
        monitor.stop()
    }

    @Test("TipTap anti-misfire guards reject sequential landing, base drift, bounce, long hold, excessive travel, and palm contacts")
    func tipTapAntiMisfireGuards() {
        let provider = FakeMultitouchFrameProvider()
        let dispatcher = RecordingActionDispatcher()
        let monitor = RawTrackpadGestureMonitor(
            frameProvider: provider,
            actionDispatcher: dispatcher,
            bindings: TrackpadGesture.allCases.map { TrackpadGestureBinding(gesture: $0, action: .snapLeftHalf) }
        )
        let box = RecordingBox()
        monitor.setGestureObserver { box.append($0) }

        func touch(_ id: Int32, _ x: CGFloat, _ y: CGFloat, phase: MultitouchContactPhase, size: Float = 1.0) -> MultitouchContact {
            MultitouchContact(id: id, phase: phase, normalizedPosition: CGPoint(x: x, y: y), size: size)
        }

        // 1. Reject sequential landing (< 90ms base dwell)
        _ = monitor.processFrame(MultitouchFrame(timestamp: 1.00, contacts: [touch(1, 0.50, 0.50, phase: .makeTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 1.03, contacts: [touch(1, 0.50, 0.50, phase: .touching), touch(2, 0.70, 0.50, phase: .makeTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 1.09, contacts: [touch(1, 0.50, 0.50, phase: .touching), touch(2, 0.70, 0.50, phase: .breakTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 1.30, contacts: []))
        #expect(box.all.isEmpty)

        // 2. Reject base finger drift (> 0.035)
        _ = monitor.processFrame(MultitouchFrame(timestamp: 2.00, contacts: [touch(1, 0.50, 0.50, phase: .makeTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 2.12, contacts: [touch(1, 0.56, 0.50, phase: .touching), touch(2, 0.72, 0.50, phase: .makeTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 2.18, contacts: [touch(1, 0.56, 0.50, phase: .touching), touch(2, 0.72, 0.50, phase: .breakTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 2.50, contacts: []))
        #expect(box.all.isEmpty)

        // 3. Reject tapper bounce (< 20ms) and long hold (> 280ms)
        _ = monitor.processFrame(MultitouchFrame(timestamp: 3.00, contacts: [touch(1, 0.50, 0.50, phase: .makeTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 3.12, contacts: [touch(1, 0.50, 0.50, phase: .touching), touch(2, 0.70, 0.50, phase: .makeTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 3.13, contacts: [touch(1, 0.50, 0.50, phase: .touching), touch(2, 0.70, 0.50, phase: .breakTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 3.45, contacts: []))
        #expect(box.all.isEmpty)

        _ = monitor.processFrame(MultitouchFrame(timestamp: 4.00, contacts: [touch(1, 0.50, 0.50, phase: .makeTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 4.12, contacts: [touch(1, 0.50, 0.50, phase: .touching), touch(2, 0.70, 0.50, phase: .makeTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 4.48, contacts: [touch(1, 0.50, 0.50, phase: .touching), touch(2, 0.70, 0.50, phase: .breakTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 4.80, contacts: []))
        #expect(box.all.isEmpty)

        // 4. Reject excessive tapper travel (> 0.04)
        _ = monitor.processFrame(MultitouchFrame(timestamp: 5.00, contacts: [touch(1, 0.50, 0.50, phase: .makeTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 5.12, contacts: [touch(1, 0.50, 0.50, phase: .touching), touch(2, 0.70, 0.50, phase: .makeTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 5.18, contacts: [touch(1, 0.50, 0.50, phase: .touching), touch(2, 0.79, 0.50, phase: .breakTouch)]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 5.50, contacts: []))
        #expect(box.all.isEmpty)

        // 5. Reject palm resting alongside valid touch (oversized contact is ignored)
        _ = monitor.processFrame(MultitouchFrame(timestamp: 6.00, contacts: [
            touch(1, 0.50, 0.50, phase: .makeTouch),
            touch(88, 0.10, 0.10, phase: .touching, size: 3.5)
        ]))
        _ = monitor.processFrame(MultitouchFrame(timestamp: 6.12, contacts: [
            touch(1, 0.50, 0.50, phase: .touching),
            touch(2, 0.70, 0.50, phase: .makeTouch),
            touch(88, 0.10, 0.10, phase: .touching, size: 3.5)
        ]))
        let result = monitor.processFrame(MultitouchFrame(timestamp: 6.18, contacts: [
            touch(1, 0.50, 0.50, phase: .touching),
            touch(2, 0.70, 0.50, phase: .breakTouch),
            touch(88, 0.10, 0.10, phase: .touching, size: 3.5)
        ]))
        #expect(result == .tipTapRight)

        let emitted = box.all
        #expect(emitted == [.tipTapRight])
    }

    @Test("notifyPhysicalClick while awaitingAllLiftAfterEmit does not clear lift-lock or emit phantom gestures")
    func notifyPhysicalClickWhileAwaitingLiftDoesNotEmitPhantomGesture() throws {
        let provider = FakeMultitouchFrameProvider()
        let dispatcher = RecordingActionDispatcher()
        let bindings = TrackpadGesture.allCases.map {
            TrackpadGestureBinding(gesture: $0, action: .showSnapWheel, isEnabled: true)
        }
        let monitor = RawTrackpadGestureMonitor(
            frameProvider: provider,
            actionDispatcher: dispatcher,
            bindings: bindings
        )
        let box = RecordingBox()
        monitor.setGestureObserver { box.append($0) }
        try monitor.start()

        func touch(_ id: Int32, _ x: CGFloat, _ y: CGFloat, phase: MultitouchContactPhase = .touching) -> MultitouchContact {
            MultitouchContact(id: id, phase: phase, normalizedPosition: CGPoint(x: x, y: y))
        }

        // 1. Emit .twoFingerSwipeLeft -> enters awaitingAllLiftAfterEmit
        provider.emit(MultitouchFrame(timestamp: 1.00, contacts: [touch(1, 0.50, 0.50, phase: .makeTouch), touch(2, 0.65, 0.50, phase: .makeTouch)]))
        provider.emit(MultitouchFrame(timestamp: 1.06, contacts: [touch(1, 0.25, 0.50), touch(2, 0.40, 0.50)]))
        #expect(box.all == [.twoFingerSwipeLeft])

        // 2. Physical click while fingers remain resting on the trackpad (no lift-off yet)
        let clickResult = monitor.notifyPhysicalClick(timestamp: 1.12)
        #expect(clickResult == nil)

        // 3. Continued two-finger movement right without finger lift-off must NOT emit a phantom swipe
        let cont1 = monitor.processFrame(MultitouchFrame(timestamp: 1.18, contacts: [touch(1, 0.25, 0.50), touch(2, 0.40, 0.50)]))
        let cont2 = monitor.processFrame(MultitouchFrame(timestamp: 1.25, contacts: [touch(1, 0.55, 0.50), touch(2, 0.70, 0.50)]))
        #expect(cont1 == nil)
        #expect(cont2 == nil)
        #expect(box.all == [.twoFingerSwipeLeft])

        // 4. Only after an explicit full lift-off and cooldown can a new gesture fire
        _ = monitor.processFrame(MultitouchFrame(timestamp: 1.30, contacts: []))
        provider.emit(MultitouchFrame(timestamp: 1.65, contacts: [touch(3, 0.30, 0.50, phase: .makeTouch), touch(4, 0.45, 0.50, phase: .makeTouch)]))
        provider.emit(MultitouchFrame(timestamp: 1.71, contacts: [touch(3, 0.58, 0.50), touch(4, 0.73, 0.50)]))
        #expect(box.all == [.twoFingerSwipeLeft, .twoFingerSwipeRight])
        monitor.stop()
    }
}

private final class RecordingBox: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[TrackpadGesture]>(initialState: [])
    func append(_ gesture: TrackpadGesture) {
        lock.withLock { $0.append(gesture) }
    }
    var last: TrackpadGesture? {
        lock.withLock { $0.last }
    }
    var all: [TrackpadGesture] {
        lock.withLock { $0 }
    }
}
