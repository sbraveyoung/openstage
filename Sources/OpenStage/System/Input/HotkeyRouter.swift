@preconcurrency import Carbon.HIToolbox
import CoreGraphics
import Foundation
import os

/// Central keyboard and hotkey router bridging `CarbonHotKeyRegistering`, `EventTapManaging`,
/// `SymbolicHotKeyGuarding`, `MagicKeyManager`, and `ShortcutSuperkey` to `ActionDispatching`
/// across all 68 `ShortcutAction` cases.
public final class HotkeyRouter: @unchecked Sendable {
    private enum DispatchChannel: Equatable {
        case carbon
        case eventTap
        case magicKey
        case superkey
        case optionStageDigit
    }

    private enum DispatchTarget: Hashable {
        case action(ShortcutAction)
        case extendedOptionStageDigit(stageIndex: Int, moveFocusedWindow: Bool)
        case bentoPreset(UUID)
        case savedWorkspace(UUID)
        case tabStackOverview
    }

    private struct MouseTriggerKey: Hashable, Sendable {
        let buttonNumber: Int
        let modifiers: ShortcutModifiers
    }

    private struct State {
        var isStarted: Bool = false
        var isRecordingShortcut: Bool = false
        var isSwitcherInterceptionEnabled: Bool = false
        var preset: ShortcutPreset
        var comboToAction: [ShortcutKeyCombo: ShortcutAction] = [:]
        var actionToCombo: [ShortcutAction: ShortcutKeyCombo] = [:]
        var mouseTriggerToAction: [MouseTriggerKey: ShortcutAction] = [:]
        var actionToMouseBinding: [ShortcutAction: MouseButtonBinding] = [:]
        var bentoHotkeysByPresetID: [UUID: ShortcutKeyCombo] = [:]
        var comboToBentoPresetIDs: [ShortcutKeyCombo: [UUID]] = [:]
        var savedWorkspaceHotkeysByID: [UUID: ShortcutKeyCombo] = [:]
        var comboToSavedWorkspaceIDs: [ShortcutKeyCombo: [UUID]] = [:]
        var tabStackOverviewHotkey: ShortcutKeyCombo?
        var tabStackOverviewCarbonID: UInt32?
        var carbonIDToTarget: [UInt32: DispatchTarget] = [:]
        var actionToCarbonID: [ShortcutAction: UInt32] = [:]
        var bentoPresetToCarbonID: [UUID: UInt32] = [:]
        var savedWorkspaceToCarbonID: [UUID: UInt32] = [:]
        var nextCarbonID: UInt32 = 1
        var carbonEpoch: UInt64 = 0
        var recentDispatches: [DispatchTarget: (channel: DispatchChannel, uptimeNs: UInt64, isLiveEvent: Bool)] = [:]
        var optionStageDigitHandler: (@Sendable (_ stageIndex: Int, _ moveFocusedWindow: Bool) -> Void)?
        var bentoPresetHandler: (@Sendable (_ presetID: UUID) -> Void)?
        var savedWorkspaceHandler: (@Sendable (_ setupID: UUID) -> Void)?
        var tabStackOverviewHandler: (@Sendable () -> Void)?
        var singleKeyTextInputSuppressionCheck: (@Sendable () -> Bool)?
        var preFilterHandler: (@Sendable (EventTapEventSnapshot) -> EventTapDisposition)?
    }

    private let carbonManager: any CarbonHotKeyRegistering
    private let eventTapManager: any EventTapManaging
    private let symbolicHotKeyGuard: any SymbolicHotKeyGuarding
    private let magicKeyManager: MagicKeyManager
    private let superkey: ShortcutSuperkey
    private let actionDispatcher: any ActionDispatching
    private let lock: OSAllocatedUnfairLock<State>
    /// Serializes Carbon registration/unregistration operations.
    /// Lock ordering invariant: always acquire `carbonMutationLock` before `lock` (never `lock` -> `carbonMutationLock`).
    private let carbonMutationLock = NSLock()

    public init(
        preset: ShortcutPreset = ShortcutPreset.builtIn(.openStageDefault),
        carbonManager: any CarbonHotKeyRegistering = CarbonHotKeyManager(),
        eventTapManager: any EventTapManaging = EventTapThread(),
        symbolicHotKeyGuard: any SymbolicHotKeyGuarding = SymbolicHotKeyGuard(),
        magicKeyManager: MagicKeyManager = MagicKeyManager(),
        superkey: ShortcutSuperkey? = nil,
        actionDispatcher: any ActionDispatching
    ) {
        self.carbonManager = carbonManager
        self.eventTapManager = eventTapManager
        self.symbolicHotKeyGuard = symbolicHotKeyGuard
        self.magicKeyManager = magicKeyManager
        let resolvedSuperkey = superkey ?? ShortcutSuperkey(config: preset.superkey)
        resolvedSuperkey.config = preset.superkey
        self.superkey = resolvedSuperkey
        self.actionDispatcher = actionDispatcher
        var initialState = State(preset: preset)
        Self.populateLookupTables(from: preset, into: &initialState)
        self.lock = OSAllocatedUnfairLock(initialState: initialState)
    }

    deinit {
        stop()
    }

    public var isStarted: Bool {
        lock.withLock { $0.isStarted }
    }

    public var isEventTapRunning: Bool {
        eventTapManager.isRunning
    }

    /// Registers a high-priority pre-filter executed on `EventTapThread` before shortcut dispatch.
    /// Used by visible overlays (Switcher keyboard capture, SnapWheel mouse triggers & active-wheel clicks)
    /// to consume events directly inside `CGEventTap` without leaking to underlying apps.
    public func setPreFilterHandler(
        _ handler: (@Sendable (EventTapEventSnapshot) -> EventTapDisposition)?
    ) {
        lock.withLock { $0.preFilterHandler = handler }
    }

    /// Registers a handler for extended `⌥1–⌥9` / `⌥⇧1–⌥⇧9` Stage-index keystrokes that go beyond
    /// the built-in `ShortcutAction.switchToStage1..5` / `moveFocusedWindowToStage1..3` enum cases.
    public func setOptionStageDigitHandler(
        _ handler: (@Sendable (_ stageIndex: Int, _ moveFocusedWindow: Bool) -> Void)?
    ) {
        lock.withLock { $0.optionStageDigitHandler = handler }
    }

    /// Registers a handler for per-layout Bento/TabStack preset global hotkeys (#12).
    public func setBentoPresetHandler(
        _ handler: (@Sendable (_ presetID: UUID) -> Void)?
    ) {
        lock.withLock { $0.bentoPresetHandler = handler }
    }

    /// Registers a handler for Saved Workspace global hotkeys (#24).
    public func setSavedWorkspaceHandler(
        _ handler: (@Sendable (_ setupID: UUID) -> Void)?
    ) {
        lock.withLock { $0.savedWorkspaceHandler = handler }
    }

    /// Registers a handler for toggling/showing TabStack Overview.
    public func setTabStackOverviewHandler(
        _ handler: (@Sendable () -> Void)?
    ) {
        lock.withLock { $0.tabStackOverviewHandler = handler }
    }

