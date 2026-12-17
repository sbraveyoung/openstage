import AppKit
import OpenStageCore
import OpenStageLayout
import OpenStagePersistence
import OpenStageSystem
import Combine
import CoreGraphics
import Foundation
import Observation
import os
import SwiftUI

/// `LiquidGlassPanel` subclass supporting conditional key-window focus when Switcher search is active.
@MainActor
public final class SwitcherPanel: LiquidGlassPanel {
    public var allowsKeyFocus: Bool = false
    internal var onDidBecomeKey: (@MainActor () -> Void)?
    internal var onDidResignKey: (@MainActor () -> Void)?

    public override var canBecomeKey: Bool {
        allowsKeyFocus
    }

    public override var canBecomeMain: Bool {
        allowsKeyFocus
    }

    public override func becomeKey() {
        super.becomeKey()
        onDidBecomeKey?()
    }

    public override func resignKey() {
        super.resignKey()
        onDidResignKey?()
    }
}

/// Helper converting AppKit `NSEvent.ModifierFlags` to `ShortcutModifiers`.
public enum SwitcherModifierConverter: Sendable {
    public static func shortcutModifiers(from flags: NSEvent.ModifierFlags) -> ShortcutModifiers {
        var result: ShortcutModifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.function) { result.insert(.function) }
        return result
    }
}

/// Monitor abstraction for Switcher keyboard navigation, `⌘` release commit, and search typing.
public protocol SwitcherInputMonitoring: Sendable {
    @MainActor
    func start(
        onFlagsChanged: @escaping @MainActor (ShortcutModifiers) -> Void,
        onKeyDown: @escaping @MainActor (SwitcherKeyEvent, ShortcutModifiers) -> Bool
    )
    @MainActor
    func stop()
}

private struct SwitcherMonitorTokenBox: @unchecked Sendable {
    let token: Any
}

/// Live `NSEvent` local + global monitor used when Switcher runs in an interactive AppKit session.
/// When a `CGEventTap` (`EventTapThread`) is active, global keyboard capture is handled and consumed
/// directly inside `CGEventTap` via `SwitcherController.handleEventTapSnapshot(_:)` so keys never leak
/// to underlying applications; this monitor retains local monitoring for search `NSTextView` IME handling
/// and falls back to `NSEvent.addGlobalMonitorForEvents` only when `CGEventTap` is unavailable.
public final class LiveSwitcherInputMonitor: SwitcherInputMonitoring, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[SwitcherMonitorTokenBox]>(initialState: [])
    private let enabled: Bool
    private let isEventTapActive: @Sendable () -> Bool

    public init(
        enabled: Bool = true,
        isEventTapActive: @escaping @Sendable () -> Bool = { false }
    ) {
        self.enabled = enabled
        self.isEventTapActive = isEventTapActive
    }

    deinit {
        let existing = lock.withLock { state -> [SwitcherMonitorTokenBox] in
            let current = state
            state.removeAll()
            return current
        }
        Self.removeMonitors(existing)
    }

    @MainActor
    public func start(
        onFlagsChanged: @escaping @MainActor (ShortcutModifiers) -> Void,
        onKeyDown: @escaping @MainActor (SwitcherKeyEvent, ShortcutModifiers) -> Bool
    ) {
        stop()
        guard enabled else { return }

        var tokens: [SwitcherMonitorTokenBox] = []
        let eventTapActive = isEventTapActive()
        let localMask: NSEvent.EventTypeMask = eventTapActive ? [.keyDown] : [.flagsChanged, .keyDown]

        if let localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: localMask,
            handler: { event in
                Self.processLocalEvent(
                    event,
                    keyWindow: NSApp?.keyWindow,
                    onFlagsChanged: onFlagsChanged,
                    onKeyDown: onKeyDown
                )
            }
        ) {
            tokens.append(SwitcherMonitorTokenBox(token: localMonitor))
        }

        if !eventTapActive,
           let globalMonitor = Self.installGlobalMonitor(
               onFlagsChanged: onFlagsChanged,
               onKeyDown: onKeyDown
           ) {
            tokens.append(SwitcherMonitorTokenBox(token: globalMonitor))
        }

        let finalTokens = tokens
        lock.withLock { $0 = finalTokens }
    }

    private nonisolated static func installGlobalMonitor(
        onFlagsChanged: @escaping @MainActor (ShortcutModifiers) -> Void,
        onKeyDown: @escaping @MainActor (SwitcherKeyEvent, ShortcutModifiers) -> Bool
    ) -> Any? {
        NSEvent.addGlobalMonitorForEvents(
            matching: [.flagsChanged, .keyDown],
            handler: { event in
                let eventType = event.type
                let mods = SwitcherModifierConverter.shortcutModifiers(from: event.modifierFlags)
                let keyEvent = (eventType == .keyDown) ? Self.translateKeyEvent(event, modifiers: mods) : nil
                Task { @MainActor in
                    switch eventType {
                    case .flagsChanged:
                        onFlagsChanged(mods)
                    case .keyDown:
                        if let keyEvent {
                            _ = onKeyDown(keyEvent, mods)
                        }
                    default:
                        break
                    }
                }
            }
        )
    }

    @MainActor
    public func stop() {
        let existing = lock.withLock { state -> [SwitcherMonitorTokenBox] in
            let current = state
            state.removeAll()
            return current
        }
        Self.removeMonitors(existing)
    }

    private static func removeMonitors(_ boxes: [SwitcherMonitorTokenBox]) {
        guard !boxes.isEmpty else { return }
        if Thread.isMainThread {
            for box in boxes {
                NSEvent.removeMonitor(box.token)
            }
        } else {
            Task { @MainActor in
                for box in boxes {
                    NSEvent.removeMonitor(box.token)
                }
            }
        }
    }

    @MainActor
    internal static func activeSwitcherSearchTextView(in keyWindow: NSWindow?) -> NSTextView? {
        guard let switcherPanel = keyWindow as? SwitcherPanel,
              switcherPanel.allowsKeyFocus,
              let textView = switcherPanel.firstResponder as? NSTextView,
              textView.window === switcherPanel else {
            return nil
        }
        return textView
    }

    internal nonisolated static func isScreenshotShortcut(keyCode: UInt16, modifiers: ShortcutModifiers) -> Bool {
        let primary = modifiers.intersection([.command, .option, .control, .shift])
        // macOS built-in screenshot keys (3 / 4 / 5) with ⌘⇧ or ⌃⌘⇧
        if keyCode == 20 || keyCode == 21 || keyCode == 23 {
            return primary == [.command, .shift] || primary == [.command, .control, .shift]
        }
        // WeChat / WeCom / DingTalk / Lark / Snipaste / custom screenshot triggers on 'A'
        if keyCode == 0 {
            return primary == [.command, .control]
                || primary == [.command, .option]
                || primary == [.control, .shift]
                || primary == [.control, .option]
                || primary == [.command, .control, .option]
                || primary == [.command, .control, .shift]
        }
        return false
    }

    internal nonisolated static func digitInfoForKeyCode(_ keyCode: UInt16) -> (index: Int, character: String)? {
        switch keyCode {
        case 18: return (0, "1")
        case 19: return (1, "2")
        case 20: return (2, "3")
        case 21: return (3, "4")
        case 23: return (4, "5")
        case 22: return (5, "6")
        case 26: return (6, "7")
        case 28: return (7, "8")
        case 25: return (8, "9")
        default: return nil
        }
    }

    @MainActor
    internal static func processLocalEvent(
        _ event: NSEvent,
        keyWindow: NSWindow?,
        onFlagsChanged: @MainActor (ShortcutModifiers) -> Void,
        onKeyDown: @MainActor (SwitcherKeyEvent, ShortcutModifiers) -> Bool
    ) -> NSEvent? {
        let mods = SwitcherModifierConverter.shortcutModifiers(from: event.modifierFlags)
        switch event.type {
        case .flagsChanged:
            onFlagsChanged(mods)
            return event
        case .keyDown:
            if isScreenshotShortcut(keyCode: event.keyCode, modifiers: mods) {
                return event
            }
            // When the SwiftUI search NSTextView holds focus, preserve macOS Chinese/CJK IME composition
            // and normal text-editing keystrokes; only intercept modal actions or ⌘-held search typing outside marked text.
            if let textView = activeSwitcherSearchTextView(in: keyWindow) {
                if textView.hasMarkedText() {
                    return event
                }
                if event.keyCode == 44,
                   mods.intersection([.command, .option, .control, .shift]).isEmpty {
                    return event
                }
                if let keyEvent = translateKeyEvent(event, modifiers: mods) {
                    switch keyEvent {
                    case .up, .down, .tab, .returnKey, .escape, .closeWindow, .bringHere, .cycleGrouping, .jumpToStage, .focusSearch:
                        let consumed = onKeyDown(keyEvent, mods)
                        return consumed ? nil : event
                    case .character:
                        if mods.contains(.command) {
                            let primaryMods = mods.intersection([.command, .option, .control, .shift])
                            let isCocoaEditingShortcut =
                                (primaryMods == [.command] && [0, 6, 7, 8, 9].contains(event.keyCode))
                                || (primaryMods == [.command, .shift] && event.keyCode == 6)
                            if isCocoaEditingShortcut {
                                return event
                            }
                            let consumed = onKeyDown(keyEvent, mods)
                            return consumed ? nil : event
                        }
                        return event
                    case .backspace, .left, .right:
                        return event
                    }
                }
                return event
            }
            if let keyEvent = translateKeyEvent(event, modifiers: mods) {
                let consumed = onKeyDown(keyEvent, mods)
                return consumed ? nil : event
            }
            return event
        default:
            return event
        }
    }

    internal nonisolated static func translateKeyEvent(_ event: NSEvent, modifiers: ShortcutModifiers) -> SwitcherKeyEvent? {
        if isScreenshotShortcut(keyCode: event.keyCode, modifiers: modifiers) {
            return nil
        }
        let primaryMods = modifiers.intersection([.command, .option, .control, .shift])
        switch event.keyCode {
        case 48: // Tab
            return .tab(shift: modifiers.contains(.shift))
        case 36, 76: // Return / Keypad Enter
            return .returnKey
        case 53: // Escape
            return .escape
        case 123: // Left Arrow
            return .left
        case 124: // Right Arrow
            return .right
        case 125: // Down Arrow
            return .down
        case 126: // Up Arrow
            return .up
        case 51, 117: // Delete / Forward Delete
            return .backspace
        case 11 where primaryMods == [.command, .option]: // ⌘⌥B
            return .bringHere
        case 5 where primaryMods == [.command, .option]: // ⌘⌥G
            return .cycleGrouping
        case 13 where primaryMods == [.command, .option]: // ⌘⌥W
            return .closeWindow
        case 3 where primaryMods == [.command]: // ⌘F
            return .focusSearch
        case 44 where primaryMods.isEmpty: // '/'
            return .focusSearch
        default:
            if primaryMods == [.command], let digit = digitInfoForKeyCode(event.keyCode) {
                return .jumpToStage(digit.index)
            }
            if !modifiers.contains(.control),
               !modifiers.contains(.option),
               let chars = event.charactersIgnoringModifiers,
               !chars.isEmpty,
               chars.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                if modifiers.contains(.command) {
                    let isSearchable = chars.unicodeScalars.allSatisfy {
                        CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
                    }
                    guard isSearchable else { return nil }
                }
                return .character(chars)
            }
            return nil
        }
    }

    /// Translates a raw hardware keyCode + modifiers from `CGEventTap` into a `SwitcherKeyEvent`.
    public nonisolated static func translateKeyCode(_ keyCode: UInt16, modifiers: ShortcutModifiers) -> SwitcherKeyEvent? {
        if isScreenshotShortcut(keyCode: keyCode, modifiers: modifiers) {
            return nil
        }
        let primaryMods = modifiers.intersection([.command, .option, .control, .shift])
        switch keyCode {
        case 48: // Tab
            return .tab(shift: modifiers.contains(.shift))
        case 36, 76: // Return / Keypad Enter
            return .returnKey
        case 53: // Escape
            return .escape
        case 123: // Left Arrow
            return .left
        case 124: // Right Arrow
            return .right
        case 125: // Down Arrow
            return .down
        case 126: // Up Arrow
            return .up
        case 51, 117: // Delete / Forward Delete
            return .backspace
        case 11 where primaryMods == [.command, .option]: // ⌘⌥B
            return .bringHere
        case 5 where primaryMods == [.command, .option]: // ⌘⌥G
            return .cycleGrouping
        case 13 where primaryMods == [.command, .option]: // ⌘⌥W
            return .closeWindow
        case 3 where primaryMods == [.command]: // ⌘F
            return .focusSearch
        case 44 where primaryMods.isEmpty: // '/'
            return .focusSearch
        default:
            if primaryMods == [.command], let digit = digitInfoForKeyCode(keyCode) {
                return .jumpToStage(digit.index)
            }
            if !modifiers.contains(.control), !modifiers.contains(.option) {
                let translator = LiveUCKeyTranslator()
                let label = translator.keyLabel(for: keyCode, modifiers: modifiers.intersection([.shift]))
                if label.count == 1,
                   label.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) {
                    if modifiers.contains(.command) {
                        let isSearchable = label.unicodeScalars.allSatisfy {
                            CharacterSet.letters.contains($0) || CharacterSet.decimalDigits.contains($0)
                        }
                        guard isSearchable else { return nil }
                    }
                    return .character(modifiers.contains(.shift) ? label : label.lowercased())
                }
            }
            return nil
        }
    }
}

private struct SwitcherPanelBox: @unchecked Sendable {
    let panel: SwitcherPanel
}

private struct SwitcherCancellableBox: @unchecked Sendable {
    let rawValue: AnyCancellable
}

private struct SwitcherExposureBox: @unchecked Sendable {
    let provider: any DesktopExposureProviding
}

private struct SwitcherInputMonitorBox: @unchecked Sendable {
    let monitor: any SwitcherInputMonitoring
}

private struct InFlightThumbnailTask: Sendable {
    let id: UUID
    let task: Task<Void, Never>
}

private final class SwitcherTeardownResources: @unchecked Sendable {
    private struct State: Sendable {
        var panel: SwitcherPanelBox?
        var retiringPanel: SwitcherPanelBox?
        var exposureToken: UUID?
        var exposureProvider: SwitcherExposureBox?
        var trackerCancellable: SwitcherCancellableBox?
        var stageCancellable: SwitcherCancellableBox?
        var thumbnailTasks: [WindowID: InFlightThumbnailTask] = [:]
        var thumbnailBatchTask: InFlightThumbnailTask? = nil
        var closeVerificationTasks: [WindowID: InFlightThumbnailTask] = [:]
        var focusRetryTask: Task<Void, Never>?
        var browserTabsTask: Task<Void, Never>?
        var selectedThumbnailUpgradeTask: Task<Void, Never>?
        var inputMonitor: SwitcherInputMonitorBox?
        var dismissEventMonitors: [SwitcherMonitorTokenBox] = []
        var dismissNotificationObservers: [SwitcherMonitorTokenBox] = []
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    func setPanel(_ panel: SwitcherPanel?) {
        lock.withLock { $0.panel = panel.map(SwitcherPanelBox.init(panel:)) }
    }

    func setRetiringPanel(_ panel: SwitcherPanel?) {
        lock.withLock { $0.retiringPanel = panel.map(SwitcherPanelBox.init(panel:)) }
    }

    func setExposure(token: UUID?, provider: (any DesktopExposureProviding)?) {
        let old = lock.withLock { state -> (UUID?, SwitcherExposureBox?) in
            let prev = (state.exposureToken, state.exposureProvider)
            state.exposureToken = token
            state.exposureProvider = provider.map(SwitcherExposureBox.init(provider:))
            return prev
        }
        if let oldToken = old.0 {
            old.1?.provider.removeObserver(oldToken)
        }
    }

