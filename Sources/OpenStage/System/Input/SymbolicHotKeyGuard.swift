import AppKit
import Darwin
import Foundation
import os

/// Verified macOS WindowServer symbolic hotkey identifiers (`CGSGetSymbolicHotKeyValue`).
public enum SymbolicHotKeyID: Int32, Codable, Sendable, CaseIterable, Hashable {
    case commandTabForward = 1
    case commandTabBackward = 2
    case commandBacktick = 27
    case missionControl = 32
    case applicationWindows = 33
    case showDesktop = 36
    case spotlight = 64
    case spaceLeft = 79
    case spaceRight = 81
    case windowFill = 237
    case windowCenter = 238
    case windowReturnToPreviousSize = 239
    case windowTileLeftHalf = 240
    case windowTileRightHalf = 241
}

/// Resolved macOS WindowServer symbolic hotkey shortcut + enabled state (`CGSGetSymbolicHotKeyValue`).
public struct SymbolicHotKeyBinding: Equatable, Sendable {
    public let combo: ShortcutKeyCombo
    public let isEnabled: Bool

    public init(combo: ShortcutKeyCombo, isEnabled: Bool) {
        self.combo = combo
        self.isEnabled = isEnabled
    }
}

/// Low-level WindowServer symbolic hotkey driver abstraction (`CGSIsSymbolicHotKeyEnabled` / `CGSSetSymbolicHotKeyEnabled`).
public protocol SymbolicHotKeyDriving: Sendable {
    func isEnabled(_ id: SymbolicHotKeyID) -> Bool?
    @discardableResult
    func setEnabled(_ id: SymbolicHotKeyID, enabled: Bool) -> Bool
    func symbolicHotKeyBinding(_ id: SymbolicHotKeyID) -> SymbolicHotKeyBinding?
    func invalidateBindingCache()
}

public extension SymbolicHotKeyDriving {
    func symbolicHotKeyBinding(_ id: SymbolicHotKeyID) -> SymbolicHotKeyBinding? { nil }
    func invalidateBindingCache() {}
}

/// High-level guard protocol that suppresses conflicting system hotkeys and strictly restores their prior state.
public protocol SymbolicHotKeyGuarding: Sendable {
    var suppressedIDs: Set<SymbolicHotKeyID> { get }
    @discardableResult
    func suppress(_ ids: Set<SymbolicHotKeyID>) -> Set<SymbolicHotKeyID>
    func restore(_ ids: Set<SymbolicHotKeyID>)
    func restoreAll()
    func recoverFromUncleanExitIfNeeded()
    func ensureGuaranteedHotKeysEnabled()
    func symbolicHotKeyBinding(_ id: SymbolicHotKeyID) -> SymbolicHotKeyBinding?
    func invalidateBindingCache()
}

public extension SymbolicHotKeyGuarding {
    func recoverFromUncleanExitIfNeeded() {}
    func ensureGuaranteedHotKeysEnabled() {}
    func symbolicHotKeyBinding(_ id: SymbolicHotKeyID) -> SymbolicHotKeyBinding? { nil }
    func invalidateBindingCache() {}
}

/// Dynamic `dlopen`/`dlsym` CoreGraphics driver for `CGSIsSymbolicHotKeyEnabled`, `CGSSetSymbolicHotKeyEnabled`,
/// and `CGSGetSymbolicHotKeyValue`.
public final class LiveSymbolicHotKeyDriver: SymbolicHotKeyDriving, @unchecked Sendable {
    private typealias CGSIsEnabledFn = @convention(c) (Int32) -> Bool
    private typealias CGSSetEnabledFn = @convention(c) (Int32, Bool) -> Int32
    private typealias CGSGetValueFn = @convention(c) (
        Int32,
        UnsafeMutablePointer<UInt16>?,
        UnsafeMutablePointer<UInt16>?,
        UnsafeMutablePointer<UInt64>?
    ) -> Int32

    private struct ResolvedSymbols: @unchecked Sendable {
        let handle: UnsafeMutableRawPointer?
        let isEnabledFn: CGSIsEnabledFn?
        let setEnabledFn: CGSSetEnabledFn?
        let getValueFn: CGSGetValueFn?
    }

    private struct BindingCacheEntry {
        let binding: SymbolicHotKeyBinding?
        let fetchedAt: TimeInterval
    }

    private let symbols: ResolvedSymbols
    private let bindingCache = OSAllocatedUnfairLock<[SymbolicHotKeyID: BindingCacheEntry]>(initialState: [:])
    private let bindingCacheTTL: TimeInterval = 10.0