    /// Synchronizes the optional global hotkey bound to TabStack Overview (`⌃⌥O` by default when configured).
    public func syncTabStackOverviewHotkey(_ combo: ShortcutKeyCombo?) {
        let registrationEpoch = lock.withLock { state -> UInt64? in
            state.tabStackOverviewHotkey = combo?.normalizedForMatching
            state.carbonEpoch &+= 1
            return (state.isStarted && !state.isRecordingShortcut) ? state.carbonEpoch : nil
        }
        if let registrationEpoch {
            registerCarbonBindings(expectedEpoch: registrationEpoch)
        }
    }

    /// Registers a check evaluated before dispatching unmodified single-key Saved Workspace hotkeys
    /// so typing into focused text inputs passes through unmodified.
    public func setSingleKeyTextInputSuppressionCheck(
        _ check: (@Sendable () -> Bool)?
    ) {
        lock.withLock { $0.singleKeyTextInputSuppressionCheck = check }
    }

    /// Synchronizes global hotkeys bound to Bento/TabStack layout presets (#12).
    public func syncBentoPresetHotkeys(_ entries: [(presetID: UUID, combo: ShortcutKeyCombo)]) {
        let registrationEpoch = lock.withLock { state -> UInt64? in
            state.bentoHotkeysByPresetID.removeAll()
            state.comboToBentoPresetIDs.removeAll()
            for (presetID, rawCombo) in entries {
                let combo = rawCombo.normalizedForMatching
                state.bentoHotkeysByPresetID[presetID] = combo
                var ids = state.comboToBentoPresetIDs[combo] ?? []
                if !ids.contains(presetID) {
                    ids.append(presetID)
                }
                state.comboToBentoPresetIDs[combo] = ids
            }
            state.carbonEpoch &+= 1
            return (state.isStarted && !state.isRecordingShortcut) ? state.carbonEpoch : nil
        }
        if let registrationEpoch {
            registerCarbonBindings(expectedEpoch: registrationEpoch)
        }
    }

    /// Synchronizes global hotkeys bound to Saved Workspaces (#24).
    public func syncSavedWorkspaceHotkeys(_ entries: [(setupID: UUID, combo: ShortcutKeyCombo)]) {
        let registrationEpoch = lock.withLock { state -> UInt64? in
            state.savedWorkspaceHotkeysByID.removeAll()
            state.comboToSavedWorkspaceIDs.removeAll()
            for (setupID, rawCombo) in entries {
                let combo = rawCombo.normalizedForMatching
                state.savedWorkspaceHotkeysByID[setupID] = combo
                var ids = state.comboToSavedWorkspaceIDs[combo] ?? []
                if !ids.contains(setupID) {
                    ids.append(setupID)
                }
                state.comboToSavedWorkspaceIDs[combo] = ids
            }
            state.carbonEpoch &+= 1
            return (state.isStarted && !state.isRecordingShortcut) ? state.carbonEpoch : nil
        }
        if let registrationEpoch {
            registerCarbonBindings(expectedEpoch: registrationEpoch)
        }
    }

    /// When `true`, all shortcut dispatching and switcher interception pause while `KeyRecorderView` records.
    /// Active Carbon hotkey registrations are temporarily suspended while recording so `KeyRecorderView`
    /// can intercept keystrokes for conflict detection, and restored when recording ends.
    public var isRecordingShortcut: Bool {
        get { lock.withLock { $0.isRecordingShortcut } }
        set {
            enum Transition {
                case none
                case suspendCarbon
                case restoreCarbon(UInt64)
            }
            let transition = lock.withLock { state -> Transition in
                guard state.isRecordingShortcut != newValue else { return .none }
                state.isRecordingShortcut = newValue
                state.carbonEpoch &+= 1
                guard state.isStarted else { return .none }
                if newValue {
                    state.carbonIDToTarget.removeAll()
                    state.actionToCarbonID.removeAll()
                    state.bentoPresetToCarbonID.removeAll()
                    state.savedWorkspaceToCarbonID.removeAll()
                    state.tabStackOverviewCarbonID = nil
                    return .suspendCarbon
                } else {
                    return .restoreCarbon(state.carbonEpoch)
                }
            }
            switch transition {
            case .none:
                break
            case .suspendCarbon:
                suspendAllCarbonBindingsIfInactive()
            case .restoreCarbon(let epoch):
                registerCarbonBindings(expectedEpoch: epoch)
            }
        }
    }

    public var isSwitcherInterceptionEnabled: Bool {
        lock.withLock { $0.isSwitcherInterceptionEnabled }
    }

    public var currentPreset: ShortcutPreset {
        lock.withLock { $0.preset }
    }

    /// Returns the primary hold modifiers (`⌘`, `⌥`, `⌃`) currently bound to `action`,
    /// or empty if `action` is unbound or uses an unmodified key.
    public func holdModifiers(for action: ShortcutAction) -> ShortcutModifiers {
        let systemCycle = systemWindowCycleBinding()
        return lock.withLock { state in
            let combo: ShortcutKeyCombo?
            if action == .showSwitcher || action == .showAppWindowsSwitcher {
                combo = Self.resolvedSwitcherCombo(for: action, in: state, systemWindowCycle: systemCycle)
            } else {
                combo = state.actionToCombo[action]?.normalizedForMatching
            }
            guard let combo else {
                return []
            }
            return combo.modifiers.intersection([.command, .option, .control])
        }
    }

    public func resolvedSystemWindowCycleShortcut() -> SystemWindowCycleShortcutResolver.ResolvedBinding {
        let flavor = lock.withLock { $0.preset.keyboardFlavor }
        return SystemWindowCycleShortcutResolver.resolve(using: symbolicHotKeyGuard, fallbackFlavor: flavor)
    }

    private func systemWindowCycleBinding() -> SymbolicHotKeyBinding? {
        symbolicHotKeyGuard.symbolicHotKeyBinding(.commandBacktick)
    }

    private static func resolvedSwitcherCombo(
        for action: ShortcutAction,
        in state: State,
        systemWindowCycle: SymbolicHotKeyBinding?
    ) -> ShortcutKeyCombo? {
        if let explicit = state.actionToCombo[action]?.normalizedForMatching {
            if action == .showAppWindowsSwitcher,
               SystemWindowCycleShortcutResolver.isSystemDefaultWindowCycleCombo(explicit),
               let systemWindowCycle {
                return systemWindowCycle.isEnabled ? systemWindowCycle.combo.normalizedForMatching : nil
            }
            return explicit
        }
        guard !state.preset.bindings.contains(where: { $0.action == action }) else {
            return nil
        }
        switch action {
        case .showSwitcher:
            return ShortcutKeyCombo(keyCode: UInt16(kVK_Tab), modifiers: [.command])
        case .showAppWindowsSwitcher:
            if let systemWindowCycle {
                return systemWindowCycle.isEnabled ? systemWindowCycle.combo.normalizedForMatching : nil
            }
            return SystemWindowCycleShortcutResolver.defaultSystemCombo(for: state.preset.keyboardFlavor)
        default:
            return nil
        }
    }

