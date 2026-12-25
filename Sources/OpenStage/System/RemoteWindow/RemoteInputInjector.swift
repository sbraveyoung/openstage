import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import ImageIO
import OpenStagePersistence
import os

public enum RemoteMouseButton: String, Codable, Sendable, Equatable {
    case left
    case right

    public var cgButton: CGMouseButton {
        switch self {
        case .left: return .left
        case .right: return .right
        }
    }
}

/// Strict 11-key allowlist matching `specs/006-single-window-phone-remote/data-model.md`.
public enum RemoteAllowedKey: String, Codable, Sendable, CaseIterable, Equatable {
    case escape
    case `return`
    case tab
    case backspace
    case arrowUp
    case arrowDown
    case arrowLeft
    case arrowRight
    case copy
    case paste
    case undo

    public var keyCode: CGKeyCode {
        switch self {
        case .escape: return 53
        case .return: return 36
        case .tab: return 48
        case .backspace: return 51
        case .arrowUp: return 126
        case .arrowDown: return 125
        case .arrowLeft: return 123
        case .arrowRight: return 124
        case .copy: return 8   // C
        case .paste: return 9  // V
        case .undo: return 6   // Z
        }
    }

    public var flags: CGEventFlags {
        switch self {
        case .copy, .paste, .undo:
            return .maskCommand
        case .escape, .return, .tab, .backspace, .arrowUp, .arrowDown, .arrowLeft, .arrowRight:
            return []
        }
    }
}

/// Live window identity and Quartz frame backing bounded input injection.
public struct RemoteTargetWindowContext: Sendable, Equatable {
    public let windowID: UInt32
    public let pid: pid_t
    public let frame: CGRect

    public init(windowID: UInt32, pid: pid_t, frame: CGRect) {
        self.windowID = windowID
        self.pid = pid
        self.frame = frame
    }
}

/// Validates untrusted uploaded image bytes and re-encodes verified raster frames to clean PNG bytes
/// (stripping EXIF metadata and rejecting non-image payloads or decompression bombs).
public enum RemoteClipboardImageValidator: Sendable {
    public static let maxInputBytes: Int = 1_500_000
    public static let maxNormalizedPNGBytes: Int = 16_777_216
    public static let maxPixelDimension: Int = 4096
    private static let allowedUTTypes: Set<String> = [
        "public.png",
        "public.jpeg",
        "org.webmproject.webp",
        "public.webp",
        "public.tiff",
        "public.heic"
    ]

    public static func normalizeToPNGData(_ rawData: Data) -> Data? {
        guard !rawData.isEmpty, rawData.count <= maxInputBytes else { return nil }
        let options: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(rawData as CFData, options as CFDictionary),
              CGImageSourceGetCount(source) >= 1,
              let utType = CGImageSourceGetType(source) as String?,
              allowedUTTypes.contains(utType) else {
            return nil
        }
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, options as CFDictionary) as? [CFString: Any],
              let pixelW = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let pixelH = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue,
              (1...maxPixelDimension).contains(pixelW),
              (1...maxPixelDimension).contains(pixelH) else {
            return nil
        }
        guard let cgImage = CGImageSourceCreateImageAtIndex(source, 0, options as CFDictionary),
              (1...maxPixelDimension).contains(cgImage.width),
              (1...maxPixelDimension).contains(cgImage.height) else {
            return nil
        }
        let rep = NSBitmapImageRep(cgImage: cgImage)
        guard let png = rep.representation(using: .png, properties: [:]),
              !png.isEmpty,
              png.count <= maxNormalizedPNGBytes else {
            return nil
        }
        return png
    }
}

/// Immutable snapshot of one pasteboard item preserving all representations across CJK paste.
public struct RemotePasteboardItemSnapshot: Sendable, Equatable {
    public let entries: [(typeRawValue: String, data: Data)]

