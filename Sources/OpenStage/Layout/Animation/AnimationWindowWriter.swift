import OpenStageSystem
import Foundation

/// Execution statistics recorded by `AnimationWindowWriter`.
public struct AnimationWriterStats: Sendable, Equatable {
    public var batchesProcessed: UInt64
    public var batchesDroppedForPause: UInt64
    public var framesApplied: UInt64
    public var writeErrors: UInt64
    public var lastAppliedGeneration: UInt64?

    public init(
        batchesProcessed: UInt64 = 0,
        batchesDroppedForPause: UInt64 = 0,
        framesApplied: UInt64 = 0,
        writeErrors: UInt64 = 0,
        lastAppliedGeneration: UInt64? = nil
    ) {
        self.batchesProcessed = batchesProcessed
        self.batchesDroppedForPause = batchesDroppedForPause
        self.framesApplied = framesApplied
        self.writeErrors = writeErrors
        self.lastAppliedGeneration = lastAppliedGeneration
    }
}

/// Dedicated async writer draining the single-slot `AnimationWriteMailbox` onto `WindowFrameApplying`
/// (which handles per-PID `AppAXThreadRegistry` + `EnhancedUITransactionCoordinator` leases),
/// while honoring Red Line 4 exposure / Space transition pauses.
public actor AnimationWindowWriter {
    private let mailbox: AnimationWriteMailbox
    private let windowApplier: any WindowFrameApplying
    private let nativeSpaceCoordinator: NativeSpaceCoordinator?
    private let exposureProvider: (any DesktopExposureProviding)?

    private var consumerTask: Task<Void, Never>?
    private var consumerTaskToken: UUID?
    private var retiringTask: Task<Void, Never>?
    private var retiringTaskToken: UUID?
    private var statsValue = AnimationWriterStats()
    private var batchWaiters: [CheckedContinuation<Void, Never>] = []

    public init(
        mailbox: AnimationWriteMailbox,
        windowApplier: any WindowFrameApplying,
        nativeSpaceCoordinator: NativeSpaceCoordinator? = nil,
        exposureProvider: (any DesktopExposureProviding)? = nil
    ) {
        self.mailbox = mailbox
        self.windowApplier = windowApplier
        self.nativeSpaceCoordinator = nativeSpaceCoordinator
        self.exposureProvider = exposureProvider
    }

    deinit {
        consumerTask?.cancel()
    }

    public var isRunning: Bool {
        consumerTask != nil
    }

    public func stats() -> AnimationWriterStats {
        statsValue
    }

    /// Starts the single long-lived mailbox consumer loop.
    public func start() {
        guard consumerTask == nil else { return }
        let token = UUID()
        let priorTask = retiringTask
        retiringTask = nil
        retiringTaskToken = nil
        consumerTaskToken = token
        mailbox.reopen()
        consumerTask = Task { [weak self] in
            if let priorTask {
                await priorTask.value
            }
            await self?.runLoopIfCurrent(token: token)
        }
    }

    /// Stops the writer loop, closes the mailbox, and awaits clean shutdown.
    public func stop() async {
        guard let task = consumerTask else {
            if let pendingRetire = retiringTask {
                await pendingRetire.value
            }
            resumeAllWaiters()
            return
        }
        let token = consumerTaskToken
        consumerTask = nil
        consumerTaskToken = nil
        retiringTask = task
        retiringTaskToken = token
        task.cancel()
        mailbox.close()
        await task.value
        if retiringTaskToken == token {
            retiringTask = nil
            retiringTaskToken = nil
        }
        if consumerTask == nil {
            resumeAllWaiters()
        }
    }

    /// Suspends until at least one additional batch has been processed (or dropped while paused).
    public func waitForNextBatchHandled() async {
        await withCheckedContinuation { continuation in
            batchWaiters.append(continuation)
        }
    }

    private func runLoopIfCurrent(token: UUID) async {
        guard !Task.isCancelled, consumerTaskToken == token else {
            clearConsumerIfMatching(token: token)
            return
        }
        await runLoop(token: token)
    }

    private func runLoop(token: UUID) async {
        while !Task.isCancelled && consumerTaskToken == token {
            guard let batch = await mailbox.takeNextBatch() else {
                break
            }
            if Task.isCancelled || consumerTaskToken != token {
                break
            }

            if exposureProvider?.isExposureActive == true || nativeSpaceCoordinator?.isRelayoutPaused == true {
                statsValue.batchesDroppedForPause &+= 1
                resumeAllWaiters()
                continue
            }

            if batch.mutations.isEmpty {
                statsValue.batchesProcessed &+= 1
                statsValue.lastAppliedGeneration = batch.generation
                resumeAllWaiters()
                continue
            }

            do {
                let results = try await windowApplier.applyBatchFrames(batch.mutations)
                statsValue.batchesProcessed &+= 1
                statsValue.framesApplied &+= UInt64(results.filter(\.succeeded).count)
                statsValue.lastAppliedGeneration = batch.generation
            } catch {
                statsValue.writeErrors &+= 1
                OpenStageLog.layout.debug("AnimationWindowWriter batch \(batch.generation) error: \(error.localizedDescription)")
            }
            resumeAllWaiters()
        }
        clearConsumerIfMatching(token: token)
        resumeAllWaiters()
    }

    private func clearConsumerIfMatching(token: UUID) {
        if consumerTaskToken == token {
            consumerTask = nil
            consumerTaskToken = nil
        }
    }

    private func resumeAllWaiters() {
        guard !batchWaiters.isEmpty else { return }
        let waiters = batchWaiters
        batchWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }
}