    /// Starts Carbon hotkey handling, optional `CGEventTap` interception, and symbolic hotkey guards.
    public func start(
        enableEventTap: Bool = true,
        interceptSwitcherHotKeys: Bool = false
    ) throws {
        carbonManager.setHandler { [weak self] hotKeyID in
            self?.handleCarbonHotKey(id: hotKeyID)
        }

        let (isRecording, startEpoch) = lock.withLock { state -> (Bool, UInt64) in
            state.isStarted = true
            state.isSwitcherInterceptionEnabled = interceptSwitcherHotKeys
            state.carbonEpoch &+= 1
            return (state.isRecordingShortcut, state.carbonEpoch)
        }

        if !isRecording {
            registerCarbonBindings(expectedEpoch: startEpoch)
        }

        if enableEventTap && !eventTapManager.isRunning {
            do {
                try eventTapManager.start(eventMask: EventTapThread.defaultEventMask) { [weak self] snapshot in
                    self?.handleEventTapSnapshot(snapshot) ?? .passThrough
                }
            } catch {
                lock.withLock { state in
                    state.isStarted = false
                    state.isSwitcherInterceptionEnabled = false
                    state.carbonEpoch &+= 1
                    state.carbonIDToTarget.removeAll()
                    state.actionToCarbonID.removeAll()
                    state.bentoPresetToCarbonID.removeAll()
                    state.savedWorkspaceToCarbonID.removeAll()
                    state.tabStackOverviewCarbonID = nil
                }
                suspendAllCarbonBindingsIfInactive()
                throw error
            }
        }

        syncSymbolicHotKeyGuard()

        OpenStageLog.input.info("HotkeyRouter started (eventTap=\(enableEventTap), switcherInterception=\(interceptSwitcherHotKeys)).")
    }

    /// Stops all hotkey registrations, stops the event tap, and unconditionally restores suppressed symbolic hotkeys.
    public func stop() {
        let wasStarted = lock.withLock { state -> Bool in
            let previous = state.isStarted
            state.isStarted = false
            state.isSwitcherInterceptionEnabled = false
            state.carbonEpoch &+= 1
            state.carbonIDToTarget.removeAll()
            state.actionToCarbonID.removeAll()
            state.bentoPresetToCarbonID.removeAll()
            state.savedWorkspaceToCarbonID.removeAll()
            state.tabStackOverviewCarbonID = nil
            return previous
        }

        suspendAllCarbonBindingsIfInactive()
        if eventTapManager.isRunning {
            eventTapManager.stop()
        }
        symbolicHotKeyGuard.restoreAll()

        if wasStarted {
            OpenStageLog.input.info("HotkeyRouter stopped and symbolic hotkeys restored.")
        }
    }

    /// Enables or disables `⌘Tab` / `⌘\`` switcher interception at runtime, acquiring or restoring `SymbolicHotKeyGuard`.
    public func setSwitcherInterceptionEnabled(_ enabled: Bool) {
        let started = lock.withLock { state -> Bool in
            state.isSwitcherInterceptionEnabled = enabled
            return state.isStarted
        }

        guard started else { return }
        syncSymbolicHotKeyGuard()
    }

    /// Synchronizes `SymbolicHotKeyGuard` with the active `.showSwitcher` / `.showAppWindowsSwitcher` bindings
    /// and `isSwitcherInterceptionEnabled`, immediately restoring any system hotkeys no longer shadowed.
    public func syncSymbolicHotKeyGuard() {
        let tapRunning = eventTapManager.isRunning
        let systemCycle = systemWindowCycleBinding()
        let needed: Set<SymbolicHotKeyID> = lock.withLock { state in
            guard state.isStarted, tapRunning, state.isSwitcherInterceptionEnabled else {
                return []
            }
            var ids: Set<SymbolicHotKeyID> = []
            if Self.isSystemCmdTabCombo(Self.resolvedSwitcherCombo(for: .showSwitcher, in: state, systemWindowCycle: systemCycle)) {
                ids.insert(.commandTabForward)
                ids.insert(.commandTabBackward)
            }
            if Self.isSystemWindowCycleCombo(
                Self.resolvedSwitcherCombo(for: .showAppWindowsSwitcher, in: state, systemWindowCycle: systemCycle),
                systemWindowCycle: systemCycle
            ) {
                ids.insert(.commandBacktick)
            }
            return ids
        }
        let toRestore = Self.guardedSwitcherSymbolicIDs.subtracting(needed)
        if !toRestore.isEmpty {
            symbolicHotKeyGuard.restore(toRestore)
        }
        if !needed.isEmpty {
            _ = symbolicHotKeyGuard.suppress(needed)
        }
    }

    /// Applies a full `ShortcutPreset`, refreshing superkey config, lookup maps, Carbon registrations, and symbolic guard.
    public func applyPreset(_ preset: ShortcutPreset) {
        let registrationEpoch = lock.withLock { state -> UInt64? in
            state.preset = preset
            Self.populateLookupTables(from: preset, into: &state)
            superkey.config = preset.superkey
            state.carbonEpoch &+= 1
            return (state.isStarted && !state.isRecordingShortcut) ? state.carbonEpoch : nil
        }

        if let registrationEpoch {
            registerCarbonBindings(expectedEpoch: registrationEpoch)
        }
        syncSymbolicHotKeyGuard()
    }

    /// Binds a `ShortcutKeyCombo` to a `ShortcutAction`, optionally replacing any conflicting binding.
    public func bind(
        _ combo: ShortcutKeyCombo,
        to action: ShortcutAction,
        replaceExistingConflict: Bool = true
    ) {
        let registrationEpoch = lock.withLock { state -> UInt64? in
            if replaceExistingConflict, let conflictingAction = state.comboToAction[combo], conflictingAction != action {
                state.comboToAction.removeValue(forKey: combo)
                state.actionToCombo.removeValue(forKey: conflictingAction)
                if let idx = state.preset.bindings.firstIndex(where: { $0.action == conflictingAction }) {
                    state.preset.bindings[idx].combo = nil
                    state.preset.bindings[idx].isEnabled = false
                }
            }

            if let previousCombo = state.actionToCombo[action] {
                state.comboToAction.removeValue(forKey: previousCombo)
            }

            state.comboToAction[combo] = action
            state.actionToCombo[action] = combo
            if let idx = state.preset.bindings.firstIndex(where: { $0.action == action }) {
                state.preset.bindings[idx].combo = combo
                state.preset.bindings[idx].isEnabled = true
            } else {
                state.preset.bindings.append(ShortcutBinding(action: action, combo: combo, isEnabled: true))
            }
            state.carbonEpoch &+= 1
            return (state.isStarted && !state.isRecordingShortcut) ? state.carbonEpoch : nil
        }

        if let registrationEpoch {
            registerCarbonBindings(expectedEpoch: registrationEpoch)
        }
        syncSymbolicHotKeyGuard()
    }

    /// Unbinds the specified `ShortcutAction`.
    public func unbind(_ action: ShortcutAction) {
        let (started, removedID) = lock.withLock { state -> (Bool, UInt32?) in
            if let oldCombo = state.actionToCombo.removeValue(forKey: action) {
                state.comboToAction.removeValue(forKey: oldCombo)
            }
            if let idx = state.preset.bindings.firstIndex(where: { $0.action == action }) {
                state.preset.bindings[idx].combo = nil
                state.preset.bindings[idx].isEnabled = false
            } else {
                state.preset.bindings.append(ShortcutBinding(action: action, combo: nil, isEnabled: false))
            }
            let carbonID = state.actionToCarbonID.removeValue(forKey: action)
            if let carbonID {
                state.carbonIDToTarget.removeValue(forKey: carbonID)
            }
            return (state.isStarted, carbonID)
        }

        if started, let removedID {
            carbonMutationLock.lock()
            carbonManager.unregister(id: removedID)
            carbonMutationLock.unlock()
        }
        syncSymbolicHotKeyGuard()
    }