    public init(entries: [(typeRawValue: String, data: Data)]) {
        self.entries = entries
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.entries.count == rhs.entries.count else { return false }
        for (l, r) in zip(lhs.entries, rhs.entries) {
            if l.typeRawValue != r.typeRawValue || l.data != r.data {
                return false
            }
        }
        return true
    }
}

@MainActor
public protocol RemotePasteboardAccessing: AnyObject {
    var changeCount: Int { get }
    func snapshotItems() -> [RemotePasteboardItemSnapshot]
    func writePlainText(_ text: String) -> Int
    func writeImageData(_ imageData: Data, utType: String) -> Int
    func restoreItems(_ items: [RemotePasteboardItemSnapshot])
}

@MainActor
public final class SystemRemotePasteboardAdapter: RemotePasteboardAccessing {
    private let pasteboard: NSPasteboard

    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public var changeCount: Int { pasteboard.changeCount }

    public func snapshotItems() -> [RemotePasteboardItemSnapshot] {
        guard let items = pasteboard.pasteboardItems else { return [] }
        return items.compactMap { item in
            let entries: [(String, Data)] = item.types.compactMap { type in
                guard let data = item.data(forType: type) else { return nil }
                return (type.rawValue, data)
            }
            return entries.isEmpty ? nil : RemotePasteboardItemSnapshot(entries: entries)
        }
    }

    public func writePlainText(_ text: String) -> Int {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        return pasteboard.changeCount
    }

    public func writeImageData(_ imageData: Data, utType: String = "public.png") -> Int {
        pasteboard.clearContents()
        pasteboard.setData(imageData, forType: NSPasteboard.PasteboardType(utType))
        if utType != NSPasteboard.PasteboardType.tiff.rawValue,
           let rep = NSBitmapImageRep(data: imageData),
           let tiff = rep.tiffRepresentation {
            pasteboard.setData(tiff, forType: .tiff)
        }
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
        pasteboard.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        return pasteboard.changeCount
    }

    public func restoreItems(_ items: [RemotePasteboardItemSnapshot]) {
        pasteboard.clearContents()
        guard !items.isEmpty else { return }
        let restored: [NSPasteboardItem] = items.map { snapshot in
            let item = NSPasteboardItem()
            for entry in snapshot.entries {
                item.setData(entry.data, forType: NSPasteboard.PasteboardType(entry.typeRawValue))
            }
            return item
        }
        pasteboard.writeObjects(restored)
    }
}

@MainActor
public final class InMemoryRemotePasteboardAdapter: RemotePasteboardAccessing {
    public private(set) var changeCount: Int = 0
    public private(set) var items: [RemotePasteboardItemSnapshot]
    public var onWritePlainText: ((String) -> Void)?
    public var onWriteImageData: ((Data, String) -> Void)?

    public init(initialItems: [RemotePasteboardItemSnapshot] = []) {
        self.items = initialItems
    }

    public func snapshotItems() -> [RemotePasteboardItemSnapshot] {
        items
    }

    public func writePlainText(_ text: String) -> Int {
        items = [RemotePasteboardItemSnapshot(entries: [(NSPasteboard.PasteboardType.string.rawValue, Data(text.utf8))])]
        changeCount += 1
        let written = changeCount
        onWritePlainText?(text)
        return written
    }

    public func writeImageData(_ imageData: Data, utType: String = "public.png") -> Int {
        items = [RemotePasteboardItemSnapshot(entries: [(utType, imageData)])]
        changeCount += 1
        let written = changeCount
        onWriteImageData?(imageData, utType)
        return written
    }

    public func restoreItems(_ items: [RemotePasteboardItemSnapshot]) {
        self.items = items
        changeCount += 1
    }

    public func simulateExternalCopy(_ text: String) {
        items = [RemotePasteboardItemSnapshot(entries: [(NSPasteboard.PasteboardType.string.rawValue, Data(text.utf8))])]
        changeCount += 1
    }
}

public protocol RemoteInputInjecting: AnyObject, Sendable {
    @discardableResult
    func injectPointerDown(
        at point: CGPoint,
        button: RemoteMouseButton,
        clickCount: Int,
        target: RemoteTargetWindowContext
    ) -> Bool

