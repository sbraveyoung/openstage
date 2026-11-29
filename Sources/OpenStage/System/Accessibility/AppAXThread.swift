import CoreFoundation
import Foundation
import os

/// Protocol for a single per-PID dedicated AX thread hosting a `CFRunLoop`.
public protocol AppAXThreadProtocol: Sendable {
    var pid: pid_t { get }
    var threadName: String { get }
    var isRunning: Bool { get }
    func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T
    func performUncancellableCleanup(_ work: @escaping @Sendable () -> Void) async
    func stop()
}

private struct CFRunLoopBox: @unchecked Sendable {
    let runLoop: CFRunLoop
}

private struct CFRunLoopSourceBox: @unchecked Sendable {
    let source: CFRunLoopSource
}

private struct ContextPtrBox: @unchecked Sendable {
    let rawValue: UnsafeMutableRawPointer
}

private final class RunLoopSourceContextBox: @unchecked Sendable {
    weak var owner: AppAXThreadWorker?

    init(owner: AppAXThreadWorker) {
        self.owner = owner
    }
}

private let appAXThreadSourcePerform: @convention(c) (UnsafeMutableRawPointer?) -> Void = { info in
    guard let info else { return }
    let box = Unmanaged<RunLoopSourceContextBox>.fromOpaque(info).takeUnretainedValue()
    box.owner?.drainPendingJobsOnThread()
}

private final class AppAXThreadWorker: @unchecked Sendable {
    static let threadDictionaryPIDKey = "com.openstage.ax.pid"

    struct Job: @unchecked Sendable {
        let execute: () -> Void
        let cancelStopped: () -> Void
    }

    private struct State: Sendable {
        var runLoop: CFRunLoopBox?
        var source: CFRunLoopSourceBox?
        var contextBoxPtr: ContextPtrBox?
        var isStarted = false
        var isStopped = false
        var pendingJobs: [Job] = []
    }

    let pid: pid_t
    let threadName: String

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let readySemaphore = DispatchSemaphore(value: 0)

    var isRunning: Bool {
        lock.withLock { $0.isStarted && !$0.isStopped }
    }

    init(pid: pid_t, threadName: String) {
        self.pid = pid
        self.threadName = threadName
    }

    func startAndWaitReady(qualityOfService: QualityOfService) {
        let workerThread = Thread { [self] in
            self.threadMain()
        }
        workerThread.name = threadName
        workerThread.qualityOfService = qualityOfService
        workerThread.start()
        readySemaphore.wait()
    }

    func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()

        return try await withCheckedThrowingContinuation { continuation in
            let job = Job(
                execute: {
                    do {
                        let result = try work()
                        continuation.resume(returning: result)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                },
                cancelStopped: { [pid] in
                    continuation.resume(throwing: AXClientError.threadStopped(pid))
                }
            )
            enqueue(job: job)
        }
    }

    func performUncancellableCleanup(_ work: @escaping @Sendable () -> Void) async {
        await withCheckedContinuation { continuation in
            let job = Job(
                execute: {
                    work()
                    continuation.resume()
                },
                cancelStopped: {
                    continuation.resume()
                }
            )
            enqueue(job: job)
        }
    }

    func stop() {
        let cleanup = lock.withLock { state -> (CFRunLoopBox?, CFRunLoopSourceBox?, [Job]) in
            if state.isStopped {
                let remaining = state.pendingJobs
                state.pendingJobs.removeAll()
                return (nil, nil, remaining)
            }
            state.isStopped = true
            let runLoop = state.runLoop
            let source = state.source
            let remaining = state.pendingJobs
            state.pendingJobs.removeAll()
            return (runLoop, source, remaining)
        }

        if let source = cleanup.1 {
            CFRunLoopSourceInvalidate(source.source)
        }
        if let runLoop = cleanup.0 {
            CFRunLoopStop(runLoop.runLoop)
            CFRunLoopWakeUp(runLoop.runLoop)
        }
        for job in cleanup.2 {
            job.cancelStopped()
        }
    }

    private func enqueue(job: Job) {
        let signalTargets: (CFRunLoopBox, CFRunLoopSourceBox)? = lock.withLock { state in
            guard !state.isStopped, let runLoop = state.runLoop, let source = state.source else {
                return nil
            }
            state.pendingJobs.append(job)
            return (runLoop, source)
        }

        guard let (runLoop, source) = signalTargets else {
            job.cancelStopped()
            return
        }

        CFRunLoopSourceSignal(source.source)
        CFRunLoopWakeUp(runLoop.runLoop)
    }