    /// Binds a mouse button + modifiers to a `ShortcutAction`, optionally replacing any conflicting binding.
    public func bindMouseButton(
        buttonNumber: Int,
        modifiers: ShortcutModifiers = [],
        to action: ShortcutAction,
        replaceExistingConflict: Bool = true
    ) {
        let triggerKey = MouseTriggerKey(buttonNumber: buttonNumber, modifiers: modifiers.canonicalized)
        lock.withLock { state in
            if replaceExistingConflict,
               let conflictingAction = state.mouseTriggerToAction[triggerKey],
               conflictingAction != action {
                state.mouseTriggerToAction.removeValue(forKey: triggerKey)
                state.actionToMouseBinding.removeValue(forKey: conflictingAction)
                state.preset.mouseBindings.removeAll { $0.action == conflictingAction }
            }
            if let old = state.actionToMouseBinding.removeValue(forKey: action) {
                let oldKey = MouseTriggerKey(buttonNumber: old.buttonNumber, modifiers: old.modifiers.canonicalized)
                state.mouseTriggerToAction.removeValue(forKey: oldKey)
            }
            let binding = MouseButtonBinding(
                buttonNumber: buttonNumber,
                modifiers: modifiers.canonicalized,
                action: action,
                isEnabled: true
            )
            state.mouseTriggerToAction[triggerKey] = action
            state.actionToMouseBinding[action] = binding
            state.preset.mouseBindings.removeAll { $0.action == action }
            state.preset.mouseBindings.append(binding)
        }
    }

    /// Unbinds any mouse button trigger associated with `action`.
    public func unbindMouseButton(for action: ShortcutAction) {
        lock.withLock { state in
            if let old = state.actionToMouseBinding.removeValue(forKey: action) {
                let oldKey = MouseTriggerKey(buttonNumber: old.buttonNumber, modifiers: old.modifiers.canonicalized)
                state.mouseTriggerToAction.removeValue(forKey: oldKey)
            }
            state.preset.mouseBindings.removeAll { $0.action == action }
        }
    }

    /// Returns a conflict description if a mouse button + modifiers collides with another action.
    public func mouseConflictDescription(
        buttonNumber: Int,
        modifiers: ShortcutModifiers,
        excluding excludingAction: ShortcutAction? = nil
    ) -> String? {
        let key = MouseTriggerKey(buttonNumber: buttonNumber, modifiers: modifiers.canonicalized)
        return lock.withLock { state in
            guard let existing = state.mouseTriggerToAction[key], existing != excludingAction else {
                return nil
            }
            return "Already assigned to \(existing.displayTitle)"
        }
    }

    /// Returns existing actions bound to `combo` (excluding `excludingAction`).
    public func conflictingActions(
        for combo: ShortcutKeyCombo,
        excluding excludingAction: ShortcutAction? = nil
    ) -> [ShortcutAction] {
        let normalized = combo.normalizedForMatching
        return lock.withLock { state in
            state.preset.bindings.compactMap { binding in
                guard binding.isEnabled,
                      binding.combo?.normalizedForMatching == normalized,
                      binding.action != excludingAction else {
                    return nil
                }
                return binding.action
            }
        }
    }

    /// Returns a human-readable warning if `combo` collides with a well-known macOS symbolic hotkey or existing binding.
    public func conflictDescription(
        for combo: ShortcutKeyCombo,
        excluding excludingAction: ShortcutAction? = nil,
        excludingPresetID: UUID? = nil,
        excludingWorkspaceID: UUID? = nil,
        excludingTabStackOverview: Bool = false
    ) -> String? {
        let appConflicts = conflictingActions(for: combo, excluding: excludingAction)
        if let first = appConflicts.first {
            return "Already assigned to \(first.displayTitle)"
        }
        let normalized = combo.normalizedForMatching
        let (hasConflictingPreset, hasConflictingWorkspace, hasConflictingOverview) = lock.withLock { state in
            (
                (state.comboToBentoPresetIDs[normalized] ?? []).contains { $0 != excludingPresetID },
                (state.comboToSavedWorkspaceIDs[normalized] ?? []).contains { $0 != excludingWorkspaceID },
                !excludingTabStackOverview && state.tabStackOverviewHotkey == normalized
            )
        }
        if hasConflictingPreset {
            return "Already assigned to a Bento layout preset"
        }
        if hasConflictingWorkspace {
            return "Already assigned to a Saved Workspace"
        }
        if hasConflictingOverview {
            return "Already assigned to TabStack Overview"
        }
        if combo.keyCode == UInt16(kVK_Space) && combo.modifiers == [.command] {
            return "Conflicts with macOS Spotlight shortcut"
        }
        return nil
    }

    /// Directly resolves and dispatches a `ShortcutKeyCombo` when not recording.
    @discardableResult
    public func routeCombo(_ combo: ShortcutKeyCombo) -> ShortcutAction? {
        routeCombo(combo, channel: .eventTap, isLiveEvent: false, isAutoRepeat: false).action
    }

    @discardableResult
    private func routeCombo(
        _ combo: ShortcutKeyCombo,
        channel: DispatchChannel,
        isLiveEvent: Bool,
        isAutoRepeat: Bool
    ) -> (action: ShortcutAction?, handled: Bool) {
        let normalized = combo.normalizedForMatching
        let isSingleKey = Self.isUnmodifiedPrintableSingleKey(normalized)
        enum RouteResolution {
            case actionCandidate(ShortcutAction, suppressionCheck: (@Sendable () -> Bool)?)
            case bentoPresetCandidate(UUID, suppressionCheck: (@Sendable () -> Bool)?)
            case savedWorkspaceCandidate(UUID, suppressionCheck: (@Sendable () -> Bool)?)
            case tabStackOverviewCandidate(suppressionCheck: (@Sendable () -> Bool)?)
        }
        let needsSystemCycleCheck = lock.withLock { state -> Bool in
            !state.isRecordingShortcut && state.comboToAction[normalized] == .showAppWindowsSwitcher
        }
        let systemCycle = needsSystemCycleCheck ? systemWindowCycleBinding() : nil
        let candidate = lock.withLock { state -> RouteResolution? in
            guard !state.isRecordingShortcut else { return nil }
            if let resolved = state.comboToAction[normalized] {
                if (resolved == .showSwitcher || resolved == .showAppWindowsSwitcher),
                   Self.resolvedSwitcherCombo(for: resolved, in: state, systemWindowCycle: systemCycle) != normalized {
                    // Disabled or overridden system switcher combo must not dispatch via stale comboToAction.
                } else {
                    return .actionCandidate(resolved, suppressionCheck: state.singleKeyTextInputSuppressionCheck)
                }
            }
            if let presetID = state.comboToBentoPresetIDs[normalized]?.first {
                return .bentoPresetCandidate(presetID, suppressionCheck: state.singleKeyTextInputSuppressionCheck)
            }
            if let setupID = state.comboToSavedWorkspaceIDs[normalized]?.first {
                return .savedWorkspaceCandidate(setupID, suppressionCheck: state.singleKeyTextInputSuppressionCheck)
            }
            if state.tabStackOverviewHotkey == normalized {
                return .tabStackOverviewCandidate(suppressionCheck: state.singleKeyTextInputSuppressionCheck)
            }
            return nil
        }
        switch candidate {
        case let .actionCandidate(resolved, suppressionCheck):
            if isSingleKey && (suppressionCheck?() ?? false) {
                return (nil, false)
            }
            let shouldDispatch = lock.withLock { state -> Bool in
                guard !state.isRecordingShortcut else { return false }
                if isAutoRepeat && Self.isNonRepeatingToggleAction(resolved) {
                    return false
                }
                return Self.shouldDispatch(
                    .action(resolved),
                    channel: channel,
                    isLiveEvent: isLiveEvent,
                    state: &state
                )
            }
            if shouldDispatch {
                actionDispatcher.dispatch(resolved)
            }
            return (resolved, true)
        case let .bentoPresetCandidate(presetID, suppressionCheck):
            if isSingleKey && (suppressionCheck?() ?? false) {
                return (nil, false)
            }
            if isAutoRepeat {
                return (nil, true)
            }
            let handlerToInvoke = lock.withLock { state -> (@Sendable (UUID) -> Void)? in
                guard !state.isRecordingShortcut else { return nil }
                let allowed = Self.shouldDispatch(
                    .bentoPreset(presetID),
                    channel: channel,
                    isLiveEvent: isLiveEvent,
                    state: &state
                )
                return allowed ? state.bentoPresetHandler : nil
            }
            handlerToInvoke?(presetID)
            return (nil, true)
        case let .savedWorkspaceCandidate(setupID, suppressionCheck):
            if isSingleKey && (suppressionCheck?() ?? false) {
                return (nil, false)
            }
            if isAutoRepeat {
                return (nil, true)
            }
            let handlerToInvoke = lock.withLock { state -> (@Sendable (UUID) -> Void)? in
                guard !state.isRecordingShortcut else { return nil }
                let allowed = Self.shouldDispatch(
                    .savedWorkspace(setupID),
                    channel: channel,
                    isLiveEvent: isLiveEvent,
                    state: &state
                )
                return allowed ? state.savedWorkspaceHandler : nil
            }
            handlerToInvoke?(setupID)
            return (nil, true)
        case let .tabStackOverviewCandidate(suppressionCheck):
            if isSingleKey && (suppressionCheck?() ?? false) {
                return (nil, false)
            }
            if isAutoRepeat {
                return (nil, true)
            }
            let handlerToInvoke = lock.withLock { state -> (@Sendable () -> Void)? in
                guard !state.isRecordingShortcut else { return nil }
                let allowed = Self.shouldDispatch(
                    .tabStackOverview,
                    channel: channel,
                    isLiveEvent: isLiveEvent,
                    state: &state
                )
                return allowed ? state.tabStackOverviewHandler : nil
            }
            handlerToInvoke?()
            return (nil, true)
        case nil:
            return (nil, false)
        }
    }

