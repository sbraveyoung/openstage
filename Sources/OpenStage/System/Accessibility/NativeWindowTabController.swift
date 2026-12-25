import ApplicationServices
import Foundation
import OpenStagePersistence

/// Snapshot captured for an inactive-Stage window before cross-Stage document-open polling.
public struct NativeWindowTabSnapshot: Sendable, Equatable {
    public let windowID: WindowID
    public let pid: pid_t
    public let title: String
    public let documentURL: String?
    public let nativeTabCount: Int?

    public init(
        windowID: WindowID,
        pid: pid_t,
        title: String,
        documentURL: String?,
        nativeTabCount: Int?
    ) {
        self.windowID = windowID
        self.pid = pid
        self.title = title
        self.documentURL = documentURL
        self.nativeTabCount = nativeTabCount
    }
}

/// Injectable collaborator for inspecting macOS native in-window `AXTabGroup` counts
/// and detaching absorbed tabs strictly via the locale-independent `"moveTabToNewWindow:"`
/// accessibility menu identifier.
public protocol NativeWindowTabControlling: Sendable {
    func inspectNativeTabCount(
        pid: pid_t,
        windowID: WindowID
    ) async -> Int?

    func detachActiveNativeTabViaIdentifier(
        pid: pid_t,
        windowID: WindowID
    ) async -> Bool
}

public final class LiveNativeWindowTabController: NativeWindowTabControlling, @unchecked Sendable {
    private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let axGetWindowFn: GetWindowFn? = {
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        guard let sym = dlsym(rtldDefault, "_AXUIElementGetWindow") else {
            return nil
        }
        return unsafeBitCast(sym, to: GetWindowFn.self)
    }()

    private let axClient: any AXClientProviding
    private let axThreadRegistry: any AppAXThreadScheduling
    private let isLiveRuntime: Bool

    public init(
        axClient: any AXClientProviding,
        axThreadRegistry: any AppAXThreadScheduling,
        isLiveRuntime: Bool
    ) {
        self.axClient = axClient
        self.axThreadRegistry = axThreadRegistry
        self.isLiveRuntime = isLiveRuntime
    }

