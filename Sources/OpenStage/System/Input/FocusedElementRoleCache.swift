import ApplicationServices
import Foundation
import os

/// Thread-safe, lock-free-read cache of whether the system's currently focused UI element
/// is a text input control (text field, text area, combo box, search/secure field).
///
/// Updated asynchronously on the frontmost app's dedicated `AppAXThread` via
/// `kAXFocusedUIElementChangedNotification` and application activation hooks so
/// `EventTapThread` NEVER performs synchronous cross-process AX IPC on keystrokes.
public final class FocusedElementRoleCache: @unchecked Sendable {
    public static let shared = FocusedElementRoleCache()

    private struct State: Sendable {
        var frontmostPID: pid_t = 0
        var isFocusedElementTextInput: Bool = false
        var hasFreshSampleForFrontmostPID: Bool = false
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    /// Non-blocking memory read safe for `EventTapThread`.
    /// When a frontmost external PID is active and its initial async sample has not yet landed,
    /// conservatively returns `true` so user text input is never swallowed.
    public func isFocusedElementTextInput() -> Bool {
        lock.withLock { state in
            guard state.frontmostPID > 0 else {
                return state.isFocusedElementTextInput
            }
            if !state.hasFreshSampleForFrontmostPID {
                return true
            }
            return state.isFocusedElementTextInput
        }
    }

    public func currentFrontmostPID() -> pid_t {
        lock.withLock { $0.frontmostPID }
    }

    /// Marks `pid` as the active frontmost application and invalidates stale sample state
    /// until the corresponding `AppAXThread` delivers a fresh focused-element reading.
    public func noteFrontmostApplicationActivated(pid: pid_t) {
        guard pid > 0 else { return }
        lock.withLock { state in
            if state.frontmostPID != pid {
                state.frontmostPID = pid
                state.hasFreshSampleForFrontmostPID = false
                state.isFocusedElementTextInput = true
            }
        }
    }

    /// Records a focused-element reading produced on `pid`'s `AppAXThread`.
    public func update(pid: pid_t, isTextInput: Bool, markAsFrontmost: Bool = false) {
        guard pid > 0 else { return }
        lock.withLock { state in
            if markAsFrontmost || state.frontmostPID == 0 {
                state.frontmostPID = pid
            }
            guard state.frontmostPID == pid else { return }
            state.isFocusedElementTextInput = isTextInput
            state.hasFreshSampleForFrontmostPID = true
        }
    }

    /// Resets the cache (e.g., on shutdown or in isolated unit tests).
    public func reset() {
        lock.withLock { state in
            state = State()
        }
    }

    /// Evaluates whether `element` is a text input control.
    /// MUST ONLY be called on an `AppAXThread` (never on `EventTapThread` or `@MainActor`).
    public static func isTextInputAXElement(_ element: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(element, 0.05)

        var roleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &roleRef) == .success,
           let role = roleRef as? String {
            if isTextInputRole(role) {
                return true
            }
        }
        var subroleRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subroleRef) == .success,
           let subrole = subroleRef as? String {
            if isTextInputSubrole(subrole) {
                return true
            }
        }
        return false
    }

    /// Reads the focused UI element for `pid`'s `AXUIElementCreateApplication(pid)` on the current
    /// `AppAXThread` and updates this cache.
    public func refreshOnCurrentAXThread(pid: pid_t, markAsFrontmost: Bool = false) {
        guard pid > 0 else { return }
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, 0.05)
        var focusedRef: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard err == .success, let focused = focusedRef else {
            update(pid: pid, isTextInput: false, markAsFrontmost: markAsFrontmost)
            return
        }
        let element = unsafeDowncast(focused, to: AXUIElement.self)
        let isText = Self.isTextInputAXElement(element)
        update(pid: pid, isTextInput: isText, markAsFrontmost: markAsFrontmost)
    }

    /// Pure role classifier exposed for deterministic unit tests.
    public static func isTextInputRole(_ role: String) -> Bool {
        switch role {
        case kAXTextFieldRole,
             kAXTextAreaRole,
             kAXComboBoxRole,
             "AXSearchField",
             "AXSecureTextField":
            return true
        default:
            return false
        }
    }

    /// Pure subrole classifier exposed for deterministic unit tests.
    public static func isTextInputSubrole(_ subrole: String) -> Bool {
        subrole == kAXSearchFieldSubrole
            || subrole == kAXSecureTextFieldSubrole
    }
}