    func setSubscriptions(tracker: AnyCancellable?, stage: AnyCancellable?) {
        let trackerBox = tracker.map(SwitcherCancellableBox.init(rawValue:))
        let stageBox = stage.map(SwitcherCancellableBox.init(rawValue:))
        let old = lock.withLock { state -> (SwitcherCancellableBox?, SwitcherCancellableBox?) in
            let prev = (state.trackerCancellable, state.stageCancellable)
            state.trackerCancellable = trackerBox
            state.stageCancellable = stageBox
            return prev
        }
        old.0?.rawValue.cancel()
        old.1?.rawValue.cancel()
    }

    func setInputMonitor(_ monitor: (any SwitcherInputMonitoring)?) {
        lock.withLock { $0.inputMonitor = monitor.map(SwitcherInputMonitorBox.init(monitor:)) }
    }

    func setThumbnailTask(_ task: Task<Void, Never>, id: UUID, for windowID: WindowID) {
        let previous = lock.withLock { state -> InFlightThumbnailTask? in
            let old = state.thumbnailTasks[windowID]
            state.thumbnailTasks[windowID] = InFlightThumbnailTask(id: id, task: task)
            return old
        }
        previous?.task.cancel()
    }

    func clearThumbnailTaskIfMatching(id: UUID, for windowID: WindowID) {
        lock.withLock { state in
            if state.thumbnailTasks[windowID]?.id == id {
                state.thumbnailTasks.removeValue(forKey: windowID)
            }
        }
    }

    func hasThumbnailTask(for windowID: WindowID) -> Bool {
        lock.withLock { $0.thumbnailTasks[windowID] != nil }
    }

    func cancelThumbnailTask(for windowID: WindowID) {
        let entry = lock.withLock { $0.thumbnailTasks.removeValue(forKey: windowID) }
        entry?.task.cancel()
    }

    func setThumbnailBatchTask(_ task: Task<Void, Never>, id: UUID) {
        let previous = lock.withLock { state -> InFlightThumbnailTask? in
            let old = state.thumbnailBatchTask
            state.thumbnailBatchTask = InFlightThumbnailTask(id: id, task: task)
            return old
        }
        previous?.task.cancel()
    }

    func clearThumbnailBatchTaskIfMatching(id: UUID) {
        lock.withLock { state in
            if state.thumbnailBatchTask?.id == id {
                state.thumbnailBatchTask = nil
            }
        }
    }

    func cancelAllThumbnailTasks() {
        let (entries, batch, upgradeTask) = lock.withLock { state -> ([InFlightThumbnailTask], InFlightThumbnailTask?, Task<Void, Never>?) in
            let all = Array(state.thumbnailTasks.values)
            let prevBatch = state.thumbnailBatchTask
            let prevUpgrade = state.selectedThumbnailUpgradeTask
            state.thumbnailTasks.removeAll()
            state.thumbnailBatchTask = nil
            state.selectedThumbnailUpgradeTask = nil
            return (all, prevBatch, prevUpgrade)
        }
        batch?.task.cancel()
        upgradeTask?.cancel()
        for entry in entries {
            entry.task.cancel()
        }
    }

    func waitForAllThumbnailTasks() async {
        while true {
            let (tasks, batchTask) = lock.withLock {
                (Array($0.thumbnailTasks.values.map(\.task)), $0.thumbnailBatchTask?.task)
            }
            guard !tasks.isEmpty || batchTask != nil else { break }
            if let batchTask {
                await batchTask.value
            }
            for task in tasks {
                await task.value
            }
        }
    }

    func setCloseVerificationTask(_ task: Task<Void, Never>, id: UUID, for windowID: WindowID) {
        let previous = lock.withLock { state -> InFlightThumbnailTask? in
            let old = state.closeVerificationTasks[windowID]
            state.closeVerificationTasks[windowID] = InFlightThumbnailTask(id: id, task: task)
            return old
        }
        previous?.task.cancel()
    }

    func clearCloseVerificationTaskIfMatching(id: UUID, for windowID: WindowID) {
        lock.withLock { state in
            if state.closeVerificationTasks[windowID]?.id == id {
                state.closeVerificationTasks.removeValue(forKey: windowID)
            }
        }
    }

    func cancelCloseVerificationTask(for windowID: WindowID) {
        let entry = lock.withLock { $0.closeVerificationTasks.removeValue(forKey: windowID) }
        entry?.task.cancel()
    }

    func cancelAllCloseVerificationTasks() {
        let entries = lock.withLock { state -> [InFlightThumbnailTask] in
            let all = Array(state.closeVerificationTasks.values)
            state.closeVerificationTasks.removeAll()
            return all
        }
        for entry in entries {
            entry.task.cancel()
        }
    }

    func waitForAllCloseVerificationTasks() async {
        while true {
            let tasks = lock.withLock { Array($0.closeVerificationTasks.values.map(\.task)) }
            guard !tasks.isEmpty else { break }
            for task in tasks {
                await task.value
            }
        }
    }

    func setFocusRetryTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.focusRetryTask
            state.focusRetryTask = task
            return prev
        }
        old?.cancel()
    }

    func cancelFocusRetryTask() {
        setFocusRetryTask(nil)
    }

    func setBrowserTabsTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.browserTabsTask
            state.browserTabsTask = task
            return prev
        }
        old?.cancel()
    }

    func cancelBrowserTabsTask() {
        setBrowserTabsTask(nil)
    }

    func setSelectedThumbnailUpgradeTask(_ task: Task<Void, Never>?) {
        let old = lock.withLock { state -> Task<Void, Never>? in
            let prev = state.selectedThumbnailUpgradeTask
            state.selectedThumbnailUpgradeTask = task
            return prev
        }
        old?.cancel()
    }

    func cancelSelectedThumbnailUpgradeTask() {
        setSelectedThumbnailUpgradeTask(nil)
    }

    func replaceDismissalMonitors(
        eventMonitors: [SwitcherMonitorTokenBox],
        notificationObservers: [SwitcherMonitorTokenBox]
    ) {
        let old = lock.withLock { state -> ([SwitcherMonitorTokenBox], [SwitcherMonitorTokenBox]) in
            let prev = (state.dismissEventMonitors, state.dismissNotificationObservers)
            state.dismissEventMonitors = eventMonitors
            state.dismissNotificationObservers = notificationObservers
            return prev
        }
        Self.cleanupDismissalMonitors(eventMonitors: old.0, notificationObservers: old.1)
    }

    static func cleanupDismissalMonitors(
        eventMonitors: [SwitcherMonitorTokenBox],
        notificationObservers: [SwitcherMonitorTokenBox]
    ) {
        for box in eventMonitors {
            NSEvent.removeMonitor(box.token)
        }
        for box in notificationObservers {
            NotificationCenter.default.removeObserver(box.token)
        }
    }

    func takeAllForDeinit() -> (
        panel: SwitcherPanelBox?,
        retiringPanel: SwitcherPanelBox?,
        exposureToken: UUID?,
        exposureProvider: SwitcherExposureBox?,
        trackerCancellable: SwitcherCancellableBox?,
        stageCancellable: SwitcherCancellableBox?,
        thumbnailTasks: [Task<Void, Never>],
        thumbnailBatchTask: Task<Void, Never>?,
        closeVerificationTasks: [Task<Void, Never>],
        focusRetryTask: Task<Void, Never>?,
        browserTabsTask: Task<Void, Never>?,
        selectedThumbnailUpgradeTask: Task<Void, Never>?,
        inputMonitor: SwitcherInputMonitorBox?,
        dismissEventMonitors: [SwitcherMonitorTokenBox],
        dismissNotificationObservers: [SwitcherMonitorTokenBox]
    ) {
        lock.withLock { state in
            let snapshot = (
                state.panel,
                state.retiringPanel,
                state.exposureToken,
                state.exposureProvider,
                state.trackerCancellable,
                state.stageCancellable,
                Array(state.thumbnailTasks.values.map(\.task)),
                state.thumbnailBatchTask?.task,
                Array(state.closeVerificationTasks.values.map(\.task)),
                state.focusRetryTask,
                state.browserTabsTask,
                state.selectedThumbnailUpgradeTask,
                state.inputMonitor,
                state.dismissEventMonitors,
                state.dismissNotificationObservers
            )
            state = State()
            return snapshot
        }
    }
}

/// View model bridging `SwitcherView` to `SwitcherController` via a weak reference
/// so `SwitcherPanel` -> `NSHostingView` -> `SwitcherView` never retains the controller.
@MainActor
@Observable
public final class SwitcherViewModel {
    public internal(set) var isShowing: Bool = false
    public internal(set) var scope: SwitcherScope = .allWindows
    public internal(set) var layoutMode: SwitcherLayoutMode = .grid
    public internal(set) var groupingMode: SwitcherGroupingMode = .byStage
    public internal(set) var sortOrder: SwitcherSortOrder = .mru
    public internal(set) var searchQuery: String = ""
    public internal(set) var isInteractiveMode: Bool = false
    public internal(set) var isKeepOpenPinned: Bool = false
    public internal(set) var searchFocusGeneration: UInt64 = 0
    public internal(set) var keyboardSelectionGeneration: UInt64 = 0
    public internal(set) var hasPointerInteracted: Bool = false
    public internal(set) var selectedItemKey: SwitcherItemSelectionKey?
    public internal(set) var selectedWindowID: WindowID?
    public internal(set) var selectedAppBundleID: String?
    public internal(set) var groups: [SwitcherStageGroup] = []
    public internal(set) var flattenedItems: [SwitcherWindowItem] = []
    public internal(set) var appResults: [SwitcherAppItem] = []
    public internal(set) var thumbnails: [WindowID: CGImage] = [:]
    public internal(set) var hasScreenRecordingPermission: Bool = true
    public internal(set) var gridColumns: Int = 4
    public internal(set) var backgroundTint: Double = 0.45
    public internal(set) var activeStageName: String = ""
    public internal(set) var showsOptionKeepOpenHint: Bool = true
    public internal(set) var selectedBrowserTabsState: SwitcherBrowserTabsState = .idle

    @ObservationIgnored
    internal weak var controller: SwitcherController?

    internal var activeSearchTextView: NSTextView? {
        guard let panel = controller?.activePanel,
              panel.allowsKeyFocus,
              let textView = panel.firstResponder as? NSTextView,
              textView.window === panel else {
            return nil
        }
        return textView
    }

    public init(controller: SwitcherController? = nil) {
        self.controller = controller
    }

    public func setSearchQuery(_ query: String) {
        controller?.setSearchQuery(query)
    }

    public func activateInteractiveSearch() {
        controller?.activateInteractiveSearch()
    }

    @discardableResult
    internal func ensureSearchTextFieldFirstResponder() -> Bool {
        controller?.ensureSearchTextFieldFirstResponder() ?? false
    }

    public func setLayoutMode(_ mode: SwitcherLayoutMode) {
        controller?.setLayoutMode(mode)
    }

    public func setGroupingMode(_ mode: SwitcherGroupingMode) {
        controller?.setGroupingMode(mode)
    }

    public func cycleGroupingMode() {
        controller?.cycleGroupingMode()
    }

    public func setSortOrder(_ order: SwitcherSortOrder) {
        controller?.setSortOrder(order)
    }

    public func selectItem(_ key: SwitcherItemSelectionKey) {
        controller?.selectItem(key, interactive: true)
    }

    public func selectItemFromHover(_ key: SwitcherItemSelectionKey) {
        controller?.selectItemFromHover(key)
    }

    public func selectWindow(_ windowID: WindowID) {
        controller?.selectWindow(windowID, interactive: true)
    }

    public func selectWindowFromHover(_ windowID: WindowID) {
        controller?.selectWindowFromHover(windowID)
    }

    public func selectApp(_ bundleIdentifier: String) {
        controller?.selectApp(bundleIdentifier, interactive: true)
    }

    public func selectAppFromHover(_ bundleIdentifier: String) {
        controller?.selectAppFromHover(bundleIdentifier)
    }

    public func launchApp(_ bundleIdentifier: String) {
        Task { @MainActor [weak controller] in
            await controller?.launchApp(bundleIdentifier)
        }
    }

    public func commitSelection() {
        Task { @MainActor [weak controller] in
            await controller?.commitSelection()
        }
    }

    public func bringSelectedWindowToActiveStage() {
        Task { @MainActor [weak controller] in
            await controller?.bringSelectedWindowToActiveStage()
        }
    }

    public func toggleKeepOpenPinned() {
        controller?.toggleKeepOpenPinned()
    }

    public func closeWindow(_ windowID: WindowID) {
        Task { @MainActor [weak controller] in
            await controller?.closeWindow(windowID)
        }
    }

    public func dismiss() {
        controller?.dismiss()
    }

    public func requestScreenRecordingPermission() {
        controller?.onRequestScreenRecordingPermission?()
    }

    public func activateBrowserTab(_ tab: SwitcherBrowserTabItem) {
        Task { @MainActor [weak controller] in
            await controller?.activateBrowserTab(tab)
        }
    }

    public func openAutomationSettings() {
        controller?.onOpenAutomationSettings?()
    }
}

/// Coordinates the OpenStage Window Switcher (`⌘Tab` / `⌘\`` replacement), live ScreenCaptureKit
/// thumbnails, MRU tracking, fuzzy search, Stage grouping, quick close, and Red Line 4 gating.
@MainActor
@Observable
public final class SwitcherController {
    public let viewModel: SwitcherViewModel
    public private(set) var isShowing: Bool = false {
        didSet {
            viewModel.isShowing = isShowing
            let showing = isShowing
            eventTapMirror.withLock { $0.isShowing = showing }
        }
    }
    public private(set) var scope: SwitcherScope = .allWindows {
        didSet {
            viewModel.scope = scope
            let isAppScope: Bool = {
                if case .appWindows = scope { return true }
                return false
            }()
            eventTapMirror.withLock { $0.isAppWindowsScope = isAppScope }
        }
    }
    public private(set) var layoutMode: SwitcherLayoutMode = .grid {
        didSet { viewModel.layoutMode = layoutMode }
    }
    public private(set) var groupingMode: SwitcherGroupingMode = .byStage {
        didSet { viewModel.groupingMode = groupingMode }
    }
    public private(set) var sortOrder: SwitcherSortOrder = .mru {
        didSet { viewModel.sortOrder = sortOrder }
    }
    public private(set) var searchQuery: String = "" {
        didSet { viewModel.searchQuery = searchQuery }
    }
    public private(set) var isInteractiveMode: Bool = false {
        didSet {
            viewModel.isInteractiveMode = isInteractiveMode
            let interactive = isInteractiveMode
            eventTapMirror.withLock { $0.isInteractiveMode = interactive }
            if !isInteractiveMode {
                resources.cancelFocusRetryTask()
            }
            if let panel = activePanel {
                panel.allowsKeyFocus = isInteractiveMode
                if orderPanelsOnScreen, isInteractiveMode != oldValue {
                    if isInteractiveMode {
                        panel.styleMask.remove(.nonactivatingPanel)
                        NSApp?.activate(ignoringOtherApps: true)
                        if isShowing {
                            panel.makeKeyAndOrderFront(nil)
                        }
                    } else {
                        panel.styleMask.insert(.nonactivatingPanel)
                    }
                }
            }
            if isInteractiveMode && isShowing && isInteractiveMode != oldValue {
                scheduleInteractiveSearchFocusRetry()
            }
        }
    }
    public private(set) var searchFocusGeneration: UInt64 = 0 {
        didSet { viewModel.searchFocusGeneration = searchFocusGeneration }
    }
    public private(set) var keyboardSelectionGeneration: UInt64 = 0 {
        didSet { viewModel.keyboardSelectionGeneration = keyboardSelectionGeneration }
    }
    public private(set) var hasPointerInteracted: Bool = false {
        didSet { viewModel.hasPointerInteracted = hasPointerInteracted }
    }
    public private(set) var initialPointerLocationAppKit: CGPoint = .zero
    public private(set) var selectedItemKey: SwitcherItemSelectionKey? {
        didSet { viewModel.selectedItemKey = selectedItemKey }
    }
    public private(set) var selectedWindowID: WindowID? {
        didSet { viewModel.selectedWindowID = selectedWindowID }
    }
    public private(set) var selectedAppBundleID: String? {
        didSet { viewModel.selectedAppBundleID = selectedAppBundleID }
    }
    public private(set) var groups: [SwitcherStageGroup] = [] {
        didSet { viewModel.groups = groups }
    }
    public private(set) var flattenedItems: [SwitcherWindowItem] = [] {
        didSet { viewModel.flattenedItems = flattenedItems }
    }
    public private(set) var appResults: [SwitcherAppItem] = [] {
        didSet { viewModel.appResults = appResults }
    }
    public private(set) var thumbnails: [WindowID: CGImage] = [:] {
        didSet { viewModel.thumbnails = thumbnails }
    }
    public private(set) var activePanel: SwitcherPanel?
    public private(set) var mruOrder: [WindowID] = []
    public private(set) var presentationGeneration: UInt64 = 0

