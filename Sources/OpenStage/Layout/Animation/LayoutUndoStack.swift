import OpenStagePersistence
import CoreGraphics
import Foundation
import os

/// Complete stage layout snapshot captured before mutating window frames, BSP trees,
/// Bento pane states, or native tab groups so `ShortcutAction.undoLayout` can restore state.
public struct LayoutSnapshot: Identifiable, Codable, Sendable, Equatable {
    public let id: UUID
    public let timestamp: Date
    public let stageID: StageID
    public let mode: DefaultWindowMode
    public let reason: String
    public let windowFrames: [WindowID: CGRect]
    public let tileTree: TileTreeRoot?
    public let bentoPresetID: UUID?
    public let bentoPaneStates: [UUID: BentoPaneRuntimeState]?
    public let tabGroups: [NativeTabGroup]?

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        stageID: StageID,
        mode: DefaultWindowMode,
        reason: String,
        windowFrames: [WindowID: CGRect],
        tileTree: TileTreeRoot? = nil,
        bentoPresetID: UUID? = nil,
        bentoPaneStates: [UUID: BentoPaneRuntimeState]? = nil,
        tabGroups: [NativeTabGroup]? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.stageID = stageID
        self.mode = mode
        self.reason = reason
        self.windowFrames = windowFrames
        self.tileTree = tileTree
        self.bentoPresetID = bentoPresetID
        self.bentoPaneStates = bentoPaneStates
        self.tabGroups = tabGroups
    }
}

/// Thread-safe bounded multi-step undo/redo history stack for layout operations.
public final class LayoutUndoStack: @unchecked Sendable {
    private struct State: Sendable {
        var undoStack: [LayoutSnapshot] = []
        var redoStack: [LayoutSnapshot] = []
    }

    public let maxDepth: Int
    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init(maxDepth: Int = 30) {
        self.maxDepth = max(1, maxDepth)
    }

    public var canUndo: Bool {
        lock.withLock { !$0.undoStack.isEmpty }
    }

    public var canRedo: Bool {
        lock.withLock { !$0.redoStack.isEmpty }
    }

    public var undoCount: Int {
        lock.withLock { $0.undoStack.count }
    }

    public var redoCount: Int {
        lock.withLock { $0.redoStack.count }
    }

    public func peekUndo() -> LayoutSnapshot? {
        lock.withLock { $0.undoStack.last }
    }

    public func peekRedo() -> LayoutSnapshot? {
        lock.withLock { $0.redoStack.last }
    }

    /// Pushes a snapshot onto the undo stack, clears redo history, and evicts oldest entries beyond `maxDepth`.
    public func push(_ snapshot: LayoutSnapshot) {
        lock.withLock { state in
            state.undoStack.append(snapshot)
            state.redoStack.removeAll()
            if state.undoStack.count > maxDepth {
                state.undoStack.removeFirst(state.undoStack.count - maxDepth)
            }
        }
    }

    /// Pops the most recent undo snapshot while recording `current` onto the redo stack.
    public func popUndo(current: LayoutSnapshot) -> LayoutSnapshot? {
        lock.withLock { state in
            guard let previous = state.undoStack.popLast() else {
                return nil
            }
            state.redoStack.append(current)
            if state.redoStack.count > maxDepth {
                state.redoStack.removeFirst(state.redoStack.count - maxDepth)
            }
            return previous
        }
    }

    /// Pops the most recent redo snapshot while recording `current` onto the undo stack.
    public func popRedo(current: LayoutSnapshot) -> LayoutSnapshot? {
        lock.withLock { state in
            guard let next = state.redoStack.popLast() else {
                return nil
            }
            state.undoStack.append(current)
            if state.undoStack.count > maxDepth {
                state.undoStack.removeFirst(state.undoStack.count - maxDepth)
            }
            return next
        }
    }

    /// Clears all snapshots, or only snapshots belonging to `stageID`.
    public func clear(stageID: StageID? = nil) {
        lock.withLock { state in
            if let stageID {
                state.undoStack.removeAll { $0.stageID == stageID }
                state.redoStack.removeAll { $0.stageID == stageID }
            } else {
                state.undoStack.removeAll()
                state.redoStack.removeAll()
            }
        }
    }
}
