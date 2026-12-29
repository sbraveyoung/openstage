import AppKit
import ApplicationServices
import OpenStagePersistence
import CoreGraphics
import Darwin
import Foundation
import os

/// Pure `Sendable` abstraction over macOS Accessibility (`AXUIElement` / `AXObserver`).
/// Zero non-`Sendable` CF types (`AXUIElement`, `AXObserver`, `CFRunLoop`) cross this boundary.
public protocol AXClientProviding: Sendable {
    func isProcessTrusted() -> Bool
    func enumerateWindows(pid: pid_t) throws -> [AXWindowSnapshot]
    func readWindowSnapshot(pid: pid_t, windowID: WindowID) throws -> AXWindowSnapshot?
    func readFocusedWindowID(pid: pid_t) throws -> WindowID?
    func setWindowFrame(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect
    func setWindowFrameOneShotUnchecked(
        _ frame: CGRect,
        positionOnly: Bool,
        pid: pid_t,
        windowID: WindowID
    ) throws -> CGRect
    func setWindowFrameFastIntermediate(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect
    func setWindowPositionFast(
        _ origin: CGPoint,
        fallbackFrame: CGRect,
        pid: pid_t,
        windowID: WindowID,
        acceptAppliedFrame: (@Sendable (CGRect) -> Bool)?
    ) throws -> CGRect
    func raiseWindow(pid: pid_t, windowID: WindowID) throws
    func focusWindow(pid: pid_t, windowID: WindowID) throws
    func closeWindow(pid: pid_t, windowID: WindowID) throws
    func setMinimized(_ minimized: Bool, pid: pid_t, windowID: WindowID) throws
    func setWindowFullscreen(_ fullscreen: Bool, pid: pid_t, windowID: WindowID) throws
    func setApplicationHidden(_ hidden: Bool, pid: pid_t) throws
    func setApplicationFrontmost(pid: pid_t) throws
    func readWindowTitle(pid: pid_t, windowID: WindowID) throws -> String?
    func isEnhancedUserInterfaceEnabled(pid: pid_t) throws -> Bool
    func setEnhancedUserInterfaceEnabled(_ enabled: Bool, pid: pid_t) throws
    func attachObserver(pid: pid_t, onEvent: @escaping @Sendable (AXObserverNotificationEvent) -> Void) throws
    func detachObserver(pid: pid_t) throws
    func resolveWindowIDFromRemoteToken(_ token: Data) -> WindowID?
    func adjustHorizontalSplitterIfAvailable(pid: pid_t, windowID: WindowID, targetLeadingWidth: CGFloat) throws -> Bool
    func healInvertedCompanionOverlaysIfNeeded(pid: pid_t, windowID: WindowID) throws
}

public extension AXClientProviding {
    func setWindowFrameOneShotUnchecked(
        _ frame: CGRect,
        positionOnly: Bool,
        pid: pid_t,
        windowID: WindowID
    ) throws -> CGRect {
        try setWindowFrame(frame, pid: pid, windowID: windowID)
    }
    func setWindowFrameFastIntermediate(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect {
        try setWindowFrame(frame, pid: pid, windowID: windowID)
    }
    func setWindowPositionFast(
        _ origin: CGPoint,
        fallbackFrame: CGRect,
        pid: pid_t,
        windowID: WindowID,
        acceptAppliedFrame: (@Sendable (CGRect) -> Bool)?
    ) throws -> CGRect {
        try setWindowFrame(fallbackFrame, pid: pid, windowID: windowID)
    }
    func setMinimized(_ minimized: Bool, pid: pid_t, windowID: WindowID) throws {}
    func setWindowFullscreen(_ fullscreen: Bool, pid: pid_t, windowID: WindowID) throws {}
    func setApplicationHidden(_ hidden: Bool, pid: pid_t) throws {}
    func setApplicationFrontmost(pid: pid_t) throws {}
    func readWindowTitle(pid: pid_t, windowID: WindowID) throws -> String? {
        try readWindowSnapshot(pid: pid, windowID: windowID)?.title
    }
    func adjustHorizontalSplitterIfAvailable(pid: pid_t, windowID: WindowID, targetLeadingWidth: CGFloat) throws -> Bool {
        false
    }
    func healInvertedCompanionOverlaysIfNeeded(pid: pid_t, windowID: WindowID) throws {}
}

private struct AXElementBox: @unchecked Sendable {
    let element: AXUIElement
}

private struct CFArrayBox: @unchecked Sendable {
    let array: CFArray
}

private struct CFRunLoopBox: @unchecked Sendable {
    let runLoop: CFRunLoop
}

private struct CFRunLoopSourceBox: @unchecked Sendable {
    let source: CFRunLoopSource
}

private struct ContextPtrBox: @unchecked Sendable {
    let rawValue: UnsafeMutableRawPointer
}

private struct AXObserverBox: @unchecked Sendable {
    let observer: AXObserver
    let source: CFRunLoopSourceBox
    let runLoop: CFRunLoopBox
    let callbackContextPtr: ContextPtrBox
}

private final class ObserverCallbackContext: @unchecked Sendable {
    weak var client: LiveAXClient?
    let pid: pid_t

    init(client: LiveAXClient, pid: pid_t) {
        self.client = client
        self.pid = pid
    }
}

private struct AXPrivateSymbols: @unchecked Sendable {
    typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    typealias CreateWithRemoteTokenFn = @convention(c) (CFData) -> Unmanaged<AXUIElement>?
    typealias MainConnectionIDFn = @convention(c) () -> Int32
    typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    let getWindow: GetWindowFn?
    let createWithRemoteToken: CreateWithRemoteTokenFn?
    let mainConnectionID: MainConnectionIDFn?
    let copySpacesForWindows: CopySpacesForWindowsFn?

    static let shared = AXPrivateSymbols()

    private init() {
        let path = "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices"
        if let handle = dlopen(path, RTLD_LAZY) {
            if let sym = dlsym(handle, "_AXUIElementGetWindow") {
                self.getWindow = unsafeBitCast(sym, to: GetWindowFn.self)
            } else {
                self.getWindow = nil
            }
            if let sym = dlsym(handle, "_AXUIElementCreateWithRemoteToken") {
                self.createWithRemoteToken = unsafeBitCast(sym, to: CreateWithRemoteTokenFn.self)
            } else {
                self.createWithRemoteToken = nil
            }
        } else {
            self.getWindow = nil
            self.createWithRemoteToken = nil
        }

        let skyLightPath = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        if let slHandle = dlopen(skyLightPath, RTLD_LAZY | RTLD_LOCAL) {
            if let mc = dlsym(slHandle, "CGSMainConnectionID") ?? dlsym(slHandle, "SLSMainConnectionID") {
                self.mainConnectionID = unsafeBitCast(mc, to: MainConnectionIDFn.self)
            } else {
                self.mainConnectionID = nil
            }
            if let cs = dlsym(slHandle, "SLSCopySpacesForWindows") ?? dlsym(slHandle, "CGSCopySpacesForWindows") {
                self.copySpacesForWindows = unsafeBitCast(cs, to: CopySpacesForWindowsFn.self)
            } else {
                self.copySpacesForWindows = nil
            }
        } else {
            self.mainConnectionID = nil
            self.copySpacesForWindows = nil
        }
    }

    func hasAnyUserOrManagedSpace(windowID: WindowID) -> Bool? {
        guard let mainConnectionID, let copySpacesForWindows else { return nil }
        let cid = mainConnectionID()
        guard cid != 0 else { return nil }
        let cfWindows = [NSNumber(value: windowID.rawValue)] as CFArray
        guard let unmanaged = copySpacesForWindows(cid, 0x7, cfWindows) else { return nil }
        let arr = unmanaged.takeRetainedValue() as NSArray
        return arr.count > 0
    }
}

/// Public System-layer bridge over `_AXUIElementGetWindow` so higher targets never `dlopen` `HIServices` directly.
public enum AXPrivateWindowBridge {
    public static func windowID(for element: AXUIElement) -> CGWindowID? {
        guard let getWindow = AXPrivateSymbols.shared.getWindow else { return nil }
        var wid: CGWindowID = 0
        guard getWindow(element, &wid) == .success, wid != 0 else { return nil }
        return wid
    }
}

private let axObserverCallback: AXObserverCallback = { _, element, notification, refcon in
    guard let refcon else { return }
    let context = Unmanaged<ObserverCallbackContext>.fromOpaque(refcon).takeUnretainedValue()
    context.client?.handleObserverNotification(
        pid: context.pid,
        element: element,
        notification: notification as String
    )
}

/// Live `AXUIElement` & `AXObserver` implementation using `dlsym` private SPIs (`_AXUIElementGetWindow`
/// and `_AXUIElementCreateWithRemoteToken`), per-operation `AXUIElementSetMessagingTimeout`, and a
/// per-PID element cache for `CFEqual` resolution of `AXUIElementDestroyed` notifications.
public final class LiveAXClient: AXClientProviding, @unchecked Sendable {
    private struct PerPIDState: Sendable {
        var windowsByID: [WindowID: AXElementBox] = [:]
        var observedTitleWindows: [WindowID: AXElementBox] = [:]
        var observer: AXObserverBox?
        var onEvent: (@Sendable (AXObserverNotificationEvent) -> Void)?
    }

    private static let enhancedUIAttribute = "AXEnhancedUserInterface"
    private static let fullScreenAttribute = "AXFullScreen"
    private static let observedNotifications: [String] = [
        kAXWindowCreatedNotification,
        kAXUIElementDestroyedNotification,
        kAXWindowMovedNotification,
        kAXWindowResizedNotification,
        kAXWindowMiniaturizedNotification,
        kAXWindowDeminiaturizedNotification,
        kAXTitleChangedNotification,
        kAXFocusedWindowChangedNotification,
        kAXFocusedUIElementChangedNotification,
        kAXMainWindowChangedNotification,
        kAXApplicationActivatedNotification,
        kAXApplicationDeactivatedNotification,
        kAXApplicationHiddenNotification,
        kAXApplicationShownNotification
    ]

    public static var isGetWindowSymbolAvailable: Bool {
        AXPrivateSymbols.shared.getWindow != nil
    }

    public static var isRemoteTokenSymbolAvailable: Bool {
        AXPrivateSymbols.shared.createWithRemoteToken != nil
    }

    private struct StashedIDsProviderState: Sendable {
        var provider: (@Sendable () -> Set<WindowID>)?
    }

    private struct ExcludedManagedIDsProviderState: Sendable {
        var provider: (@Sendable (WindowID) -> Set<WindowID>)?
    }

    private struct MutabilityCacheEntry: Sendable {
        let pid: pid_t
        let isResizable: Bool
        let isMovable: Bool
    }

    private struct LayerZeroCacheEntry: Sendable {
        let uptime: TimeInterval
        let entries: [WindowServerSubwindowEntry]
    }

    private static let frameAttributeNamesBox = CFArrayBox(
        array: [kAXPositionAttribute as CFString, kAXSizeAttribute as CFString] as CFArray
    )
    private static var frameAttributeNames: CFArray { frameAttributeNamesBox.array }

    public let messagingTimeoutSeconds: Float
    private let windowServerFocus: any WindowServerFocusing
    private let now: @Sendable () -> Date
    private let lock = OSAllocatedUnfairLock(initialState: [pid_t: PerPIDState]())
    private let mutabilityCache = OSAllocatedUnfairLock<[WindowID: MutabilityCacheEntry]>(initialState: [:])
    private let layerZeroEntriesCache = OSAllocatedUnfairLock<LayerZeroCacheEntry?>(initialState: nil)
    private let stashedIDsProviderLock = OSAllocatedUnfairLock(initialState: StashedIDsProviderState())
    private let excludedManagedIDsProviderLock = OSAllocatedUnfairLock(initialState: ExcludedManagedIDsProviderState())

    public init(
        messagingTimeoutSeconds: Float = 0.75,
        stashedWindowIDsProvider: (@Sendable () -> Set<WindowID>)? = nil,
        now: @escaping @Sendable () -> Date = { Date() },
        windowServerFocus: any WindowServerFocusing = LiveWindowServerFocus.shared
    ) {
        self.messagingTimeoutSeconds = max(0.05, messagingTimeoutSeconds)
        self.windowServerFocus = windowServerFocus
        self.now = now
        if let stashedWindowIDsProvider {
            self.stashedIDsProviderLock.withLock { $0.provider = stashedWindowIDsProvider }
        }
    }

    /// Registers a provider returning window IDs currently alpha-stashed in `WindowStashJournal`
    /// so `enumerateWindows` exempts them from `meta.alpha < 0.02` ghost filtering.
    public func setStashedWindowIDsProvider(_ provider: (@Sendable () -> Set<WindowID>)?) {
        stashedIDsProviderLock.withLock { $0.provider = provider }
    }

    /// Registers a provider returning top-level managed window IDs (excluding the queried parent window)
    /// so companion overlay Z-order checks ignore independent same-PID managed windows.
    public func setExcludedManagedWindowIDsProvider(_ provider: (@Sendable (WindowID) -> Set<WindowID>)?) {
        excludedManagedIDsProviderLock.withLock { $0.provider = provider }
    }

    deinit {
        let states = lock.withLock { map -> [PerPIDState] in
            let all = Array(map.values)
            map.removeAll()
            return all
        }
        mutabilityCache.withLock { $0.removeAll() }
        for state in states {
            if let obs = state.observer {
                for box in state.observedTitleWindows.values {
                    _ = AXUIElementRemoveNotificationCompat(
                        observer: obs.observer,
                        element: box.element,
                        notification: kAXTitleChangedNotification as CFString
                    )
                }
                CFRunLoopRemoveSource(obs.runLoop.runLoop, obs.source.source, .defaultMode)
                CFRunLoopSourceInvalidate(obs.source.source)
                Unmanaged<ObserverCallbackContext>.fromOpaque(obs.callbackContextPtr.rawValue).release()
            }
        }
    }

    public func isProcessTrusted() -> Bool {
        AXIsProcessTrusted()
    }

    private static func isSelfPID(_ pid: pid_t) -> Bool {
        pid <= 0 || pid == ProcessInfo.processInfo.processIdentifier
    }

    public func enumerateWindows(pid: pid_t) throws -> [AXWindowSnapshot] {
        try enumerateWindows(pid: pid, precomputedCGMetadata: nil)
    }

    /// Enumerates manageable AX windows for `pid`, optionally reusing a pre-captured per-PID
    /// slice of `CGWindowListCopyWindowInfo(.optionAll)` so full-inventory refreshes avoid
    /// `O(P * W_system)` repeated WindowServer copies.
    public func enumerateWindows(
        pid: pid_t,
        precomputedCGMetadata: [UInt32: CGWindowMeta]?
    ) throws -> [AXWindowSnapshot] {
        guard !Self.isSelfPID(pid) else { return [] }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }

        let appElement = makeApplicationElement(pid: pid)
        var rawWindows: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &rawWindows)
        if err != .success {
            if err == .noValue {
                updateWindowCache(pid: pid, entries: [])
                return []
            }
            throw Self.mapAXError(err, context: "enumerateWindows(\(pid))", pid: pid)
        }

        guard let windowElements = rawWindows as? [AXUIElement] else {
            updateWindowCache(pid: pid, entries: [])
            return []
        }

        if windowElements.isEmpty {
            updateWindowCache(pid: pid, entries: [])
            return []
        }

        let focusedWindowElement = readElementAttribute(appElement, attribute: kAXFocusedWindowAttribute as CFString)
        let focusedWindowID = focusedWindowElement.flatMap(resolveWindowID(for:))
        let cgWindowInfoByID = precomputedCGMetadata ?? Self.captureCGWindowMetadata(forPID: pid)
        let stashedProvider = stashedIDsProviderLock.withLock { $0.provider }
        let stashedWindowIDs = stashedProvider?() ?? []
        let runningApp = NSRunningApplication(processIdentifier: pid)
        let isAppHidden = runningApp?.isHidden ?? false
        let appBundleIdentifier = runningApp?.bundleIdentifier

        struct AcceptedEntry {
            var snapshot: AXWindowSnapshot
            var element: AXUIElement
        }
        var accepted: [AcceptedEntry] = []
        var acceptedIndexByWindowID: [WindowID: Int] = [:]

        for windowElement in windowElements {
            guard let windowID = resolveWindowID(for: windowElement) else {
                continue
            }
            let meta = cgWindowInfoByID[windowID.rawValue]
            if let meta {
                if Self.shouldSkipCGWindow(
                    windowID: windowID,
                    layer: meta.layer,
                    alpha: meta.alpha,
                    stashedWindowIDs: stashedWindowIDs
                ) {
                    continue
                }
            }
            let snapshot = readSnapshot(
                for: windowElement,
                windowID: windowID,
                pid: pid,
                focusedWindowID: focusedWindowID
            )
            guard Self.isUserManageableAXWindow(snapshot, bundleIdentifier: appBundleIdentifier) else {
                continue
            }
            if !isAppHidden,
               !snapshot.isMinimized,
               !snapshot.isFullscreen,
               !stashedWindowIDs.contains(windowID),
               meta?.isOnscreen == false,
               AXPrivateSymbols.shared.hasAnyUserOrManagedSpace(windowID: windowID) == false {
                continue
            }
            // Deduplicate strictly by CGWindowID so distinct windows stacked at identical bounds
            // (e.g. TabStack / overlapping terminal or browser windows) are NEVER dropped.
            if let existingIndex = acceptedIndexByWindowID[windowID] {
                let existing = accepted[existingIndex].snapshot
                let existingScore = Self.preferenceScore(for: existing)
                let candidateScore = Self.preferenceScore(for: snapshot)
                if candidateScore > existingScore {
                    accepted[existingIndex] = AcceptedEntry(snapshot: snapshot, element: windowElement)
                }
                continue
            }
            acceptedIndexByWindowID[windowID] = accepted.count
            accepted.append(AcceptedEntry(snapshot: snapshot, element: windowElement))
        }

        let snapshots = accepted.map(\.snapshot)
        let cacheEntries = accepted.map { ($0.snapshot.windowID, AXElementBox(element: $0.element)) }
        updateWindowCache(pid: pid, entries: cacheEntries)
        return snapshots
    }

    /// Returns `true` if a WindowServer window entry should be filtered out during enumeration.
    /// Alpha-hidden windows recorded in `WindowStashJournal` are explicitly exempt from the
    /// `alpha < 0.02` ghost filter so stashed windows remain discoverable and restorable.
    public static func shouldSkipCGWindow(
        windowID: WindowID,
        layer: Int,
        alpha: Double,
        stashedWindowIDs: Set<WindowID>
    ) -> Bool {
        if layer != 0 {
            return true
        }
        if alpha < 0.02 && !stashedWindowIDs.contains(windowID) {
            return true
        }
        return false
    }

    /// Deduplicates AX window snapshots strictly by `WindowID` (`CGWindowID`), keeping the
    /// highest-scored snapshot per unique window ID without collapsing distinct windows that
    /// share identical frames.
    public static func deduplicateSnapshotsByWindowID(_ snapshots: [AXWindowSnapshot]) -> [AXWindowSnapshot] {
        var accepted: [AXWindowSnapshot] = []
        var indexByID: [WindowID: Int] = [:]
        for snapshot in snapshots {
            if let existingIndex = indexByID[snapshot.windowID] {
                if preferenceScore(for: snapshot) > preferenceScore(for: accepted[existingIndex]) {
                    accepted[existingIndex] = snapshot
                }
            } else {
                indexByID[snapshot.windowID] = accepted.count
                accepted.append(snapshot)
            }
        }
        return accepted
    }

    public struct CGWindowMeta: Sendable {
        public let layer: Int
        public let alpha: Double
        public let isOnscreen: Bool

        public init(layer: Int, alpha: Double, isOnscreen: Bool) {
            self.layer = layer
            self.alpha = alpha
            self.isOnscreen = isOnscreen
        }
    }

    /// Captures `CGWindowListCopyWindowInfo(.optionAll)` ONCE and buckets entries by owning PID
    /// for batch `WindowInventoryCoordinator.refreshAll()` scans.
    public static func captureCGWindowMetadataByPID() -> [pid_t: [UInt32: CGWindowMeta]] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return [:]
        }
        var grouped: [pid_t: [UInt32: CGWindowMeta]] = [:]
        for info in list {
            guard let ownerPID = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  ownerPID > 0,
                  let wid = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value else {
                continue
            }
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0
            let isOnscreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
            grouped[pid_t(ownerPID), default: [:]][wid] = CGWindowMeta(
                layer: layer,
                alpha: alpha,
                isOnscreen: isOnscreen
            )
        }
        return grouped
    }

    private static func captureCGWindowMetadata(forPID pid: pid_t) -> [UInt32: CGWindowMeta] {
        captureCGWindowMetadataByPID()[pid] ?? [:]
    }

    /// Reads ONLY `kAXTitleAttribute` for a single cached window element (1 AX RPC),
    /// avoiding full-PID re-enumeration for focused tab title fallback checks.
    public func readWindowTitle(pid: pid_t, windowID: WindowID) throws -> String? {
        guard !Self.isSelfPID(pid) else { return nil }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }
        let element = try resolveWindowElement(pid: pid, windowID: windowID)
        return readStringAttribute(element, attribute: kAXTitleAttribute as CFString)
    }

    private static let transientWebAppBundlePrefixes: [String] = [
        "com.google.chrome.app.",
        "com.microsoft.edgemac.app.",
        "com.brave.browser.app.",
        "com.apple.safari.webapp."
    ]

    /// Shared filter rejecting small transient `AXDialog`s and Chromium/Safari PWA permission
    /// popups (e.g. `320x154` notification prompts) that otherwise pollute Stage lists.
    public static func isSmallTransientDialogOrBubble(
        subrole: String?,
        bundleIdentifier: String? = nil,
        frame: CGRect,
        isMain: Bool,
        isMinimized: Bool,
        isFullscreen: Bool,
        isResizable: Bool = true
    ) -> Bool {
        let isCompactPopup = !isMinimized && !isFullscreen && frame.width <= 460 && frame.height <= 300
        if subrole == "AXDialog" {
            return !isResizable || isCompactPopup
        }
        guard isCompactPopup else { return false }
        if let bid = bundleIdentifier?.lowercased(),
           transientWebAppBundlePrefixes.contains(where: { bid.hasPrefix($0) }) {
            // Chromium / Safari PWA permission prompts (e.g. 320x154) are promoted to AXMain=true
            // whenever the real main window is hidden or minimized.
            return true
        }
        guard !isMain else { return false }
        return !isResizable
    }

    internal static func isUserManageableAXWindow(
        _ snapshot: AXWindowSnapshot,
        bundleIdentifier: String? = nil
    ) -> Bool {
        if let role = snapshot.role, role != "AXWindow" {
            return false
        }
        if let subrole = snapshot.subrole {
            let excludedSubroles: Set<String> = [
                "AXUnknown",
                "AXSystemDialog",
                "AXFloatingWindow",
                "AXSystemFloatingWindow",
                "AXPopover",
                "AXSheet",
                "AXDrawer",
                "AXHelpTag"
            ]
            if excludedSubroles.contains(subrole) {
                return false
            }
        }
        if isSmallTransientDialogOrBubble(
            subrole: snapshot.subrole,
            bundleIdentifier: bundleIdentifier,
            frame: snapshot.frame,
            isMain: snapshot.isMain,
            isMinimized: snapshot.isMinimized,
            isFullscreen: snapshot.isFullscreen,
            isResizable: snapshot.isResizable
        ) {
            return false
        }
        if !snapshot.isMinimized && !snapshot.isFullscreen {
            if snapshot.frame.width < 80 || snapshot.frame.height < 60 {
                return false
            }
        }
        return true
    }

    private static func preferenceScore(for snapshot: AXWindowSnapshot) -> Int {
        var score = 0
        if snapshot.isFocused { score += 100 }
        if snapshot.isMain { score += 50 }
        if snapshot.subrole == "AXStandardWindow" { score += 20 }
        if let title = snapshot.title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            score += 10
        }
        return score
    }

    public func readWindowSnapshot(pid: pid_t, windowID: WindowID) throws -> AXWindowSnapshot? {
        guard !Self.isSelfPID(pid) else { return nil }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }

        let appElement = makeApplicationElement(pid: pid)
        let focusedWindowElement = readElementAttribute(appElement, attribute: kAXFocusedWindowAttribute as CFString)
        let focusedWindowID = focusedWindowElement.flatMap(resolveWindowID(for:))

        if let cached = cachedElement(pid: pid, windowID: windowID) {
            if let resolvedID = resolveWindowID(for: cached), resolvedID == windowID {
                return readSnapshot(
                    for: cached,
                    windowID: windowID,
                    pid: pid,
                    focusedWindowID: focusedWindowID
                )
            }
        }

        let snapshots = try enumerateWindows(pid: pid)
        return snapshots.first(where: { $0.windowID == windowID })
    }

    public func readFocusedWindowID(pid: pid_t) throws -> WindowID? {
        guard !Self.isSelfPID(pid) else { return nil }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }

        let appElement = makeApplicationElement(pid: pid)
        var rawFocused: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &rawFocused)
        if err == .noValue || err == .attributeUnsupported {
            return nil
        }
        if err != .success {
            throw Self.mapAXError(err, context: "readFocusedWindowID(\(pid))", pid: pid)
        }
        guard let rawFocused, CFGetTypeID(rawFocused) == AXUIElementGetTypeID() else {
            return nil
        }
        let focusedElement = unsafeDowncast(rawFocused, to: AXUIElement.self)
        return resolveWindowID(for: focusedElement)
    }

    public func setWindowFrame(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect {
        guard !Self.isSelfPID(pid) else { return frame }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }

        let windowElement = try resolveWindowElement(pid: pid, windowID: windowID)
        let currentFrame = readFrame(for: windowElement)

        if Self.framesApproximatelyEqual(currentFrame, frame, tolerance: 0.5) {
            return currentFrame
        }

        let sizeChanged = abs(currentFrame.width - frame.width) > 0.5 || abs(currentFrame.height - frame.height) > 0.5
        let originChanged = abs(currentFrame.origin.x - frame.origin.x) > 0.5 || abs(currentFrame.origin.y - frame.origin.y) > 0.5

        // Size -> Position -> Size prevents cross-display constraint clamping; ignore attributeUnsupported on fixed-size windows.
        var didSetSize = false
        if sizeChanged {
            do {
                try setCGSizeAttribute(frame.size, on: windowElement, pid: pid, context: "setWindowFrame.size1")
                didSetSize = true
            } catch AXClientError.attributeUnsupported {
                didSetSize = false
            }
        }
        if originChanged || sizeChanged {
            try setCGPointAttribute(frame.origin, on: windowElement, pid: pid, context: "setWindowFrame.position")
        }
        if didSetSize {
            try? setCGSizeAttribute(frame.size, on: windowElement, pid: pid, context: "setWindowFrame.size2")
        }

        var applied = readFrame(for: windowElement)
        if abs(applied.origin.x - frame.origin.x) > 2.0 || abs(applied.origin.y - frame.origin.y) > 2.0 {
            try? setCGPointAttribute(frame.origin, on: windowElement, pid: pid, context: "setWindowFrame.position2")
            applied = readFrame(for: windowElement)
        }
        return applied
    }

    internal static func writeOneShotAttributes(
        positionOnly: Bool,
        setPosition: () throws -> Void,
        setSize: () throws -> Void
    ) rethrows {
        if positionOnly {
            try setPosition()
            return
        }
        // Size -> Position -> Size prevents right/bottom-edge clamping when moving an oversized window
        // (or restoring a corner-parked window) into a smaller pane without adding pre-read/readback IPC.
        try setSize()
        try setPosition()
        try setSize()
    }

    public func setWindowFrameOneShotUnchecked(
        _ frame: CGRect,
        positionOnly: Bool,
        pid: pid_t,
        windowID: WindowID
    ) throws -> CGRect {
        guard !Self.isSelfPID(pid) else { return frame }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }

        let windowElement = try resolveWindowElement(pid: pid, windowID: windowID)
        var supportsSize = !positionOnly
        try Self.writeOneShotAttributes(
            positionOnly: positionOnly,
            setPosition: {
                try setCGPointAttribute(frame.origin, on: windowElement, pid: pid, context: "setWindowFrameOneShot.position")
            },
            setSize: {
                guard supportsSize else { return }
                do {
                    try setCGSizeAttribute(frame.size, on: windowElement, pid: pid, context: "setWindowFrameOneShot.size")
                } catch AXClientError.attributeUnsupported {
                    // Fixed-size windows keep their intrinsic dimensions.
                    supportsSize = false
                }
            }
        )
        return frame
    }

    public func setWindowFrameFastIntermediate(_ frame: CGRect, pid: pid_t, windowID: WindowID) throws -> CGRect {
        guard !Self.isSelfPID(pid) else { return frame }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }

        let windowElement = try resolveWindowElement(pid: pid, windowID: windowID)
        try setCGPointAttribute(frame.origin, on: windowElement, pid: pid, context: "setWindowFrameFastIntermediate.position")
        do {
            try setCGSizeAttribute(frame.size, on: windowElement, pid: pid, context: "setWindowFrameFastIntermediate.size")
        } catch AXClientError.attributeUnsupported {
            // Fixed-size windows keep their intrinsic dimensions.
        }
        return frame
    }

    public func setWindowPositionFast(
        _ origin: CGPoint,
        fallbackFrame: CGRect,
        pid: pid_t,
        windowID: WindowID,
        acceptAppliedFrame: (@Sendable (CGRect) -> Bool)?
    ) throws -> CGRect {
        guard !Self.isSelfPID(pid) else { return fallbackFrame }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }

        let windowElement = try resolveWindowElement(pid: pid, windowID: windowID)
        try setCGPointAttribute(origin, on: windowElement, pid: pid, context: "setWindowPositionFast.position")
        var applied = readFrame(for: windowElement)
        if acceptAppliedFrame?(applied) == true {
            return applied
        }
        if abs(applied.origin.x - origin.x) > 2.0 || abs(applied.origin.y - origin.y) > 2.0 {
            try? setCGPointAttribute(origin, on: windowElement, pid: pid, context: "setWindowPositionFast.position2")
            applied = readFrame(for: windowElement)
        }
        return applied
    }

    public static func parentProcessID(of pid: pid_t) -> pid_t? {
        guard pid > 0 else { return nil }
        var kp = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard Darwin.sysctl(&mib, u_int(mib.count), &kp, &size, nil, 0) == 0,
              size > 0 else {
            return nil
        }
        let ppid = kp.kp_eproc.e_ppid
        return ppid > 0 ? ppid : nil
    }

    private func captureFrontToBackLayerZeroEntries(bypassCache: Bool = false) -> [WindowServerSubwindowEntry] {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        if !bypassCache,
           let cached = layerZeroEntriesCache.withLock({ $0 }),
           nowUptime - cached.uptime <= 0.035 {
            return cached.entries
        }
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return []
        }
        let entries = list.compactMap { info -> WindowServerSubwindowEntry? in
            let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0
            guard layer == 0,
                  let num = (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  num > 0,
                  let pidVal = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  pidVal > 0,
                  let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
                  let bounds = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  bounds.width >= 120,
                  bounds.height >= 120 else {
                return nil
            }
            return WindowServerSubwindowEntry(
                windowID: WindowID(num),
                ownerPID: pid_t(pidVal),
                frame: bounds,
                layer: layer,
                isOnScreen: true
            )
        }
        layerZeroEntriesCache.withLock {
            $0 = LayerZeroCacheEntry(uptime: nowUptime, entries: entries)
        }
        return entries
    }

    public func invalidateLayerZeroEntriesCache() {
        layerZeroEntriesCache.withLock { $0 = nil }
    }

    private func evaluateCompanionZOrder(
        forParentWindowID windowID: WindowID,
        pid: pid_t,
        bypassCache: Bool = false
    ) -> (entries: [WindowServerSubwindowEntry], parentIndex: Int?, companions: [WindowServerSubwindowEntry], evaluation: ParentRaiseZOrderEvaluation) {
        let entries = captureFrontToBackLayerZeroEntries(bypassCache: bypassCache)
        guard let parentIdx = entries.firstIndex(where: { $0.windowID == windowID && $0.ownerPID == pid }) else {
            return (
                entries,
                nil,
                [],
                ParentRaiseZOrderEvaluation(shouldSkipParentRaise: false, companionsToReRaiseBackToFront: [])
            )
        }
        let parentEntry = entries[parentIdx]
        var childCache: [pid_t: Bool] = [:]
        let isChildOfParent: (pid_t) -> Bool = { candidatePID in
            if let cached = childCache[candidatePID] {
                return cached
            }
            let isChild = Self.parentProcessID(of: candidatePID) == pid
            childCache[candidatePID] = isChild
            return isChild
        }
        let excludedIDs = excludedManagedIDsProviderLock.withLock { $0.provider }?(windowID) ?? []
        let companions = AttachedSubwindowGeometry.companionOverlayEntries(
            parentWindowID: windowID,
            parentPID: pid,
            parentFrame: parentEntry.frame,
            entries: entries,
            excludedManagedWindowIDs: excludedIDs,
            childProcessCheck: isChildOfParent
        )
        let evaluation = AttachedSubwindowGeometry.evaluateParentRaiseZOrder(
            parentWindowID: windowID,
            parentPID: pid,
            frontToBackEntries: entries,
            companions: companions,
            selfPID: ProcessInfo.processInfo.processIdentifier,
            childProcessCheck: isChildOfParent
        )
        return (entries, parentIdx, companions, evaluation)
    }

    private func raiseWindowIfResolvable(pid: pid_t, windowID: WindowID) {
        guard pid > 0, !Self.isSelfPID(pid) else { return }
        guard let windowElement = try? resolveWindowElement(pid: pid, windowID: windowID) else { return }
        _ = AXUIElementPerformAction(windowElement, kAXRaiseAction as CFString)
    }

    public func raiseWindow(pid: pid_t, windowID: WindowID) throws {
        guard !Self.isSelfPID(pid) else { return }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }
        let zEval = evaluateCompanionZOrder(forParentWindowID: windowID, pid: pid).evaluation
        if zEval.shouldSkipParentRaise {
            return
        }
        let windowElement = try resolveWindowElement(pid: pid, windowID: windowID)
        let err = AXUIElementPerformAction(windowElement, kAXRaiseAction as CFString)
        invalidateLayerZeroEntriesCache()
        if err != .success && err != .actionUnsupported {
            throw Self.mapAXError(err, context: "raiseWindow(\(windowID.rawValue))", pid: pid)
        }
        for comp in zEval.companionsToReRaiseBackToFront {
            raiseWindowIfResolvable(pid: comp.ownerPID, windowID: comp.windowID)
        }
    }

    public func focusWindow(pid: pid_t, windowID: WindowID) throws {
        guard !Self.isSelfPID(pid) else { return }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }
        let zContext = evaluateCompanionZOrder(forParentWindowID: windowID, pid: pid)
        let zEval = zContext.evaluation

        // Direct WindowServer frontmost activation avoids synthetic mouse-click injection
        // (`SLPSPostEventRecordTo`); best-effort AX key-window promotion updates multi-window apps cleanly.
        if !zEval.shouldSkipParentRaise && windowServerFocus.focusWindow(pid: pid, windowID: windowID) {
            if let windowElement = try? resolveWindowElement(pid: pid, windowID: windowID) {
                let appElement = makeApplicationElement(pid: pid)
                _ = AXUIElementSetAttributeValue(
                    windowElement,
                    kAXMinimizedAttribute as CFString,
                    kCFBooleanFalse
                )
                _ = AXUIElementSetAttributeValue(windowElement, kAXMainAttribute as CFString, kCFBooleanTrue)
                _ = AXUIElementSetAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, windowElement)
                _ = AXUIElementPerformAction(windowElement, kAXRaiseAction as CFString)
            }
            invalidateLayerZeroEntriesCache()
            for comp in zEval.companionsToReRaiseBackToFront {
                raiseWindowIfResolvable(pid: comp.ownerPID, windowID: comp.windowID)
            }
            if !zContext.companions.isEmpty {
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    guard let self else { return }
                    try? self.healInvertedCompanionOverlaysIfNeeded(pid: pid, windowID: windowID)
                }
            }
            return
        }

        let appElement = makeApplicationElement(pid: pid)
        let windowElement = try resolveWindowElement(pid: pid, windowID: windowID)

        _ = AXUIElementSetAttributeValue(
            windowElement,
            kAXMinimizedAttribute as CFString,
            kCFBooleanFalse
        )
        _ = AXUIElementSetAttributeValue(windowElement, kAXMainAttribute as CFString, kCFBooleanTrue)
        _ = AXUIElementSetAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, windowElement)

        // Perform AXRaise BEFORE activating owning application so app activation keeps child-process
        // overlays (`WeChatAppEx`) and docked subwindows ordered above the main window.
        if !zEval.shouldSkipParentRaise {
            let raiseErr = AXUIElementPerformAction(windowElement, kAXRaiseAction as CFString)
            invalidateLayerZeroEntriesCache()
            if raiseErr != .success && raiseErr != .actionUnsupported {
                throw Self.mapAXError(raiseErr, context: "focusWindow.raise(\(windowID.rawValue))", pid: pid)
            }
        }

        let postActivationCompanionHeal: (@Sendable () -> Void)?
        if zContext.companions.isEmpty {
            postActivationCompanionHeal = nil
        } else {
            postActivationCompanionHeal = { [weak self] in
                guard let self else { return }
                DispatchQueue.global(qos: .userInitiated).async {
                    try? self.healInvertedCompanionOverlaysIfNeeded(pid: pid, windowID: windowID)
                }
            }
        }

        Self.activateOwningApplication(pid: pid, onActivated: postActivationCompanionHeal)

        let frontErr = AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        invalidateLayerZeroEntriesCache()
        if frontErr != .success && frontErr != .attributeUnsupported {
            throw Self.mapAXError(frontErr, context: "focusWindow.frontmost(\(pid))", pid: pid)
        }

        for comp in zEval.companionsToReRaiseBackToFront {
            raiseWindowIfResolvable(pid: comp.ownerPID, windowID: comp.windowID)
        }

        Self.reassertActivationIfNeeded(pid: pid, onActivated: postActivationCompanionHeal)
    }

    public func healInvertedCompanionOverlaysIfNeeded(pid: pid_t, windowID: WindowID) throws {
        guard !Self.isSelfPID(pid) else { return }
        guard isProcessTrusted() else { return }
        let context = evaluateCompanionZOrder(forParentWindowID: windowID, pid: pid, bypassCache: true)
        guard let parentIdx = context.parentIndex, !context.companions.isEmpty else {
            return
        }
        let hasInvertedCompanion = context.companions.contains { comp in
            guard let compIdx = context.entries.firstIndex(where: { $0.windowID == comp.windowID }) else {
                return false
            }
            return compIdx > parentIdx
        }
        guard hasInvertedCompanion else { return }
        for comp in context.evaluation.companionsToReRaiseBackToFront {
            raiseWindowIfResolvable(pid: comp.ownerPID, windowID: comp.windowID)
        }
    }

    public func setMinimized(_ minimized: Bool, pid: pid_t, windowID: WindowID) throws {
        guard !Self.isSelfPID(pid) else { return }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }
        let windowElement = try resolveWindowElement(pid: pid, windowID: windowID)
        let err = AXUIElementSetAttributeValue(
            windowElement,
            kAXMinimizedAttribute as CFString,
            minimized ? kCFBooleanTrue : kCFBooleanFalse
        )
        if err != .success && err != .attributeUnsupported {
            throw Self.mapAXError(err, context: "setMinimized(\(minimized), \(windowID.rawValue))", pid: pid)
        }
    }

    public func setWindowFullscreen(_ fullscreen: Bool, pid: pid_t, windowID: WindowID) throws {
        guard !Self.isSelfPID(pid) else { return }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }
        let windowElement = try resolveWindowElement(pid: pid, windowID: windowID)
        let err = AXUIElementSetAttributeValue(
            windowElement,
            Self.fullScreenAttribute as CFString,
            fullscreen ? kCFBooleanTrue : kCFBooleanFalse
        )
        if err != .success && err != .attributeUnsupported {
            throw Self.mapAXError(err, context: "setWindowFullscreen(\(fullscreen), \(windowID.rawValue))", pid: pid)
        }
    }

    public func setApplicationHidden(_ hidden: Bool, pid: pid_t) throws {
        guard !Self.isSelfPID(pid) else { return }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }
        let appElement = makeApplicationElement(pid: pid)
        let err = AXUIElementSetAttributeValue(
            appElement,
            kAXHiddenAttribute as CFString,
            hidden ? kCFBooleanTrue : kCFBooleanFalse
        )
        if err != .success && err != .attributeUnsupported {
            throw Self.mapAXError(err, context: "setApplicationHidden(\(hidden), \(pid))", pid: pid)
        }
    }

    public func setApplicationFrontmost(pid: pid_t) throws {
        guard !Self.isSelfPID(pid) else { return }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }
        let appElement = makeApplicationElement(pid: pid)
        _ = AXUIElementSetAttributeValue(appElement, kAXHiddenAttribute as CFString, kCFBooleanFalse)
        let err = AXUIElementSetAttributeValue(appElement, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        if err != .success && err != .attributeUnsupported {
            throw Self.mapAXError(err, context: "setApplicationFrontmost(\(pid))", pid: pid)
        }
    }

    private static func performOnMainAsync(_ work: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
            return
        }
        DispatchQueue.main.async {
            MainActor.assumeIsolated { work() }
        }
    }

    private static func performAppActivationOnMain(
        pid: pid_t,
        requireInactive: Bool,
        onActivated: (@Sendable () -> Void)? = nil
    ) {
        guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier else { return }
        performOnMainAsync {
            guard let app = NSRunningApplication(processIdentifier: pid),
                  !app.isTerminated,
                  (!requireInactive || !app.isActive) else {
                return
            }
            if app.isHidden {
                app.unhide()
            }
            NSApp?.yieldActivation(to: app)
            _ = app.activate()
            onActivated?()
        }
    }

    private static func activateOwningApplication(
        pid: pid_t,
        onActivated: (@Sendable () -> Void)? = nil
    ) {
        performAppActivationOnMain(pid: pid, requireInactive: false, onActivated: onActivated)
    }

    private static func reassertActivationIfNeeded(
        pid: pid_t,
        onActivated: (@Sendable () -> Void)? = nil
    ) {
        performAppActivationOnMain(pid: pid, requireInactive: true, onActivated: onActivated)
    }

    public func closeWindow(pid: pid_t, windowID: WindowID) throws {
        guard !Self.isSelfPID(pid) else { return }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }
        let windowElement = try resolveWindowElement(pid: pid, windowID: windowID)
        guard let closeButton = readElementAttribute(windowElement, attribute: kAXCloseButtonAttribute as CFString) else {
            throw AXClientError.attributeUnsupported(kAXCloseButtonAttribute)
        }
        let err = AXUIElementPerformAction(closeButton, kAXPressAction as CFString)
        if err != .success {
            throw Self.mapAXError(err, context: "closeWindow(\(windowID.rawValue))", pid: pid)
        }
    }

    public func isEnhancedUserInterfaceEnabled(pid: pid_t) throws -> Bool {
        guard !Self.isSelfPID(pid) else { return false }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }
        let appElement = makeApplicationElement(pid: pid)
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, Self.enhancedUIAttribute as CFString, &value)
        if err == .attributeUnsupported || err == .noValue {
            return false
        }
        if err != .success {
            throw Self.mapAXError(err, context: "isEnhancedUserInterfaceEnabled(\(pid))", pid: pid)
        }
        return (value as? Bool) ?? false
    }

    public func setEnhancedUserInterfaceEnabled(_ enabled: Bool, pid: pid_t) throws {
        guard !Self.isSelfPID(pid) else { return }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }
        let appElement = makeApplicationElement(pid: pid)
        let err = AXUIElementSetAttributeValue(
            appElement,
            Self.enhancedUIAttribute as CFString,
            enabled ? kCFBooleanTrue : kCFBooleanFalse
        )
        if err == .attributeUnsupported {
            throw AXClientError.attributeUnsupported("AXEnhancedUserInterface")
        }
        if err != .success {
            throw Self.mapAXError(err, context: "setEnhancedUserInterfaceEnabled(\(pid))", pid: pid)
        }
    }

    public func attachObserver(
        pid: pid_t,
        onEvent: @escaping @Sendable (AXObserverNotificationEvent) -> Void
    ) throws {
        guard !Self.isSelfPID(pid) else { return }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }

        // Detach any prior observer for this PID cleanly first.
        try detachObserver(pid: pid)

        var observerRef: AXObserver?
        let createErr = AXObserverCreate(pid, axObserverCallback, &observerRef)
        guard createErr == .success, let observer = observerRef else {
            throw Self.mapAXError(createErr, context: "AXObserverCreate(\(pid))", pid: pid)
        }

        let appElement = makeApplicationElement(pid: pid)
        let callbackContext = ObserverCallbackContext(client: self, pid: pid)
        let unmanagedContext = Unmanaged.passRetained(callbackContext)
        let contextPtr = unmanagedContext.toOpaque()

        var addedAny = false
        for notification in Self.observedNotifications {
            let addErr = AXObserverAddNotification(observer, appElement, notification as CFString, contextPtr)
            if addErr == .success || addErr == .notificationAlreadyRegistered {
                addedAny = true
            }
        }

        if !addedAny {
            unmanagedContext.release()
            throw AXClientError.cannotComplete(pid)
        }

        let runLoop = CFRunLoopGetCurrent()!
        let source = AXObserverGetRunLoopSource(observer)
        CFRunLoopAddSource(runLoop, source, .defaultMode)

        let observerBox = AXObserverBox(
            observer: observer,
            source: CFRunLoopSourceBox(source: source),
            runLoop: CFRunLoopBox(runLoop: runLoop),
            callbackContextPtr: ContextPtrBox(rawValue: contextPtr)
        )

        lock.withLock { map in
            var state = map[pid] ?? PerPIDState()
            state.observer = observerBox
            state.onEvent = onEvent
            map[pid] = state
        }
        syncPerWindowTitleNotifications(pid: pid)
    }

    public func detachObserver(pid: pid_t) throws {
        let removedState: PerPIDState? = lock.withLock { map in
            map.removeValue(forKey: pid)
        }
        invalidateWindowMutabilityCache(forPID: pid)

        guard let removedBox = removedState?.observer else { return }

        if let removedTitleWindows = removedState?.observedTitleWindows {
            for box in removedTitleWindows.values {
                _ = AXUIElementRemoveNotificationCompat(
                    observer: removedBox.observer,
                    element: box.element,
                    notification: kAXTitleChangedNotification as CFString
                )
            }
        }
        let appElement = makeApplicationElement(pid: pid)
        for notification in Self.observedNotifications {
            _ = AXUIElementRemoveNotificationCompat(
                observer: removedBox.observer,
                element: appElement,
                notification: notification as CFString
            )
        }
        CFRunLoopRemoveSource(removedBox.runLoop.runLoop, removedBox.source.source, .defaultMode)
        CFRunLoopSourceInvalidate(removedBox.source.source)
        Unmanaged<ObserverCallbackContext>.fromOpaque(removedBox.callbackContextPtr.rawValue).release()
    }

    public func resolveWindowIDFromRemoteToken(_ token: Data) -> WindowID? {
        guard let fn = AXPrivateSymbols.shared.createWithRemoteToken else {
            return nil
        }
        guard let element = fn(token as CFData)?.takeRetainedValue() else {
            return nil
        }
        return resolveWindowID(for: element)
    }

    public func adjustHorizontalSplitterIfAvailable(
        pid: pid_t,
        windowID: WindowID,
        targetLeadingWidth: CGFloat
    ) throws -> Bool {
        guard !Self.isSelfPID(pid) else { return false }
        guard isProcessTrusted() else {
            throw AXClientError.accessibilityNotTrusted
        }
        let windowElement = try resolveWindowElement(pid: pid, windowID: windowID)
        let windowFrame = readFrame(for: windowElement)
        guard windowFrame.width >= 300,
              targetLeadingWidth >= 200,
              targetLeadingWidth < windowFrame.width - 200 else {
            return false
        }

        let targetX = windowFrame.minX + targetLeadingWidth
        var queue: [(element: AXUIElement, depth: Int)] = [(windowElement, 0)]
        var head = 0
        var visited = 0
        let maxDepth = 5
        let maxVisited = 160

        while head < queue.count && visited < maxVisited {
            let (current, depth) = queue[head]
            head += 1
            visited += 1

            let role = readStringAttribute(current, attribute: kAXRoleAttribute as CFString)
            if role == (kAXSplitGroupRole as String) {
                let orientation = readStringAttribute(current, attribute: kAXOrientationAttribute as CFString)
                if orientation == nil || orientation == (kAXHorizontalOrientationValue as String) {
                    let splitters = readElementArrayAttribute(current, attribute: kAXSplittersAttribute as CFString)
                    for splitter in splitters {
                        if tryAdjustVerticalDividerElement(splitter, windowFrame: windowFrame, targetX: targetX, targetLeadingWidth: targetLeadingWidth) {
                            return true
                        }
                    }
                }
            } else if role == (kAXSplitterRole as String) {
                if tryAdjustVerticalDividerElement(current, windowFrame: windowFrame, targetX: targetX, targetLeadingWidth: targetLeadingWidth) {
                    return true
                }
            }

            if depth < maxDepth {
                let children = readElementArrayAttribute(current, attribute: kAXChildrenAttribute as CFString)
                for child in children {
                    if queue.count >= maxVisited { break }
                    queue.append((child, depth + 1))
                }
            }
        }
        return false
    }

    private func tryAdjustVerticalDividerElement(
        _ splitter: AXUIElement,
        windowFrame: CGRect,
        targetX: CGFloat,
        targetLeadingWidth: CGFloat
    ) -> Bool {
        let size = readCGSizeAttribute(splitter, attribute: kAXSizeAttribute as CFString) ?? .zero
        guard size.height >= windowFrame.height * 0.45, size.width <= 28 else {
            return false
        }
        guard let initialOrigin = readCGPointAttribute(splitter, attribute: kAXPositionAttribute as CFString) else {
            return false
        }

        var posSettable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(splitter, kAXPositionAttribute as CFString, &posSettable) == .success,
           posSettable.boolValue {
            var nextPoint = CGPoint(x: targetX, y: initialOrigin.y)
            if let axVal = AXValueCreate(.cgPoint, &nextPoint),
               AXUIElementSetAttributeValue(splitter, kAXPositionAttribute as CFString, axVal) == .success,
               let afterPos = readCGPointAttribute(splitter, attribute: kAXPositionAttribute as CFString) {
                let movedCloser = abs(afterPos.x - targetX) <= 24
                    || (abs(initialOrigin.x - targetX) - abs(afterPos.x - targetX)) >= 16
                if movedCloser {
                    return true
                }
            }
        }

        var valueSettable = DarwinBoolean(false)
        if AXUIElementIsAttributeSettable(splitter, kAXValueAttribute as CFString, &valueSettable) == .success,
           valueSettable.boolValue {
            let minVal = readNumberAttribute(splitter, attribute: kAXMinValueAttribute as CFString) ?? 0
            let maxVal = readNumberAttribute(splitter, attribute: kAXMaxValueAttribute as CFString) ?? windowFrame.width
            let desiredValue = min(maxVal, max(minVal, targetLeadingWidth))
            let nsNum = NSNumber(value: Double(desiredValue))
            if AXUIElementSetAttributeValue(splitter, kAXValueAttribute as CFString, nsNum) == .success,
               let afterPos = readCGPointAttribute(splitter, attribute: kAXPositionAttribute as CFString) {
                let movedCloser = abs(afterPos.x - targetX) <= 24
                    || (abs(initialOrigin.x - targetX) - abs(afterPos.x - targetX)) >= 16
                if movedCloser {
                    return true
                }
            }
        }
        return false
    }

    // MARK: - Error Mapping & Helpers

    private static let apiDisabledHandlerLock = OSAllocatedUnfairLock<
        (handler: (@Sendable () -> Void)?, lastFiredUptime: TimeInterval)
    >(initialState: (nil, -.infinity))

    /// Registers a throttled process-wide callback invoked whenever any live Accessibility IPC
    /// returns `AXError.apiDisabled`, allowing `PermissionsManager` to detect background TCC revocation immediately.
    public static func setAPIDisabledObserver(_ handler: (@Sendable () -> Void)?) {
        apiDisabledHandlerLock.withLock { state in
            state.handler = handler
            state.lastFiredUptime = -.infinity
        }
    }

    public static func mapAXError(_ error: AXError, context: String, pid: pid_t = 0) -> AXClientError {
        switch error {
        case .invalidUIElement:
            return .invalidElement
        case .cannotComplete:
            return .cannotComplete(pid)
        case .attributeUnsupported:
            return .attributeUnsupported(context)
        case .actionUnsupported:
            return .actionUnsupported(context)
        case .apiDisabled:
            let nowUptime = ProcessInfo.processInfo.systemUptime
            let handlerToInvoke: (@Sendable () -> Void)? = apiDisabledHandlerLock.withLock { state in
                guard let handler = state.handler,
                      nowUptime - state.lastFiredUptime >= 0.5 else {
                    return nil
                }
                state.lastFiredUptime = nowUptime
                return handler
            }
            handlerToInvoke?()
            return .apiDisabled
        case .notImplemented:
            return .symbolUnavailable(context)
        default:
            return .axError(error.rawValue, context: context)
        }
    }

    fileprivate func handleObserverNotification(pid: pid_t, element: AXUIElement, notification: String) {
        if notification == kAXFocusedUIElementChangedNotification {
            let isText = FocusedElementRoleCache.isTextInputAXElement(element)
            FocusedElementRoleCache.shared.update(pid: pid, isTextInput: isText)
            return
        }
        if notification == kAXApplicationActivatedNotification {
            FocusedElementRoleCache.shared.refreshOnCurrentAXThread(pid: pid, markAsFrontmost: true)
        }
        guard let kind = Self.mapNotificationKind(notification) else {
            return
        }

        let resolvedWindowID: WindowID?
        if kind == .windowDestroyed {
            // Never perform AX IPC on a destroyed AXUIElement; resolve via CFEqual on our cache.
            resolvedWindowID = resolveAndEvictDestroyedElement(pid: pid, destroyedElement: element)
        } else if Self.isWindowLevelNotification(kind) {
            let elementBox = AXElementBox(element: element)
            let cacheLookup = lock.withLock { map -> (matchedWID: WindowID?, hasCachedWindows: Bool) in
                guard let state = map[pid] else { return (nil, false) }
                for (wid, box) in state.windowsByID where CFEqual(box.element, elementBox.element) {
                    return (wid, true)
                }
                return (nil, !state.windowsByID.isEmpty)
            }
            if let matchedWID = cacheLookup.matchedWID {
                resolvedWindowID = matchedWID
            } else if kind == .titleChanged && cacheLookup.hasCachedWindows {
                // Drop noisy child-element title updates (e.g. Quick Look playback counters)
                // without hitting `_AXUIElementGetWindow` or clobbering `windowsByID`.
                return
            } else {
                let wid = resolveWindowID(for: element)
                if let wid {
                    let alreadyCached = lock.withLock { $0[pid]?.windowsByID[wid] != nil }
                    if !alreadyCached,
                       readStringAttribute(element, attribute: kAXRoleAttribute as CFString) == (kAXWindowRole as String) {
                        cacheWindowElement(pid: pid, windowID: wid, element: element)
                    }
                }
                resolvedWindowID = wid
            }
        } else {
            resolvedWindowID = nil
        }

        let callback = lock.withLock { $0[pid]?.onEvent }
        callback?(AXObserverNotificationEvent(pid: pid, windowID: resolvedWindowID, kind: kind, timestamp: now()))
    }

    private func AXUIElementRemoveNotificationCompat(
        observer: AXObserver,
        element: AXUIElement,
        notification: CFString
    ) -> AXError {
        AXObserverRemoveNotification(observer, element, notification)
    }

    private func makeApplicationElement(pid: pid_t) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, messagingTimeoutSeconds)
        return element
    }

    private func resolveWindowElement(pid: pid_t, windowID: WindowID) throws -> AXUIElement {
        if let cached = cachedElement(pid: pid, windowID: windowID),
           resolveWindowID(for: cached) == windowID {
            return cached
        }

        let appElement = makeApplicationElement(pid: pid)
        var rawWindows: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &rawWindows)
        if err != .success {
            throw Self.mapAXError(err, context: "resolveWindowElement(\(pid))", pid: pid)
        }
        guard let windowElements = rawWindows as? [AXUIElement] else {
            throw AXClientError.invalidWindowID(windowID)
        }

        var entries: [(WindowID, AXElementBox)] = []
        var matched: AXUIElement?
        for element in windowElements {
            if let resolvedID = resolveWindowID(for: element) {
                entries.append((resolvedID, AXElementBox(element: element)))
                if resolvedID == windowID {
                    matched = element
                }
            }
        }
        updateWindowCache(pid: pid, entries: entries)

        guard let matched else {
            throw AXClientError.invalidWindowID(windowID)
        }
        return matched
    }

    private func resolveWindowID(for element: AXUIElement) -> WindowID? {
        guard let getWindow = AXPrivateSymbols.shared.getWindow else {
            return nil
        }
        var rawWindowID: CGWindowID = 0
        let err = getWindow(element, &rawWindowID)
        guard err == .success, rawWindowID != 0 else {
            return nil
        }
        return WindowID(rawValue: rawWindowID)
    }

    private static let snapshotBatchAttributes: [String] = [
        kAXTitleAttribute,
        kAXRoleAttribute,
        kAXSubroleAttribute,
        kAXIdentifierAttribute,
        kAXDocumentAttribute,
        kAXPositionAttribute,
        kAXSizeAttribute,
        kAXMinimizedAttribute,
        kAXMainAttribute,
        fullScreenAttribute,
        kAXFocusedAttribute
    ]

    private func readSnapshot(
        for element: AXUIElement,
        windowID: WindowID,
        pid: pid_t,
        focusedWindowID: WindowID?
    ) -> AXWindowSnapshot {
        var title: String?
        var role: String?
        var subrole: String?
        var identifier: String?
        var documentURL: String?
        var origin = CGPoint.zero
        var size = CGSize.zero
        var isMinimized = false
        var isMain = false
        var isFullscreen = false
        var isFocusedAttr = false

        var valuesRef: CFArray?
        let batchErr = AXUIElementCopyMultipleAttributeValues(
            element,
            Self.snapshotBatchAttributes as CFArray,
            [],
            &valuesRef
        )
        if batchErr == .success, let rawValues = valuesRef as? [Any], rawValues.count >= 11 {
            func validValue(at index: Int) -> Any? {
                let candidate = rawValues[index]
                let cfObj = candidate as AnyObject
                if CFGetTypeID(cfObj) == AXValueGetTypeID() {
                    let axVal = unsafeDowncast(cfObj, to: AXValue.self)
                    if AXValueGetType(axVal) == .axError {
                        return nil
                    }
                }
                return candidate
            }
            func boolValue(at index: Int) -> Bool {
                guard let val = validValue(at: index) else { return false }
                if let b = val as? Bool { return b }
                if let n = val as? NSNumber { return n.boolValue }
                return false
            }

            title = validValue(at: 0) as? String
            role = validValue(at: 1) as? String
            subrole = validValue(at: 2) as? String
            identifier = validValue(at: 3) as? String
            documentURL = Self.normalizeDocumentAttributeValue(validValue(at: 4))
            if let posVal = validValue(at: 5) {
                let cfObj = posVal as AnyObject
                if CFGetTypeID(cfObj) == AXValueGetTypeID() {
                    let axVal = unsafeDowncast(cfObj, to: AXValue.self)
                    AXValueGetValue(axVal, .cgPoint, &origin)
                }
            }
            if let sizeVal = validValue(at: 6) {
                let cfObj = sizeVal as AnyObject
                if CFGetTypeID(cfObj) == AXValueGetTypeID() {
                    let axVal = unsafeDowncast(cfObj, to: AXValue.self)
                    AXValueGetValue(axVal, .cgSize, &size)
                }
            }
            isMinimized = boolValue(at: 7)
            isMain = boolValue(at: 8)
            isFullscreen = boolValue(at: 9)
            isFocusedAttr = boolValue(at: 10)
        } else {
            if batchErr == .apiDisabled {
                _ = Self.mapAXError(batchErr, context: "readSnapshot(\(pid))", pid: pid)
            }
            title = readStringAttribute(element, attribute: kAXTitleAttribute as CFString)
            role = readStringAttribute(element, attribute: kAXRoleAttribute as CFString)
            subrole = readStringAttribute(element, attribute: kAXSubroleAttribute as CFString)
            identifier = readStringAttribute(element, attribute: kAXIdentifierAttribute as CFString)
            documentURL = readDocumentURLAttribute(element)
            let fallbackFrame = readFrame(for: element)
            origin = fallbackFrame.origin
            size = fallbackFrame.size
            isMinimized = readBoolAttribute(element, attribute: kAXMinimizedAttribute as CFString) ?? false
            isMain = readBoolAttribute(element, attribute: kAXMainAttribute as CFString) ?? false
            isFullscreen = readBoolAttribute(element, attribute: Self.fullScreenAttribute as CFString) ?? false
            isFocusedAttr = readBoolAttribute(element, attribute: kAXFocusedAttribute as CFString) ?? false
        }

        let frame = CGRect(origin: origin, size: size)
        let isFocused = (focusedWindowID == windowID) || isFocusedAttr

        let queryMutability: () -> (isResizable: Bool, isMovable: Bool) = {
            var sizeSettable = DarwinBoolean(false)
            AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &sizeSettable)
            var posSettable = DarwinBoolean(false)
            AXUIElementIsAttributeSettable(element, kAXPositionAttribute as CFString, &posSettable)
            return (sizeSettable.boolValue, posSettable.boolValue)
        }
        let mutability: (isResizable: Bool, isMovable: Bool)
        if windowID.rawValue != 0 {
            mutability = resolveWindowMutability(pid: pid, windowID: windowID, query: queryMutability)
        } else {
            mutability = queryMutability()
        }

        return AXWindowSnapshot(
            windowID: windowID,
            pid: pid,
            title: title,
            role: role,
            subrole: subrole,
            identifier: identifier,
            frame: frame,
            isMinimized: isMinimized,
            isMain: isMain,
            isFocused: isFocused,
            isFullscreen: isFullscreen,
            isResizable: mutability.isResizable,
            isMovable: mutability.isMovable,
            documentURL: documentURL
        )
    }

    internal static func extractFrame(fromMultipleAttributeValues values: CFArray?) -> CGRect? {
        guard let values, CFArrayGetCount(values) >= 2,
              let rawPos = CFArrayGetValueAtIndex(values, 0),
              let rawSize = CFArrayGetValueAtIndex(values, 1) else {
            return nil
        }
        let posObj = Unmanaged<CFTypeRef>.fromOpaque(rawPos).takeUnretainedValue()
        let sizeObj = Unmanaged<CFTypeRef>.fromOpaque(rawSize).takeUnretainedValue()
        guard CFGetTypeID(posObj) == AXValueGetTypeID(),
              CFGetTypeID(sizeObj) == AXValueGetTypeID() else {
            return nil
        }
        let posValue = unsafeDowncast(posObj, to: AXValue.self)
        let sizeValue = unsafeDowncast(sizeObj, to: AXValue.self)
        guard AXValueGetType(posValue) == .cgPoint,
              AXValueGetType(sizeValue) == .cgSize else {
            return nil
        }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(posValue, .cgPoint, &point),
              AXValueGetValue(sizeValue, .cgSize, &size) else {
            return nil
        }
        return CGRect(origin: point, size: size)
    }

    internal func resolveWindowMutability(
        pid: pid_t,
        windowID: WindowID,
        query: () -> (isResizable: Bool, isMovable: Bool)
    ) -> (isResizable: Bool, isMovable: Bool) {
        if let cached = mutabilityCache.withLock({ $0[windowID] }), cached.pid == pid {
            return (cached.isResizable, cached.isMovable)
        }
        let resolved = query()
        mutabilityCache.withLock { cache in
            if cache[windowID] == nil {
                while cache.count >= 512, let victim = cache.keys.first {
                    cache.removeValue(forKey: victim)
                }
            }
            cache[windowID] = MutabilityCacheEntry(
                pid: pid,
                isResizable: resolved.isResizable,
                isMovable: resolved.isMovable
            )
        }
        return resolved
    }

    internal func invalidateWindowMutabilityCache(forPID pid: pid_t) {
        mutabilityCache.withLock { cache in
            guard !cache.isEmpty else { return }
            var staleIDs: [WindowID] = []
            for (windowID, entry) in cache where entry.pid == pid {
                staleIDs.append(windowID)
            }
            for windowID in staleIDs {
                cache.removeValue(forKey: windowID)
            }
        }
    }

    internal func invalidateWindowMutabilityCache(forWindowID windowID: WindowID) {
        mutabilityCache.withLock { cache in
            _ = cache.removeValue(forKey: windowID)
        }
    }

    private func pruneWindowMutabilityCache(forPID pid: pid_t, keeping activeWindowIDs: Set<WindowID>) {
        mutabilityCache.withLock { cache in
            guard !cache.isEmpty else { return }
            var staleIDs: [WindowID] = []
            for (windowID, entry) in cache where entry.pid == pid && !activeWindowIDs.contains(windowID) {
                staleIDs.append(windowID)
            }
            for windowID in staleIDs {
                cache.removeValue(forKey: windowID)
            }
        }
    }

    public static func normalizeDocumentAttributeValue(_ value: Any?) -> String? {
        let raw: String?
        if let str = value as? String {
            raw = str
        } else if let url = value as? URL {
            raw = url.absoluteString
        } else {
            raw = nil
        }
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }
        if trimmed.hasPrefix("/") || trimmed.hasPrefix("~/") {
            let expanded = NSString(string: trimmed).expandingTildeInPath
            return URL(fileURLWithPath: expanded).absoluteString
        }
        return trimmed
    }

    private func readDocumentURLAttribute(_ element: AXUIElement) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXDocumentAttribute as CFString, &value) == .success else {
            return nil
        }
        return Self.normalizeDocumentAttributeValue(value)
    }

    private func readFrame(for element: AXUIElement) -> CGRect {
        var valuesRef: CFArray?
        if AXUIElementCopyMultipleAttributeValues(element, Self.frameAttributeNames, [], &valuesRef) == .success,
           let frame = Self.extractFrame(fromMultipleAttributeValues: valuesRef) {
            return frame
        }
        let origin = readCGPointAttribute(element, attribute: kAXPositionAttribute as CFString) ?? .zero
        let size = readCGSizeAttribute(element, attribute: kAXSizeAttribute as CFString) ?? .zero
        return CGRect(origin: origin, size: size)
    }

    private func readStringAttribute(_ element: AXUIElement, attribute: CFString) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? String
    }

    private func readBoolAttribute(_ element: AXUIElement, attribute: CFString) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else {
            return nil
        }
        return value as? Bool
    }

    private func readElementAttribute(_ element: AXUIElement, attribute: CFString) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value,
              CFGetTypeID(value) == AXUIElementGetTypeID() else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    private func readElementArrayAttribute(_ element: AXUIElement, attribute: CFString) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let array = value as? [AnyObject] else {
            return []
        }
        return array.compactMap { item in
            guard CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
            return unsafeDowncast(item, to: AXUIElement.self)
        }
    }

    private func readNumberAttribute(_ element: AXUIElement, attribute: CFString) -> CGFloat? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let number = value as? NSNumber else {
            return nil
        }
        return CGFloat(number.doubleValue)
    }

    private func readCGPointAttribute(_ element: AXUIElement, attribute: CFString) -> CGPoint? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value,
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = unsafeDowncast(value, to: AXValue.self)
        var point = CGPoint.zero
        return AXValueGetValue(axValue, .cgPoint, &point) ? point : nil
    }

    private func readCGSizeAttribute(_ element: AXUIElement, attribute: CFString) -> CGSize? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success,
              let value,
              CFGetTypeID(value) == AXValueGetTypeID() else {
            return nil
        }
        let axValue = unsafeDowncast(value, to: AXValue.self)
        var size = CGSize.zero
        return AXValueGetValue(axValue, .cgSize, &size) ? size : nil
    }

    private func setCGPointAttribute(_ point: CGPoint, on element: AXUIElement, pid: pid_t, context: String) throws {
        var mutablePoint = point
        guard let value = AXValueCreate(.cgPoint, &mutablePoint) else {
            throw AXClientError.invalidElement
        }
        let err = AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
        if err != .success {
            throw Self.mapAXError(err, context: context, pid: pid)
        }
    }

    private func setCGSizeAttribute(_ size: CGSize, on element: AXUIElement, pid: pid_t, context: String) throws {
        var mutableSize = size
        guard let value = AXValueCreate(.cgSize, &mutableSize) else {
            throw AXClientError.invalidElement
        }
        let err = AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
        if err != .success {
            throw Self.mapAXError(err, context: context, pid: pid)
        }
    }

    private func cachedElement(pid: pid_t, windowID: WindowID) -> AXUIElement? {
        lock.withLock { $0[pid]?.windowsByID[windowID] }?.element
    }

    private func cacheWindowElement(pid: pid_t, windowID: WindowID, element: AXUIElement) {
        let box = AXElementBox(element: element)
        lock.withLock { map in
            var state = map[pid] ?? PerPIDState()
            state.windowsByID[windowID] = box
            map[pid] = state
        }
        syncPerWindowTitleNotifications(pid: pid)
    }

    private func updateWindowCache(pid: pid_t, entries: [(WindowID, AXElementBox)]) {
        let activeWindowIDs = Set(entries.map(\.0))
        lock.withLock { map in
            var state = map[pid] ?? PerPIDState()
            state.windowsByID = Dictionary(entries, uniquingKeysWith: { _, latest in latest })
            map[pid] = state
        }
        pruneWindowMutabilityCache(forPID: pid, keeping: activeWindowIDs)
        syncPerWindowTitleNotifications(pid: pid)
    }

    private func syncPerWindowTitleNotifications(pid: pid_t) {
        let snapshot = lock.withLock { map -> (observerBox: AXObserverBox, currentWindows: [WindowID: AXElementBox], observed: [WindowID: AXElementBox])? in
            guard let state = map[pid], let obs = state.observer else { return nil }
            return (obs, state.windowsByID, state.observedTitleWindows)
        }
        guard let snapshot else { return }
        let contextPtr = snapshot.observerBox.callbackContextPtr.rawValue

        var toAdd: [(WindowID, AXElementBox)] = []
        var toRemove: [WindowID: AXElementBox] = [:]

        for (wid, existingBox) in snapshot.observed {
            guard let currentBox = snapshot.currentWindows[wid] else {
                toRemove[wid] = existingBox
                continue
            }
            if !CFEqual(currentBox.element, existingBox.element) {
                toRemove[wid] = existingBox
                toAdd.append((wid, currentBox))
            }
        }
        for (wid, currentBox) in snapshot.currentWindows where snapshot.observed[wid] == nil {
            toAdd.append((wid, currentBox))
        }
        guard !toAdd.isEmpty || !toRemove.isEmpty else { return }

        for (_, box) in toRemove {
            _ = AXUIElementRemoveNotificationCompat(
                observer: snapshot.observerBox.observer,
                element: box.element,
                notification: kAXTitleChangedNotification as CFString
            )
        }
        var actuallyAdded: [(WindowID, AXElementBox)] = []
        for (wid, box) in toAdd {
            let err = AXObserverAddNotification(
                snapshot.observerBox.observer,
                box.element,
                kAXTitleChangedNotification as CFString,
                contextPtr
            )
            if err == .success || err == .notificationAlreadyRegistered {
                actuallyAdded.append((wid, box))
            }
        }

        let removedIDs = Array(toRemove.keys)
        let addedEntries = actuallyAdded
        lock.withLock { map in
            guard var state = map[pid] else { return }
            for wid in removedIDs {
                state.observedTitleWindows.removeValue(forKey: wid)
            }
            for (wid, box) in addedEntries {
                state.observedTitleWindows[wid] = box
            }
            map[pid] = state
        }
    }

    private func resolveAndEvictDestroyedElement(pid: pid_t, destroyedElement: AXUIElement) -> WindowID? {
        let destroyedBox = AXElementBox(element: destroyedElement)
        let removedWindowID: WindowID? = lock.withLock { map in
            guard var state = map[pid] else { return nil }
            for (windowID, box) in state.windowsByID {
                if CFEqual(box.element, destroyedBox.element) {
                    state.windowsByID.removeValue(forKey: windowID)
                    state.observedTitleWindows.removeValue(forKey: windowID)
                    map[pid] = state
                    return windowID
                }
            }
            return nil
        }
        if let removedWindowID {
            invalidateWindowMutabilityCache(forWindowID: removedWindowID)
        }
        return removedWindowID
    }

    private static func framesApproximatelyEqual(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= tolerance
            && abs(lhs.origin.y - rhs.origin.y) <= tolerance
            && abs(lhs.size.width - rhs.size.width) <= tolerance
            && abs(lhs.size.height - rhs.size.height) <= tolerance
    }

    private static func mapNotificationKind(_ notification: String) -> AXObserverEventKind? {
        switch notification {
        case kAXWindowCreatedNotification:
            return .windowCreated
        case kAXUIElementDestroyedNotification:
            return .windowDestroyed
        case kAXWindowMovedNotification:
            return .windowMoved
        case kAXWindowResizedNotification:
            return .windowResized
        case kAXWindowMiniaturizedNotification:
            return .windowMiniaturized
        case kAXWindowDeminiaturizedNotification:
            return .windowDeminiaturized
        case kAXTitleChangedNotification:
            return .titleChanged
        case kAXFocusedWindowChangedNotification:
            return .focusedWindowChanged
        case kAXMainWindowChangedNotification:
            return .mainWindowChanged
        case kAXApplicationActivatedNotification:
            return .applicationActivated
        case kAXApplicationDeactivatedNotification:
            return .applicationDeactivated
        case kAXApplicationHiddenNotification:
            return .applicationHidden
        case kAXApplicationShownNotification:
            return .applicationShown
        default:
            return nil
        }
    }

    private static func isWindowLevelNotification(_ kind: AXObserverEventKind) -> Bool {
        switch kind {
        case .windowCreated, .windowMoved, .windowResized, .windowMiniaturized,
             .windowDeminiaturized, .titleChanged, .focusedWindowChanged, .mainWindowChanged:
            return true
        case .windowDestroyed, .applicationActivated, .applicationDeactivated,
             .applicationHidden, .applicationShown:
            return false
        }
    }
}