    public var selectedIndex: Int? {
        if let selectedItemKey,
           let idx = flattenedItems.firstIndex(where: { $0.selectionKey == selectedItemKey }) {
            return idx
        }
        guard let selectedWindowID else { return nil }
        return flattenedItems.firstIndex(where: { $0.windowID == selectedWindowID })
    }

    private func applySelection(itemKey: SwitcherItemSelectionKey?, appBundleID: String?) {
        guard selectedItemKey != itemKey || selectedAppBundleID != appBundleID else {
            return
        }
        selectedItemKey = itemKey
        selectedWindowID = itemKey?.windowID
        selectedAppBundleID = appBundleID
        refreshSelectedBrowserTabsIfNeeded()
        if isShowing,
           enableLiveThumbnails,
           layoutMode == .listPreview,
           let targetID = selectedWindowID {
            scheduleSelectedThumbnailUpgrade(windowID: targetID, generation: presentationGeneration)
        } else {
            resources.cancelSelectedThumbnailUpgradeTask()
        }
    }

    @ObservationIgnored
    public let stageManager: StageManager
    @ObservationIgnored
    public let windowTracker: any WindowTrackingProviding
    @ObservationIgnored
    public let windowAccessibility: any WindowFrameApplying
    @ObservationIgnored
    public let thumbnailProvider: any WindowThumbnailProviding
    @ObservationIgnored
    public let topologyProvider: any DisplayTopologyProviding
    @ObservationIgnored
    public let desktopExposure: any DesktopExposureProviding
    @ObservationIgnored
    public let inputMonitor: any SwitcherInputMonitoring
    @ObservationIgnored
    public let thumbnailMaxSize: CGSize
    public private(set) var gridColumns: Int {
        didSet { viewModel.gridColumns = gridColumns }
    }
    public private(set) var enableLiveThumbnails: Bool = true
    public private(set) var includeMinimizedWindows: Bool = true
    public private(set) var currentDisplayOnly: Bool = false
    public private(set) var visibleSpacesOnly: Bool = false
    public private(set) var backgroundTint: Double = 0.45 {
        didSet { viewModel.backgroundTint = backgroundTint }
    }
    public var keepOpenAfterRelease: Bool = false
    public private(set) var activeHoldModifiers: ShortcutModifiers = [.command] {
        didSet {
            viewModel.showsOptionKeepOpenHint = !activeHoldModifiers.contains(.option)
            let hold = activeHoldModifiers
            eventTapMirror.withLock { $0.activeHoldModifiers = hold }
        }
    }

    @ObservationIgnored
    public var onRequestScreenRecordingPermission: (() -> Void)?
    @ObservationIgnored
    public var installedAppProvider: (any InstalledApplicationProviding)?
    @ObservationIgnored
    public var onLaunchInstalledApp: (@Sendable (SwitcherAppItem, StageID?) async -> Bool)?
    @ObservationIgnored
    public var onBringWindowToActiveStage: (@MainActor (WindowID, StageID) async -> Void)?
    @ObservationIgnored
    public var triggerHoldModifiersProvider: (@Sendable (ShortcutAction) -> ShortcutModifiers)?
    @ObservationIgnored
    public var triggerKeyComboProvider: (@MainActor (ShortcutAction) -> ShortcutKeyCombo?)?
    @ObservationIgnored
    public var liveHardwareModifiersProvider: (@Sendable () -> ShortcutModifiers)?
    @ObservationIgnored
    public var visibleSpaceWindowIDsProvider: (@Sendable ([WindowID]) -> Set<WindowID>?)?
    @ObservationIgnored
    public var pointerLocationProvider: (@MainActor () -> CGPoint)?
    @ObservationIgnored
    public var closeVerificationDelay: Duration = .milliseconds(300)
    @ObservationIgnored
    public var windowCloseVerifier: (@MainActor (WindowID) async -> Bool)?
    @ObservationIgnored
    public var browserTabsLoader: (@Sendable (String) async -> SwitcherBrowserTabsState)?
    @ObservationIgnored
    public var onActivateBrowserTab: (@MainActor (SwitcherBrowserTabItem) async -> Bool)?
    @ObservationIgnored
    public var onOpenAutomationSettings: (@MainActor () -> Void)?

    private struct EventTapMirrorState: Sendable {
        var isShowing: Bool = false
        var isInteractiveMode: Bool = false
        var activeTriggerKeyCode: UInt16? = nil
        var isAppWindowsScope: Bool = false
        var activeHoldModifiers: ShortcutModifiers = [.command]
        var lastObservedModifiers: ShortcutModifiers? = nil
    }

    @ObservationIgnored
    private let currentModifiers: @Sendable () -> ShortcutModifiers
    @ObservationIgnored
    private let permissionCheck: @Sendable () -> Bool
    @ObservationIgnored
    private let forceVisualEffectFallback: Bool
    @ObservationIgnored
    private let orderPanelsOnScreen: Bool
    @ObservationIgnored
    private var optimisticallyClosedIDs: Set<WindowID> = []
    @ObservationIgnored
    private var needsAttentionWindowIDs: Set<WindowID> = []
    @ObservationIgnored
    private var lastShortcutStepUptime: TimeInterval = 0
    @ObservationIgnored
    private var ignoreResignDismissUntilUptime: TimeInterval = 0
    private struct CachedThumbnailEntry {
        var capturedAt: TimeInterval
        var maxSize: CGSize
        var lastUsedTick: UInt64
    }

    private static let maxCachedThumbnailCount = 64
    private static let thumbnailCacheTTLSeconds: TimeInterval = 5.0
    private static let maxConcurrentThumbnailCaptures = 4

    @ObservationIgnored
    private var thumbnailCacheMeta: [WindowID: CachedThumbnailEntry] = [:]
    @ObservationIgnored
    private var thumbnailLRUTick: UInt64 = 0
    @ObservationIgnored
    private var retiringPanel: SwitcherPanel?
    @ObservationIgnored
    private var isFocusingSearchTextField: Bool = false
    @ObservationIgnored
    private var wasOpenedInteractively: Bool = false
    @ObservationIgnored
    private let eventTapMirror = OSAllocatedUnfairLock<EventTapMirrorState>(
        initialState: EventTapMirrorState()
    )

    public private(set) var isKeepOpenPinned: Bool = false {
        didSet { viewModel.isKeepOpenPinned = isKeepOpenPinned }
    }
    @ObservationIgnored
    private var keepOpenDetector = SwitcherKeepOpenDetector()
    @ObservationIgnored
    private var enteredInteractiveViaKeepOpenPin: Bool = false
    @ObservationIgnored
    public private(set) var panelFocusReclaimCount: UInt64 = 0
    @ObservationIgnored
    public var landingHighlighter: SwitcherLandingHighlighter?

    public func toggleKeepOpenPinned() {
        isKeepOpenPinned.toggle()
        keepOpenDetector.setPinned(isKeepOpenPinned)
        if isKeepOpenPinned {
            enteredInteractiveViaKeepOpenPin = false
            isInteractiveMode = true
        }
    }

    @discardableResult
    public func bringSelectedWindowToActiveStage() async -> WindowID? {
        guard isShowing,
              let targetID = selectedWindowID,
              let activeStageID = stageManager.activeStageID else {
            return nil
        }
        if let onBringWindowToActiveStage {
            await onBringWindowToActiveStage(targetID, activeStageID)
        } else {
            try? await stageManager.moveWindow(targetID, toStageID: activeStageID, atZIndex: nil)
        }
        await stageManager.ensureWindowVisible(targetID)
        if isShowing {
            let preferredKey = flattenedItems.first(where: { $0.windowID == targetID && $0.stageID == activeStageID })?.selectionKey
                ?? flattenedItems.first(where: { $0.windowID == targetID })?.selectionKey
                ?? SwitcherItemSelectionKey(windowID: targetID, stageID: activeStageID)
            applySelection(itemKey: preferredKey, appBundleID: nil)
            rebuildItems(preserveSelection: true)
            refreshThumbnails(generation: presentationGeneration)
        }
        if !desktopExposure.isExposureActive {
            try? await windowAccessibility.raiseWindow(targetID)
            if !isInteractiveMode {
                try? await windowAccessibility.focusWindow(targetID)
            }
            if let frame = windowTracker.window(for: targetID)?.frame
                ?? stageManager.stage(for: activeStageID)?.windowRecords[targetID]?.lastKnownFrame?.cgRect {
                let primaryHeight = LayoutGeometry.primaryDisplayHeight(from: topologyProvider.connectedMonitors())
                landingHighlighter?.highlightLandingWindow(cgFrame: frame, primaryDisplayHeight: primaryHeight)
            }
        }
        reclaimPanelFocusAfterWindowBringIfNeeded()
        return targetID
    }

    private func reclaimPanelFocusAfterWindowBringIfNeeded() {
        guard isShowing else { return }
        guard isInteractiveMode else {
            if orderPanelsOnScreen {
                activePanel?.orderFrontRegardless()
            }
            return
        }
        panelFocusReclaimCount &+= 1
        if let panel = activePanel {
            panel.allowsKeyFocus = true
            if orderPanelsOnScreen {
                ignoreResignDismissUntilUptime = ProcessInfo.processInfo.systemUptime + 0.15
                panel.styleMask.remove(.nonactivatingPanel)
                NSApp?.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
            }
        }
        scheduleInteractiveSearchFocusRetry()
    }

    @discardableResult
    public func jumpToStage(index: Int) async -> Bool {
        guard isShowing else { return false }
        let stages = stageManager.stages
        guard stages.indices.contains(index) else { return false }
        let targetStageID = stages[index].id
        dismiss()
        _ = try? await stageManager.switchToStage(targetStageID, reason: .shortcut)
        return true
    }

    public var preferActiveAppDefaultScope: Bool = false
    /// When enabled (P2-3 `stageScopedCmdBacktick`), `.appWindows` (`⌘\``) filters strictly to the
    /// active Stage's windows for that application when the active Stage owns any matching windows.
    public var stageScopedAppWindows: Bool = false
    public var onWillShow: (@MainActor () -> Void)?
    public var onDidDismiss: (@MainActor () -> Void)?
    public var onBeforeActivateWindow: (@MainActor (WindowID, StageID?) async -> Void)?