    /// Routes a `ShortcutKeyCombo` including per-layout Bento preset and Saved Workspace hotkeys; returns true if matched and not suppressed.
    @discardableResult
    public func routeComboIncludingBentoPresets(
        _ combo: ShortcutKeyCombo,
        isLiveEvent: Bool = false,
        isAutoRepeat: Bool = false
    ) -> Bool {
        routeCombo(
            combo,
            channel: .eventTap,
            isLiveEvent: isLiveEvent,
            isAutoRepeat: isAutoRepeat
        ).handled
    }

    /// Directly dispatches a `ShortcutAction` when not recording.
    public func triggerAction(_ action: ShortcutAction) {
        let recording = lock.withLock { $0.isRecordingShortcut }
        guard !recording else { return }
        actionDispatcher.dispatch(action)
    }

    /// Handles a Carbon hotkey callback ID.
    public func handleCarbonHotKey(id: UInt32) {
        enum CarbonDispatch {
            case action(ShortcutAction)
            case bentoPreset(UUID, (@Sendable (UUID) -> Void)?)
            case savedWorkspace(UUID, (@Sendable (UUID) -> Void)?)
            case tabStackOverview((@Sendable () -> Void)?)
        }
        let resolution = lock.withLock { state -> CarbonDispatch? in
            guard !state.isRecordingShortcut,
                  let target = state.carbonIDToTarget[id],
                  Self.shouldDispatch(
                      target,
                      channel: .carbon,
                      isLiveEvent: false,
                      state: &state
                  ) else {
                return nil
            }
            switch target {
            case let .action(action):
                return .action(action)
            case let .bentoPreset(presetID):
                return .bentoPreset(presetID, state.bentoPresetHandler)
            case let .savedWorkspace(setupID):
                return .savedWorkspace(setupID, state.savedWorkspaceHandler)
            case .tabStackOverview:
                return .tabStackOverview(state.tabStackOverviewHandler)
            case .extendedOptionStageDigit:
                return nil
            }
        }
        switch resolution {
        case let .action(action):
            actionDispatcher.dispatch(action)
        case let .bentoPreset(presetID, handler):
            handler?(presetID)
        case let .savedWorkspace(setupID, handler):
            handler?(setupID)
        case let .tabStackOverview(handler):
            handler?()
        case nil:
            break
        }
    }

    @discardableResult
    private func dispatchAction(
        _ action: ShortcutAction,
        channel: DispatchChannel,
        isLiveEvent: Bool,
        isAutoRepeat: Bool
    ) -> Bool {
        let allowed = lock.withLock { state -> Bool in
            guard !state.isRecordingShortcut else { return false }
            if isAutoRepeat && Self.isNonRepeatingToggleAction(action) {
                return false
            }
            return Self.shouldDispatch(
                .action(action),
                channel: channel,
                isLiveEvent: isLiveEvent,
                state: &state
            )
        }
        if allowed {
            actionDispatcher.dispatch(action)
        }
        return allowed
    }

    private func dispatchOptionStageDigit(
        stageIndex: Int,
        moveFocusedWindow: Bool,
        channel: DispatchChannel,
        isLiveEvent: Bool,
        isAutoRepeat: Bool
    ) -> Bool {
        let decision = lock.withLock { state -> (hasHandler: Bool, handler: (@Sendable (Int, Bool) -> Void)?) in
            guard !state.isRecordingShortcut,
                  let handler = state.optionStageDigitHandler else {
                return (false, nil)
            }
            if isAutoRepeat {
                return (true, nil)
            }
            let target = Self.canonicalDispatchTarget(
                stageIndex: stageIndex,
                moveFocusedWindow: moveFocusedWindow
            )
            guard Self.shouldDispatch(
                target,
                channel: channel,
                isLiveEvent: isLiveEvent,
                state: &state
            ) else {
                return (true, nil)
            }
            return (true, handler)
        }
        if let handler = decision.handler {
            handler(stageIndex, moveFocusedWindow)
        }
        return decision.hasHandler
    }

    private static func canonicalDispatchTarget(
        stageIndex: Int,
        moveFocusedWindow: Bool
    ) -> DispatchTarget {
        if moveFocusedWindow {
            switch stageIndex {
            case 0: return .action(.moveFocusedWindowToStage1)
            case 1: return .action(.moveFocusedWindowToStage2)
            case 2: return .action(.moveFocusedWindowToStage3)
            default: return .extendedOptionStageDigit(stageIndex: stageIndex, moveFocusedWindow: true)
            }
        } else {
            switch stageIndex {
            case 0: return .action(.switchToStage1)
            case 1: return .action(.switchToStage2)
            case 2: return .action(.switchToStage3)
            case 3: return .action(.switchToStage4)
            case 4: return .action(.switchToStage5)
            default: return .extendedOptionStageDigit(stageIndex: stageIndex, moveFocusedWindow: false)
            }
        }
    }