    @discardableResult
    func injectPointerMove(
        to point: CGPoint,
        draggedButton: RemoteMouseButton?,
        target: RemoteTargetWindowContext
    ) -> Bool

    @discardableResult
    func injectPointerUp(
        at point: CGPoint,
        button: RemoteMouseButton,
        clickCount: Int,
        target: RemoteTargetWindowContext
    ) -> Bool

    @discardableResult
    func injectScroll(
        at point: CGPoint,
        dx: Double,
        dy: Double,
        target: RemoteTargetWindowContext
    ) -> Bool

    @discardableResult
    func injectKey(
        _ key: RemoteAllowedKey,
        target: RemoteTargetWindowContext
    ) -> Bool

    @discardableResult
    func injectText(
        _ text: String,
        target: RemoteTargetWindowContext
    ) async -> Bool

    @discardableResult
    func injectClipboardImage(
        _ pngData: Data,
        target: RemoteTargetWindowContext
    ) async -> Bool

    @discardableResult
    func setTargetWindowFrame(
        _ frame: CGRect,
        target: RemoteTargetWindowContext
    ) -> Bool
}

public enum RecordedRemoteInputEvent: Sendable, Equatable {
    case pointerDown(point: CGPoint, button: RemoteMouseButton, clickCount: Int, windowID: UInt32)
    case pointerMove(point: CGPoint, draggedButton: RemoteMouseButton?, windowID: UInt32)
    case pointerUp(point: CGPoint, button: RemoteMouseButton, clickCount: Int, windowID: UInt32)
    case scroll(point: CGPoint, dx: Double, dy: Double, windowID: UInt32)
    case key(RemoteAllowedKey, windowID: UInt32)
    case text(String, windowID: UInt32)
    case clipboardImage(Data, windowID: UInt32)
    case setWindowFrame(CGRect, windowID: UInt32)
}

