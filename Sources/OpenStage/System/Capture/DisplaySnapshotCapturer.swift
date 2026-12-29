import CoreGraphics
import Foundation
import os
@preconcurrency import ScreenCaptureKit

/// Low-level display region screenshot contract used by the Stage-switch GPU snapshot curtain.
public protocol DisplaySnapshotCapturing: Sendable {
    var hasPermission: Bool { get }
    func captureRect(_ cgRect: CGRect) async -> CGImage?
}

/// Actor-isolated cache for macOS 14.0–15.1 fallback `SCShareableContent` lookups.
private actor DisplayShareableContentCache {
    private var cachedContent: SCShareableContent?
    private var cachedAt: TimeInterval = 0
    private let cacheLifetime: TimeInterval = 1.0

    func captureRect(_ cgRect: CGRect) async -> CGImage? {
        let now = ProcessInfo.processInfo.systemUptime
        let content: SCShareableContent
        if let cachedContent, (now - cachedAt) <= cacheLifetime {
            content = cachedContent
        } else {
            do {
                let fresh = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                cachedContent = fresh
                cachedAt = ProcessInfo.processInfo.systemUptime
                content = fresh
            } catch {
                return nil
            }
        }
        guard let targetDisplay = content.displays.first(where: { display in
            display.frame.intersects(cgRect)
        }) else {
            return nil
        }

        let filter = SCContentFilter(display: targetDisplay, excludingWindows: [])
        let config = SCStreamConfiguration()
        let rawScale: CGFloat
        if let mode = CGDisplayCopyDisplayMode(targetDisplay.displayID), mode.width > 0 {
            rawScale = CGFloat(mode.pixelWidth) / CGFloat(mode.width)
        } else {
            rawScale = 2.0
        }
        let scale = min(4.0, max(1.0, rawScale))
        let localX = max(0, cgRect.minX - targetDisplay.frame.minX)
        let localY = max(0, cgRect.minY - targetDisplay.frame.minY)
        let availableWidth = max(1, targetDisplay.frame.width - localX)
        let availableHeight = max(1, targetDisplay.frame.height - localY)
        config.sourceRect = CGRect(
            x: localX,
            y: localY,
            width: max(1, min(cgRect.width, availableWidth)),
            height: max(1, min(cgRect.height, availableHeight))
        )
        config.width = max(1, min(16384, Int((config.sourceRect.width * scale).rounded())))
        config.height = max(1, min(16384, Int((config.sourceRect.height * scale).rounded())))
        config.showsCursor = false
        config.captureResolution = .best
        return try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
    }
}

/// Captures a single Retina frame of a screen region using `SCScreenshotManager.captureImage(in:)`
/// on macOS 15.2+ (warm ~8–15ms at 5K), with an actor-cached `SCContentFilter` fallback on macOS 14.0–15.1.
/// Never triggers a TCC prompt: returns `nil` immediately when `CGPreflightScreenCaptureAccess()` is `false`.
public final class LiveDisplaySnapshotCapturer: DisplaySnapshotCapturing, Sendable {
    private let timeoutNanoseconds: UInt64
    private let permissionCheck: @Sendable () -> Bool
    private let legacyCache = DisplayShareableContentCache()

    public init(
        timeoutMilliseconds: Int = 75,
        permissionCheck: @escaping @Sendable () -> Bool = { CGPreflightScreenCaptureAccess() }
    ) {
        self.timeoutNanoseconds = UInt64(max(10, timeoutMilliseconds)) * 1_000_000
        self.permissionCheck = permissionCheck
    }

    public var hasPermission: Bool {
        permissionCheck()
    }

    public func captureRect(_ cgRect: CGRect) async -> CGImage? {
        guard hasPermission,
              !cgRect.isNull,
              !cgRect.isInfinite,
              cgRect.width >= 1,
              cgRect.height >= 1 else {
            return nil
        }

        let legacyCache = self.legacyCache
        let timeoutNs = self.timeoutNanoseconds
        return await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
            let resumed = OSAllocatedUnfairLock<Bool>(initialState: false)
            let captureTask = Task<Void, Never> {
                let image: CGImage?
                if #available(macOS 15.2, *) {
                    image = try? await SCScreenshotManager.captureImage(in: cgRect)
                } else {
                    image = await legacyCache.captureRect(cgRect)
                }
                let shouldResume = resumed.withLock { alreadyResumed -> Bool in
                    guard !alreadyResumed else { return false }
                    alreadyResumed = true
                    return true
                }
                if shouldResume {
                    continuation.resume(returning: image)
                }
            }
            let timeoutTask = Task<Void, Never> {
                try? await Task.sleep(nanoseconds: timeoutNs)
                let shouldResume = resumed.withLock { alreadyResumed -> Bool in
                    guard !alreadyResumed else { return false }
                    alreadyResumed = true
                    return true
                }
                if shouldResume {
                    captureTask.cancel()
                    continuation.resume(returning: nil)
                }
            }
            _ = timeoutTask
        }
    }
}