    func drainPendingJobsOnThread() {
        while true {
            let nextJob: Job? = lock.withLock { state in
                guard !state.isStopped, !state.pendingJobs.isEmpty else {
                    return nil
                }
                return state.pendingJobs.removeFirst()
            }
            guard let nextJob else { break }
            autoreleasepool {
                nextJob.execute()
            }
        }
    }

    private func threadMain() {
        Thread.current.threadDictionary[Self.threadDictionaryPIDKey] = pid
        let runLoop = CFRunLoopGetCurrent()!

        let contextBox = RunLoopSourceContextBox(owner: self)
        let unmanagedContext = Unmanaged.passRetained(contextBox)
        let contextPtr = unmanagedContext.toOpaque()

        var sourceContext = CFRunLoopSourceContext(
            version: 0,
            info: contextPtr,
            retain: nil,
            release: nil,
            copyDescription: nil,
            equal: nil,
            hash: nil,
            schedule: nil,
            cancel: nil,
            perform: appAXThreadSourcePerform
        )
        let source = CFRunLoopSourceCreate(kCFAllocatorDefault, 0, &sourceContext)!
        CFRunLoopAddSource(runLoop, source, .defaultMode)

        let runLoopBox = CFRunLoopBox(runLoop: runLoop)
        let sourceBox = CFRunLoopSourceBox(source: source)
        let contextBoxPtr = ContextPtrBox(rawValue: contextPtr)

        let shouldRun = lock.withLock { state -> Bool in
            state.runLoop = runLoopBox
            state.source = sourceBox
            state.contextBoxPtr = contextBoxPtr
            state.isStarted = true
            return !state.isStopped
        }

        readySemaphore.signal()

        if shouldRun {
            while lock.withLock({ !$0.isStopped }) {
                autoreleasepool {
                    CFRunLoopRun()
                }
            }
        }

        let teardown = lock.withLock { state -> (ContextPtrBox?, [Job]) in
            state.isStopped = true
            let ptr = state.contextBoxPtr
            let remaining = state.pendingJobs
            state.contextBoxPtr = nil
            state.runLoop = nil
            state.source = nil
            state.pendingJobs.removeAll()
            return (ptr, remaining)
        }

        CFRunLoopRemoveSource(runLoop, source, .defaultMode)
        CFRunLoopSourceInvalidate(source)

        for job in teardown.1 {
            job.cancelStopped()
        }
        if let ptr = teardown.0 {
            Unmanaged<RunLoopSourceContextBox>.fromOpaque(ptr.rawValue).release()
        }
    }
}

/// Dedicated `Foundation.Thread` + `CFRunLoop` pinned to a single target `pid_t`.
/// Enforces Red Line 1: all `AXUIElement` and `AXObserver` operations for a PID execute
/// exclusively on this dedicated background thread and NEVER on the main thread or shared queue.
public final class AppAXThread: AppAXThreadProtocol, @unchecked Sendable {
    public let pid: pid_t
    public let threadName: String

    private let worker: AppAXThreadWorker

    public static var currentThreadPID: pid_t? {
        Thread.current.threadDictionary[AppAXThreadWorker.threadDictionaryPIDKey] as? pid_t
    }

    public static func assertOnDedicatedAXThread(pid: pid_t) {
        precondition(!Thread.isMainThread, "AXUIElement work must NEVER run on the main thread")
        assert(currentThreadPID == pid, "Expected dedicated AppAXThread for PID \(pid)")
    }

    public var isRunning: Bool {
        worker.isRunning
    }

    public init(pid: pid_t, qualityOfService: QualityOfService = .userInitiated) {
        self.pid = pid
        let name = "com.openstage.ax.pid-\(pid)"
        self.threadName = name
        self.worker = AppAXThreadWorker(pid: pid, threadName: name)
        self.worker.startAndWaitReady(qualityOfService: qualityOfService)
    }

    deinit {
        worker.stop()
    }

    public func perform<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await worker.perform(work)
    }

    public func performUncancellableCleanup(_ work: @escaping @Sendable () -> Void) async {
        await worker.performUncancellableCleanup(work)
    }

    public func stop() {
        worker.stop()
    }
}
