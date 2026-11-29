import AppKit
import OpenStagePersistence
import OpenStageSystem
import Foundation

public struct WatchdogCLIArguments: Sendable, Equatable {
    public let parentPID: Int32?
    public let journalURL: URL
    public let lockURL: URL

    public init(parentPID: Int32?, journalURL: URL, lockURL: URL) {
        self.parentPID = parentPID
        self.journalURL = journalURL
        self.lockURL = lockURL
    }

    public static func parse(
        _ arguments: [String],
        defaultPaths: AppSupportPaths = .live()
    ) throws -> WatchdogCLIArguments {
        var parentPID: Int32?
        var journalURL = defaultPaths.windowStashJournalURL
        var lockURL = defaultPaths.windowStashLockURL

        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            switch arg {
            case "--parent-pid":
                if index + 1 < arguments.count, let parsed = Int32(arguments[index + 1]) {
                    parentPID = parsed
                    index += 2
                    continue
                }
            case "--journal", "--journal-path":
                if index + 1 < arguments.count {
                    journalURL = URL(fileURLWithPath: arguments[index + 1], isDirectory: false)
                    index += 2
                    continue
                }
            case "--lock", "--lock-path":
                if index + 1 < arguments.count {
                    lockURL = URL(fileURLWithPath: arguments[index + 1], isDirectory: false)
                    index += 2
                    continue
                }
            default:
                break
            }
            index += 1
        }

        return WatchdogCLIArguments(parentPID: parentPID, journalURL: journalURL, lockURL: lockURL)
    }
}

public struct WatchdogRescueReport: Sendable, Equatable {
    public let rescuedWindowIDs: [WindowID]
    public let failedWindowIDs: [WindowID]
    public let destroyedStashSpaceID: CGSSpaceID?
    public let wasJournalMissingOrEmpty: Bool

    public init(
        rescuedWindowIDs: [WindowID],
        failedWindowIDs: [WindowID],
        destroyedStashSpaceID: CGSSpaceID?,
        wasJournalMissingOrEmpty: Bool
    ) {
        self.rescuedWindowIDs = rescuedWindowIDs
        self.failedWindowIDs = failedWindowIDs
        self.destroyedStashSpaceID = destroyedStashSpaceID
        self.wasJournalMissingOrEmpty = wasJournalMissingOrEmpty
    }
}

/// Entry handler invoked when OpenStage is launched with `--watchdog` by `WindowStashWatchdog`.
/// Blocks on `FileLocking.acquireExclusive()` until the parent process releases or crashes,
/// then rescues any still-stashed windows back to an active managed user space with alpha restored.
public enum WatchdogEntryHandler {
    public static func run(
        arguments: [String],
        defaultPaths: AppSupportPaths = .live(),
        skyLight: any SkyLightBridging = SkyLightBridge(),
        fileLockFactory: @Sendable (URL) -> any FileLocking = { POSIXFileLock(lockURL: $0) },
        frameParker: (any WindowFrameParking)? = LiveWindowFrameParker(axClient: LiveAXClient()),
        waitForLock: Bool = true
    ) -> Int32 {
        do {
            let config = try WatchdogCLIArguments.parse(arguments, defaultPaths: defaultPaths)
            let lock = fileLockFactory(config.lockURL)
            let report = try performRescue(
                config: config,
                skyLight: skyLight,
                fileLock: lock,
                frameParker: frameParker,
                waitForLock: waitForLock
            )
            if report.wasJournalMissingOrEmpty {
                OpenStageLog.app.info("Watchdog observed clean parent exit with empty stash journal.")
            } else {
                OpenStageLog.app.warning(
                    "Watchdog rescued \(report.rescuedWindowIDs.count) stashed window(s); failed=\(report.failedWindowIDs.count)."
                )
            }
            return report.failedWindowIDs.isEmpty ? 0 : 1
        } catch {
            OpenStageLog.app.error("Watchdog rescue failed: \(error.localizedDescription)")
            return 1
        }
    }