    private static func isNonRepeatingToggleAction(_ action: ShortcutAction) -> Bool {
        switch action {
        case .toggleStagesBar, .toggleAutoTile, .toggleWindowFloat, .toggleWindowTileIgnore,
             .showSnapWheel, .openAIStaging, .openSettings, .createStage, .closeStage,
             .nextStage, .previousStage, .lastStage,
             .switchToStage1, .switchToStage2, .switchToStage3, .switchToStage4, .switchToStage5:
            return true
        default:
            return false
        }
    }

    private static let dedupWindowNs: UInt64 = 80_000_000
    private static let stageSwitchDedupWindowNs: UInt64 = 250_000_000

    private static func effectiveDedupWindowNs(for target: DispatchTarget) -> UInt64 {
        switch target {
        case let .action(action):
            switch action {
            case .nextStage, .previousStage, .lastStage,
                 .switchToStage1, .switchToStage2, .switchToStage3, .switchToStage4, .switchToStage5:
                return stageSwitchDedupWindowNs
            default:
                return dedupWindowNs
            }
        case let .extendedOptionStageDigit(_, moveFocusedWindow):
            return moveFocusedWindow ? dedupWindowNs : stageSwitchDedupWindowNs
        case .bentoPreset, .savedWorkspace, .tabStackOverview:
            return dedupWindowNs
        }
    }

    private static func shouldDispatch(
        _ target: DispatchTarget,
        channel: DispatchChannel,
        isLiveEvent: Bool,
        state: inout State
    ) -> Bool {
        let nowNs = DispatchTime.now().uptimeNanoseconds
        let windowNs = effectiveDedupWindowNs(for: target)
        state.recentDispatches = state.recentDispatches.filter { key, entry in
            nowNs >= entry.uptimeNs && (nowNs - entry.uptimeNs) < effectiveDedupWindowNs(for: key)
        }
        if let prev = state.recentDispatches[target],
           (prev.isLiveEvent || isLiveEvent),
           prev.channel != channel,
           nowNs >= prev.uptimeNs,
           (nowNs - prev.uptimeNs) < windowNs {
            return false
        }
        state.recentDispatches[target] = (channel, nowNs, isLiveEvent)
        return true
    }

    /// Processes an intercepted `EventTapEventSnapshot` from `EventTapManaging`.
    public func handleEventTapSnapshot(_ snapshot: EventTapEventSnapshot) -> EventTapDisposition {
        let (isRecording, preFilter) = lock.withLock { ($0.isRecordingShortcut, $0.preFilterHandler) }
        if isRecording {
            return .passThrough
        }
        if let preFilter, preFilter(snapshot) == .consume {
            return .consume
        }

        let isLiveEvent = snapshot.timestamp > 0

        switch snapshot.kind {
        case .flagsChanged:
            let (magicEvents, consumedByHyper) = magicKeyManager.handleFlagsChanged(
                modifiers: snapshot.modifiers,
                keyCode: snapshot.keyCode,
                timestamp: snapshot.timestamp
            )
            if consumedByHyper {
                return .consume
            }
            for event in magicEvents {
                if case .modifierDoubleTap = event,
                   let doubleTapAction = magicKeyManager.configuration.doubleTapAction {
                    dispatchAction(
                        doubleTapAction,
                        channel: .magicKey,
                        isLiveEvent: isLiveEvent,
                        isAutoRepeat: snapshot.isAutoRepeat
                    )
                }
            }
            if let tapFallback = superkey.handleFlagsChanged(snapshot.modifiers) {
                dispatchAction(
                    tapFallback,
                    channel: .superkey,
                    isLiveEvent: isLiveEvent,
                    isAutoRepeat: snapshot.isAutoRepeat
                )
            }
            return .passThrough

        case .keyUp:
            let hyperUp = magicKeyManager.handleKeyUp(keyCode: snapshot.keyCode)
            return hyperUp.consumedByHyperKey ? .consume : .passThrough

        case .keyDown:
            let (effectiveMods, consumedByHyper) = magicKeyManager.handleKeyDown(
                keyCode: snapshot.keyCode,
                modifiers: snapshot.modifiers,
                isRepeat: snapshot.isAutoRepeat
            )
            if consumedByHyper {
                return .consume
            }

            enum SwitcherEventTapResolution {
                case matched(ShortcutAction, requiresTextSuppressionCheck: Bool)
                case passThroughSystemSwitcher
                case none
            }
            let directCombo = ShortcutKeyCombo(keyCode: snapshot.keyCode, modifiers: effectiveMods).normalizedForMatching
            let hasPrimaryModifiers = !effectiveMods.intersection([.command, .option, .control]).isEmpty
            let needsSystemCycleCheck = lock.withLock { state -> Bool in
                if hasPrimaryModifiers {
                    return true
                }
                if let explicit = state.actionToCombo[.showAppWindowsSwitcher]?.normalizedForMatching {
                    return explicit.modifiers.intersection([.command, .option, .control]).isEmpty
                }
                return false
            }
            let systemCycle = needsSystemCycleCheck ? systemWindowCycleBinding() : nil
            let (switcherResolution, keyboardFlavor, suppressionCheck) = lock.withLock { state -> (SwitcherEventTapResolution, ShortcutKeyboardFlavor, (@Sendable () -> Bool)?) in
                func matchAction(_ action: ShortcutAction) -> SwitcherEventTapResolution? {
                    guard let bound = Self.resolvedSwitcherCombo(for: action, in: state, systemWindowCycle: systemCycle) else {
                        if action == .showAppWindowsSwitcher,
                           let explicit = state.actionToCombo[action]?.normalizedForMatching,
                           SystemWindowCycleShortcutResolver.isSystemDefaultWindowCycleCombo(explicit),
                           systemCycle?.isEnabled == false {
                            let isDirectExplicit = (explicit == directCombo)
                            let isShiftExplicit: Bool = {
                                guard effectiveMods.contains(.shift),
                                      !explicit.modifiers.contains(.shift) else {
                                    return false
                                }
                                let unshifted = ShortcutKeyCombo(
                                    keyCode: snapshot.keyCode,
                                    modifiers: effectiveMods.subtracting([.shift])
                                ).normalizedForMatching
                                return explicit == unshifted
                            }()
                            if isDirectExplicit || isShiftExplicit {
                                return .passThroughSystemSwitcher
                            }
                        }
                        return nil
                    }
                    let isDirectMatch = (bound == directCombo)
                        && (state.actionToCombo[action] != nil || state.comboToAction[directCombo] == nil)
                    let isShiftReverseMatch: Bool = {
                        guard effectiveMods.contains(.shift),
                              !bound.modifiers.contains(.shift),
                              state.comboToAction[directCombo] == nil,
                              (state.comboToBentoPresetIDs[directCombo]?.isEmpty ?? true),
                              (state.comboToSavedWorkspaceIDs[directCombo]?.isEmpty ?? true),
                              state.tabStackOverviewHotkey != directCombo else {
                            return false
                        }
                        let unshifted = ShortcutKeyCombo(
                            keyCode: snapshot.keyCode,
                            modifiers: effectiveMods.subtracting([.shift])
                        ).normalizedForMatching
                        return bound == unshifted
                    }()
                    guard isDirectMatch || isShiftReverseMatch else {
                        return nil
                    }
                    let isSystemTrigger = (action == .showSwitcher && Self.isSystemCmdTabCombo(bound))
                        || (action == .showAppWindowsSwitcher && Self.isSystemWindowCycleCombo(bound, systemWindowCycle: systemCycle))
                    if isSystemTrigger && !state.isSwitcherInterceptionEnabled {
                        return .passThroughSystemSwitcher
                    }
                    let requiresSuppression = Self.isUnmodifiedPrintableSingleKey(bound)
                        || Self.isUnmodifiedPrintableSingleKey(directCombo)
                    return .matched(action, requiresTextSuppressionCheck: requiresSuppression)
                }

                if let res = matchAction(.showSwitcher) {
                    return (res, state.preset.keyboardFlavor, state.singleKeyTextInputSuppressionCheck)
                }
                if let res = matchAction(.showAppWindowsSwitcher) {
                    return (res, state.preset.keyboardFlavor, state.singleKeyTextInputSuppressionCheck)
                }
                return (.none, state.preset.keyboardFlavor, state.singleKeyTextInputSuppressionCheck)
            }
            switch switcherResolution {
            case let .matched(action, requiresTextSuppressionCheck):
                if requiresTextSuppressionCheck && (suppressionCheck?() ?? false) {
                    return .passThrough
                }
                dispatchAction(
                    action,
                    channel: .eventTap,
                    isLiveEvent: isLiveEvent,
                    isAutoRepeat: snapshot.isAutoRepeat
                )
                return .consume
            case .passThroughSystemSwitcher:
                return .passThrough
            case .none:
                break
            }

            if let superCombo = superkey.handleKeyDown(keyCode: snapshot.keyCode, modifiers: effectiveMods),
               routeComboIncludingBentoPresets(
                   superCombo,
                   isLiveEvent: isLiveEvent,
                   isAutoRepeat: snapshot.isAutoRepeat
               ) {
                return .consume
            }

            if routeComboIncludingBentoPresets(
                directCombo,
                isLiveEvent: isLiveEvent,
                isAutoRepeat: snapshot.isAutoRepeat
            ) {
                return .consume
            }

            if let (stageIndex, moveFocused) = Self.optionDigitStageTarget(for: directCombo, keyboardFlavor: keyboardFlavor),
               dispatchOptionStageDigit(
                   stageIndex: stageIndex,
                   moveFocusedWindow: moveFocused,
                   channel: .optionStageDigit,
                   isLiveEvent: isLiveEvent,
                   isAutoRepeat: snapshot.isAutoRepeat
               ) {
                return .consume
            }

            return .passThrough

        case .otherMouseDown, .rightMouseDown:
            if snapshot.kind == .rightMouseDown && !snapshot.modifiers.hasPrimaryModifier {
                return .passThrough
            }
            let button = snapshot.kind == .rightMouseDown ? 1 : snapshot.buttonNumber
            let key = MouseTriggerKey(buttonNumber: button, modifiers: snapshot.modifiers.canonicalized)
            let matchedAction = lock.withLock { $0.mouseTriggerToAction[key] }
            if let matchedAction {
                dispatchAction(
                    matchedAction,
                    channel: .eventTap,
                    isLiveEvent: isLiveEvent,
                    isAutoRepeat: false
                )
                return .consume
            }
            return .passThrough

        case .leftMouseDown, .leftMouseDragged, .leftMouseUp,
             .rightMouseDragged, .rightMouseUp,
             .otherMouseDragged, .otherMouseUp,
             .mouseMoved, .other:
            return .passThrough
        }
    }

