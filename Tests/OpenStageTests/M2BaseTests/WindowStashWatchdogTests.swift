@testable import OpenStage
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Foundation
import Testing

@Suite("M2Base Watchdog & POSIXFileLock")
struct WindowStashWatchdogTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("M2BaseWatchdogTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("POSIXFileLock enforces mutual exclusion across descriptors and releases cleanly")
    func posixFileLockMutualExclusion() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let lockURL = dir.appendingPathComponent("window-stash.journal.json.lock")
        let lockA = POSIXFileLock(lockURL: lockURL)
        let lockB = POSIXFileLock(lockURL: lockURL)

        #expect(try lockA.tryAcquireExclusive() == true)
        #expect(lockA.isHeld == true)
        #expect(try lockA.isLockedByAnotherProcess() == false)

        #expect(try lockB.tryAcquireExclusive() == false)
        #expect(try lockB.isLockedByAnotherProcess() == true)

        lockA.release()
        #expect(lockA.isHeld == false)
        #expect(try lockB.isLockedByAnotherProcess() == false)
        #expect(try lockB.tryAcquireExclusive() == true)
        lockB.release()
    }

    @Test("WindowStashWatchdog arms once with expected CLI args and disarms cleanly")
    func watchdogSpawningAndDisarm() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let spawner = FakeWatchdogProcessSpawner()
        let watchdog = WindowStashWatchdog(
            spawner: spawner,
            executablePathProvider: { "/usr/local/bin/OpenStage" }
        )

        let pid1 = try watchdog.armIfNeeded(
            parentPID: 7777,
            journalURL: paths.windowStashJournalURL,
            lockURL: paths.windowStashLockURL
        )
        let pid2 = try watchdog.armIfNeeded(
            parentPID: 7777,
            journalURL: paths.windowStashJournalURL,
            lockURL: paths.windowStashLockURL
        )

        #expect(pid1 == 42000)
        #expect(pid2 == 42000)
        #expect(spawner.spawnCalls.count == 1)
        #expect(spawner.spawnCalls[0].arguments == [
            "--watchdog",
            "--parent-pid", "7777",
            "--journal", paths.windowStashJournalURL.path,
            "--lock", paths.windowStashLockURL.path
        ])

        watchdog.disarm()
        #expect(spawner.terminatedPIDs == [42000])
        #expect(watchdog.activeWatchdogPID == nil)
    }

    @Test("WatchdogCLIArguments parses both --journal/--lock and --journal-path/--lock-path")
    func watchdogCLIParsing() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let parsed = try WatchdogCLIArguments.parse([
            "OpenStage",
            "--watchdog",
            "--parent-pid", "9123",
            "--journal-path", dir.appendingPathComponent("j.json").path,
            "--lock-path", dir.appendingPathComponent("l.lock").path
        ])
        #expect(parsed.parentPID == 9123)
        #expect(parsed.journalURL.lastPathComponent == "j.json")
        #expect(parsed.lockURL.lastPathComponent == "l.lock")
    }

    @Test("WatchdogEntryHandler exits cleanly when journal is empty after parent exit")
    func watchdogCleanExitOnEmptyJournal() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let fake = FakeSkyLightBridge()
        let lock = POSIXFileLock(lockURL: paths.windowStashLockURL)
        let config = WatchdogCLIArguments(
            parentPID: 100,
            journalURL: paths.windowStashJournalURL,
            lockURL: paths.windowStashLockURL
        )

        let report = try WatchdogEntryHandler.performRescue(
            config: config,
            skyLight: fake,
            fileLock: lock,
            waitForLock: false
        )

        #expect(report.wasJournalMissingOrEmpty == true)
        #expect(report.rescuedWindowIDs.isEmpty)
        #expect(fake.snapshot().disableUpdateCount == 0)
    }

    @Test("WatchdogEntryHandler blocks until parent lock releases, rescues private-space & alpha windows, and clears journal")
    func watchdogBlockingCrashRescue() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let paths = AppSupportPaths(rootURL: dir)
        let fake = FakeSkyLightBridge()
        let w1 = WindowID(301)
        let w2 = WindowID(302)
        fake.configure { state in
            state.windowSpaces[w1] = [1]
            state.windowSpaces[w2] = [1]
            state.windowAlphas[w1] = 0.9
            state.windowAlphas[w2] = 0.0
            let created = state.nextPrivateSpaceID
            state.nextPrivateSpaceID += 1
            state.privateSpaces.insert(created)
            state.windowSpaces[w1] = [created]
            state.windowSpaces[w2] = [created]
        }
        let stashSID = try #require(fake.snapshot().privateSpaces.first)

        let parentLock = POSIXFileLock(lockURL: paths.windowStashLockURL)
        #expect(try parentLock.tryAcquireExclusive() == true)

        let parentJournal = WindowStashJournal(paths: paths, fileLock: parentLock)
        try parentJournal.recordStashedWindows(
            [
                StashedWindowRecord(
                    windowID: w1,
                    pid: 10,
                    stashMethod: .privateSpace,
                    stashSpaceID: stashSID,
                    originalSpaceID: 1,
                    displayUUID: "DISPLAY-PRIMARY-UUID",
                    originalAlpha: 0.9
                ),
                StashedWindowRecord(
                    windowID: w2,
                    pid: 11,
                    stashMethod: .alphaOffscreenHide,
                    originalSpaceID: 1,
                    displayUUID: "DISPLAY-PRIMARY-UUID",
                    originalAlpha: 1.0
                )
            ],
            stashSpaceID: stashSID,
            method: .privateSpace
        )

        let watchdogLock = POSIXFileLock(lockURL: paths.windowStashLockURL)
        let config = WatchdogCLIArguments(
            parentPID: ProcessInfo.processInfo.processIdentifier,
            journalURL: paths.windowStashJournalURL,
            lockURL: paths.windowStashLockURL
        )

        let rescueTask = Task.detached {
            try WatchdogEntryHandler.performRescue(
                config: config,
                skyLight: fake,
                fileLock: watchdogLock,
                waitForLock: true
            )
        }

        // Give the watchdog task a moment to block on flock(LOCK_EX), then simulate parent crash by releasing lock.
        try await Task.sleep(for: .milliseconds(40))
        parentLock.release()

        let report = try await rescueTask.value
        #expect(report.wasJournalMissingOrEmpty == false)
        #expect(Set(report.rescuedWindowIDs) == [w1, w2])
        #expect(report.failedWindowIDs.isEmpty)
        #expect(report.destroyedStashSpaceID == stashSID)

        #expect(fake.snapshot().windowSpaces[w1] == [1])
        #expect(fake.snapshot().windowAlphas[w1] == Float(0.9))
        #expect(fake.snapshot().windowAlphas[w2] == Float(1.0))
        #expect(fake.snapshot().destroyedSpaces == [stashSID])
        #expect(fake.snapshot().disableUpdateCount == 1)
        #expect(fake.snapshot().reenableUpdateCount == 1)
        #expect(try parentJournal.pendingRescueEntries().isEmpty)
    }

    @Test("POSIXWatchdogSpawner validates executable path and WatchdogEntryHandler.run returns accurate exit codes")
    func spawnerValidationAndCLIRunExitCodes() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let spawner = POSIXWatchdogSpawner()
        #expect(throws: WatchdogSpawnError.missingExecutablePath) {
            _ = try spawner.spawnWatchdog(executablePath: "", arguments: ["--watchdog"])
        }
        #expect(throws: WatchdogSpawnError.spawnFailed(errno: ENOENT)) {
            _ = try spawner.spawnWatchdog(executablePath: "/nonexistent/openstage-watchdog-bin", arguments: ["--watchdog"])
        }
        #expect(spawner.isProcessAlive(pid: 0) == false)
        #expect(spawner.isProcessAlive(pid: -1) == false)

        let paths = AppSupportPaths(rootURL: dir)
        let args = [
            "OpenStage",
            "--watchdog",
            "--journal", paths.windowStashJournalURL.path,
            "--lock", paths.windowStashLockURL.path
        ]

        // Empty journal -> exit 0.
        let cleanCode = WatchdogEntryHandler.run(
            arguments: args,
            defaultPaths: paths,
            skyLight: FakeSkyLightBridge(),
            waitForLock: false
        )
        #expect(cleanCode == 0)

        // Non-empty privateSpace journal when SkyLight is unavailable -> exit 1 and keeps entries for safety.
        let journal = WindowStashJournal(paths: paths)
        try journal.recordStashedWindows(
            [StashedWindowRecord(windowID: WindowID(404), pid: 12, stashMethod: .privateSpace, stashSpaceID: 9001, originalSpaceID: 1)],
            stashSpaceID: 9001,
            method: .privateSpace
        )
        let failedCode = WatchdogEntryHandler.run(
            arguments: args,
            defaultPaths: paths,
            skyLight: FakeSkyLightBridge(capabilities: .unavailable),
            waitForLock: false
        )
        #expect(failedCode == 1)
        #expect(try journal.pendingRescueEntries().map(\.windowID) == [WindowID(404)])
    }

    @Test("POSIXFileLock O_CLOEXEC and POSIX_SPAWN_CLOEXEC_DEFAULT prevent child fd inheritance")
    func cloexecPreventsWatchdogChildFromHoldingParentFlock() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let lockURL = dir.appendingPathComponent("cloexec.lock")
        let parentLock = POSIXFileLock(lockURL: lockURL)
        #expect(try parentLock.tryAcquireExclusive() == true)

        let spawner = POSIXWatchdogSpawner()
        let childPID = try spawner.spawnWatchdog(executablePath: "/bin/sleep", arguments: ["2"])
        defer { spawner.terminateProcess(pid: childPID) }

        #expect(spawner.isProcessAlive(pid: childPID) == true)

        // Release parent lock while child is still alive: if O_CLOEXEC/FD_CLOEXEC were missing,
        // the child would still hold the flock FD and probeLock would fail!
        parentLock.release()
        let probeLock = POSIXFileLock(lockURL: lockURL)
        #expect(try probeLock.tryAcquireExclusive() == true)
        probeLock.release()
    }
}
