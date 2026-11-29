@testable import OpenStageCore
@testable import OpenStagePersistence
@testable import OpenStageSystem
import Darwin
import Foundation
import Testing

@Suite("M7 Feature #35 — UserActionLibrary, Runner & ProcessSupervisor")
struct UserActionLibraryAndRunnerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("openstage-m7-actions-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("UserActionLibrary persists CRUD, resolves by id/name, validates all 4 kinds, and quarantines corrupt JSON")
    func libraryPersistenceValidationAndLookup() throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let paths = AppSupportPaths(rootURL: tempDir)
        let library = UserActionLibrary(paths: paths, durableFile: DurableFile(useFullFsync: false))

        let shortcutAction = UserActionRecord(
            name: "Balance Tiles",
            kind: .shortcut,
            target: ShortcutAction.retileStage.rawValue,
            shortcutIdentifier: ShortcutAction.retileStage.rawValue
        )
        let cmdAction = UserActionRecord(
            name: "Git Status",
            kind: .command,
            target: "/bin/echo",
            arguments: ["hello"]
        )
        try library.upsertAction(shortcutAction)
        try library.upsertAction(cmdAction)

        let reloaded = UserActionLibrary(paths: paths, durableFile: DurableFile(useFullFsync: false))
        guard case .loaded = try reloaded.load() else {
            Issue.record("Expected .loaded outcome")
            return
        }
        #expect(reloaded.allActions().count == 2)
        #expect(reloaded.action(id: shortcutAction.id) == shortcutAction)
        #expect(reloaded.action(named: "  balance tiles ") == shortcutAction)

        // Validation checks
        #expect(throws: UserActionValidationError.emptyName) {
            try reloaded.upsertAction(UserActionRecord(name: "   ", kind: .command, target: "/bin/echo"))
        }
        #expect(throws: UserActionValidationError.emptyTarget) {
            try reloaded.upsertAction(UserActionRecord(name: "Bad", kind: .openFile, target: "  "))
        }
        #expect(throws: UserActionValidationError.invalidTimeout(0)) {
            try reloaded.upsertAction(UserActionRecord(name: "Bad", kind: .command, target: "/bin/echo", timeoutSeconds: 0))
        }
        #expect(throws: UserActionValidationError.invalidShortcutIdentifier("notARealShortcut")) {
            try reloaded.upsertAction(
                UserActionRecord(name: "Bad Shortcut", kind: .shortcut, target: "notARealShortcut", shortcutIdentifier: "notARealShortcut")
            )
        }

        // Corrupt JSON quarantine
        try Data("corrupt".utf8).write(to: paths.userActionsURL)
        guard case .quarantined = try reloaded.load() else {
            Issue.record("Expected .quarantined outcome")
            return
        }
        #expect(reloaded.allActions().isEmpty)
    }

    @Test("UserActionRunner executes all 4 action kinds and rejects disabled actions")
    func runnerAllFourActionKinds() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let library = UserActionLibrary(paths: AppSupportPaths(rootURL: tempDir), durableFile: DurableFile(useFullFsync: false))
        let workspace = FakeWorkspaceActionLauncher()
        let supervisor = UserActionProcessSupervisor()
        let dispatcher = RecordingActionDispatcher()
        let runner = UserActionRunner(
            library: library,
            workspaceLauncher: workspace,
            processSupervisor: supervisor,
            actionDispatcher: dispatcher
        )

        let openApp = UserActionRecord(
            name: "Launch Safari",
            kind: .openApplication,
            target: "com.apple.Safari",
            arguments: ["--new-window"]
        )
        let openFile = UserActionRecord(
            name: "Open Repo",
            kind: .openFile,
            target: tempDir.path
        )
        let shortcut = UserActionRecord(
            name: "Snap Left",
            kind: .shortcut,
            target: ShortcutAction.snapLeftHalf.rawValue,
            shortcutIdentifier: ShortcutAction.snapLeftHalf.rawValue
        )
        let command = UserActionRecord(
            name: "Echo Working Dir",
            kind: .command,
            target: "/bin/pwd",
            workingDirectory: tempDir.path
        )

        try library.upsertAction(openApp)
        try library.upsertAction(openFile)
        try library.upsertAction(shortcut)
        try library.upsertAction(command)

        let r1 = try await runner.run(id: openApp.id)
        #expect(r1.kind == .openApplication)
        #expect(workspace.openAppCalls == [.init(target: "com.apple.Safari", arguments: ["--new-window"])])

        let r2 = try await runner.run(named: "open repo")
        #expect(r2.kind == .openFile)
        #expect(workspace.openFileCalls == [tempDir.path])

        let r3 = try await runner.run(id: shortcut.id)
        #expect(r3.dispatchedShortcut == .snapLeftHalf)
        #expect(dispatcher.dispatchedActions == [.snapLeftHalf])

        let r4 = try await runner.run(id: command.id)
        #expect(r4.processResult?.exitCode == 0)
        let expectedDir = URL(fileURLWithPath: tempDir.path).resolvingSymlinksInPath().path
        let actualDir = URL(fileURLWithPath: r4.processResult?.stdout.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
            .resolvingSymlinksInPath().path
        #expect(actualDir == expectedDir)

        // Disabled action throws actionDisabled
        try library.setEnabled(false, forActionID: shortcut.id)
        await #expect(throws: UserActionExecutionError.actionDisabled(id: shortcut.id, name: shortcut.name)) {
            try await runner.run(id: shortcut.id)
        }
    }

    @Test("UserActionProcessSupervisor captures large >64KB output without pipe deadlock and truncates cleanly")
    func supervisorBoundedLargeOutputNoDeadlock() async throws {
        let supervisor = UserActionProcessSupervisor()
        let request = SupervisedProcessRequest(
            executablePath: "/bin/sh",
            arguments: ["-c", "python3 -c 'import sys; sys.stdout.write(\"A\"*131072); sys.stderr.write(\"B\"*131072)' 2>/dev/null || dd if=/dev/zero bs=1024 count=128 2>/dev/null | tr '\\0' 'A'"],
            timeout: .seconds(10),
            maxOutputBytes: 4096
        )

        let result = try await supervisor.runCommand(request)
        #expect(result.exitCode == 0)
        #expect(result.stdout.utf8.count == 4096)
        #expect(result.stdoutTruncated == true)
        #expect(supervisor.activeExecutionCount == 0)
    }

    @Test("UserActionProcessSupervisor enforces timeout SIGTERM->SIGKILL and kills process-group children")
    func supervisorTimeoutKillsChildProcesses() async throws {
        let tempDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pidFile = tempDir.appendingPathComponent("child.pid")
        let supervisor = UserActionProcessSupervisor()
        let request = SupervisedProcessRequest(
            executablePath: "/bin/sh",
            arguments: ["-c", "sleep 30 & echo $! > '\(pidFile.path)'; wait"],
            timeout: .milliseconds(180),
            terminationGracePeriod: .milliseconds(80)
        )

        var caughtTimeout = false
        do {
            _ = try await supervisor.runCommand(request)
        } catch let error as UserActionProcessError {
            if case .timedOut = error {
                caughtTimeout = true
            }
        }
        #expect(caughtTimeout)
        #expect(supervisor.activeExecutionCount == 0)

        // Give kernel a brief moment to finalize process group teardown, then verify child PID is dead.
        try await Task.sleep(for: .milliseconds(80))
        if let pidText = try? String(contentsOf: pidFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           let childPID = pid_t(pidText) {
            let killCheck = Darwin.kill(childPID, 0)
            #expect(killCheck == -1 && errno == ESRCH)
        }
    }

    @Test("UserActionProcessSupervisor handles Task cancellation and enforces concurrency cap")
    func supervisorCancellationAndConcurrencyLimit() async throws {
        let supervisor = UserActionProcessSupervisor(maxConcurrentProcesses: 1)

        let longTask = Task {
            try await supervisor.runCommand(
                SupervisedProcessRequest(
                    executablePath: "/bin/sleep",
                    arguments: ["15"],
                    timeout: .seconds(15),
                    terminationGracePeriod: .milliseconds(60)
                )
            )
        }

        // Wait until first process is active in supervisor.
        for _ in 0..<40 {
            if supervisor.activeExecutionCount == 1 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(supervisor.activeExecutionCount == 1)

        // Second concurrent command must hit concurrency cap.
        await #expect(throws: UserActionProcessError.concurrencyLimitExceeded(limit: 1)) {
            _ = try await supervisor.runCommand(
                SupervisedProcessRequest(executablePath: "/bin/echo", arguments: ["blocked"])
            )
        }

        // Cancel first task and verify clean teardown.
        longTask.cancel()
        do {
            _ = try await longTask.value
            Issue.record("Expected cancelled task to throw")
        } catch {
            // Expected UserActionProcessError.cancelled or CancellationError
        }

        for _ in 0..<40 {
            if supervisor.activeExecutionCount == 0 { break }
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(supervisor.activeExecutionCount == 0)
    }

    @Test("UserActionProcessSupervisor survives 200 tight-loop fast-exit iterations without SIGTRAP or ECHILD exit-code overwrite")
    func supervisorFastExitStressZeroCrash() async throws {
        let supervisor = UserActionProcessSupervisor()
        for iteration in 0..<200 {
            let result = try await supervisor.runCommand(
                SupervisedProcessRequest(
                    executablePath: "/bin/sh",
                    arguments: ["-c", "echo out-\(iteration); echo err-\(iteration) >&2; exit 42"],
                    timeout: .seconds(5)
                )
            )
            #expect(result.exitCode == 42)
            #expect(result.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "out-\(iteration)")
            #expect(result.stderr.trimmingCharacters(in: .whitespacesAndNewlines) == "err-\(iteration)")
        }
        #expect(supervisor.activeExecutionCount == 0)
    }

    @Test("UserActionProcessSupervisor handles background grandchild pipe writes across the 150ms drain window without data races")
    func supervisorGrandchildPipeWriteAcrossDrainWindow() async throws {
        let supervisor = UserActionProcessSupervisor()
        for _ in 0..<10 {
            let result = try await supervisor.runCommand(
                SupervisedProcessRequest(
                    executablePath: "/bin/sh",
                    arguments: ["-c", "(sleep 0.14; printf 'chunk1'; sleep 0.03; printf 'chunk2') & exit 7"],
                    timeout: .seconds(5),
                    maxOutputBytes: 4096
                )
            )
            #expect(result.exitCode == 7)
        }
        #expect(supervisor.activeExecutionCount == 0)
    }

    @Test("UserActionProcessSupervisor survives rapid staggered cancellation storm without SIGTRAP, zombie hangs, or leaked handles")
    func supervisorRapidCancellationStorm() async throws {
        let supervisor = UserActionProcessSupervisor(maxConcurrentProcesses: 32)
        for _ in 0..<5 {
            var tasks: [Task<ProcessExecutionResult, Error>] = []
            tasks.reserveCapacity(15)

            for idx in 0..<15 {
                let task = Task {
                    try await supervisor.runCommand(
                        SupervisedProcessRequest(
                            executablePath: "/bin/sh",
                            arguments: ["-c", "sleep 2; echo done"],
                            timeout: .seconds(5),
                            terminationGracePeriod: .milliseconds(30)
                        )
                    )
                }
                tasks.append(task)

                let delayMs = [0, 2, 10][idx % 3]
                if delayMs == 0 {
                    task.cancel()
                } else {
                    Task {
                        try? await Task.sleep(for: .milliseconds(delayMs))
                        task.cancel()
                    }
                }
            }

            for task in tasks {
                _ = try? await task.value
            }

            for _ in 0..<60 {
                if supervisor.activeExecutionCount == 0 { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(supervisor.activeExecutionCount == 0)
        }
    }
}