    private static func populateLookupTables(from preset: ShortcutPreset, into state: inout State) {
        state.comboToAction.removeAll()
        state.actionToCombo.removeAll()
        state.mouseTriggerToAction.removeAll()
        state.actionToMouseBinding.removeAll()
        for binding in preset.bindings where binding.isEnabled {
            if let combo = binding.combo?.normalizedForMatching {
                state.comboToAction[combo] = binding.action
                state.actionToCombo[binding.action] = combo
            }
        }
        for mouseBinding in preset.mouseBindings where mouseBinding.isEnabled {
            let key = MouseTriggerKey(
                buttonNumber: mouseBinding.buttonNumber,
                modifiers: mouseBinding.modifiers.canonicalized
            )
            state.mouseTriggerToAction[key] = mouseBinding.action
            state.actionToMouseBinding[mouseBinding.action] = mouseBinding
        }
    }

    private func suspendAllCarbonBindingsIfInactive() {
        carbonMutationLock.lock()
        defer { carbonMutationLock.unlock() }
        let shouldUnregister = lock.withLock { !$0.isStarted || $0.isRecordingShortcut }
        if shouldUnregister {
            carbonManager.unregisterAll()
        }
    }

    private func registerCarbonBindings(expectedEpoch myEpoch: UInt64) {
        carbonMutationLock.lock()
        defer { carbonMutationLock.unlock() }

        let systemCycle = systemWindowCycleBinding()
        let bindingsToRegister: [(UInt32, DispatchTarget, ShortcutKeyCombo)]? = lock.withLock { state in
            guard state.carbonEpoch == myEpoch,
                  state.isStarted,
                  !state.isRecordingShortcut else {
                return nil
            }
            state.carbonIDToTarget.removeAll()
            state.actionToCarbonID.removeAll()
            state.bentoPresetToCarbonID.removeAll()
            state.savedWorkspaceToCarbonID.removeAll()
            state.tabStackOverviewCarbonID = nil
            var items: [(UInt32, DispatchTarget, ShortcutKeyCombo)] = []

            for binding in state.preset.bindings where binding.isEnabled {
                guard let combo = binding.combo?.normalizedForMatching else { continue }
                // Unmodified single-key shortcuts & switcher interception (`⌘Tab`/`⌘\``/`⌘<`)
                // route exclusively via EventTap so text-input suppression and SymbolicHotKeyGuard work cleanly.
                if isSwitcherCombo(combo, systemWindowCycle: systemCycle) || Self.isUnmodifiedPrintableSingleKey(combo) {
                    continue
                }
                let id = state.nextCarbonID
                state.nextCarbonID &+= 1
                if state.nextCarbonID == 0 { state.nextCarbonID = 1 }
                let target = DispatchTarget.action(binding.action)
                state.carbonIDToTarget[id] = target
                state.actionToCarbonID[binding.action] = id
                items.append((id, target, combo))
            }
            var seenPresetCombos = Set<ShortcutKeyCombo>()
            for (presetID, combo) in state.bentoHotkeysByPresetID {
                guard !Self.isUnmodifiedPrintableSingleKey(combo),
                      state.comboToAction[combo] == nil,
                      !isSwitcherCombo(combo, systemWindowCycle: systemCycle),
                      seenPresetCombos.insert(combo).inserted else {
                    continue
                }
                let id = state.nextCarbonID
                state.nextCarbonID &+= 1
                if state.nextCarbonID == 0 { state.nextCarbonID = 1 }
                let target = DispatchTarget.bentoPreset(presetID)
                state.carbonIDToTarget[id] = target
                state.bentoPresetToCarbonID[presetID] = id
                items.append((id, target, combo))
            }
            var seenWorkspaceCombos = Set<ShortcutKeyCombo>()
            for (setupID, combo) in state.savedWorkspaceHotkeysByID {
                // Unmodified single-key workspace shortcuts route exclusively via EventTap
                // (never Carbon) so focused text-input suppression can pass them through.
                guard !Self.isUnmodifiedPrintableSingleKey(combo),
                      state.comboToAction[combo] == nil,
                      (state.comboToBentoPresetIDs[combo]?.isEmpty ?? true),
                      !isSwitcherCombo(combo, systemWindowCycle: systemCycle),
                      seenWorkspaceCombos.insert(combo).inserted else {
                    continue
                }
                let id = state.nextCarbonID
                state.nextCarbonID &+= 1
                if state.nextCarbonID == 0 { state.nextCarbonID = 1 }
                let target = DispatchTarget.savedWorkspace(setupID)
                state.carbonIDToTarget[id] = target
                state.savedWorkspaceToCarbonID[setupID] = id
                items.append((id, target, combo))
            }
            if let overviewCombo = state.tabStackOverviewHotkey,
               !Self.isUnmodifiedPrintableSingleKey(overviewCombo),
               state.comboToAction[overviewCombo] == nil,
               (state.comboToBentoPresetIDs[overviewCombo]?.isEmpty ?? true),
               (state.comboToSavedWorkspaceIDs[overviewCombo]?.isEmpty ?? true),
               !isSwitcherCombo(overviewCombo, systemWindowCycle: systemCycle) {
                let id = state.nextCarbonID
                state.nextCarbonID &+= 1
                if state.nextCarbonID == 0 { state.nextCarbonID = 1 }
                let target = DispatchTarget.tabStackOverview
                state.carbonIDToTarget[id] = target
                state.tabStackOverviewCarbonID = id
                items.append((id, target, overviewCombo))
            }
            return items
        }

        guard let bindingsToRegister else { return }

        let preUnregisterDecision = lock.withLock { state -> (stillCurrent: Bool, shouldClearAll: Bool) in
            let current = state.carbonEpoch == myEpoch && state.isStarted && !state.isRecordingShortcut
            return (current, !state.isStarted || state.isRecordingShortcut)
        }
        guard preUnregisterDecision.stillCurrent else {
            if preUnregisterDecision.shouldClearAll {
                carbonManager.unregisterAll()
            }
            return
        }

        carbonManager.unregisterAll()

        for (id, target, combo) in bindingsToRegister {
            enum PreRegisterDecision {
                case proceed
                case skipUnbound
                case abort(clearAll: Bool)
            }
            let preDecision = lock.withLock { state -> PreRegisterDecision in
                guard state.carbonEpoch == myEpoch,
                      state.isStarted,
                      !state.isRecordingShortcut else {
                    return .abort(clearAll: !state.isStarted || state.isRecordingShortcut)
                }
                let matches: Bool
                switch target {
                case let .action(action):
                    matches = state.actionToCarbonID[action] == id
                case let .bentoPreset(presetID):
                    matches = state.bentoPresetToCarbonID[presetID] == id
                case let .savedWorkspace(setupID):
                    matches = state.savedWorkspaceToCarbonID[setupID] == id
                case .tabStackOverview:
                    matches = state.tabStackOverviewCarbonID == id
                case .extendedOptionStageDigit:
                    matches = false
                }
                return matches ? .proceed : .skipUnbound
            }

            switch preDecision {
            case .abort(let clearAll):
                if clearAll {
                    carbonManager.unregisterAll()
                }
                return
            case .skipUnbound:
                continue
            case .proceed:
                break
            }

            do {
                _ = try carbonManager.register(id: id, combo: combo)
            } catch {
                OpenStageLog.input.warning(
                    "Carbon hotkey registration failed for \(String(describing: target)): \(error.localizedDescription)"
                )
                continue
            }

            enum PostRegisterDecision {
                case keep
                case unregisterUnbound
                case abort(clearAll: Bool)
            }
            let postDecision = lock.withLock { state -> PostRegisterDecision in
                guard state.carbonEpoch == myEpoch,
                      state.isStarted,
                      !state.isRecordingShortcut else {
                    return .abort(clearAll: !state.isStarted || state.isRecordingShortcut)
                }
                let matches: Bool
                switch target {
                case let .action(action):
                    matches = state.actionToCarbonID[action] == id
                case let .bentoPreset(presetID):
                    matches = state.bentoPresetToCarbonID[presetID] == id
                case let .savedWorkspace(setupID):
                    matches = state.savedWorkspaceToCarbonID[setupID] == id
                case .tabStackOverview:
                    matches = state.tabStackOverviewCarbonID == id
                case .extendedOptionStageDigit:
                    matches = false
                }
                return matches ? .keep : .unregisterUnbound
            }

            switch postDecision {
            case .keep:
                break
            case .unregisterUnbound:
                carbonManager.unregister(id: id)
            case .abort(let clearAll):
                carbonManager.unregister(id: id)
                if clearAll {
                    carbonManager.unregisterAll()
                }
                return
            }
        }
    }