/// Deterministic no-op input injector for headless tests and mock E2E runs.
/// Never writes text contents to OSLog.
public final class NoOpRemoteInputInjector: RemoteInputInjecting, @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock<[RecordedRemoteInputEvent]>(initialState: [])

    public init() {}

    public var events: [RecordedRemoteInputEvent] { lock.withLock { $0 } }

    public func reset() {
        lock.withLock { $0.removeAll() }
    }

    @discardableResult
    public func injectPointerDown(
        at point: CGPoint,
        button: RemoteMouseButton,
        clickCount: Int,
        target: RemoteTargetWindowContext
    ) -> Bool {
        guard let clamped = Self.clamp(point, to: target.frame) else { return false }
        let count = min(3, max(1, clickCount))
        lock.withLock { $0.append(.pointerDown(point: clamped, button: button, clickCount: count, windowID: target.windowID)) }
        return true
    }

    @discardableResult
    public func injectPointerMove(
        to point: CGPoint,
        draggedButton: RemoteMouseButton?,
        target: RemoteTargetWindowContext
    ) -> Bool {
        guard let clamped = Self.clamp(point, to: target.frame) else { return false }
        lock.withLock { $0.append(.pointerMove(point: clamped, draggedButton: draggedButton, windowID: target.windowID)) }
        return true
    }

    @discardableResult
    public func injectPointerUp(
        at point: CGPoint,
        button: RemoteMouseButton,
        clickCount: Int,
        target: RemoteTargetWindowContext
    ) -> Bool {
        guard let clamped = Self.clamp(point, to: target.frame) else { return false }
        let count = min(3, max(1, clickCount))
        lock.withLock { $0.append(.pointerUp(point: clamped, button: button, clickCount: count, windowID: target.windowID)) }
        return true
    }

    @discardableResult
    public func injectScroll(
        at point: CGPoint,
        dx: Double,
        dy: Double,
        target: RemoteTargetWindowContext
    ) -> Bool {
        guard let clamped = Self.clamp(point, to: target.frame), dx.isFinite, dy.isFinite else { return false }
        let safeDX = min(1200.0, max(-1200.0, dx))
        let safeDY = min(1200.0, max(-1200.0, dy))
        lock.withLock { $0.append(.scroll(point: clamped, dx: safeDX, dy: safeDY, windowID: target.windowID)) }
        return true
    }

    @discardableResult
    public func injectKey(_ key: RemoteAllowedKey, target: RemoteTargetWindowContext) -> Bool {
        lock.withLock { $0.append(.key(key, windowID: target.windowID)) }
        return true
    }

    @discardableResult
    public func injectText(_ text: String, target: RemoteTargetWindowContext) async -> Bool {
        guard !text.isEmpty, text.utf8.count <= LiveRemoteInputInjector.maxTextUTF8Bytes else { return false }
        lock.withLock { $0.append(.text(text, windowID: target.windowID)) }
        return true
    }

    @discardableResult
    public func injectClipboardImage(_ pngData: Data, target: RemoteTargetWindowContext) async -> Bool {
        guard !pngData.isEmpty,
              pngData.count <= RemoteClipboardImageValidator.maxNormalizedPNGBytes,
              target.pid > 0 else {
            return false
        }
        lock.withLock { $0.append(.clipboardImage(pngData, windowID: target.windowID)) }
        return true
    }

    @discardableResult
    public func setTargetWindowFrame(_ frame: CGRect, target: RemoteTargetWindowContext) -> Bool {
        guard frame.origin.x.isFinite,
              frame.origin.y.isFinite,
              frame.width.isFinite,
              frame.height.isFinite,
              frame.width >= 80,
              frame.height >= 60,
              target.pid > 0 else {
            return false
        }
        lock.withLock { $0.append(.setWindowFrame(frame, windowID: target.windowID)) }
        return true
    }

    private static func clamp(_ point: CGPoint, to frame: CGRect) -> CGPoint? {
        guard point.x.isFinite, point.y.isFinite, frame.width >= 1, frame.height >= 1 else { return nil }
        let maxX = frame.origin.x + max(0, frame.width - 1)
        let maxY = frame.origin.y + max(0, frame.height - 1)
        guard point.x >= frame.origin.x, point.x <= maxX, point.y >= frame.origin.y, point.y <= maxY else {
            return nil
        }
        return point
    }
}

/// Live Quartz `CGEvent` + pasteboard-guarded CJK text injector scoped strictly to one target window.
/// Never logs text payloads.
public final class LiveRemoteInputInjector: RemoteInputInjecting, @unchecked Sendable {
    public static let maxTextUTF8Bytes: Int = 4096

    private let accessibilityTrustedProvider: @Sendable () -> Bool
    private let pasteboardFactory: @MainActor () -> any RemotePasteboardAccessing
    private let activateTargetHandler: @Sendable (RemoteTargetWindowContext) -> Bool
    private let postKeyHandler: @Sendable (CGKeyCode, CGEventFlags) -> Bool
    private let postMouseHandler: @Sendable (CGEventType, CGPoint, CGMouseButton, Int) -> Bool
    private let postScrollHandler: @Sendable (CGPoint, Int32, Int32) -> Bool
    private let setWindowFrameHandler: @Sendable (CGRect, RemoteTargetWindowContext) -> Bool
    private let pasteRestoreDelayNanoseconds: UInt64
    private let imagePasteRestoreDelayNanoseconds: UInt64
    private let textChainLock = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