    public static func performRescue(
        config: WatchdogCLIArguments,
        skyLight: any SkyLightBridging,
        fileLock: any FileLocking,
        durableFile: DurableFile = DurableFile(),
        frameParker: (any WindowFrameParking)? = LiveWindowFrameParker(axClient: LiveAXClient()),
        waitForLock: Bool = true
    ) throws -> WatchdogRescueReport {
        if waitForLock {
            try fileLock.acquireExclusive()
        } else {
            guard try fileLock.tryAcquireExclusive() else {
                throw WindowSpaceStashError.leaseAcquisitionFailed
            }
        }
        defer { fileLock.release() }

        let journal = WindowStashJournal(
            journalURL: config.journalURL,
            lockURL: config.lockURL,
            durableFile: durableFile,
            fileLock: fileLock
        )

        guard let record = try journal.readJournal(), !record.entries.isEmpty else {
            return WatchdogRescueReport(
                rescuedWindowIDs: [],
                failedWindowIDs: [],
                destroyedStashSpaceID: nil,
                wasJournalMissingOrEmpty: true
            )
        }

        let spaceBridge = WindowSpaceBridge(bridge: skyLight)
        (frameParker as? LiveWindowFrameParker)?.setSynchronousRestoreMode(true)
        var rescued: [WindowID] = []
        var failed: [WindowID] = []

        spaceBridge.withCompositorFrozen {
            let displays = spaceBridge.managedDisplaySpaces()
            for entry in record.entries {
                let safeAlpha: Float = entry.originalAlpha > 0.01 ? entry.originalAlpha : 1.0
                switch entry.stashMethod {
                case .privateSpace:
                    let targetSpace = Self.resolveRescueSpace(for: entry, displays: displays)
                    let moved = targetSpace.map { spaceBridge.moveWindows([entry.windowID], toManagedSpace: $0) } ?? false
                    if spaceBridge.capabilities.windowAlpha {
                        _ = spaceBridge.setWindowAlpha(safeAlpha, for: entry.windowID)
                    }
                    if moved {
                        rescued.append(entry.windowID)
                    } else {
                        failed.append(entry.windowID)
                    }

                case .alphaOffscreenHide:
                    if entry.pid > 0, let app = NSRunningApplication(processIdentifier: entry.pid) {
                        app.unhide()
                    }
                    if let originalFrame = entry.originalFrame,
                       originalFrame.x.isFinite,
                       originalFrame.y.isFinite,
                       originalFrame.width.isFinite,
                       originalFrame.height.isFinite,
                       originalFrame.width > 0,
                       originalFrame.height > 0 {
                        if entry.pid > 0, let liveParker = frameParker as? LiveWindowFrameParker {
                            _ = liveParker.restoreFrame(windowID: entry.windowID, pid: entry.pid, originalFrame: originalFrame)
                        } else {
                            _ = frameParker?.restoreFrame(windowID: entry.windowID, originalFrame: originalFrame)
                        }
                    }
                    let alphaRestored = spaceBridge.setWindowAlpha(safeAlpha, for: entry.windowID)
                    if alphaRestored {
                        rescued.append(entry.windowID)
                    } else {
                        failed.append(entry.windowID)
                    }

                case .miniaturizeHide:
                    // Un-hide any hidden application on crash rescue; avoid blocking AX calls inside watchdog.
                    if entry.pid > 0, let app = NSRunningApplication(processIdentifier: entry.pid) {
                        app.unhide()
                    }
                    if spaceBridge.capabilities.windowAlpha {
                        _ = spaceBridge.setWindowAlpha(safeAlpha, for: entry.windowID)
                    }
                    rescued.append(entry.windowID)
                }
            }
        }

        var destroyedSpaceID: CGSSpaceID?
        if let stashSpaceID = record.stashSpaceID, failed.isEmpty {
            if spaceBridge.destroySpace(stashSpaceID) {
                destroyedSpaceID = stashSpaceID
            }
        }

        if failed.isEmpty {
            try journal.clearAll()
        } else if !rescued.isEmpty {
            try journal.removeRestoredWindows(rescued)
        }

        return WatchdogRescueReport(
            rescuedWindowIDs: rescued,
            failedWindowIDs: failed,
            destroyedStashSpaceID: destroyedSpaceID,
            wasJournalMissingOrEmpty: false
        )
    }

    private static func resolveRescueSpace(
        for entry: StashedWindowRecord,
        displays: [ManagedDisplaySpacesSnapshot]
    ) -> CGSSpaceID? {
        if let originalSpaceID = entry.originalSpaceID {
            for display in displays {
                if let space = display.spaces.first(where: { $0.spaceID == originalSpaceID }),
                   space.type == .user {
                    return originalSpaceID
                }
            }
        }

        if let displayUUID = entry.displayUUID,
           let display = displays.first(where: { $0.displayIdentifier == displayUUID }) {
            if let current = display.currentSpaceID,
               display.spaces.first(where: { $0.spaceID == current })?.type == .user {
                return current
            }
            if let firstUser = display.spaces.first(where: { $0.type == .user }) {
                return firstUser.spaceID
            }
        }

        for display in displays {
            if let current = display.currentSpaceID,
               display.spaces.first(where: { $0.spaceID == current })?.type == .user {
                return current
            }
            if let firstUser = display.spaces.first(where: { $0.type == .user }) {
                return firstUser.spaceID
            }
        }

        return nil
    }
}