    private static func isUnmodifiedPrintableSingleKey(_ combo: ShortcutKeyCombo) -> Bool {
        !combo.modifiers.hasPrimaryModifier && !LiveUCKeyTranslator.isFunctionKeyCode(combo.keyCode)
    }

    private static let guardedSwitcherSymbolicIDs: Set<SymbolicHotKeyID> = [
        .commandTabForward,
        .commandTabBackward,
        .commandBacktick
    ]

    private static func isSystemCmdTabCombo(_ combo: ShortcutKeyCombo?) -> Bool {
        guard let combo else { return false }
        let mods = combo.modifiers.intersection([.command, .option, .control])
        return mods == [.command] && combo.keyCode == UInt16(kVK_Tab)
    }

    private static func isSystemWindowCycleCombo(
        _ combo: ShortcutKeyCombo?,
        systemWindowCycle: SymbolicHotKeyBinding?
    ) -> Bool {
        guard let combo = combo?.normalizedForMatching else { return false }
        if let systemWindowCycle,
           systemWindowCycle.isEnabled,
           combo == systemWindowCycle.combo.normalizedForMatching {
            return true
        }
        return SystemWindowCycleShortcutResolver.isSystemDefaultWindowCycleCombo(combo)
    }

    private func isSwitcherCombo(
        _ combo: ShortcutKeyCombo,
        systemWindowCycle: SymbolicHotKeyBinding?
    ) -> Bool {
        Self.isSystemCmdTabCombo(combo) || Self.isSystemWindowCycleCombo(combo, systemWindowCycle: systemWindowCycle)
    }

    private static func optionDigitStageTarget(
        for combo: ShortcutKeyCombo,
        keyboardFlavor: ShortcutKeyboardFlavor = .standard
    ) -> (stageIndex: Int, moveFocusedWindow: Bool)? {
        let mods = combo.modifiers.canonicalized
        let moveFocused: Bool
        if mods == [.option] || (keyboardFlavor == .european && mods == [.control, .option]) {
            moveFocused = false
        } else if mods == [.option, .shift] || (keyboardFlavor == .european && mods == [.control, .option, .shift]) {
            moveFocused = true
        } else {
            return nil
        }

        let digitKeyCodes: [UInt16] = [
            UInt16(kVK_ANSI_1), UInt16(kVK_ANSI_2), UInt16(kVK_ANSI_3),
            UInt16(kVK_ANSI_4), UInt16(kVK_ANSI_5), UInt16(kVK_ANSI_6),
            UInt16(kVK_ANSI_7), UInt16(kVK_ANSI_8), UInt16(kVK_ANSI_9)
        ]
        guard let index = digitKeyCodes.firstIndex(of: combo.keyCode) else {
            return nil
        }
        return (index, moveFocused)
    }
}