    public init(
        accessibilityTrustedProvider: @escaping @Sendable () -> Bool = { AXIsProcessTrusted() },
        pasteboardFactory: @escaping @MainActor () -> any RemotePasteboardAccessing = { SystemRemotePasteboardAdapter() },
        activateTargetHandler: (@Sendable (RemoteTargetWindowContext) -> Bool)? = nil,
        postKeyHandler: (@Sendable (CGKeyCode, CGEventFlags) -> Bool)? = nil,
        postMouseHandler: (@Sendable (CGEventType, CGPoint, CGMouseButton, Int) -> Bool)? = nil,
        postScrollHandler: (@Sendable (CGPoint, Int32, Int32) -> Bool)? = nil,
        setWindowFrameHandler: (@Sendable (CGRect, RemoteTargetWindowContext) -> Bool)? = nil,
        pasteRestoreDelayNanoseconds: UInt64 = 180_000_000,
        imagePasteRestoreDelayNanoseconds: UInt64? = nil
    ) {
        self.accessibilityTrustedProvider = accessibilityTrustedProvider
        self.pasteboardFactory = pasteboardFactory
        self.activateTargetHandler = activateTargetHandler ?? Self.defaultActivateTarget
        self.postKeyHandler = postKeyHandler ?? Self.defaultPostKey
        self.postMouseHandler = postMouseHandler ?? Self.defaultPostMouse
        self.postScrollHandler = postScrollHandler ?? Self.defaultPostScroll
        self.setWindowFrameHandler = setWindowFrameHandler ?? Self.defaultSetWindowFrame
        self.pasteRestoreDelayNanoseconds = pasteRestoreDelayNanoseconds
        self.imagePasteRestoreDelayNanoseconds = imagePasteRestoreDelayNanoseconds
            ?? (pasteRestoreDelayNanoseconds == 180_000_000 ? 220_000_000 : pasteRestoreDelayNanoseconds)
    }

    @discardableResult
    public func injectPointerDown(
        at point: CGPoint,
        button: RemoteMouseButton,
        clickCount: Int,
        target: RemoteTargetWindowContext
    ) -> Bool {
        guard accessibilityTrustedProvider(),
              let safePoint = Self.verifiedInBoundsPoint(point, in: target.frame),
              activateTargetHandler(target) else {
            return false
        }
        let eventType: CGEventType = (button == .right) ? .rightMouseDown : .leftMouseDown
        let count = min(3, max(1, clickCount))
        return postMouseHandler(eventType, safePoint, button.cgButton, count)
    }

    @discardableResult
    public func injectPointerMove(
        to point: CGPoint,
        draggedButton: RemoteMouseButton?,
        target: RemoteTargetWindowContext
    ) -> Bool {
        guard accessibilityTrustedProvider(),
              let safePoint = Self.verifiedInBoundsPoint(point, in: target.frame) else {
            return false
        }
        let eventType: CGEventType
        let cgButton: CGMouseButton
        switch draggedButton {
        case .left:
            eventType = .leftMouseDragged
            cgButton = .left
        case .right:
            eventType = .rightMouseDragged
            cgButton = .right
        case .none:
            eventType = .mouseMoved
            cgButton = .left
        }
        return postMouseHandler(eventType, safePoint, cgButton, 1)
    }

    @discardableResult
    public func injectPointerUp(
        at point: CGPoint,
        button: RemoteMouseButton,
        clickCount: Int,
        target: RemoteTargetWindowContext
    ) -> Bool {
        guard accessibilityTrustedProvider(),
              let safePoint = Self.verifiedInBoundsPoint(point, in: target.frame) else {
            return false
        }
        let eventType: CGEventType = (button == .right) ? .rightMouseUp : .leftMouseUp
        let count = min(3, max(1, clickCount))
        return postMouseHandler(eventType, safePoint, button.cgButton, count)
    }

    @discardableResult
    public func injectScroll(
        at point: CGPoint,
        dx: Double,
        dy: Double,
        target: RemoteTargetWindowContext
    ) -> Bool {
        guard accessibilityTrustedProvider(),
              dx.isFinite,
              dy.isFinite,
              let safePoint = Self.verifiedInBoundsPoint(point, in: target.frame) else {
            return false
        }
        let clampedDX = Int32(min(1200.0, max(-1200.0, dx)).rounded())
        let clampedDY = Int32(min(1200.0, max(-1200.0, dy)).rounded())
        return postScrollHandler(safePoint, clampedDX, clampedDY)
    }