    public init() {
        let handle = dlopen("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", RTLD_LAZY)
        let isFn = handle.flatMap { dlsym($0, "CGSIsSymbolicHotKeyEnabled") }.map {
            unsafeBitCast($0, to: CGSIsEnabledFn.self)
        }
        let setFn = handle.flatMap { dlsym($0, "CGSSetSymbolicHotKeyEnabled") }.map {
            unsafeBitCast($0, to: CGSSetEnabledFn.self)
        }
        let getFn = handle.flatMap { dlsym($0, "CGSGetSymbolicHotKeyValue") }.map {
            unsafeBitCast($0, to: CGSGetValueFn.self)
        }
        if isFn == nil || setFn == nil {
            OpenStageLog.input.warning("CGS symbolic hotkey symbols unavailable; LiveSymbolicHotKeyDriver disabled.")
        }
        self.symbols = ResolvedSymbols(handle: handle, isEnabledFn: isFn, setEnabledFn: setFn, getValueFn: getFn)
    }

    deinit {
        if let handle = symbols.handle {
            dlclose(handle)
        }
    }

    public func isEnabled(_ id: SymbolicHotKeyID) -> Bool? {
        guard let fn = symbols.isEnabledFn else { return nil }
        return fn(id.rawValue)
    }

    @discardableResult
    public func setEnabled(_ id: SymbolicHotKeyID, enabled: Bool) -> Bool {
        bindingCache.withLock { _ = $0.removeValue(forKey: id) }
        guard let fn = symbols.setEnabledFn else { return false }
        let status = fn(id.rawValue, enabled)
        return status == 0
    }

    public func invalidateBindingCache() {
        bindingCache.withLock { $0.removeAll() }
    }

    public func symbolicHotKeyBinding(_ id: SymbolicHotKeyID) -> SymbolicHotKeyBinding? {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = bindingCache.withLock({ cache -> SymbolicHotKeyBinding?? in
            guard let entry = cache[id], (now - entry.fetchedAt) < bindingCacheTTL else {
                return nil
            }
            return .some(entry.binding)
        }) {
            return cached
        }
        guard let getFn = symbols.getValueFn else { return nil }
        var charCode: UInt16 = 0
        var virtualKeyCode: UInt16 = 0
        var cgsModifiers: UInt64 = 0
        let status = getFn(id.rawValue, &charCode, &virtualKeyCode, &cgsModifiers)
        let resolved: SymbolicHotKeyBinding?
        if status == 0 && virtualKeyCode != 0xFFFF {
            let flags = CGEventFlags(rawValue: cgsModifiers)
            let modifiers = ShortcutModifiers(cgEventFlags: flags)
            let combo = ShortcutKeyCombo(keyCode: virtualKeyCode, modifiers: modifiers).normalizedForMatching
            let enabled = isEnabled(id) ?? true
            resolved = SymbolicHotKeyBinding(combo: combo, isEnabled: enabled)
        } else {
            resolved = nil
        }
        bindingCache.withLock { $0[id] = BindingCacheEntry(binding: resolved, fetchedAt: now) }
        return resolved
    }
}

private struct TerminationObserverBox: @unchecked Sendable {
    let token: NSObjectProtocol
}

/// Temporarily disables conflicting macOS symbolic hotkeys (such as `⌘Tab` / `⌘\``)
/// and guarantees restoration of each hotkey's exact original enabled state on `restore`,
/// `restoreAll`, `NSApplication.willTerminateNotification`, `deinit`, and next-launch crash recovery.
public final class SymbolicHotKeyGuard: SymbolicHotKeyGuarding, @unchecked Sendable {
    public static let systemSwitcherHotKeyIDs: Set<SymbolicHotKeyID> = [
        .commandTabForward,
        .commandTabBackward,
        .commandBacktick
    ]

    private struct PersistedGuardState: Codable {
        var originalStates: [String: Bool]
    }

    private let driver: any SymbolicHotKeyDriving
    private let persistenceURL: URL?
    private let guaranteedEnabledOnRestoreIDs: Set<SymbolicHotKeyID>
    private let lock = NSLock()
    private var savedOriginalStates: [SymbolicHotKeyID: Bool] = [:]
    private var terminationObserver: TerminationObserverBox?

    public init(
        driver: any SymbolicHotKeyDriving = LiveSymbolicHotKeyDriver(),
        observeAppTermination: Bool = true,
        persistenceURL: URL? = nil,
        guaranteedEnabledOnRestoreIDs: Set<SymbolicHotKeyID> = []
    ) {
        self.driver = driver
        self.persistenceURL = persistenceURL
        self.guaranteedEnabledOnRestoreIDs = guaranteedEnabledOnRestoreIDs
        if observeAppTermination {
            let token = NotificationCenter.default.addObserver(
                forName: NSApplication.willTerminateNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                self?.restoreAll()
            }
            let boxed = TerminationObserverBox(token: token)
            lock.lock()
            terminationObserver = boxed
            lock.unlock()
        }
    }

    deinit {
        lock.lock()
        let observerBox = terminationObserver
        terminationObserver = nil
        lock.unlock()
        if let observerBox {
            NotificationCenter.default.removeObserver(observerBox.token)
        }
        restoreAll()
    }

    public var suppressedIDs: Set<SymbolicHotKeyID> {
        lock.lock()
        defer { lock.unlock() }
        return Set(savedOriginalStates.keys)
    }