    /// High-priority `CGEventTap` pre-filter invoked from `EventTapThread` while Switcher is visible.
    /// Consumes Switcher navigation/action keys directly inside `CGEventTap` so zero keystrokes leak
    /// into underlying desktop applications, while preserving macOS CJK IME composition when the
    /// interactive search field owns key focus.
    public nonisolated func handleEventTapSnapshot(_ snapshot: EventTapEventSnapshot) -> EventTapDisposition {
        if snapshot.kind == .flagsChanged {
            let mods = snapshot.modifiers
            let wasShowing = eventTapMirror.withLock { state -> Bool in
                state.lastObservedModifiers = mods
                return state.isShowing
            }
            guard wasShowing else {
                return .passThrough
            }
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    self?.handleModifierFlagsChanged(mods)
                }
            }
            return .passThrough
        }

        let state = eventTapMirror.withLock { $0 }
        guard state.isShowing else {
            return .passThrough
        }

        switch snapshot.kind {
        case .flagsChanged:
            return .passThrough

        case .keyDown:
            if LiveSwitcherInputMonitor.isScreenshotShortcut(keyCode: snapshot.keyCode, modifiers: snapshot.modifiers) {
                return .passThrough
            }
            if state.isInteractiveMode {
                // When interactive search field is active, let the local NSEvent monitor + NSTextView
                // handle typing and CJK IME marked text without interfering from CGEventTap.
                return .passThrough
            }
            let primaryMods = snapshot.modifiers.intersection([.command, .option, .control])
            let matchesActiveTriggerRepeat: Bool = {
                guard !state.activeHoldModifiers.isEmpty,
                      primaryMods == state.activeHoldModifiers else {
                    return false
                }
                if let triggerKeyCode = state.activeTriggerKeyCode,
                   snapshot.keyCode == triggerKeyCode {
                    return true
                }
                if state.isAppWindowsScope && (snapshot.keyCode == 50 || snapshot.keyCode == 10) {
                    return true
                }
                return false
            }()
            if matchesActiveTriggerRepeat {
                let mods = snapshot.modifiers
                let shift = mods.contains(.shift)
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        _ = self?.handleKeyEvent(.tab(shift: shift), modifiers: mods)
                    }
                }
                return .consume
            }
            if snapshot.keyCode == 53,
               snapshot.modifiers.intersection([.command, .option, .control, .shift]).isEmpty {
                eventTapMirror.withLock { $0.isShowing = false }
            }
            // Intercept Switcher navigation, ⌘1-9 stage jump, ⌘⌥B/G/W, and ⌘-held search typing.
            if let keyEvent = LiveSwitcherInputMonitor.translateKeyCode(snapshot.keyCode, modifiers: snapshot.modifiers) {
                let mods = snapshot.modifiers
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated {
                        _ = self?.handleKeyEvent(keyEvent, modifiers: mods)
                    }
                }
                return .consume
            }
            // Consume unmodified stray keys while Switcher is visible so they never leak to underlying apps.
            return .consume

        default:
            return .passThrough
        }
    }

    private nonisolated static func digitIndexForKeyCode(_ keyCode: UInt16) -> Int? {
        switch keyCode {
        case 18: return 0 // 1
        case 19: return 1 // 2
        case 20: return 2 // 3
        case 21: return 3 // 4
        case 23: return 4 // 5
        case 22: return 5 // 6
        case 26: return 6 // 7
        case 28: return 7 // 8
        case 25: return 8 // 9
        default: return nil
        }
    }

    @discardableResult
    public func selectByNumericShortcut(_ index: Int) -> Bool {
        guard isShowing, flattenedItems.indices.contains(index) else { return false }
        applySelection(itemKey: flattenedItems[index].selectionKey, appBundleID: nil)
        Task { @MainActor [weak self] in
            _ = await self?.commitSelection()
        }
        return true
    }

    @ObservationIgnored
    private let resources = SwitcherTeardownResources()

    public init(
        stageManager: StageManager,
        windowTracker: any WindowTrackingProviding,
        windowAccessibility: any WindowFrameApplying,
        thumbnailProvider: any WindowThumbnailProviding,
        topologyProvider: any DisplayTopologyProviding,
        desktopExposure: any DesktopExposureProviding,
        inputMonitor: (any SwitcherInputMonitoring)? = nil,
        currentModifiers: @escaping @Sendable () -> ShortcutModifiers = {
            SwitcherModifierConverter.shortcutModifiers(from: NSEvent.modifierFlags)
        },
        permissionCheck: @escaping @Sendable () -> Bool = { CGPreflightScreenCaptureAccess() },
        thumbnailMaxSize: CGSize = CGSize(width: 1120, height: 720),
        gridColumns: Int = 4,
        enableLiveThumbnails: Bool = true,
        forceVisualEffectFallback: Bool = false,
        orderPanelsOnScreen: Bool = true,
        installedAppProvider: (any InstalledApplicationProviding)? = nil,
        onLaunchInstalledApp: (@Sendable (SwitcherAppItem, StageID?) async -> Bool)? = nil
    ) {
        self.stageManager = stageManager
        self.windowTracker = windowTracker
        self.windowAccessibility = windowAccessibility
        self.thumbnailProvider = thumbnailProvider
        self.topologyProvider = topologyProvider
        self.desktopExposure = desktopExposure
        self.inputMonitor = inputMonitor ?? LiveSwitcherInputMonitor(enabled: orderPanelsOnScreen)
        self.currentModifiers = currentModifiers
        self.permissionCheck = permissionCheck
        self.thumbnailMaxSize = thumbnailMaxSize
        self.gridColumns = max(1, min(8, gridColumns))
        self.enableLiveThumbnails = enableLiveThumbnails
        self.forceVisualEffectFallback = forceVisualEffectFallback
        self.orderPanelsOnScreen = orderPanelsOnScreen
        self.installedAppProvider = installedAppProvider
        self.onLaunchInstalledApp = onLaunchInstalledApp
        if orderPanelsOnScreen && self.inputMonitor is LiveSwitcherInputMonitor {
            self.liveHardwareModifiersProvider = {
                ShortcutModifiers(cgEventFlags: CGEventSource.flagsState(.combinedSessionState))
            }
        } else {
            self.liveHardwareModifiersProvider = nil
        }

        self.viewModel = SwitcherViewModel()
        self.viewModel.gridColumns = self.gridColumns
        self.viewModel.hasScreenRecordingPermission = permissionCheck()
        self.viewModel.controller = self

        resources.setInputMonitor(self.inputMonitor)
        seedInitialMRU()
        installSubscriptions()
    }

    deinit {
        let captured = resources.takeAllForDeinit()
        captured.trackerCancellable?.rawValue.cancel()
        captured.stageCancellable?.rawValue.cancel()
        for task in captured.thumbnailTasks {
            task.cancel()
        }
        captured.thumbnailBatchTask?.cancel()
        for task in captured.closeVerificationTasks {
            task.cancel()
        }
        captured.focusRetryTask?.cancel()
        captured.browserTabsTask?.cancel()
        captured.selectedThumbnailUpgradeTask?.cancel()
        if let token = captured.exposureToken {
            captured.exposureProvider?.provider.removeObserver(token)
        }
        let monitorBox = captured.inputMonitor
        let panelsToClose = [captured.panel?.panel, captured.retiringPanel?.panel].compactMap { $0 }
        SwitcherTeardownResources.cleanupDismissalMonitors(
            eventMonitors: captured.dismissEventMonitors,
            notificationObservers: captured.dismissNotificationObservers
        )
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                monitorBox?.monitor.stop()
                for panel in panelsToClose {
                    panel.onDidBecomeKey = nil
                    panel.onDidResignKey = nil
                    panel.detachContentAndClose()
                }
                activePanel = nil
                retiringPanel = nil
            }
        } else {
            Task { @MainActor in
                monitorBox?.monitor.stop()
                for panel in panelsToClose {
                    panel.onDidBecomeKey = nil
                    panel.onDidResignKey = nil
                    panel.detachContentAndClose()
                }
            }
        }
    }

    // MARK: - Action Interception & Lifecycle

    /// Entry point invoked by `HotkeyRouter` / `ActionDispatching` for `.showSwitcher` and `.showAppWindowsSwitcher`.
    @discardableResult
    public func handleShortcutAction(_ action: ShortcutAction) -> Bool {
        guard action == .showSwitcher || action == .showAppWindowsSwitcher else {
            return false
        }

        let resolvedHold = (triggerHoldModifiersProvider?(action) ?? [.command])
            .intersection([.command, .option, .control])
        activeHoldModifiers = resolvedHold
        lastShortcutStepUptime = ProcessInfo.processInfo.systemUptime

        let mods = currentModifiers()
        let backward = mods.contains(.shift)

        let targetScope: SwitcherScope
        switch action {
        case .showSwitcher:
            if preferActiveAppDefaultScope {
                let focused = windowTracker.focusedWindowID.flatMap { windowTracker.window(for: $0) }
                    ?? windowTracker.windows.first(where: \.isFocused)
                    ?? windowTracker.windows.first
                targetScope = .appWindows(
                    bundleIdentifier: focused?.bundleIdentifier,
                    pid: focused?.pid
                )
            } else {
                targetScope = .allWindows
            }
        case .showAppWindowsSwitcher:
            let focused = windowTracker.focusedWindowID.flatMap { windowTracker.window(for: $0) }
                ?? windowTracker.windows.first(where: \.isFocused)
                ?? windowTracker.windows.first
            targetScope = .appWindows(
                bundleIdentifier: focused?.bundleIdentifier,
                pid: focused?.pid
            )
        default:
            return false
        }

        let openInteractive = resolvedHold.isEmpty || keepOpenAfterRelease
        if !isShowing {
            return show(scope: targetScope, backward: backward, interactive: openInteractive)
        }

        if scope != targetScope {
            return show(scope: targetScope, backward: backward, interactive: openInteractive)
        }

        stepSelection(delta: backward ? -1 : 1)
        return true
    }

    @discardableResult
    public func show(
        scope: SwitcherScope = .allWindows,
        backward: Bool = false,
        interactive: Bool = false
    ) -> Bool {
        // Red Line 4 gate: refuse to show while Mission Control / Show Desktop / Space transition is active.
        guard !desktopExposure.isExposureActive else {
            return false
        }

        let inferredAction: ShortcutAction = {
            if case .appWindows = scope { return .showAppWindowsSwitcher }
            return .showSwitcher
        }()
        if let triggerHoldModifiersProvider {
            activeHoldModifiers = triggerHoldModifiersProvider(inferredAction)
                .intersection([.command, .option, .control])
        }
        let defaultTriggerKeyCode: UInt16 = (inferredAction == .showAppWindowsSwitcher) ? 50 : 48
        let resolvedTriggerKeyCode = triggerKeyComboProvider?(inferredAction)?.keyCode ?? defaultTriggerKeyCode
        let holdModifiersSnapshot = activeHoldModifiers
        eventTapMirror.withLock { state in
            state.activeTriggerKeyCode = resolvedTriggerKeyCode
            state.isAppWindowsScope = (inferredAction == .showAppWindowsSwitcher)
            state.activeHoldModifiers = holdModifiersSnapshot
        }

        onWillShow?()
        presentationGeneration &+= 1
        wasOpenedInteractively = false
        let activeGeneration = presentationGeneration
        resources.cancelAllThumbnailTasks()
        resources.cancelAllCloseVerificationTasks()
        // Keep warm cached thumbnails across consecutive Switcher invocations to eliminate blank flash;
        // only prune thumbnails belonging to windows that no longer exist or expired past TTL.
        let liveIDs = Set(windowTracker.windows.map(\.windowID))
        pruneThumbnailCache(keepingOnly: liveIDs)
        optimisticallyClosedIDs.removeAll()

        self.scope = scope
        self.searchQuery = ""
        self.appResults = []
        self.selectedAppBundleID = nil
        self.hasPointerInteracted = false
        self.initialPointerLocationAppKit = pointerLocationProvider?()
            ?? (orderPanelsOnScreen ? NSEvent.mouseLocation : .zero)
        let shouldPinKeepOpen = keepOpenAfterRelease
        self.isKeepOpenPinned = shouldPinKeepOpen
        self.keepOpenDetector.setPinned(shouldPinKeepOpen)
        self.enteredInteractiveViaKeepOpenPin = false
        let effectiveInteractive = interactive || shouldPinKeepOpen || activeHoldModifiers.isEmpty
        self.wasOpenedInteractively = effectiveInteractive
        self.isInteractiveMode = effectiveInteractive
        if effectiveInteractive {
            self.searchFocusGeneration &+= 1
        }
        self.viewModel.hasScreenRecordingPermission = permissionCheck()
        self.isShowing = true

        rebuildItems(preserveSelection: false)

        if flattenedItems.isEmpty {
            applySelection(itemKey: nil, appBundleID: appResults.first?.bundleIdentifier)
        } else if flattenedItems.count == 1 {
            applySelection(itemKey: flattenedItems[0].selectionKey, appBundleID: nil)
        } else if backward {
            applySelection(itemKey: flattenedItems[flattenedItems.count - 1].selectionKey, appBundleID: nil)
        } else {
            applySelection(itemKey: flattenedItems[1].selectionKey, appBundleID: nil)
        }
        keyboardSelectionGeneration &+= 1

        presentPanel()
        startInputMonitoring()
        installDismissalMonitorsIfNeeded()
        refreshThumbnails(generation: activeGeneration)

        if !isInteractiveMode, !isKeepOpenPinned, !activeHoldModifiers.isEmpty {
            let liveModifiers = liveHardwareModifiersProvider?()
                ?? eventTapMirror.withLock { $0.lastObservedModifiers }
            if let liveModifiers, !liveModifiers.isSuperset(of: activeHoldModifiers) {
                let expectedGeneration = activeGeneration
                Task { @MainActor [weak self] in
                    await self?.commitQuickSwitchSelectionIfNeeded(expectedGeneration: expectedGeneration)
                }
            }
        }
        return true
    }

    public func dismiss() {
        guard isShowing || activePanel != nil else { return }
        presentationGeneration &+= 1
        wasOpenedInteractively = false
        eventTapMirror.withLock { state in
            state.activeTriggerKeyCode = nil
            state.isAppWindowsScope = false
            state.lastObservedModifiers = nil
        }
        isShowing = false
        isInteractiveMode = false
        isKeepOpenPinned = false
        enteredInteractiveViaKeepOpenPin = false
        hasPointerInteracted = false
        initialPointerLocationAppKit = .zero
        needsAttentionWindowIDs.removeAll()
        keepOpenDetector.reset()
        onDidDismiss?()
        appResults = []
        applySelection(itemKey: nil, appBundleID: nil)
        pruneThumbnailCache()
        resources.cancelAllThumbnailTasks()
        resources.cancelAllCloseVerificationTasks()
        resources.cancelFocusRetryTask()
        resources.cancelBrowserTabsTask()
        viewModel.selectedBrowserTabsState = .idle
        inputMonitor.stop()
        removeDismissalMonitors()

        if let panel = activePanel {
            panel.onDidBecomeKey = nil
            panel.onDidResignKey = nil
            activePanel = nil
            resources.setPanel(nil)
            if orderPanelsOnScreen && !OpenStageMotionPreferences.shouldReduceMotion {
                if let previousRetiring = retiringPanel {
                    retiringPanel = nil
                    resources.setRetiringPanel(nil)
                    previousRetiring.onDidBecomeKey = nil
                    previousRetiring.detachContentAndClose()
                }
                retiringPanel = panel
                resources.setRetiringPanel(panel)
                NSAnimationContext.runAnimationGroup(
                    { context in
                        context.duration = 0.12
                        context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                        panel.animator().alphaValue = 0.0
                    },
                    completionHandler: { [weak self, weak panel] in
                        Task { @MainActor [weak self, weak panel] in
                            guard let panel else { return }
                            panel.detachContentAndClose()
                            if let self, self.retiringPanel === panel {
                                self.retiringPanel = nil
                                self.resources.setRetiringPanel(nil)
                            }
                        }
                    }
                )
            } else {
                panel.detachContentAndClose()
            }
        } else {
            resources.setPanel(nil)
        }
    }

    public func teardown() {
        if let retiring = retiringPanel {
            retiringPanel = nil
            resources.setRetiringPanel(nil)
            retiring.onDidBecomeKey = nil
            retiring.detachContentAndClose()
        }
        dismiss()
        resources.setSubscriptions(tracker: nil, stage: nil)
        resources.setExposure(token: nil, provider: nil)
    }

    public func waitForPendingThumbnails() async {
        await resources.waitForAllThumbnailTasks()
    }

    public func waitForPendingCloseVerifications() async {
        await resources.waitForAllCloseVerificationTasks()
    }

    // MARK: - Modifier & Keyboard Handling

    public func handleModifierFlagsChanged(_ modifiers: ShortcutModifiers) {
        guard isShowing else { return }
        if !activeHoldModifiers.contains(.option) {
            let previousPinned = keepOpenDetector.isKeepOpenPinned
            _ = keepOpenDetector.processFlagsChanged(modifiers, timestamp: ProcessInfo.processInfo.systemUptime)
            let currentPinned = keepOpenDetector.isKeepOpenPinned
            if currentPinned != previousPinned {
                isKeepOpenPinned = currentPinned
                if currentPinned {
                    if !isInteractiveMode {
                        enteredInteractiveViaKeepOpenPin = true
                        isInteractiveMode = true
                    }
                    return
                } else if enteredInteractiveViaKeepOpenPin {
                    enteredInteractiveViaKeepOpenPin = false
                    if !keepOpenAfterRelease,
                       searchQuery.isEmpty,
                       !hasPointerInteracted,
                       !activeHoldModifiers.isEmpty,
                       modifiers.isSuperset(of: activeHoldModifiers) {
                        isInteractiveMode = false
                    }
                }
            }
        }
        guard !isInteractiveMode, !isKeepOpenPinned else { return }
        guard !activeHoldModifiers.isEmpty else { return }
        if !modifiers.isSuperset(of: activeHoldModifiers) {
            let expectedGeneration = presentationGeneration
            Task { @MainActor [weak self] in
                await self?.commitQuickSwitchSelectionIfNeeded(expectedGeneration: expectedGeneration)
            }
        }
    }

    @discardableResult
    public func handleKeyEvent(_ event: SwitcherKeyEvent, modifiers: ShortcutModifiers = []) -> Bool {
        guard isShowing else { return false }
        keepOpenDetector.recordKeyDown()

        switch event {
        case let .tab(shift):
            let primaryMods = modifiers.intersection([.command, .option, .control])
            if isInteractiveMode,
               !activeHoldModifiers.isEmpty,
               primaryMods == activeHoldModifiers,
               (ProcessInfo.processInfo.systemUptime - lastShortcutStepUptime) < 0.05 {
                // Prevent Carbon + local monitor double-step when EventTap is unavailable.
                return true
            }
            if activeHoldModifiers.isEmpty || !modifiers.isSuperset(of: activeHoldModifiers) {
                enteredInteractiveViaKeepOpenPin = false
                isInteractiveMode = true
            }
            stepSelection(delta: shift ? -1 : 1)
            return true

        case .left:
            enteredInteractiveViaKeepOpenPin = false
            isInteractiveMode = true
            stepSelection(delta: -1)
            return true

        case .right:
            enteredInteractiveViaKeepOpenPin = false
            isInteractiveMode = true
            stepSelection(delta: 1)
            return true

        case .up:
            enteredInteractiveViaKeepOpenPin = false
            isInteractiveMode = true
            moveSelectionVertically(deltaRows: -1)
            return true

        case .down:
            enteredInteractiveViaKeepOpenPin = false
            isInteractiveMode = true
            moveSelectionVertically(deltaRows: 1)
            return true

        case .returnKey:
            Task { @MainActor [weak self] in
                await self?.commitSelection()
            }
            return true

        case .escape:
            dismiss()
            return true

        case .closeWindow:
            enteredInteractiveViaKeepOpenPin = false
            isInteractiveMode = true
            Task { @MainActor [weak self] in
                await self?.closeSelectedWindow()
            }
            return true

        case .bringHere:
            Task { @MainActor [weak self] in
                _ = await self?.bringSelectedWindowToActiveStage()
            }
            return true

        case .cycleGrouping:
            cycleGroupingMode()
            return true

        case let .jumpToStage(index):
            if searchQuery.isEmpty {
                Task { @MainActor [weak self] in
                    _ = await self?.jumpToStage(index: index)
                }
            } else {
                if !isInteractiveMode {
                    activateInteractiveSearch()
                }
                setSearchQuery(searchQuery + String(index + 1))
            }
            return true

        case .focusSearch:
            let wasInteractive = isInteractiveMode
            if !wasInteractive {
                activateInteractiveSearch()
            }
            if !wasOpenedInteractively,
               wasInteractive,
               !searchQuery.isEmpty,
               !activeHoldModifiers.isEmpty,
               modifiers.isSuperset(of: activeHoldModifiers) {
                let letter = modifiers.contains(.shift) ? "F" : "f"
                setSearchQuery(searchQuery + letter)
            } else if wasInteractive {
                scheduleInteractiveSearchFocusRetry()
            }
            return true

        case .backspace:
            if !isInteractiveMode {
                activateInteractiveSearch()
            }
            if !searchQuery.isEmpty {
                var updated = searchQuery
                updated.removeLast()
                setSearchQuery(updated)
            } else if !modifiers.contains(.command) {
                Task { @MainActor [weak self] in
                    await self?.closeSelectedWindow()
                }
            }
            return true

        case let .character(chars):
            if !isInteractiveMode {
                activateInteractiveSearch()
            }
            setSearchQuery(searchQuery + chars)
            return true
        }
    }

    // MARK: - Search, Layout, Grouping & Sort Controls

    public func activateInteractiveSearch() {
        guard isShowing else { return }
        enteredInteractiveViaKeepOpenPin = false
        isInteractiveMode = true
        searchFocusGeneration &+= 1
        if let panel = activePanel {
            panel.allowsKeyFocus = true
            if orderPanelsOnScreen {
                panel.styleMask.remove(.nonactivatingPanel)
                NSApp?.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
            }
        }
        scheduleInteractiveSearchFocusRetry()
    }

    private func scheduleInteractiveSearchFocusRetry() {
        guard isShowing, isInteractiveMode else {
            resources.cancelFocusRetryTask()
            return
        }
        if ensureSearchTextFieldFirstResponder() {
            resources.cancelFocusRetryTask()
            return
        }
        let expectedPresentationGen = presentationGeneration
        let expectedFocusGen = searchFocusGeneration
        let task = Task<Void, Never> { @MainActor [weak self] in
            for attempt in 0..<16 {
                if Task.isCancelled { return }
                if attempt > 0 {
                    try? await Task.sleep(for: .milliseconds(15))
                } else {
                    await Task.yield()
                }
                guard !Task.isCancelled,
                      let self,
                      self.isShowing,
                      self.isInteractiveMode,
                      self.presentationGeneration == expectedPresentationGen,
                      self.searchFocusGeneration == expectedFocusGen else {
                    return
                }
                if self.ensureSearchTextFieldFirstResponder() {
                    self.resources.cancelFocusRetryTask()
                    return
                }
            }
        }
        resources.setFocusRetryTask(task)
    }

    /// AppKit fallback ensuring the mounted interactive search `NSTextField` becomes first responder
    /// even when SwiftUI `@FocusState` ran before `NSHostingView` layout or key-window activation settled.
    @discardableResult
    public func ensureSearchTextFieldFirstResponder() -> Bool {
        guard !isFocusingSearchTextField else {
            return false
        }
        isFocusingSearchTextField = true
        defer { isFocusingSearchTextField = false }
        guard isShowing,
              isInteractiveMode,
              let panel = activePanel,
              panel.allowsKeyFocus else {
            return false
        }
        if let existingTextView = panel.firstResponder as? NSTextView,
           existingTextView.window === panel {
            return true
        }
        panel.contentView?.layoutSubtreeIfNeeded()
        let searchRoot = panel.glassView.glassContentContainer ?? panel.contentView
        guard let searchRoot else {
            return false
        }
        searchRoot.layoutSubtreeIfNeeded()
        panel.layoutIfNeeded()
        guard let textField = Self.findEditableSearchTextField(in: searchRoot) else {
            return false
        }
        if orderPanelsOnScreen {
            panel.styleMask.remove(.nonactivatingPanel)
            if !panel.isKeyWindow {
                NSApp?.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
            }
        }
        guard panel.makeFirstResponder(textField) else {
            return false
        }
        if let textView = panel.firstResponder as? NSTextView,
           textView.window === panel {
            Self.collapseSelectAllIfNeeded(in: textView, moveAnyCaretToEnd: false)
            return true
        }
        return false
    }

    private func handlePanelDidBecomeKey() {
        guard isShowing, isInteractiveMode else { return }
        ensureSearchTextFieldFirstResponder()
    }

    private static func findEditableSearchTextField(in root: NSView) -> NSTextField? {
        if let textField = root as? NSTextField,
           textField.isEditable,
           textField.isSelectable,
           !textField.isHiddenOrHasHiddenAncestor {
            return textField
        }
        for subview in root.subviews {
            if let found = findEditableSearchTextField(in: subview) {
                return found
            }
        }
        return nil
    }

    internal static func collapseSelectAllIfNeeded(in textView: NSTextView, moveAnyCaretToEnd: Bool) {
        guard !textView.hasMarkedText() else { return }
        let length = (textView.string as NSString).length
        guard length > 0 else { return }
        let currentSelection = textView.selectedRange()
        let isFullSelection = currentSelection.length > 0
            && currentSelection.location == 0
            && currentSelection.length == length
        if isFullSelection || (moveAnyCaretToEnd && (currentSelection.length > 0 || currentSelection.location != length)) {
            textView.setSelectedRange(NSRange(location: length, length: 0))
        }
    }

    public func setSearchQuery(_ query: String) {
        let shouldEnterInteractive = !query.isEmpty && !isInteractiveMode
        guard query != searchQuery || shouldEnterInteractive else { return }
        searchQuery = query
        if !query.isEmpty {
            enteredInteractiveViaKeepOpenPin = false
            if !isInteractiveMode {
                isInteractiveMode = true
            }
        }
        guard isShowing else { return }
        rebuildItems(preserveSelection: true)
    }

    public func setLayoutMode(_ mode: SwitcherLayoutMode) {
        layoutMode = mode
        enteredInteractiveViaKeepOpenPin = false
        isInteractiveMode = true
        if isShowing {
            presentPanel()
            refreshSelectedBrowserTabsIfNeeded()
        }
    }

    public func refreshSelectedBrowserTabsIfNeeded() {
        resources.cancelBrowserTabsTask()
        guard isShowing,
              layoutMode == .listPreview,
              let browserTabsLoader,
              let selectedID = selectedWindowID,
              let item = flattenedItems.first(where: { $0.windowID == selectedID }),
              let bundleID = item.bundleIdentifier,
              SupportedBrowser.match(bundleIdentifier: bundleID) != nil else {
            viewModel.selectedBrowserTabsState = .idle
            return
        }
        let alreadyShowingSameBrowser: Bool = {
            if case let .loaded(existing) = viewModel.selectedBrowserTabsState,
               existing.first?.bundleIdentifier == bundleID {
                return true
            }
            return false
        }()
        let generation = presentationGeneration
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard let self,
                  !Task.isCancelled,
                  self.isShowing,
                  self.presentationGeneration == generation,
                  self.selectedWindowID == selectedID else {
                return
            }
            if !alreadyShowingSameBrowser {
                self.viewModel.selectedBrowserTabsState = .loading
            }
            let state = await browserTabsLoader(bundleID)
            guard !Task.isCancelled,
                  self.isShowing,
                  self.presentationGeneration == generation,
                  self.selectedWindowID == selectedID else {
                return
            }
            self.viewModel.selectedBrowserTabsState = state
        }
        resources.setBrowserTabsTask(task)
    }

    @discardableResult
    public func activateBrowserTab(_ tab: SwitcherBrowserTabItem) async -> Bool {
        guard let onActivateBrowserTab else { return false }
        let activated = await onActivateBrowserTab(tab)
        if activated {
            dismiss()
        }
        return activated
    }

    public func setGroupingMode(_ mode: SwitcherGroupingMode) {
        groupingMode = mode
        enteredInteractiveViaKeepOpenPin = false
        isInteractiveMode = true
        guard isShowing else { return }
        rebuildItems(preserveSelection: true)
    }

    public func cycleGroupingMode() {
        let all = SwitcherGroupingMode.allCases
        let currentIdx = all.firstIndex(of: groupingMode) ?? 0
        groupingMode = all[(currentIdx + 1) % all.count]
        guard isShowing else { return }
        rebuildItems(preserveSelection: true)
    }

    public func setIncludeMinimizedWindows(_ enabled: Bool) {
        includeMinimizedWindows = enabled
        guard isShowing else { return }
        rebuildItems(preserveSelection: true)
        refreshThumbnails(generation: presentationGeneration)
    }

    public func setCurrentDisplayOnly(_ enabled: Bool) {
        currentDisplayOnly = enabled
        guard isShowing else { return }
        rebuildItems(preserveSelection: true)
        refreshThumbnails(generation: presentationGeneration)
    }

    public func setVisibleSpacesOnly(_ enabled: Bool) {
        visibleSpacesOnly = enabled
        guard isShowing else { return }
        rebuildItems(preserveSelection: true)
        refreshThumbnails(generation: presentationGeneration)
    }

    public func setBackgroundTint(_ tint: Double) {
        let clamped = tint.isFinite ? min(max(0.0, tint), 1.0) : 0.45
        backgroundTint = clamped
    }

    public func setSortOrder(_ order: SwitcherSortOrder) {
        sortOrder = order
        enteredInteractiveViaKeepOpenPin = false
        isInteractiveMode = true
        guard isShowing else { return }
        rebuildItems(preserveSelection: true)
    }

    public func setGridColumns(_ columns: Int) {
        let clamped = max(1, min(8, columns))
        gridColumns = clamped
        viewModel.gridColumns = clamped
    }

    public func setEnableLiveThumbnails(_ enabled: Bool) {
        enableLiveThumbnails = enabled
        if !enabled {
            resources.cancelAllThumbnailTasks()
            if !thumbnails.isEmpty {
                thumbnails.removeAll()
            }
        } else if isShowing {
            refreshThumbnails(generation: presentationGeneration)
        }
    }

    public func selectItem(_ key: SwitcherItemSelectionKey, interactive: Bool = true) {
        guard flattenedItems.contains(where: { $0.selectionKey == key }) else { return }
        if interactive {
            enteredInteractiveViaKeepOpenPin = false
            isInteractiveMode = true
        }
        applySelection(itemKey: key, appBundleID: nil)
    }

    public func selectItemFromHover(_ key: SwitcherItemSelectionKey) {
        guard isShowing,
              hasPointerInteracted,
              flattenedItems.contains(where: { $0.selectionKey == key }) else {
            return
        }
        applySelection(itemKey: key, appBundleID: nil)
    }

    public func selectWindow(_ windowID: WindowID, interactive: Bool = true) {
        guard let item = flattenedItems.first(where: { $0.windowID == windowID }) else { return }
        selectItem(item.selectionKey, interactive: interactive)
    }

    /// Moves Switcher focus to the hovered item when the pointer is inside the panel,
    /// without scrolling the list under the user's cursor.
    public func selectWindowFromHover(_ windowID: WindowID) {
        guard let item = flattenedItems.first(where: { $0.windowID == windowID }) else { return }
        selectItemFromHover(item.selectionKey)
    }

    public func selectApp(_ bundleIdentifier: String, interactive: Bool = true) {
        guard appResults.contains(where: { $0.bundleIdentifier == bundleIdentifier }) else { return }
        if interactive {
            enteredInteractiveViaKeepOpenPin = false
            isInteractiveMode = true
        }
        applySelection(itemKey: nil, appBundleID: bundleIdentifier)
    }

    public func selectAppFromHover(_ bundleIdentifier: String) {
        guard isShowing,
              hasPointerInteracted,
              appResults.contains(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return
        }
        applySelection(itemKey: nil, appBundleID: bundleIdentifier)
    }

    public func handleOutsideClick(globalAppKitPoint: CGPoint) {
        guard isShowing, (isInteractiveMode || isKeepOpenPinned),
              let panel = activePanel,
              !panel.frame.contains(globalAppKitPoint) else {
            return
        }
        dismiss()
    }

    public func handleAppDeactivated() {
        guard isShowing, (isInteractiveMode || isKeepOpenPinned) else { return }
        dismiss()
    }

    private func installDismissalMonitorsIfNeeded() {
        guard orderPanelsOnScreen else { return }
        var eventMonitors: [SwitcherMonitorTokenBox] = []
        var notificationObservers: [SwitcherMonitorTokenBox] = []
        if let local = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown],
            handler: { [weak self] event in
                guard let self,
                      self.isShowing,
                      (self.isInteractiveMode || self.isKeepOpenPinned),
                      let panel = self.activePanel,
                      event.window !== panel,
                      event.window?.parent !== panel,
                      !(panel.childWindows?.contains(where: { $0 === event.window }) ?? false),
                      (event.window?.level ?? .normal) < .popUpMenu,
                      event.window?.className.contains("Menu") != true,
                      event.window?.className.contains("Popover") != true,
                      !panel.frame.contains(NSEvent.mouseLocation) else {
                    return event
                }
                self.dismiss()
                return event
            }
        ) {
            eventMonitors.append(SwitcherMonitorTokenBox(token: local))
        }
        if let global = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown],
            handler: { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleOutsideClick(globalAppKitPoint: NSEvent.mouseLocation)
                }
            }
        ) {
            eventMonitors.append(SwitcherMonitorTokenBox(token: global))
        }
        let resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self,
                      ProcessInfo.processInfo.systemUptime >= self.ignoreResignDismissUntilUptime else {
                    return
                }
                self.handleAppDeactivated()
            }
        }
        notificationObservers.append(SwitcherMonitorTokenBox(token: resignObserver))
        resources.replaceDismissalMonitors(
            eventMonitors: eventMonitors,
            notificationObservers: notificationObservers
        )
    }

    private func removeDismissalMonitors() {
        resources.replaceDismissalMonitors(eventMonitors: [], notificationObservers: [])
    }

    /// Locks Switcher open (preventing modifier-release auto-dismiss) when the mouse moves
    /// inside the Switcher panel so the user can browse freely and exit via Esc or click.
    public func handlePointerMoved(globalAppKitPoint: CGPoint) {
        guard isShowing else { return }
        if let panel = activePanel, !panel.frame.contains(globalAppKitPoint) {
            return
        }
        let distance = hypot(
            globalAppKitPoint.x - initialPointerLocationAppKit.x,
            globalAppKitPoint.y - initialPointerLocationAppKit.y
        )
        guard distance >= 10.0 else { return }
        if !hasPointerInteracted {
            hasPointerInteracted = true
        }
        if !isKeepOpenPinned {
            isKeepOpenPinned = true
        }
        enteredInteractiveViaKeepOpenPin = false
        if !isInteractiveMode {
            isInteractiveMode = true
        }
    }

    public func stepSelection(delta: Int) {
        let totalCount = flattenedItems.count + appResults.count
        guard totalCount > 0 else {
            applySelection(itemKey: nil, appBundleID: nil)
            return
        }
        if appResults.isEmpty {
            let currentIdx = selectedIndex ?? 0
            let nextIdx = ((currentIdx + delta) % flattenedItems.count + flattenedItems.count) % flattenedItems.count
            applySelection(itemKey: flattenedItems[nextIdx].selectionKey, appBundleID: nil)
            keyboardSelectionGeneration &+= 1
            return
        }
        let currentIdx: Int
        if let idx = selectedIndex {
            currentIdx = idx
        } else if let appID = selectedAppBundleID,
                  let appIdx = appResults.firstIndex(where: { $0.bundleIdentifier == appID }) {
            currentIdx = flattenedItems.count + appIdx
        } else {
            currentIdx = 0
        }
        let nextIdx = ((currentIdx + delta) % totalCount + totalCount) % totalCount
        if nextIdx < flattenedItems.count {
            applySelection(itemKey: flattenedItems[nextIdx].selectionKey, appBundleID: nil)
        } else {
            applySelection(itemKey: nil, appBundleID: appResults[nextIdx - flattenedItems.count].bundleIdentifier)
        }
        keyboardSelectionGeneration &+= 1
    }

    public func moveSelectionVertically(deltaRows: Int) {
        let totalCount = flattenedItems.count + appResults.count
        guard totalCount > 0 else {
            applySelection(itemKey: nil, appBundleID: nil)
            return
        }
        guard layoutMode == .grid else {
            stepSelection(delta: deltaRows)
            return
        }

        enum GridCellTarget {
            case window(SwitcherItemSelectionKey)
            case app(String)
        }

        let windowRows = visualGridRows()
        var rows: [[GridCellTarget]] = windowRows.map { row in row.map { .window($0.selectionKey) } }
        for app in appResults {
            rows.append([.app(app.bundleIdentifier)])
        }
        guard !rows.isEmpty else { return }

        var currentRow = 0
        var currentCol = 0
        if let selectedItemKey {
            outerWindow: for (rIdx, row) in rows.enumerated() {
                for (cIdx, cell) in row.enumerated() {
                    if case let .window(key) = cell, key == selectedItemKey {
                        currentRow = rIdx
                        currentCol = cIdx
                        break outerWindow
                    }
                }
            }
        } else if let selectedWindowID {
            outerWindowByID: for (rIdx, row) in rows.enumerated() {
                for (cIdx, cell) in row.enumerated() {
                    if case let .window(key) = cell, key.windowID == selectedWindowID {
                        currentRow = rIdx
                        currentCol = cIdx
                        break outerWindowByID
                    }
                }
            }
        } else if let selectedAppBundleID {
            outerApp: for (rIdx, row) in rows.enumerated() {
                for (cIdx, cell) in row.enumerated() {
                    if case let .app(bid) = cell, bid == selectedAppBundleID {
                        currentRow = rIdx
                        currentCol = cIdx
                        break outerApp
                    }
                }
            }
        }

        let nextRow = ((currentRow + deltaRows) % rows.count + rows.count) % rows.count
        let targetRow = rows[nextRow]
        let targetCol = min(currentCol, targetRow.count - 1)
        switch targetRow[targetCol] {
        case let .window(key):
            applySelection(itemKey: key, appBundleID: nil)
        case let .app(bid):
            applySelection(itemKey: nil, appBundleID: bid)
        }
        keyboardSelectionGeneration &+= 1
    }

    private func visualGridRows() -> [[SwitcherWindowItem]] {
        let cols = max(1, gridColumns)
        let sourceGroups = groups.isEmpty
            ? [
                SwitcherStageGroup(
                    id: "all",
                    stageID: nil,
                    stageName: L10n.string("switcher.group.all_windows", fallback: "All Windows"),
                    isActiveStage: false,
                    orderIndex: 0,
                    items: flattenedItems
                )
            ]
            : groups
        var rows: [[SwitcherWindowItem]] = []
        for group in sourceGroups where !group.items.isEmpty {
            for start in stride(from: 0, to: group.items.count, by: cols) {
                let end = min(start + cols, group.items.count)
                rows.append(Array(group.items[start..<end]))
            }
        }
        return rows
    }

    // MARK: - Commit & Quick Close

    private func commitQuickSwitchSelectionIfNeeded(expectedGeneration: UInt64) async {
        guard isShowing, !isInteractiveMode, presentationGeneration == expectedGeneration else {
            return
        }
        await commitSelection()
    }

    @discardableResult
    public func commitSelection() async -> WindowID? {
        guard isShowing else { return nil }
        let targetKey = selectedItemKey
        let targetID = targetKey?.windowID ?? selectedWindowID
        let targetItem = targetKey.flatMap { key in
            flattenedItems.first(where: { $0.selectionKey == key })
        } ?? flattenedItems.first(where: { $0.windowID == targetID })
        let targetAppBundleID = selectedAppBundleID
        let targetAppItem = targetAppBundleID.flatMap { bid in
            appResults.first(where: { $0.bundleIdentifier == bid })
        }
        let resolvedStageID = targetItem?.stageID
            ?? targetKey?.stageID
            ?? targetID.flatMap { stageManager.stageContaining(windowID: $0)?.id }
        let activeStageID = stageManager.activeStageID
        dismiss()

        if targetID == nil, let targetAppItem {
            _ = await performAppLaunch(targetAppItem, targetStageID: activeStageID)
            return nil
        }

        guard let targetID else { return nil }

        if let targetStageID = resolvedStageID,
           !stageManager.isWindowCurrentlyVisibleInStage(targetID, stageID: targetStageID) {
            let scope = stageManager.recommendedWindowFocusSwitchScope(forWindowID: targetID, inStageID: targetStageID)
            let outcome = try? await stageManager.switchToStage(targetStageID, scope: scope, reason: .userAction)
            if case .deferred(.nativeSpaceTransition) = outcome {
                try? await Task.sleep(for: .milliseconds(200))
                _ = try? await stageManager.switchToStage(targetStageID, scope: scope, reason: .userAction)
            }
        }

        await onBeforeActivateWindow?(targetID, resolvedStageID)
        await stageManager.ensureWindowVisible(targetID)

        let liveAccessibility = windowAccessibility as? WindowAccessibility
        let resolvedPID = targetItem?.pid
            ?? resolvedStageID.flatMap { stageManager.stage(for: $0)?.windowRecords[targetID]?.pid }
            ?? windowTracker.window(for: targetID)?.pid
            ?? WindowAccessibility.liveWindowServerPIDLookup(targetID)

        if orderPanelsOnScreen, NSApp != nil,
           let pid = resolvedPID, pid > 0,
           let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated {
            let wasHidden = app.isHidden
            if wasHidden {
                _ = app.unhide()
            }
            await liveAccessibility?.setApplicationHidden(false, pid: pid)
            NSApp?.yieldActivation(to: app)
            _ = app.activate()
            await liveAccessibility?.setApplicationFrontmost(pid: pid)
            if wasHidden {
                try? await Task.sleep(for: .milliseconds(35))
            }
        }

        var focusSucceeded = false
        try? await windowAccessibility.raiseWindow(targetID)
        do {
            try await windowAccessibility.focusWindow(targetID)
            focusSucceeded = true
        } catch {
            focusSucceeded = false
        }

        if orderPanelsOnScreen, NSApp != nil,
           let pid = resolvedPID, pid > 0,
           let app = NSRunningApplication(processIdentifier: pid), !app.isTerminated,
           (!focusSucceeded || app.isHidden || !app.isActive) {
            if (!focusSucceeded || app.isHidden), let bundleURL = app.bundleURL {
                let openConfig = NSWorkspace.OpenConfiguration()
                openConfig.activates = true
                _ = try? await NSWorkspace.shared.openApplication(at: bundleURL, configuration: openConfig)
                try? await Task.sleep(for: .milliseconds(90))
            }
            if app.isHidden {
                _ = app.unhide()
            }
            NSApp?.yieldActivation(to: app)
            _ = app.activate()
            await liveAccessibility?.setApplicationFrontmost(pid: pid)
            if !focusSucceeded {
                var retried = false
                do {
                    try await windowAccessibility.raiseWindow(targetID)
                    try await windowAccessibility.focusWindow(targetID)
                    retried = true
                } catch {
                    retried = false
                }
                if !retried,
                   let targetStage = resolvedStageID.flatMap({ stageManager.stage(for: $0) }) {
                    let siblings = targetStage.windows.filter { wid in
                        wid != targetID && (windowTracker.window(for: wid)?.pid ?? targetStage.windowRecords[wid]?.pid) == pid
                    }
                    if let bestSibling = siblings.max(by: { lhs, rhs in
                        let lr = windowTracker.window(for: lhs)?.frame ?? targetStage.windowRecords[lhs]?.lastKnownFrame?.cgRect ?? .zero
                        let rr = windowTracker.window(for: rhs)?.frame ?? targetStage.windowRecords[rhs]?.lastKnownFrame?.cgRect ?? .zero
                        return (lr.width * lr.height) < (rr.width * rr.height)
                    }) {
                        try? await windowAccessibility.raiseWindow(bestSibling)
                        try? await windowAccessibility.focusWindow(bestSibling)
                    }
                }
            }
        }

        promoteMRU(windowID: targetID)
        return targetID
    }

    @discardableResult
    public func launchApp(_ bundleIdentifier: String) async -> Bool {
        guard let appItem = appResults.first(where: { $0.bundleIdentifier == bundleIdentifier }) else {
            return false
        }
        let targetStageID = stageManager.activeStageID
        dismiss()
        return await performAppLaunch(appItem, targetStageID: targetStageID)
    }

    private func performAppLaunch(_ appItem: SwitcherAppItem, targetStageID: StageID?) async -> Bool {
        if let onLaunchInstalledApp {
            return await onLaunchInstalledApp(appItem, targetStageID)
        }
        guard orderPanelsOnScreen else { return false }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        do {
            _ = try await NSWorkspace.shared.openApplication(at: appItem.bundleURL, configuration: config)
            return true
        } catch {
            OpenStageLog.ui.warning("Switcher failed to launch \(appItem.bundleIdentifier): \(error.localizedDescription)")
            return false
        }
    }

    public func closeSelectedWindow() async {
        guard let targetID = selectedWindowID else { return }
        await closeWindow(targetID)
    }

    public func closeWindow(_ windowID: WindowID) async {
        let nextSelectionKey = computeNextSelectionKeyAfterRemoving(windowID)
        let previousMRUIndex = mruOrder.firstIndex(of: windowID)
        let expectedGeneration = presentationGeneration

        resources.cancelThumbnailTask(for: windowID)
        resources.cancelCloseVerificationTask(for: windowID)
        thumbnails.removeValue(forKey: windowID)
        needsAttentionWindowIDs.remove(windowID)
        optimisticallyClosedIDs.insert(windowID)
        mruOrder.removeAll { $0 == windowID }

        if selectedWindowID == windowID {
            applySelection(itemKey: nextSelectionKey, appBundleID: nil)
        }
        rebuildItems(preserveSelection: true)

        do {
            try await windowAccessibility.closeWindow(windowID)
            if windowCloseVerifier != nil || orderPanelsOnScreen {
                let verifyID = UUID()
                let delay = closeVerificationDelay
                let task = Task<Void, Never> { [weak self, weak resources] in
                    defer {
                        resources?.clearCloseVerificationTaskIfMatching(id: verifyID, for: windowID)
                    }
                    try? await Task.sleep(for: delay)
                    guard !Task.isCancelled,
                          let self,
                          self.isShowing,
                          self.presentationGeneration == expectedGeneration,
                          self.optimisticallyClosedIDs.contains(windowID) else {
                        return
                    }
                    let stillOpen: Bool
                    if let verifier = self.windowCloseVerifier {
                        stillOpen = await verifier(windowID)
                    } else {
                        await (self.windowTracker as? WindowTracker)?.refreshAll()
                        let inTracker = self.windowTracker.window(for: windowID) != nil
                        let inWindowServer = WindowAccessibility.liveWindowServerPIDLookup(windowID) != nil
                        stillOpen = inTracker && inWindowServer
                    }
                    guard !Task.isCancelled,
                          stillOpen,
                          self.isShowing,
                          self.presentationGeneration == expectedGeneration else {
                        return
                    }
                    self.optimisticallyClosedIDs.remove(windowID)
                    self.needsAttentionWindowIDs.insert(windowID)
                    if !self.mruOrder.contains(windowID) {
                        if let previousMRUIndex {
                            self.mruOrder.insert(windowID, at: min(previousMRUIndex, self.mruOrder.count))
                        } else {
                            self.mruOrder.append(windowID)
                        }
                    }
                    self.rebuildItems(preserveSelection: true)
                    self.refreshThumbnails(generation: expectedGeneration)
                }
                resources.setCloseVerificationTask(task, id: verifyID, for: windowID)
            }
        } catch {
            optimisticallyClosedIDs.remove(windowID)
            if !mruOrder.contains(windowID) {
                if let previousMRUIndex {
                    mruOrder.insert(windowID, at: min(previousMRUIndex, mruOrder.count))
                } else {
                    mruOrder.append(windowID)
                }
            }
            if isShowing {
                rebuildItems(preserveSelection: true)
                refreshThumbnails(generation: presentationGeneration)
            }
        }
    }

    // MARK: - Item Building & Thumbnail Pipeline

    public func rebuildItems(preserveSelection: Bool) {
        let trackedByID = Dictionary(uniqueKeysWithValues: windowTracker.windows.map { ($0.windowID, $0) })
        let stages = stageManager.stages
        let activeStageID = stageManager.activeStageID
        viewModel.activeStageName = stageManager.activeStage?.name ?? ""

        let monitors = topologyProvider.connectedMonitors()
        let monitorByStableKey = Dictionary(monitors.map { ($0.stableKey, $0) }, uniquingKeysWith: { first, _ in first })
        let monitorByDisplayID = Dictionary(monitors.map { ($0.displayID, $0) }, uniquingKeysWith: { first, _ in first })
        let monitorOrderByKey = Dictionary(monitors.enumerated().map { ($1.stableKey, $0) }, uniquingKeysWith: { first, _ in first })
        let pointerPoint = pointerLocationProvider?() ?? (orderPanelsOnScreen ? NSEvent.mouseLocation : .zero)
        let cursorMonitor = monitors.first(where: { $0.appKitFrame.contains(pointerPoint) })
            ?? monitors.first(where: \.isMain)
            ?? monitors.first

        // Map each WindowID to all assigned Stages (deduped) and preferred single Stage metadata.
        var stagesByWindow: [WindowID: [Stage]] = [:]
        for stage in stages {
            for wid in stage.windows {
                var list = stagesByWindow[wid] ?? []
                if !list.contains(where: { $0.id == stage.id }) {
                    list.append(stage)
                    stagesByWindow[wid] = list
                }
            }
        }
        var stageMetaByWindow: [WindowID: Stage] = [:]
        for (wid, list) in stagesByWindow {
            stageMetaByWindow[wid] = list.first(where: { $0.id == activeStageID }) ?? list.first
        }

        // Collect all candidate WindowIDs (live tracked windows + stashed stage windows).
        var candidateIDs: [WindowID] = []
        var seen = Set<WindowID>()
        for window in windowTracker.windows where !optimisticallyClosedIDs.contains(window.windowID) {
            if seen.insert(window.windowID).inserted {
                candidateIDs.append(window.windowID)
            }
        }
        for stage in stages {
            for wid in stage.windows where !optimisticallyClosedIDs.contains(wid) {
                if seen.insert(wid).inserted, stage.windowRecords[wid] != nil {
                    candidateIDs.append(wid)
                }
            }
        }

        let visibleSpaceIDs: Set<WindowID>? = visibleSpacesOnly
            ? visibleSpaceWindowIDsProvider?(candidateIDs)
            : nil

        let mruRanks = Dictionary(uniqueKeysWithValues: mruOrder.enumerated().map { ($1, $0) })

        var builtItems: [SwitcherWindowItem] = []
        builtItems.reserveCapacity(candidateIDs.count)

        for wid in candidateIDs {
            if let visibleSpaceIDs, !visibleSpaceIDs.contains(wid) {
                continue
            }

            let tracked = trackedByID[wid]
            let primaryStage = stageMetaByWindow[wid]
            let primaryRecord = primaryStage?.windowRecords[wid]
            let resolvedMonitor: MonitorSnapshot? = {
                if let key = tracked?.displayStableKey, let m = monitorByStableKey[key] {
                    return m
                }
                if let did = tracked?.displayID, let m = monitorByDisplayID[did] {
                    return m
                }
                if let frame = tracked?.frame ?? primaryRecord?.lastKnownFrame?.cgRect {
                    let center = CGPoint(x: frame.midX, y: frame.midY)
                    if let m = monitors.first(where: { $0.frame.contains(center) }) {
                        return m
                    }
                }
                if let key = primaryRecord?.displayKey ?? primaryStage?.primaryDisplayKey, let m = monitorByStableKey[key] {
                    return m
                }
                return monitors.first(where: \.isMain) ?? monitors.first
            }()
            let isPinnedDisplay = resolvedMonitor?.isPinned == true
            let targetStages: [Stage?]
            if isPinnedDisplay {
                targetStages = [nil]
            } else if groupingMode == .byStage {
                let assigned = stagesByWindow[wid] ?? []
                targetStages = assigned.isEmpty ? [nil] : assigned.map { Optional($0) }
            } else {
                targetStages = [primaryStage]
            }

            for stage in targetStages {
                let record = stage?.windowRecords[wid] ?? primaryRecord

                let isMinimized = tracked?.isMinimized ?? record?.isMinimized ?? false
                if !includeMinimizedWindows && isMinimized {
                    continue
                }

                let resolvedDisplayKey = resolvedMonitor?.stableKey
                    ?? tracked?.displayStableKey
                    ?? record?.displayKey
                    ?? stage?.primaryDisplayKey
                let resolvedDisplayName = resolvedMonitor?.displayName
                    ?? L10n.string("switcher.display.unknown", fallback: "Other Display")

                if currentDisplayOnly, let cursorMonitor {
                    if let resolvedMonitor, resolvedMonitor.stableKey != cursorMonitor.stableKey {
                        continue
                    } else if resolvedMonitor == nil, let resolvedDisplayKey, resolvedDisplayKey != cursorMonitor.stableKey {
                        continue
                    }
                }

                let pid = tracked?.pid ?? record?.pid ?? 0
                let bundleID = tracked?.bundleIdentifier ?? record?.bundleIdentifier
                let resolvedAppName: String = {
                    if let name = tracked?.appName, !name.isEmpty { return name }
                    if let name = record?.appName, !name.isEmpty { return name }
                    if let bundleID, !bundleID.isEmpty { return bundleID }
                    return String(format: L10n.string("common.window_number", fallback: "Window #%u"), wid.rawValue)
                }()
                let title = tracked?.title ?? record?.title ?? ""
                let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                let isFocused = (windowTracker.focusedWindowID == wid)
                    || (tracked?.isFocused ?? false)
                    || (stage?.id == activeStageID && stage?.focusedWindowID == wid)

                // Apply SwitcherScope filter
                switch scope {
                case .allWindows:
                    break
                case let .appWindows(targetBundle, targetPID):
                    let bundleMatches = targetBundle != nil && bundleID == targetBundle
                    let pidMatches = targetPID != nil && pid == targetPID
                    guard bundleMatches || pidMatches else {
                        continue
                    }
                    if stageScopedAppWindows, let activeStageID, let owningStage = stage, owningStage.id != activeStageID {
                        continue
                    }
                }

                let stageName = stage?.name ?? L10n.string("switcher.unassigned_stage", fallback: "Unassigned")
                guard let fieldMatch = FuzzyMatcher.bestMatch(
                    query: searchQuery,
                    appName: resolvedAppName,
                    title: trimmedTitle,
                    stageName: stageName
                ) else {
                    continue
                }

                let mruRank = mruRanks[wid] ?? Int.max
                let item = SwitcherWindowItem(
                    windowID: wid,
                    pid: pid,
                    bundleIdentifier: bundleID,
                    appName: resolvedAppName,
                    title: title,
                    stageID: stage?.id,
                    stageName: stageName,
                    stageOrderIndex: stage?.orderIndex ?? Int.max,
                    isInActiveStage: stage != nil && stage?.id == activeStageID,
                    isFocused: isFocused,
                    isMinimized: isMinimized,
                    isFullscreen: tracked?.isFullscreen ?? record?.isNativeFullScreen ?? false,
                    mruRank: mruRank,
                    score: fieldMatch.score,
                    matchedTitleIndices: fieldMatch.titleMatchedIndices,
                    matchedAppIndices: fieldMatch.appMatchedIndices,
                    displayKey: resolvedDisplayKey,
                    displayName: resolvedDisplayName,
                    needsAttention: needsAttentionWindowIDs.contains(wid)
                )
                builtItems.append(item)
            }
        }

        let hasQuery = !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        let sortedComparator: (SwitcherWindowItem, SwitcherWindowItem) -> Bool = { lhs, rhs in
            if hasQuery && lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return Self.compareItems(lhs, rhs, sortOrder: self.sortOrder)
        }

        switch groupingMode {
        case .ungrouped:
            let sorted = builtItems.sorted(by: sortedComparator)
            flattenedItems = sorted
            if sorted.isEmpty {
                groups = []
            } else {
                groups = [
                    SwitcherStageGroup(
                        id: "all",
                        stageID: nil,
                        stageName: L10n.string("switcher.group.all_windows", fallback: "All Windows"),
                        isActiveStage: false,
                        orderIndex: 0,
                        items: sorted
                    )
                ]
            }

        case .byStage:
            var groupedByKey: [String: (stageID: StageID?, name: String, isActive: Bool, orderIndex: Int, items: [SwitcherWindowItem])] = [:]
            for item in builtItems {
                let key = item.stageID?.rawValue.uuidString ?? "unassigned"
                var bucket = groupedByKey[key] ?? (
                    stageID: item.stageID,
                    name: item.stageName,
                    isActive: item.isInActiveStage,
                    orderIndex: item.stageOrderIndex,
                    items: []
                )
                bucket.items.append(item)
                groupedByKey[key] = bucket
            }

            let builtGroups = groupedByKey.map { key, bucket in
                SwitcherStageGroup(
                    id: key,
                    stageID: bucket.stageID,
                    stageName: bucket.name,
                    isActiveStage: bucket.isActive,
                    orderIndex: bucket.orderIndex,
                    items: bucket.items.sorted(by: sortedComparator)
                )
            }
            .sorted { lhs, rhs in
                if hasQuery {
                    let lhsTop = lhs.items.first?.score ?? Int.min
                    let rhsTop = rhs.items.first?.score ?? Int.min
                    if lhsTop != rhsTop { return lhsTop > rhsTop }
                }
                if sortOrder == .mru {
                    if lhs.isActiveStage != rhs.isActiveStage {
                        return lhs.isActiveStage
                    }
                    let lhsRank = lhs.items.map(\.mruRank).min() ?? Int.max
                    let rhsRank = rhs.items.map(\.mruRank).min() ?? Int.max
                    if lhsRank != rhsRank { return lhsRank < rhsRank }
                }
                if lhs.orderIndex != rhs.orderIndex {
                    return lhs.orderIndex < rhs.orderIndex
                }
                return lhs.stageName.localizedCaseInsensitiveCompare(rhs.stageName) == .orderedAscending
            }

            groups = builtGroups
            flattenedItems = builtGroups.flatMap(\.items)

        case .byApp:
            var groupedByApp: [String: (name: String, items: [SwitcherWindowItem])] = [:]
            for item in builtItems {
                let rawKey = item.bundleIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let key = (rawKey?.isEmpty == false) ? "app:\(rawKey!)" : "appname:\(item.appName.lowercased())"
                var bucket = groupedByApp[key] ?? (name: item.appName, items: [])
                bucket.items.append(item)
                groupedByApp[key] = bucket
            }
            let builtGroups = groupedByApp.map { key, bucket in
                let sortedItems = bucket.items.sorted(by: sortedComparator)
                return SwitcherStageGroup(
                    id: key,
                    stageID: nil,
                    stageName: bucket.name,
                    isActiveStage: false,
                    orderIndex: sortedItems.map(\.mruRank).min() ?? Int.max,
                    items: sortedItems
                )
            }
            .sorted { lhs, rhs in
                if hasQuery {
                    let lhsTop = lhs.items.first?.score ?? Int.min
                    let rhsTop = rhs.items.first?.score ?? Int.min
                    if lhsTop != rhsTop { return lhsTop > rhsTop }
                }
                if sortOrder == .mru {
                    if lhs.orderIndex != rhs.orderIndex { return lhs.orderIndex < rhs.orderIndex }
                }
                return lhs.stageName.localizedCaseInsensitiveCompare(rhs.stageName) == .orderedAscending
            }
            groups = builtGroups
            flattenedItems = builtGroups.flatMap(\.items)

        case .byDisplay:
            var groupedByDisplay: [String: (name: String, orderIndex: Int, isActive: Bool, items: [SwitcherWindowItem])] = [:]
            for item in builtItems {
                let key = item.displayKey ?? "display:unknown"
                let name = item.displayName ?? L10n.string("switcher.display.unknown", fallback: "Other Display")
                let orderIdx = item.displayKey.flatMap { monitorOrderByKey[$0] } ?? Int.max
                let isCursorDisplay = (cursorMonitor != nil && item.displayKey == cursorMonitor?.stableKey)
                var bucket = groupedByDisplay[key] ?? (
                    name: name,
                    orderIndex: orderIdx,
                    isActive: isCursorDisplay,
                    items: []
                )
                bucket.items.append(item)
                groupedByDisplay[key] = bucket
            }
            let builtGroups = groupedByDisplay.map { key, bucket in
                SwitcherStageGroup(
                    id: "display:\(key)",
                    stageID: nil,
                    stageName: bucket.name,
                    isActiveStage: bucket.isActive,
                    orderIndex: bucket.orderIndex,
                    items: bucket.items.sorted(by: sortedComparator)
                )
            }
            .sorted { lhs, rhs in
                if hasQuery {
                    let lhsTop = lhs.items.first?.score ?? Int.min
                    let rhsTop = rhs.items.first?.score ?? Int.min
                    if lhsTop != rhsTop { return lhsTop > rhsTop }
                }
                if lhs.orderIndex != rhs.orderIndex {
                    return lhs.orderIndex < rhs.orderIndex
                }
                return lhs.stageName.localizedCaseInsensitiveCompare(rhs.stageName) == .orderedAscending
            }
            groups = builtGroups
            flattenedItems = builtGroups.flatMap(\.items)
        }

        let trimmedQuery = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        if let installedAppProvider,
           case .allWindows = scope,
           !trimmedQuery.isEmpty {
            var windowedBundleIDs = Set<String>()
            for item in flattenedItems {
                if let bid = item.bundleIdentifier?.lowercased(), !bid.isEmpty {
                    windowedBundleIDs.insert(bid)
                }
            }
            for win in windowTracker.windows {
                if let bid = win.bundleIdentifier?.lowercased(), !bid.isEmpty {
                    windowedBundleIDs.insert(bid)
                }
            }
            for stage in stages {
                for rec in stage.windowRecords.values {
                    let bid = rec.bundleIdentifier.lowercased()
                    if !bid.isEmpty {
                        windowedBundleIDs.insert(bid)
                    }
                }
            }
            windowedBundleIDs.insert("com.openstage.macos")

            appResults = installedAppProvider.installedApplications().compactMap { app in
                guard !windowedBundleIDs.contains(app.bundleIdentifier.lowercased()) else { return nil }
                guard let match = FuzzyMatcher.match(query: trimmedQuery, candidate: app.name) else { return nil }
                return SwitcherAppItem(
                    bundleIdentifier: app.bundleIdentifier,
                    name: app.name,
                    bundleURL: app.bundleURL,
                    score: match.score,
                    matchedNameIndices: match.matchedIndices
                )
            }
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }
        } else {
            appResults = []
        }

        if preserveSelection {
            if let currentKey = selectedItemKey,
               flattenedItems.contains(where: { $0.selectionKey == currentKey }) {
                applySelection(itemKey: currentKey, appBundleID: nil)
            } else if let current = selectedWindowID,
                      let matched = flattenedItems.first(where: { $0.windowID == current }) {
                applySelection(itemKey: matched.selectionKey, appBundleID: nil)
            } else if let currentApp = selectedAppBundleID,
                      appResults.contains(where: { $0.bundleIdentifier == currentApp }) {
                applySelection(itemKey: nil, appBundleID: currentApp)
            } else if let firstItem = flattenedItems.first {
                applySelection(itemKey: firstItem.selectionKey, appBundleID: nil)
            } else {
                applySelection(itemKey: nil, appBundleID: appResults.first?.bundleIdentifier)
            }
        }
    }

    private static func compareItems(
        _ lhs: SwitcherWindowItem,
        _ rhs: SwitcherWindowItem,
        sortOrder: SwitcherSortOrder
    ) -> Bool {
        switch sortOrder {
        case .mru:
            if lhs.mruRank != rhs.mruRank { return lhs.mruRank < rhs.mruRank }
            if lhs.isInActiveStage != rhs.isInActiveStage { return lhs.isInActiveStage }
            if lhs.stageOrderIndex != rhs.stageOrderIndex { return lhs.stageOrderIndex < rhs.stageOrderIndex }
            return lhs.windowID.rawValue < rhs.windowID.rawValue

        case .stageOrder:
            if lhs.stageOrderIndex != rhs.stageOrderIndex { return lhs.stageOrderIndex < rhs.stageOrderIndex }
            if lhs.mruRank != rhs.mruRank { return lhs.mruRank < rhs.mruRank }
            return lhs.windowID.rawValue < rhs.windowID.rawValue

        case .appName:
            let appCmp = lhs.appName.localizedCaseInsensitiveCompare(rhs.appName)
            if appCmp != .orderedSame { return appCmp == .orderedAscending }
            let titleCmp = lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle)
            if titleCmp != .orderedSame { return titleCmp == .orderedAscending }
            return lhs.windowID.rawValue < rhs.windowID.rawValue

        case .windowTitle:
            let titleCmp = lhs.displayTitle.localizedCaseInsensitiveCompare(rhs.displayTitle)
            if titleCmp != .orderedSame { return titleCmp == .orderedAscending }
            let appCmp = lhs.appName.localizedCaseInsensitiveCompare(rhs.appName)
            if appCmp != .orderedSame { return appCmp == .orderedAscending }
            return lhs.windowID.rawValue < rhs.windowID.rawValue
        }
    }

    private func computeNextSelectionKeyAfterRemoving(_ windowID: WindowID) -> SwitcherItemSelectionKey? {
        let startIdx = selectedIndex
            ?? flattenedItems.firstIndex(where: { $0.windowID == windowID })
        guard let idx = startIdx else {
            return selectedItemKey
        }
        if let after = flattenedItems[(idx + 1)...].first(where: { $0.windowID != windowID }) {
            return after.selectionKey
        }
        if let before = flattenedItems[..<idx].last(where: { $0.windowID != windowID }) {
            return before.selectionKey
        }
        return nil
    }

    private func nextThumbnailLRUTick() -> UInt64 {
        thumbnailLRUTick &+= 1
        return thumbnailLRUTick
    }

    private func targetThumbnailSize(for windowID: WindowID) -> CGSize {
        switch layoutMode {
        case .list:
            return CGSize(
                width: min(thumbnailMaxSize.width, 240),
                height: min(thumbnailMaxSize.height, 160)
            )
        case .grid:
            return CGSize(
                width: min(thumbnailMaxSize.width, 560),
                height: min(thumbnailMaxSize.height, 360)
            )
        case .listPreview:
            if windowID == selectedWindowID {
                return thumbnailMaxSize
            }
            return CGSize(
                width: min(thumbnailMaxSize.width, 240),
                height: min(thumbnailMaxSize.height, 160)
            )
        }
    }

    internal func pruneThumbnailCache(
        nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
        keepingOnly allowedIDs: Set<WindowID>? = nil
    ) {
        _ = nowUptime
        var nextThumbnails = thumbnails
        if let allowedIDs {
            for wid in Array(nextThumbnails.keys) where !allowedIDs.contains(wid) {
                nextThumbnails.removeValue(forKey: wid)
                thumbnailCacheMeta.removeValue(forKey: wid)
            }
        }
        thumbnailCacheMeta = thumbnailCacheMeta.filter { nextThumbnails[$0.key] != nil }

        let effectiveCap = max(Self.maxCachedThumbnailCount, flattenedItems.count)
        if nextThumbnails.count > effectiveCap {
            let sortedByOldestUse = nextThumbnails.keys.sorted { lhs, rhs in
                let lTick = thumbnailCacheMeta[lhs]?.lastUsedTick ?? 0
                let rTick = thumbnailCacheMeta[rhs]?.lastUsedTick ?? 0
                if lTick != rTick { return lTick < rTick }
                return lhs.rawValue < rhs.rawValue
            }
            let excess = nextThumbnails.count - effectiveCap
            for wid in sortedByOldestUse.prefix(excess) {
                nextThumbnails.removeValue(forKey: wid)
                thumbnailCacheMeta.removeValue(forKey: wid)
            }
        }

        if nextThumbnails.count != thumbnails.count {
            thumbnails = nextThumbnails
        }
    }

    private func scheduleSelectedThumbnailUpgrade(windowID targetID: WindowID, generation: UInt64) {
        resources.cancelSelectedThumbnailUpgradeTask()
        guard enableLiveThumbnails,
              isShowing,
              layoutMode == .listPreview,
              generation == presentationGeneration,
              selectedWindowID == targetID else {
            return
        }
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let desiredSize = targetThumbnailSize(for: targetID)
        if thumbnails[targetID] != nil,
           let meta = thumbnailCacheMeta[targetID],
           (nowUptime - meta.capturedAt) < Self.thumbnailCacheTTLSeconds,
           meta.maxSize.width >= desiredSize.width,
           meta.maxSize.height >= desiredSize.height {
            thumbnailCacheMeta[targetID]?.lastUsedTick = nextThumbnailLRUTick()
            return
        }
        let provider = thumbnailProvider
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(90))
            guard !Task.isCancelled,
                  let self,
                  self.enableLiveThumbnails,
                  self.isShowing,
                  self.layoutMode == .listPreview,
                  self.presentationGeneration == generation,
                  self.selectedWindowID == targetID else {
                return
            }
            let image = await provider.captureThumbnail(windowID: targetID, maxSize: desiredSize)
            guard !Task.isCancelled,
                  self.enableLiveThumbnails,
                  self.isShowing,
                  self.presentationGeneration == generation else {
                return
            }
            self.applyCapturedThumbnail(
                image,
                for: targetID,
                captureSize: desiredSize,
                generation: generation,
                taskID: UUID()
            )
        }
        resources.setSelectedThumbnailUpgradeTask(task)
    }

    private func refreshThumbnails(generation: UInt64) {
        guard enableLiveThumbnails,
              isShowing,
              generation == presentationGeneration else {
            resources.cancelAllThumbnailTasks()
            if !thumbnails.isEmpty {
                thumbnails.removeAll()
            }
            thumbnailCacheMeta.removeAll()
            return
        }
        let validIDs = Set(flattenedItems.map(\.windowID))
        let nowUptime = ProcessInfo.processInfo.systemUptime
        pruneThumbnailCache(nowUptime: nowUptime, keepingOnly: validIDs)

        var orderedWindowIDs: [WindowID] = []
        var seenIDs: Set<WindowID> = []
        if let selected = selectedWindowID, validIDs.contains(selected), seenIDs.insert(selected).inserted {
            orderedWindowIDs.append(selected)
        }
        for item in flattenedItems where seenIDs.insert(item.windowID).inserted {
            orderedWindowIDs.append(item.windowID)
        }

        var pendingCaptures: [(windowID: WindowID, maxSize: CGSize)] = []
        for wid in orderedWindowIDs {
            if resources.hasThumbnailTask(for: wid) {
                continue
            }
            let desiredSize = targetThumbnailSize(for: wid)
            if thumbnails[wid] != nil, let meta = thumbnailCacheMeta[wid] {
                let isFresh = (nowUptime - meta.capturedAt) < Self.thumbnailCacheTTLSeconds
                let hasSufficientSize = meta.maxSize.width >= desiredSize.width
                    && meta.maxSize.height >= desiredSize.height
                if isFresh && hasSufficientSize {
                    thumbnailCacheMeta[wid]?.lastUsedTick = nextThumbnailLRUTick()
                    continue
                }
            }
            pendingCaptures.append((wid, desiredSize))
        }

        guard !pendingCaptures.isEmpty else {
            return
        }

        let provider = thumbnailProvider
        let batchID = UUID()
        let batchTask = Task<Void, Never> { @MainActor [weak self, weak resources] in
            defer {
                resources?.clearThumbnailBatchTaskIfMatching(id: batchID)
            }
            await withTaskGroup(of: (WindowID, CGSize, CGImage?).self) { group in
                var nextIndex = 0
                let initialLimit = min(Self.maxConcurrentThumbnailCaptures, pendingCaptures.count)
                while nextIndex < initialLimit {
                    let target = pendingCaptures[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        guard !Task.isCancelled else { return (target.windowID, target.maxSize, nil) }
                        let image = await provider.captureThumbnail(windowID: target.windowID, maxSize: target.maxSize)
                        return (target.windowID, target.maxSize, image)
                    }
                }

                while let (wid, captureSize, image) = await group.next() {
                    guard !Task.isCancelled,
                          let self,
                          self.enableLiveThumbnails,
                          self.isShowing,
                          self.presentationGeneration == generation else {
                        group.cancelAll()
                        return
                    }
                    self.applyCapturedThumbnail(
                        image,
                        for: wid,
                        captureSize: captureSize,
                        generation: generation,
                        taskID: batchID
                    )
                    if nextIndex < pendingCaptures.count {
                        let target = pendingCaptures[nextIndex]
                        nextIndex += 1
                        group.addTask {
                            guard !Task.isCancelled else { return (target.windowID, target.maxSize, nil) }
                            let nextImage = await provider.captureThumbnail(windowID: target.windowID, maxSize: target.maxSize)
                            return (target.windowID, target.maxSize, nextImage)
                        }
                    }
                }
            }
        }
        resources.setThumbnailBatchTask(batchTask, id: batchID)
    }

    private func applyCapturedThumbnail(
        _ image: CGImage?,
        for windowID: WindowID,
        captureSize: CGSize,
        generation: UInt64,
        taskID: UUID
    ) {
        resources.clearThumbnailTaskIfMatching(id: taskID, for: windowID)
        guard isShowing,
              generation == presentationGeneration,
              !optimisticallyClosedIDs.contains(windowID),
              flattenedItems.contains(where: { $0.windowID == windowID }) else {
            return
        }
        if let image {
            thumbnails[windowID] = image
            thumbnailCacheMeta[windowID] = CachedThumbnailEntry(
                capturedAt: ProcessInfo.processInfo.systemUptime,
                maxSize: captureSize,
                lastUsedTick: nextThumbnailLRUTick()
            )
            pruneThumbnailCache()
        }
    }

    // MARK: - MRU & Subscriptions

    private func seedInitialMRU() {
        var initial: [WindowID] = []
        if let focused = windowTracker.focusedWindowID {
            initial.append(focused)
        }
        if let stageFocused = stageManager.activeStage?.focusedWindowID {
            initial.append(stageFocused)
        }
        if let activeZ = stageManager.activeStage?.zOrderWindowIDs {
            initial.append(contentsOf: activeZ.reversed())
        }
        for stage in stageManager.stages where stage.id != stageManager.activeStageID {
            if let f = stage.focusedWindowID { initial.append(f) }
            initial.append(contentsOf: stage.zOrderWindowIDs.reversed())
        }
        initial.append(contentsOf: windowTracker.windows.map(\.windowID))

        var seen = Set<WindowID>()
        mruOrder = initial.filter { seen.insert($0).inserted }
    }

    private func promoteMRU(windowID: WindowID) {
        mruOrder.removeAll { $0 == windowID }
        mruOrder.insert(windowID, at: 0)
    }

    private func installSubscriptions() {
        let trackerCancellable = Self.subscribeTrackerEvents(
            publisher: windowTracker.eventsPublisher,
            controller: self
        )
        let stageCancellable = Self.subscribeStageEvents(
            publisher: stageManager.eventsPublisher,
            controller: self
        )
        resources.setSubscriptions(tracker: trackerCancellable, stage: stageCancellable)

        let exposureToken = Self.subscribeExposure(
            provider: desktopExposure,
            controller: self
        )
        resources.setExposure(token: exposureToken, provider: desktopExposure)
    }

    private nonisolated static func subscribeTrackerEvents(
        publisher: AnyPublisher<WindowInventoryEvent, Never>,
        controller: SwitcherController
    ) -> AnyCancellable {
        publisher.sink { [weak controller] event in
            Task { @MainActor [weak controller] in
                controller?.handleWindowInventoryEvent(event)
            }
        }
    }

    private nonisolated static func subscribeStageEvents(
        publisher: AnyPublisher<StageManagerEvent, Never>,
        controller: SwitcherController
    ) -> AnyCancellable {
        publisher.sink { [weak controller] event in
            Task { @MainActor [weak controller] in
                controller?.handleStageManagerEvent(event)
            }
        }
    }

    private nonisolated static func subscribeExposure(
        provider: any DesktopExposureProviding,
        controller: SwitcherController
    ) -> UUID {
        provider.addObserver { [weak controller] isActive in
            guard isActive else { return }
            Task { @MainActor [weak controller] in
                controller?.dismiss()
            }
        }
    }

    private func handleWindowInventoryEvent(_ event: WindowInventoryEvent) {
        switch event {
        case let .focusedWindowChanged(wid):
            if let wid {
                promoteMRU(windowID: wid)
            }
        case let .windowAdded(window):
            optimisticallyClosedIDs.remove(window.windowID)
            if window.isFocused {
                promoteMRU(windowID: window.windowID)
            } else if !mruOrder.contains(window.windowID) {
                mruOrder.append(window.windowID)
            }
        case let .windowUpdated(window):
            if window.isFocused {
                promoteMRU(windowID: window.windowID)
            }
        case let .windowClosed(window):
            mruOrder.removeAll { $0 == window.windowID }
            optimisticallyClosedIDs.remove(window.windowID)
            needsAttentionWindowIDs.remove(window.windowID)
            resources.cancelCloseVerificationTask(for: window.windowID)
            resources.cancelThumbnailTask(for: window.windowID)
            thumbnails.removeValue(forKey: window.windowID)
            thumbnailCacheMeta.removeValue(forKey: window.windowID)
            if selectedWindowID == window.windowID {
                applySelection(itemKey: computeNextSelectionKeyAfterRemoving(window.windowID), appBundleID: nil)
            }
        case let .snapshotUpdated(windows):
            let liveIDs = Set(windows.map(\.windowID))
            let activeStageIDs: Set<StageID> = {
                var ids = Set(stageManager.activeStageIDByDisplay.values)
                if let activeID = stageManager.activeStageID {
                    ids.insert(activeID)
                }
                return ids
            }()
            let stashedStageIDs = Set(
                stageManager.stages
                    .filter { !activeStageIDs.contains($0.id) }
                    .flatMap { stage in
                        stage.windows.filter { stage.windowRecords[$0] != nil }
                    }
            )
            let validKnownIDs = liveIDs.union(stashedStageIDs)
            optimisticallyClosedIDs = optimisticallyClosedIDs
                .intersection(validKnownIDs)
                .subtracting(needsAttentionWindowIDs)
            needsAttentionWindowIDs = needsAttentionWindowIDs.intersection(validKnownIDs)
            mruOrder = mruOrder.filter { validKnownIDs.contains($0) }
            for window in windows where window.isFocused {
                promoteMRU(windowID: window.windowID)
            }
            var seenMRU = Set(mruOrder)
            for window in windows where seenMRU.insert(window.windowID).inserted {
                mruOrder.append(window.windowID)
            }
            if let current = selectedWindowID, !validKnownIDs.contains(current) {
                applySelection(itemKey: computeNextSelectionKeyAfterRemoving(current), appBundleID: nil)
            }
        }

        if isShowing {
            rebuildItems(preserveSelection: true)
            refreshThumbnails(generation: presentationGeneration)
        }
    }

    private func handleStageManagerEvent(_ event: StageManagerEvent) {
        switch event {
        case let .stageSwitched(summary):
            if let focused = summary.focusedWindowID {
                promoteMRU(windowID: focused)
            }
        case .stagesUpdated, .windowMoved, .stageModeChanged, .switchDeferred, .windowStageAssignmentsChanged:
            break
        }

        if isShowing {
            rebuildItems(preserveSelection: true)
            refreshThumbnails(generation: presentationGeneration)
        }
    }

    // MARK: - Panel Presentation & Input Monitors

    private func presentPanel() {
        let monitors = topologyProvider.connectedMonitors()
        let pointerPoint = pointerLocationProvider?() ?? (orderPanelsOnScreen ? NSEvent.mouseLocation : nil)
        let activeMonitor = pointerPoint.flatMap { point in
            monitors.first(where: { $0.appKitFrame.contains(point) })
                ?? monitors.first(where: { $0.appKitVisibleFrame.contains(point) })
        }
            ?? monitors.first(where: \.isMain)
            ?? monitors.first
        let visibleFrame = activeMonitor?.appKitVisibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 876)

        let maxWidth: CGFloat = (layoutMode == .listPreview) ? 1080 : 920
        let maxHeight: CGFloat = (layoutMode == .listPreview) ? 700 : 640
        let widthRatio: CGFloat = (layoutMode == .listPreview) ? 0.72 : 0.62
        let heightRatio: CGFloat = (layoutMode == .listPreview) ? 0.68 : 0.60
        let desiredWidth = min(max(580, visibleFrame.width * widthRatio), maxWidth)
        let desiredHeight = min(max(380, visibleFrame.height * heightRatio), maxHeight)
        let desiredRect = CGRect(
            x: visibleFrame.midX - desiredWidth / 2.0,
            y: visibleFrame.midY - desiredHeight / 2.0,
            width: desiredWidth,
            height: desiredHeight
        )
        let panelRect = LayoutGeometry.clampRect(desiredRect, within: visibleFrame)

        if let retiring = retiringPanel {
            retiringPanel = nil
            resources.setRetiringPanel(nil)
            retiring.onDidBecomeKey = nil
            retiring.onDidResignKey = nil
            retiring.detachContentAndClose()
        }

        let panel: SwitcherPanel
        let isFreshPanel: Bool
        if let existing = activePanel {
            isFreshPanel = false
            panel = existing
            panel.level = .popUpMenu
            panel.allowsKeyFocus = isInteractiveMode
            if orderPanelsOnScreen {
                if isInteractiveMode {
                    panel.styleMask.remove(.nonactivatingPanel)
                } else {
                    panel.styleMask.insert(.nonactivatingPanel)
                }
            }
            panel.setFrame(panelRect, display: orderPanelsOnScreen)
        } else {
            isFreshPanel = true
            let created = SwitcherPanel(
                contentRect: panelRect,
                cornerRadius: ObsidianTheme.panelCornerRadius,
                glassStyle: .hud,
                tintColor: ObsidianTheme.panelTintNSColor,
                forceVisualEffectFallback: forceVisualEffectFallback
            )
            created.isReleasedWhenClosed = false
            created.ignoresMouseEvents = false
            created.level = .popUpMenu
            created.collectionBehavior.insert(.fullScreenAuxiliary)
            created.allowsKeyFocus = isInteractiveMode
            created.onDidBecomeKey = { [weak self] in
                self?.handlePanelDidBecomeKey()
            }
            created.onDidResignKey = { [weak self] in
                guard let self,
                      self.orderPanelsOnScreen,
                      ProcessInfo.processInfo.systemUptime >= self.ignoreResignDismissUntilUptime else {
                    return
                }
                self.handleAppDeactivated()
            }
            if orderPanelsOnScreen && isInteractiveMode {
                created.styleMask.remove(.nonactivatingPanel)
            }
            let hostingView = NSHostingView(
                rootView: SwitcherView(viewModel: viewModel)
                    .environment(\.openStageForceVisualEffectFallback, forceVisualEffectFallback)
            )
            hostingView.sizingOptions = []
            created.setGlassContent(hostingView)
            activePanel = created
            resources.setPanel(created)
            panel = created
        }

        if orderPanelsOnScreen {
            if isInteractiveMode {
                ignoreResignDismissUntilUptime = ProcessInfo.processInfo.systemUptime + 0.15
            }
            if isFreshPanel {
                let reduceMotion = OpenStageMotionPreferences.shouldReduceMotion
                panel.alphaValue = reduceMotion ? 1.0 : 0.0
                if isInteractiveMode {
                    NSApp?.activate(ignoringOtherApps: true)
                    panel.makeKeyAndOrderFront(nil)
                    scheduleInteractiveSearchFocusRetry()
                } else {
                    panel.orderFrontRegardless()
                }
                if !reduceMotion {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.14
                        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        panel.animator().alphaValue = 1.0
                    }
                }
            } else {
                panel.alphaValue = 1.0
                if isInteractiveMode {
                    NSApp?.activate(ignoringOtherApps: true)
                    panel.makeKeyAndOrderFront(nil)
                    scheduleInteractiveSearchFocusRetry()
                } else {
                    panel.orderFrontRegardless()
                }
            }
        }
    }

    private func startInputMonitoring() {
        inputMonitor.start(
            onFlagsChanged: { [weak self] mods in
                self?.handleModifierFlagsChanged(mods)
            },
            onKeyDown: { [weak self] keyEvent, mods in
                self?.handleKeyEvent(keyEvent, modifiers: mods) ?? false
            }
        )
    }
}