    @discardableResult
    public func injectKey(_ key: RemoteAllowedKey, target: RemoteTargetWindowContext) -> Bool {
        guard accessibilityTrustedProvider(),
              target.pid > 0,
              activateTargetHandler(target) else { return false }
        return postKeyHandler(key.keyCode, key.flags)
    }

    @discardableResult
    public func injectText(_ text: String, target: RemoteTargetWindowContext) async -> Bool {
        guard accessibilityTrustedProvider(),
              target.pid > 0,
              !text.isEmpty,
              text.utf8.count <= Self.maxTextUTF8Bytes,
              !Task.isCancelled else {
            return false
        }
        // Atomically chain every pasteboard transaction inside the injector so concurrent callers
        // strictly serialize and caller cancellation never shortens the post-Cmd+V restore delay.
        let resultBox = OSAllocatedUnfairLock<Bool>(initialState: false)
        let isCancelledBeforeStart = Task.isCancelled
        let transaction = textChainLock.withLock { current -> Task<Void, Never> in
            let priorTask = current
            let next = Task.detached(priority: .userInitiated) { [weak self] in
                await priorTask?.value
                guard let self, !isCancelledBeforeStart else { return }
                let ok = await self.performSerializedTextInjection(text, target: target)
                resultBox.withLock { $0 = ok }
            }
            current = next
            return next
        }
        await transaction.value
        return resultBox.withLock { $0 }
    }

    @discardableResult
    public func injectClipboardImage(_ pngData: Data, target: RemoteTargetWindowContext) async -> Bool {
        guard accessibilityTrustedProvider(),
              target.pid > 0,
              !pngData.isEmpty,
              pngData.count <= RemoteClipboardImageValidator.maxNormalizedPNGBytes,
              !Task.isCancelled else {
            return false
        }
        let resultBox = OSAllocatedUnfairLock<Bool>(initialState: false)
        let isCancelledBeforeStart = Task.isCancelled
        let transaction = textChainLock.withLock { current -> Task<Void, Never> in
            let priorTask = current
            let next = Task.detached(priority: .userInitiated) { [weak self] in
                await priorTask?.value
                guard let self, !isCancelledBeforeStart else { return }
                let ok = await self.performSerializedImageInjection(pngData, target: target)
                resultBox.withLock { $0 = ok }
            }
            current = next
            return next
        }
        await transaction.value
        return resultBox.withLock { $0 }
    }

    @discardableResult
    public func setTargetWindowFrame(_ frame: CGRect, target: RemoteTargetWindowContext) -> Bool {
        guard accessibilityTrustedProvider(),
              target.pid > 0,
              target.pid != ProcessInfo.processInfo.processIdentifier,
              frame.origin.x.isFinite,
              frame.origin.y.isFinite,
              frame.width.isFinite,
              frame.height.isFinite,
              frame.width >= 80,
              frame.height >= 60 else {
            return false
        }
        return setWindowFrameHandler(frame, target)
    }