    public func inspectNativeTabCount(
        pid: pid_t,
        windowID: WindowID
    ) async -> Int? {
        guard isLiveRuntime,
              pid > 0,
              axClient.isProcessTrusted() else {
            return nil
        }
        return (try? await axThreadRegistry.schedule(for: pid) { () -> Int? in
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.25)

            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                  let windows = windowsRef as? [AXUIElement] else {
                return nil
            }
            for win in windows {
                AXUIElementSetMessagingTimeout(win, 0.25)
                if Self.cgWindowID(of: win) == windowID {
                    return Self.radioTabCount(in: win)
                }
            }
            return nil
        }) ?? nil
    }

    public func detachActiveNativeTabViaIdentifier(
        pid: pid_t,
        windowID: WindowID
    ) async -> Bool {
        guard isLiveRuntime,
              pid > 0,
              axClient.isProcessTrusted() else {
            return false
        }
        return (try? await axThreadRegistry.schedule(for: pid) { () -> Bool in
            let appElement = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(appElement, 0.25)

            var windowsRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &windowsRef) == .success,
                  let windows = windowsRef as? [AXUIElement],
                  let targetWin = windows.first(where: { Self.cgWindowID(of: $0) == windowID }) else {
                return false
            }
            AXUIElementSetMessagingTimeout(targetWin, 0.25)
            guard (Self.radioTabCount(in: targetWin) ?? 0) >= 2 else {
                return false
            }

            // P1-4: Strictly ensure kAXFocusedWindowAttribute matches target `windowID` before invoking
            // moveTabToNewWindow:, so we never detach a tab from a different window.
            var focusedRef: CFTypeRef?
            let focusedMatchesTarget: Bool = {
                guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &focusedRef) == .success,
                      let focusedRaw = focusedRef else {
                    return false
                }
                let focusedWin = unsafeDowncast(focusedRaw, to: AXUIElement.self)
                return Self.cgWindowID(of: focusedWin) == windowID
            }()
            if !focusedMatchesTarget {
                _ = AXUIElementSetAttributeValue(targetWin, kAXMainAttribute as CFString, kCFBooleanTrue)
                _ = AXUIElementSetAttributeValue(targetWin, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                _ = AXUIElementPerformAction(targetWin, kAXRaiseAction as CFString)
                var verifiedRef: CFTypeRef?
                guard AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &verifiedRef) == .success,
                      let verifiedRaw = verifiedRef else {
                    return false
                }
                let verifiedWin = unsafeDowncast(verifiedRaw, to: AXUIElement.self)
                guard Self.cgWindowID(of: verifiedWin) == windowID else {
                    return false
                }
            }

            var menuBarRef: CFTypeRef?
            guard AXUIElementCopyAttributeValue(appElement, kAXMenuBarAttribute as CFString, &menuBarRef) == .success,
                  let menuBarRaw = menuBarRef else {
                return false
            }
            let menuBar = unsafeDowncast(menuBarRaw, to: AXUIElement.self)
            // Locale-independent selector match only, scanning nested submenus up to depth 4 (P3-4).
            guard let item = Self.findMoveTabToNewWindowItem(in: menuBar, remainingDepth: 4) else {
                return false
            }
            var enabledRef: CFTypeRef?
            let isEnabled = (AXUIElementCopyAttributeValue(item, kAXEnabledAttribute as CFString, &enabledRef) == .success)
                ? ((enabledRef as? Bool) ?? true)
                : true
            guard isEnabled else { return false }
            return AXUIElementPerformAction(item, kAXPressAction as CFString) == .success
        }) ?? false
    }

    private static func findMoveTabToNewWindowItem(
        in element: AXUIElement,
        remainingDepth: Int
    ) -> AXUIElement? {
        guard remainingDepth >= 0 else { return nil }
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let children = childrenRef as? [AXUIElement] else {
            return nil
        }
        for child in children {
            var identRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(child, kAXIdentifierAttribute as CFString, &identRef) == .success,
               (identRef as? String) == "moveTabToNewWindow:" {
                return child
            }
            if remainingDepth > 0,
               let found = findMoveTabToNewWindowItem(in: child, remainingDepth: remainingDepth - 1) {
                return found
            }
        }
        return nil
    }

    private static func radioTabCount(in window: AXUIElement) -> Int? {
        var childrenRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, kAXChildrenAttribute as CFString, &childrenRef) == .success,
              let winChildren = childrenRef as? [AXUIElement] else {
            return nil
        }
        for child in winChildren {
            var roleRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(child, kAXRoleAttribute as CFString, &roleRef) == .success,
               (roleRef as? String) == (kAXTabGroupRole as String) {
                var tabChildrenRef: CFTypeRef?
                if AXUIElementCopyAttributeValue(child, kAXChildrenAttribute as CFString, &tabChildrenRef) == .success,
                   let tabChildren = tabChildrenRef as? [AXUIElement] {
                    var radioCount = 0
                    for tabChild in tabChildren {
                        var tabRoleRef: CFTypeRef?
                        if AXUIElementCopyAttributeValue(tabChild, kAXRoleAttribute as CFString, &tabRoleRef) == .success,
                           (tabRoleRef as? String) == (kAXRadioButtonRole as String) {
                            radioCount += 1
                        }
                    }
                    return radioCount
                }
            }
        }
        return nil
    }

    private static func cgWindowID(of element: AXUIElement) -> WindowID? {
        guard let fn = axGetWindowFn else {
            return nil
        }
        var cgWindowID: CGWindowID = 0
        guard fn(element, &cgWindowID) == .success, cgWindowID != 0 else {
            return nil
        }
        return WindowID(cgWindowID)
    }
}
