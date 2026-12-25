import Darwin
import Foundation
import IOKit.pwr_mgt
import os

// MARK: - Protocol & Headless Double

/// Abstracts macOS display keep-awake assertions, display sleep, and standard OS screen lock
/// so Daily Rhythm lock-screen synergy stays deterministic and testable.
public protocol SystemLockAndWakeControlling: AnyObject, Sendable {
    var isDisplayAwakeAssertionHeld: Bool { get }
    @discardableResult
    func acquireDisplayAwakeAssertion(reason: String) -> Bool
    func releaseDisplayAwakeAssertion()
    func putDisplaysToSleep() async -> Bool
    func lockScreenImmediately() async -> Bool
}

public final class NoOpSystemLockAndWakeController: SystemLockAndWakeControlling, @unchecked Sendable {
    private struct State: Sendable {
        var held: Bool = false
        var acquireCount: Int = 0
        var releaseCount: Int = 0
        var displaySleepCalls: Int = 0
        var lockScreenCalls: Int = 0
        var lastReason: String?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var isDisplayAwakeAssertionHeld: Bool { state.withLock { $0.held } }
    public var acquireCount: Int { state.withLock { $0.acquireCount } }
    public var releaseCount: Int { state.withLock { $0.releaseCount } }
    public var displaySleepCalls: Int { state.withLock { $0.displaySleepCalls } }
    public var lockScreenCalls: Int { state.withLock { $0.lockScreenCalls } }
    public var lastReason: String? { state.withLock { $0.lastReason } }

    @discardableResult
    public func acquireDisplayAwakeAssertion(reason: String) -> Bool {
        state.withLock {
            $0.lastReason = reason
            if !$0.held {
                $0.held = true
                $0.acquireCount += 1
            }
            return true
        }
    }

    public func releaseDisplayAwakeAssertion() {
        state.withLock {
            if $0.held {
                $0.held = false
                $0.releaseCount += 1
            }
        }
    }

    public func putDisplaysToSleep() async -> Bool {
        state.withLock { $0.displaySleepCalls += 1 }
        return true
    }

    public func lockScreenImmediately() async -> Bool {
        state.withLock { $0.lockScreenCalls += 1 }
        return true
    }
}

// MARK: - Live macOS Power Assertion & Lock Controller (Isolated SPI)

/// Executes external OS commands via an injected runner (e.g., `UserActionProcessSupervisor` from `OpenStageCore`)
/// so `OpenStageSystem` stays strictly free of upper-layer dependencies.
public typealias SystemCommandExecutor = @Sendable (
    _ executablePath: String,
    _ arguments: [String],
    _ timeout: Duration
) async -> (exitCode: Int32, stdout: String, stderr: String)

/// Manages idempotent `IOPMAssertion` display-awake holds, supervised `pmset displaysleepnow`,
/// and dynamically resolved `SACLockScreenImmediate` (falling back safely to display sleep).
public final class LiveSystemLockAndWakeController: SystemLockAndWakeControlling, @unchecked Sendable {
    private typealias LockScreenImmediateFn = @convention(c) () -> Void

    private struct State: Sendable {
        var assertionID: IOPMAssertionID = 0
        var isHeld: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())
    private let commandExecutor: SystemCommandExecutor
    private let lockScreenSymbol: (@Sendable () -> Void)?

    public init(commandExecutor: @escaping SystemCommandExecutor = defaultSystemCommandExecutor) {
        self.commandExecutor = commandExecutor
        self.lockScreenSymbol = Self.resolveLockScreenSymbol()
    }

    deinit {
        releaseDisplayAwakeAssertion()
    }

    public var isDisplayAwakeAssertionHeld: Bool {
        lock.withLock { $0.isHeld }
    }

    @discardableResult
    public func acquireDisplayAwakeAssertion(reason: String) -> Bool {
        let alreadyHeld = lock.withLock { $0.isHeld }
        if alreadyHeld { return true }

        var rawID: IOPMAssertionID = 0
        let safeReason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = (safeReason.isEmpty ? "OpenStage Rest Curtain Active" : safeReason) as CFString
        let assertionType = kIOPMAssertionTypePreventUserIdleDisplaySleep as CFString
        let result = IOPMAssertionCreateWithName(
            assertionType,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            label,
            &rawID
        )
        guard result == kIOReturnSuccess else {
            return false
        }
        let createdID = rawID

        let duplicate = lock.withLock { state -> IOPMAssertionID? in
            if state.isHeld {
                return createdID
            }
            state.assertionID = createdID
            state.isHeld = true
            return nil
        }
        if let duplicate {
            IOPMAssertionRelease(duplicate)
        }
        return true
    }

    public func releaseDisplayAwakeAssertion() {
        let idToRelease = lock.withLock { state -> IOPMAssertionID? in
            guard state.isHeld else { return nil }
            let id = state.assertionID
            state.assertionID = 0
            state.isHeld = false
            return id
        }
        if let idToRelease {
            IOPMAssertionRelease(idToRelease)
        }
    }

    public func putDisplaysToSleep() async -> Bool {
        let result = await commandExecutor("/usr/bin/pmset", ["displaysleepnow"], .seconds(5))
        return result.exitCode == 0
    }

    public func lockScreenImmediately() async -> Bool {
        if let lockScreenSymbol {
            await MainActor.run {
                lockScreenSymbol()
            }
            return true
        }
        return await putDisplaysToSleep()
    }

    private static func resolveLockScreenSymbol() -> (@Sendable () -> Void)? {
        let path = "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
        guard let handle = dlopen(path, RTLD_LAZY | RTLD_LOCAL),
              let sym = dlsym(handle, "SACLockScreenImmediate") else {
            return nil
        }
        let fn = unsafeBitCast(sym, to: LockScreenImmediateFn.self)
        return { fn() }
    }
}

public func defaultSystemCommandExecutor(
    executablePath: String,
    arguments: [String],
    timeout: Duration
) async -> (exitCode: Int32, stdout: String, stderr: String) {
    let seconds = max(0.5, Double(timeout.components.seconds) + Double(timeout.components.attoseconds) / 1e18)
    let proc = Process()
    proc.executableURL = URL(fileURLWithPath: executablePath)
    proc.arguments = arguments
    let outPipe = Pipe()
    let errPipe = Pipe()
    proc.standardOutput = outPipe
    proc.standardError = errPipe
    do {
        try proc.run()
    } catch {
        return (126, "", error.localizedDescription)
    }

    let killTimer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
    killTimer.schedule(deadline: .now() + seconds)
    killTimer.setEventHandler {
        if proc.isRunning {
            proc.terminate()
        }
    }
    killTimer.resume()

    let outHandle = outPipe.fileHandleForReading
    let errHandle = errPipe.fileHandleForReading
    let outTask = Task.detached(priority: .utility) { outHandle.readDataToEndOfFile() }
    let errTask = Task.detached(priority: .utility) { errHandle.readDataToEndOfFile() }
    let status = await Task.detached(priority: .utility) {
        proc.waitUntilExit()
        return proc.terminationStatus
    }.value
    killTimer.cancel()

    let out = String(data: await outTask.value, encoding: .utf8) ?? ""
    let err = String(data: await errTask.value, encoding: .utf8) ?? ""
    return (status, out, err)
}