    private func performSerializedImageInjection(_ pngData: Data, target: RemoteTargetWindowContext) async -> Bool {
        guard accessibilityTrustedProvider(),
              activateTargetHandler(target) else {
            return false
        }
        let snapshotAndWrite: ([RemotePasteboardItemSnapshot], Int) = await MainActor.run {
            let pb = pasteboardFactory()
            let saved = pb.snapshotItems()
            let writtenCount = pb.writeImageData(pngData, utType: "public.png")
            return (saved, writtenCount)
        }
        let posted = postKeyHandler(RemoteAllowedKey.paste.keyCode, RemoteAllowedKey.paste.flags)
        if imagePasteRestoreDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: imagePasteRestoreDelayNanoseconds)
        }
        let savedItems = snapshotAndWrite.0
        let writtenCount = snapshotAndWrite.1
        await MainActor.run {
            let pb = pasteboardFactory()
            if pb.changeCount == writtenCount {
                pb.restoreItems(savedItems)
            }
        }
        return posted
    }

    private func performSerializedTextInjection(_ text: String, target: RemoteTargetWindowContext) async -> Bool {
        guard accessibilityTrustedProvider(),
              activateTargetHandler(target) else {
            return false
        }
        let snapshotAndWrite: ([RemotePasteboardItemSnapshot], Int) = await MainActor.run {
            let pb = pasteboardFactory()
            let saved = pb.snapshotItems()
            let writtenCount = pb.writePlainText(text)
            return (saved, writtenCount)
        }
        let posted = postKeyHandler(RemoteAllowedKey.paste.keyCode, RemoteAllowedKey.paste.flags)
        if pasteRestoreDelayNanoseconds > 0 {
            try? await Task.sleep(nanoseconds: pasteRestoreDelayNanoseconds)
        }
        let savedItems = snapshotAndWrite.0
        let writtenCount = snapshotAndWrite.1
        await MainActor.run {
            let pb = pasteboardFactory()
            // Restore only if the user has not concurrently copied something else.
            if pb.changeCount == writtenCount {
                pb.restoreItems(savedItems)
            }
        }
        return posted
    }

    private static func verifiedInBoundsPoint(_ point: CGPoint, in frame: CGRect) -> CGPoint? {
        guard point.x.isFinite,
              point.y.isFinite,
              frame.origin.x.isFinite,
              frame.origin.y.isFinite,
              frame.width >= 1,
              frame.height >= 1 else {
            return nil
        }
        let maxX = frame.origin.x + max(0, frame.width - 1)
        let maxY = frame.origin.y + max(0, frame.height - 1)
        guard point.x >= frame.origin.x,
              point.x <= maxX,
              point.y >= frame.origin.y,
              point.y <= maxY else {
            return nil
        }
        return point
    }

    private static func defaultActivateTarget(_ target: RemoteTargetWindowContext) -> Bool {
        guard target.pid > 0, target.pid != ProcessInfo.processInfo.processIdentifier else { return false }
        do {
            try LiveAXClient().focusWindow(pid: target.pid, windowID: WindowID(target.windowID))
        } catch {
            return false
        }
        // Verify target owning process is actually frontmost before posting global CGEvents.
        for _ in 0..<8 {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid {
                return true
            }
            Thread.sleep(forTimeInterval: 0.015)
        }
        return NSWorkspace.shared.frontmostApplication?.processIdentifier == target.pid
    }

    private static func defaultPostMouse(
        _ type: CGEventType,
        point: CGPoint,
        button: CGMouseButton,
        clickCount: Int
    ) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: button) else {
            return false
        }
        event.setIntegerValueField(.mouseEventClickState, value: Int64(max(1, min(3, clickCount))))
        event.post(tap: .cghidEventTap)
        return true
    }

    private static func defaultPostScroll(_ point: CGPoint, dx: Int32, dy: Int32) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let event = CGEvent(
                scrollWheelEvent2Source: source,
                units: .pixel,
                wheelCount: 2,
                wheel1: dy,
                wheel2: dx,
                wheel3: 0
              ) else {
            return false
        }
        event.location = point
        event.post(tap: .cghidEventTap)
        return true
    }

    private static func defaultPostKey(_ keyCode: CGKeyCode, flags: CGEventFlags) -> Bool {
        guard let source = CGEventSource(stateID: .hidSystemState),
              let down = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: true),
              let up = CGEvent(keyboardEventSource: source, virtualKey: keyCode, keyDown: false) else {
            return false
        }
        if !flags.isEmpty {
            down.flags = flags
            up.flags = flags
        }
        down.post(tap: .cghidEventTap)
        up.post(tap: .cghidEventTap)
        return true
    }

    private static func defaultSetWindowFrame(_ frame: CGRect, target: RemoteTargetWindowContext) -> Bool {
        guard target.pid > 0, target.pid != ProcessInfo.processInfo.processIdentifier else { return false }
        return (try? LiveAXClient().setWindowFrame(frame, pid: target.pid, windowID: WindowID(target.windowID))) != nil
    }
}