    public func invalidateBindingCache() {
        driver.invalidateBindingCache()
    }

    public func symbolicHotKeyBinding(_ id: SymbolicHotKeyID) -> SymbolicHotKeyBinding? {
        guard let raw = driver.symbolicHotKeyBinding(id) else {
            return nil
        }
        lock.lock()
        let originalEnabled = savedOriginalStates[id]
        lock.unlock()
        if let originalEnabled {
            return SymbolicHotKeyBinding(combo: raw.combo, isEnabled: originalEnabled)
        }
        return raw
    }

    /// Restores symbolic hotkey states persisted by a prior session that terminated uncleanly (e.g. SIGKILL),
    /// then removes the recovery file so subsequent `suppress` calls record true pre-OpenStage states.
    public func recoverFromUncleanExitIfNeeded() {
        lock.lock()
        defer { lock.unlock() }
        if let persistenceURL,
           FileManager.default.fileExists(atPath: persistenceURL.path) {
            if let data = try? Data(contentsOf: persistenceURL),
               let decoded = try? JSONDecoder().decode(PersistedGuardState.self, from: data) {
                for (rawKey, originalEnabled) in decoded.originalStates {
                    guard let raw = Int32(rawKey),
                          let id = SymbolicHotKeyID(rawValue: raw),
                          savedOriginalStates[id] == nil else {
                        continue
                    }
                    let targetEnabled = guaranteedEnabledOnRestoreIDs.contains(id) ? true : originalEnabled
                    _ = driver.setEnabled(id, enabled: targetEnabled)
                }
            }
            if savedOriginalStates.isEmpty {
                try? FileManager.default.removeItem(at: persistenceURL)
            } else {
                persistStatesLocked()
            }
        }
        ensureGuaranteedHotKeysEnabledLocked()
    }

    /// Suppresses the given symbolic hotkey IDs, preserving each hotkey's original state only on first suppression.
    @discardableResult
    public func suppress(_ ids: Set<SymbolicHotKeyID>) -> Set<SymbolicHotKeyID> {
        lock.lock()
        defer { lock.unlock() }

        var newlySuppressed: Set<SymbolicHotKeyID> = []
        for id in ids {
            guard savedOriginalStates[id] == nil else {
                continue
            }

            guard let rawOriginalState = driver.isEnabled(id) else {
                continue
            }
            let originalState = guaranteedEnabledOnRestoreIDs.contains(id) ? true : rawOriginalState

            if driver.setEnabled(id, enabled: false) {
                savedOriginalStates[id] = originalState
                newlySuppressed.insert(id)
            }
        }

        if !newlySuppressed.isEmpty {
            persistStatesLocked()
        }
        return newlySuppressed
    }

    /// Restores the exact original enabled state for the specified symbolic hotkey IDs.
    public func restore(_ ids: Set<SymbolicHotKeyID>) {
        lock.lock()
        defer { lock.unlock() }

        var didMutate = false
        for id in ids {
            if let originalEnabled = savedOriginalStates.removeValue(forKey: id) {
                let targetEnabled = guaranteedEnabledOnRestoreIDs.contains(id) ? true : originalEnabled
                _ = driver.setEnabled(id, enabled: targetEnabled)
                didMutate = true
            }
        }
        if didMutate {
            persistStatesLocked()
        }
    }

    /// Restores all currently suppressed symbolic hotkeys to their original enabled states.
    public func restoreAll() {
        lock.lock()
        defer { lock.unlock() }

        let pairs = Array(savedOriginalStates)
        guard !pairs.isEmpty else {
            return
        }
        savedOriginalStates.removeAll()
        for (id, originalEnabled) in pairs {
            let targetEnabled = guaranteedEnabledOnRestoreIDs.contains(id) ? true : originalEnabled
            _ = driver.setEnabled(id, enabled: targetEnabled)
        }
        persistStatesLocked()
    }

    /// Explicitly ensures any configured guaranteed system hotkeys are enabled in WindowServer
    /// when they are not actively suppressed by this guard instance.
    public func ensureGuaranteedHotKeysEnabled() {
        lock.lock()
        defer { lock.unlock() }
        ensureGuaranteedHotKeysEnabledLocked()
    }

    private func ensureGuaranteedHotKeysEnabledLocked() {
        for id in guaranteedEnabledOnRestoreIDs where savedOriginalStates[id] == nil {
            if driver.isEnabled(id) != true {
                _ = driver.setEnabled(id, enabled: true)
            }
        }
    }

    private func persistStatesLocked() {
        guard let persistenceURL else { return }
        if savedOriginalStates.isEmpty {
            try? FileManager.default.removeItem(at: persistenceURL)
            return
        }
        let encodedMap = Dictionary(
            uniqueKeysWithValues: savedOriginalStates.map { (String($0.key.rawValue), $0.value) }
        )
        let payload = PersistedGuardState(originalStates: encodedMap)
        let parentDir = persistenceURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(payload) {
            try? data.write(to: persistenceURL, options: .atomic)
        }
    }
}
