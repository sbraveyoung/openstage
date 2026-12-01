import OpenStagePersistence
import CoreGraphics
import Foundation
import os
@preconcurrency import ScreenCaptureKit

/// Capture configuration options passed to `ScreenCaptureProviding`.
public struct ThumbnailCaptureOptions: Sendable, Equatable, Hashable {
    public var showsCursor: Bool
    public var ignoreShadows: Bool
    public var scalesToFit: Bool
    public var preservesAspectRatio: Bool

    public init(
        showsCursor: Bool = false,
        ignoreShadows: Bool = true,
        scalesToFit: Bool = true,
        preservesAspectRatio: Bool = true
    ) {
        self.showsCursor = showsCursor
        self.ignoreShadows = ignoreShadows
        self.scalesToFit = scalesToFit
        self.preservesAspectRatio = preservesAspectRatio
    }
}

/// Typed failures produced at the `ScreenCaptureProviding` driver boundary.
public enum ScreenCaptureError: Error, Sendable, Equatable, LocalizedError {
    case permissionDenied
    case windowNotFound(WindowID)
    case captureFailed(WindowID, underlying: String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Screen Recording permission is denied."
        case let .windowNotFound(windowID):
            return "Shareable window \(windowID.rawValue) was not found."
        case let .captureFailed(windowID, underlying):
            return "Failed to capture window \(windowID.rawValue): \(underlying)"
        }
    }
}

/// Low-level ScreenCaptureKit abstraction returning `Sendable` `CGImage` values without leaking `SC*` types.
public protocol ScreenCaptureProviding: Sendable {
    func captureWindowImage(
        windowID: WindowID,
        pixelSize: CGSize,
        options: ThumbnailCaptureOptions
    ) async throws -> CGImage
}

private func clampedThumbnailPixelDimension(_ value: CGFloat) -> Int {
    guard value.isFinite, value > 0 else { return 1 }
    let rounded = value.rounded()
    if rounded >= 16384.0 {
        return 16384
    }
    return max(1, Int(rounded))
}

/// Actor-isolated cache of `SCShareableContent` so non-`Sendable` `SC*` objects never cross concurrency boundaries.
private actor ShareableContentCache {
    private var cachedContent: SCShareableContent?
    private var cachedAt: Date = .distantPast
    private let cacheLifetime: TimeInterval
    private var isRefreshing: Bool = false
    private var refreshWaiters: [CheckedContinuation<SCShareableContent, Error>] = []

    init(cacheLifetime: TimeInterval = 0.25) {
        self.cacheLifetime = max(0, cacheLifetime)
    }

    func captureWindowImage(
        windowID: WindowID,
        pixelSize: CGSize,
        options: ThumbnailCaptureOptions
    ) async throws -> CGImage {
        let scWindow = try await resolveWindow(for: windowID)

        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let targetPixelSize = WindowThumbnailProvider.resolvedCapturePixelSize(
            windowFrame: scWindow.frame,
            maxPixelSize: pixelSize,
            preservesAspectRatio: options.preservesAspectRatio
        )
        let config = SCStreamConfiguration()
        config.width = clampedThumbnailPixelDimension(targetPixelSize.width)
        config.height = clampedThumbnailPixelDimension(targetPixelSize.height)
        config.scalesToFit = options.scalesToFit
        config.preservesAspectRatio = options.preservesAspectRatio
        config.showsCursor = options.showsCursor
        config.ignoreShadowsSingleWindow = options.ignoreShadows

        do {
            return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        } catch {
            throw Self.mapScreenCaptureError(error, windowID: windowID)
        }
    }

    private func resolveWindow(for windowID: WindowID) async throws -> SCWindow {
        let now = Date()
        let targetRawID = CGWindowID(windowID.rawValue)

        if let cachedContent,
           now.timeIntervalSince(cachedAt) <= cacheLifetime,
           let matched = cachedContent.windows.first(where: { $0.windowID == targetRawID }) {
            return matched
        }

        if isRefreshing {
            let refreshed: SCShareableContent
            do {
                refreshed = try await withCheckedThrowingContinuation { continuation in
                    refreshWaiters.append(continuation)
                }
            } catch {
                throw Self.mapScreenCaptureError(error, windowID: windowID)
            }
            guard let matched = refreshed.windows.first(where: { $0.windowID == targetRawID }) else {
                throw ScreenCaptureError.windowNotFound(windowID)
            }
            return matched
        }

        isRefreshing = true
        let refreshed: SCShareableContent
        do {
            refreshed = try await SCShareableContent.excludingDesktopWindows(
                true,
                onScreenWindowsOnly: false
            )
            cachedContent = refreshed
            cachedAt = Date()
            isRefreshing = false
            let waiters = refreshWaiters
            refreshWaiters.removeAll(keepingCapacity: false)
            for waiter in waiters {
                waiter.resume(returning: refreshed)
            }
        } catch {
            isRefreshing = false
            let waiters = refreshWaiters
            refreshWaiters.removeAll(keepingCapacity: false)
            for waiter in waiters {
                waiter.resume(throwing: error)
            }
            throw Self.mapScreenCaptureError(error, windowID: windowID)
        }

        guard let matched = refreshed.windows.first(where: { $0.windowID == targetRawID }) else {
            throw ScreenCaptureError.windowNotFound(windowID)
        }
        return matched
    }

    private static func mapScreenCaptureError(_ error: Error, windowID: WindowID) -> ScreenCaptureError {
        if let captureError = error as? ScreenCaptureError {
            return captureError
        }
        let nsError = error as NSError
        if nsError.domain == SCStreamErrorDomain {
            let code = nsError.code
            if code == SCStreamError.userDeclined.rawValue || code == SCStreamError.missingEntitlements.rawValue {
                return .permissionDenied
            }
            if code == SCStreamError.noWindowList.rawValue || code == SCStreamError.noCaptureSource.rawValue {
                return .windowNotFound(windowID)
            }
        }
        return .captureFailed(windowID, underlying: nsError.localizedDescription)
    }
}

/// Live `ScreenCaptureProviding` backed by `SCShareableContent` and `SCScreenshotManager.captureImage` (macOS 14.0+).
public struct LiveScreenCaptureProvider: ScreenCaptureProviding {
    private let contentCache: ShareableContentCache

    public init(shareableContentCacheLifetime: TimeInterval = 0.25) {
        self.contentCache = ShareableContentCache(cacheLifetime: shareableContentCacheLifetime)
    }

    public func captureWindowImage(
        windowID: WindowID,
        pixelSize: CGSize,
        options: ThumbnailCaptureOptions
    ) async throws -> CGImage {
        try await contentCache.captureWindowImage(
            windowID: windowID,
            pixelSize: pixelSize,
            options: options
        )
    }
}

/// Tuning parameters for `WindowThumbnailProvider` caching and permission-denial backoff.
public struct WindowThumbnailConfiguration: Sendable, Equatable {
    public var maxCacheEntries: Int
    public var cacheTTL: TimeInterval
    public var staleTTL: TimeInterval
    public var permissionDeniedCooldown: TimeInterval
    public var defaultCaptureOptions: ThumbnailCaptureOptions

    public init(
        maxCacheEntries: Int = 64,
        cacheTTL: TimeInterval = 15.0,
        staleTTL: TimeInterval = 120.0,
        permissionDeniedCooldown: TimeInterval = 5.0,
        defaultCaptureOptions: ThumbnailCaptureOptions = ThumbnailCaptureOptions()
    ) {
        self.maxCacheEntries = max(1, maxCacheEntries)
        self.cacheTTL = max(0, cacheTTL)
        self.staleTTL = max(cacheTTL, staleTTL)
        self.permissionDeniedCooldown = max(0, permissionDeniedCooldown)
        self.defaultCaptureOptions = defaultCaptureOptions
    }
}

/// High-level thumbnail provider contract consumed by Switcher, StagesBar, and UI controllers.
public protocol WindowThumbnailProviding: Sendable {
    func captureThumbnail(windowID: WindowID, maxSize: CGSize) async -> CGImage?
    func cachedThumbnail(windowID: WindowID, maxSize: CGSize) async -> CGImage?
    func staleCachedThumbnail(windowID: WindowID, maxSize: CGSize) async -> CGImage?
    func seedPreStashThumbnail(_ image: CGImage, windowID: WindowID, maxSize: CGSize) async
    func prewarmThumbnails(windowIDs: [WindowID], maxSize: CGSize) async
    func invalidate(windowID: WindowID) async
    func invalidate(windowIDs: [WindowID]) async
    func invalidateAll() async
}

public extension WindowThumbnailProviding {
    func staleCachedThumbnail(windowID: WindowID, maxSize: CGSize) async -> CGImage? {
        await cachedThumbnail(windowID: windowID, maxSize: maxSize)
    }

    func seedPreStashThumbnail(_ image: CGImage, windowID: WindowID, maxSize: CGSize) async {}

    func prewarmThumbnails(windowIDs: [WindowID], maxSize: CGSize) async {}
}

/// Thread-safe actor providing LRU + TTL window thumbnails, in-flight request deduplication,
/// invalidation-generation guards, and graceful `nil` fallback on TCC denial or capture errors.
public actor WindowThumbnailProvider: WindowThumbnailProviding {
    /// Computes aspect-preserving capture pixel dimensions fitting inside `maxPixelSize` so tall,
    /// narrow, or ultra-wide windows are never cropped or letterboxed during ScreenCaptureKit capture.
    public nonisolated static func resolvedCapturePixelSize(
        windowFrame: CGRect,
        maxPixelSize: CGSize,
        preservesAspectRatio: Bool
    ) -> CGSize {
        let clampedMaxW = CGFloat(clampedThumbnailPixelDimension(maxPixelSize.width))
        let clampedMaxH = CGFloat(clampedThumbnailPixelDimension(maxPixelSize.height))
        guard preservesAspectRatio,
              windowFrame.width.isFinite, windowFrame.height.isFinite,
              windowFrame.width > 0, windowFrame.height > 0 else {
            return CGSize(width: clampedMaxW, height: clampedMaxH)
        }
        let scale = min(clampedMaxW / windowFrame.width, clampedMaxH / windowFrame.height)
        guard scale.isFinite, scale > 0 else {
            return CGSize(width: clampedMaxW, height: clampedMaxH)
        }
        let targetW = max(1, (windowFrame.width * scale).rounded())
        let targetH = max(1, (windowFrame.height * scale).rounded())
        return CGSize(
            width: min(clampedMaxW, targetW),
            height: min(clampedMaxH, targetH)
        )
    }

    private struct ThumbnailCacheKey: Hashable, Sendable {
        let windowID: WindowID
        let bucketWidth: Int
        let bucketHeight: Int

        init(windowID: WindowID, maxSize: CGSize) {
            self.windowID = windowID
            self.bucketWidth = clampedThumbnailPixelDimension(maxSize.width)
            self.bucketHeight = clampedThumbnailPixelDimension(maxSize.height)
        }

        var pixelSize: CGSize {
            CGSize(width: bucketWidth, height: bucketHeight)
        }
    }

    private struct CacheEntry {
        let image: CGImage
        let capturedAt: Date
        var lastAccessedAt: Date
        var accessSequence: UInt64
    }

    private struct StaleFallbackEntry {
        let image: CGImage
        let capturedAt: Date
        var accessSequence: UInt64
    }

    private struct InFlightEntry {
        let id: UUID
        let task: Task<Void, Never>
        var waiters: [(id: UUID, continuation: CheckedContinuation<CGImage?, Never>)] = []
    }

    private let captureProvider: any ScreenCaptureProviding
    private let permissionCheck: @Sendable () -> Bool
    private let configuration: WindowThumbnailConfiguration
    private let now: @Sendable () -> Date

    private var cache: [ThumbnailCacheKey: CacheEntry] = [:]
    private var staleFallbackByWindowID: [WindowID: StaleFallbackEntry] = [:]
    private var inFlight: [ThumbnailCacheKey: InFlightEntry] = [:]
    private var accessCounter: UInt64 = 0
    private var globalGeneration: UInt64 = 0
    private var windowGenerations: [WindowID: UInt64] = [:]
    private var lastPermissionDeniedAt: Date?
    private var wasPermissionCheckDenied: Bool = false

    public init(
        captureProvider: any ScreenCaptureProviding = LiveScreenCaptureProvider(),
        permissionCheck: @escaping @Sendable () -> Bool = { CGPreflightScreenCaptureAccess() },
        configuration: WindowThumbnailConfiguration = WindowThumbnailConfiguration(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.captureProvider = captureProvider
        self.permissionCheck = permissionCheck
        self.configuration = configuration
        self.now = now
    }

    public var cachedEntryCount: Int {
        cache.count
    }

    public var staleFallbackCount: Int {
        staleFallbackByWindowID.count
    }

    public var inFlightCount: Int {
        inFlight.count
    }

    internal var totalInFlightWaiterCount: Int {
        inFlight.values.reduce(0) { $0 + $1.waiters.count }
    }

    public func cachedThumbnail(windowID: WindowID, maxSize: CGSize) async -> CGImage? {
        guard windowID.rawValue != 0,
              maxSize.width.isFinite, maxSize.height.isFinite,
              maxSize.width > 0, maxSize.height > 0 else {
            return nil
        }
        guard checkPermissionGate() else {
            return nil
        }

        let key = ThumbnailCacheKey(windowID: windowID, maxSize: maxSize)
        return validCachedImage(for: key, at: now())
    }

    /// Returns a fresh cached thumbnail if available, otherwise a stale-while-revalidate fallback
    /// snapshot within `staleTTL` (e.g. for stashed/hidden Stage windows) so Switcher & StagesBar
    /// never flash blank placeholders while refreshing.
    public func staleCachedThumbnail(windowID: WindowID, maxSize: CGSize) async -> CGImage? {
        guard windowID.rawValue != 0,
              maxSize.width.isFinite, maxSize.height.isFinite,
              maxSize.width > 0, maxSize.height > 0 else {
            return nil
        }
        let currentDate = now()
        let key = ThumbnailCacheKey(windowID: windowID, maxSize: maxSize)
        if let fresh = validCachedImage(for: key, at: currentDate) {
            return fresh
        }
        if let fallback = staleFallbackByWindowID[windowID] {
            if currentDate.timeIntervalSince(fallback.capturedAt) <= configuration.staleTTL {
                return fallback.image
            }
            staleFallbackByWindowID.removeValue(forKey: windowID)
        }
        return nil
    }

    /// Seeds a pre-stash thumbnail snapshot before a Stage's windows are hidden/moved off-screen.
    public func seedPreStashThumbnail(_ image: CGImage, windowID: WindowID, maxSize: CGSize) async {
        guard windowID.rawValue != 0,
              maxSize.width.isFinite, maxSize.height.isFinite,
              maxSize.width > 0, maxSize.height > 0 else {
            return
        }
        let timestamp = now()
        let key = ThumbnailCacheKey(windowID: windowID, maxSize: maxSize)
        accessCounter &+= 1
        cache[key] = CacheEntry(
            image: image,
            capturedAt: timestamp,
            lastAccessedAt: timestamp,
            accessSequence: accessCounter
        )
        recordStaleFallback(image, for: windowID, capturedAt: timestamp, at: timestamp)
        evictLRUIfNeeded()
    }

    /// Non-blocking background pre-warming for Switcher thumbnails, strictly gated by TCC permission
    /// and cooperative `Task` cancellation.
    public func prewarmThumbnails(windowIDs: [WindowID], maxSize: CGSize) async {
        guard !Task.isCancelled,
              maxSize.width.isFinite, maxSize.height.isFinite,
              maxSize.width > 0, maxSize.height > 0,
              checkPermissionGate() else {
            return
        }

        var seen = Set<WindowID>()
        var targets: [WindowID] = []
        targets.reserveCapacity(min(windowIDs.count, configuration.maxCacheEntries))
        for wid in windowIDs where wid.rawValue != 0 && seen.insert(wid).inserted {
            targets.append(wid)
            if targets.count >= configuration.maxCacheEntries {
                break
            }
        }

        for wid in targets {
            guard !Task.isCancelled, checkPermissionGate() else {
                return
            }
            let key = ThumbnailCacheKey(windowID: wid, maxSize: maxSize)
            if validCachedImage(for: key, at: now()) != nil {
                continue
            }
            _ = await captureThumbnail(windowID: wid, maxSize: maxSize)
            guard !Task.isCancelled else { return }
            await Task.yield()
        }
    }

    public func captureThumbnail(windowID: WindowID, maxSize: CGSize) async -> CGImage? {
        guard !Task.isCancelled,
              windowID.rawValue != 0,
              maxSize.width.isFinite, maxSize.height.isFinite,
              maxSize.width > 0, maxSize.height > 0 else {
            return nil
        }

        guard checkPermissionGate() else {
            return nil
        }

        let currentDate = now()
        let key = ThumbnailCacheKey(windowID: windowID, maxSize: maxSize)

        if let hit = validCachedImage(for: key, at: currentDate) {
            return hit
        }

        if let existing = inFlight[key] {
            return await awaitInFlightCapture(key: key, taskID: existing.id)
        }

        let startGlobalGen = globalGeneration
        let startWindowGen = windowGenerations[windowID, default: 0]
        let taskID = UUID()
        let provider = captureProvider
        let options = configuration.defaultCaptureOptions
        let pixelSize = key.pixelSize

        guard !Task.isCancelled else {
            return nil
        }

        let task = Task<Void, Never> { [weak self] in
            let result: Result<CGImage, Error> = await Signpost.measureAsync(.thumbnail, name: "CaptureWindowThumbnail") {
                do {
                    let image = try await provider.captureWindowImage(
                        windowID: windowID,
                        pixelSize: pixelSize,
                        options: options
                    )
                    return .success(image)
                } catch {
                    return .failure(error)
                }
            }

            await self?.finishInFlightCapture(
                key: key,
                taskID: taskID,
                startGlobalGen: startGlobalGen,
                startWindowGen: startWindowGen,
                result: result
            )
        }

        inFlight[key] = InFlightEntry(id: taskID, task: task)
        return await awaitInFlightCapture(key: key, taskID: taskID)
    }

    public func invalidate(windowID: WindowID) async {
        windowGenerations[windowID, default: 0] &+= 1
        staleFallbackByWindowID.removeValue(forKey: windowID)

        let keysToRemove = cache.keys.filter { $0.windowID == windowID }
        for key in keysToRemove {
            cache.removeValue(forKey: key)
        }

        let inFlightKeys = inFlight.keys.filter { $0.windowID == windowID }
        for key in inFlightKeys {
            if let entry = inFlight.removeValue(forKey: key) {
                entry.task.cancel()
                for waiter in entry.waiters {
                    waiter.continuation.resume(returning: nil)
                }
            }
        }
    }

    public func invalidate(windowIDs: [WindowID]) async {
        for windowID in windowIDs {
            await invalidate(windowID: windowID)
        }
    }

    public func invalidateAll() async {
        globalGeneration &+= 1
        cache.removeAll()
        staleFallbackByWindowID.removeAll()
        let active = inFlight
        inFlight.removeAll()
        for entry in active.values {
            entry.task.cancel()
            for waiter in entry.waiters {
                waiter.continuation.resume(returning: nil)
            }
        }
    }

    // MARK: - Private Helpers

    private func awaitInFlightCapture(key: ThumbnailCacheKey, taskID: UUID) async -> CGImage? {
        guard !Task.isCancelled else {
            cleanupOrphanedInFlightIfEmpty(key: key, taskID: taskID)
            return nil
        }

        let waiterID = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<CGImage?, Never>) in
                registerWaiter(key: key, taskID: taskID, waiterID: waiterID, continuation: continuation)
            }
        } onCancel: {
            Task {
                await self.cancelWaiter(key: key, taskID: taskID, waiterID: waiterID)
            }
        }
    }

    private func cleanupOrphanedInFlightIfEmpty(key: ThumbnailCacheKey, taskID: UUID) {
        if let entry = inFlight[key], entry.id == taskID, entry.waiters.isEmpty {
            inFlight.removeValue(forKey: key)
            entry.task.cancel()
        }
    }

    private func registerWaiter(
        key: ThumbnailCacheKey,
        taskID: UUID,
        waiterID: UUID,
        continuation: CheckedContinuation<CGImage?, Never>
    ) {
        guard !Task.isCancelled else {
            continuation.resume(returning: nil)
            cleanupOrphanedInFlightIfEmpty(key: key, taskID: taskID)
            return
        }

        guard var entry = inFlight[key], entry.id == taskID else {
            continuation.resume(returning: nil)
            return
        }

        entry.waiters.append((id: waiterID, continuation: continuation))
        inFlight[key] = entry
    }

    private func cancelWaiter(key: ThumbnailCacheKey, taskID: UUID, waiterID: UUID) {
        guard var entry = inFlight[key], entry.id == taskID else {
            return
        }
        guard let idx = entry.waiters.firstIndex(where: { $0.id == waiterID }) else {
            return
        }
        let waiter = entry.waiters.remove(at: idx)
        if entry.waiters.isEmpty {
            inFlight.removeValue(forKey: key)
            entry.task.cancel()
        } else {
            inFlight[key] = entry
        }
        waiter.continuation.resume(returning: nil)
    }

    private func checkPermissionGate() -> Bool {
        let currentDate = now()
        let permitted = permissionCheck()

        if !permitted {
            let shouldLog = !wasPermissionCheckDenied
            wasPermissionCheckDenied = true
            lastPermissionDeniedAt = currentDate
            if shouldLog {
                OpenStageLog.capture.info("Screen Recording permission unavailable; skipping thumbnail capture.")
            }
            return false
        }

        // Permission became granted: clear any previous denial cooldown immediately.
        if wasPermissionCheckDenied {
            wasPermissionCheckDenied = false
            lastPermissionDeniedAt = nil
        }

        if let deniedAt = lastPermissionDeniedAt {
            if currentDate.timeIntervalSince(deniedAt) < configuration.permissionDeniedCooldown {
                return false
            }
            lastPermissionDeniedAt = nil
        }

        return true
    }

    private func validCachedImage(for key: ThumbnailCacheKey, at currentDate: Date) -> CGImage? {
        guard var entry = cache[key] else {
            return nil
        }
        if currentDate.timeIntervalSince(entry.capturedAt) > configuration.cacheTTL {
            recordStaleFallback(entry.image, for: key.windowID, capturedAt: entry.capturedAt, at: currentDate)
            cache.removeValue(forKey: key)
            return nil
        }
        accessCounter &+= 1
        entry.lastAccessedAt = currentDate
        entry.accessSequence = accessCounter
        cache[key] = entry
        return entry.image
    }

    private func finishInFlightCapture(
        key: ThumbnailCacheKey,
        taskID: UUID,
        startGlobalGen: UInt64,
        startWindowGen: UInt64,
        result: Result<CGImage, Error>
    ) {
        let waiters: [(id: UUID, continuation: CheckedContinuation<CGImage?, Never>)]
        if let active = inFlight[key], active.id == taskID {
            inFlight.removeValue(forKey: key)
            waiters = active.waiters
        } else {
            waiters = []
        }

        let currentWindowGen = windowGenerations[key.windowID, default: 0]
        let finalImage: CGImage?
        if !Task.isCancelled,
           globalGeneration == startGlobalGen,
           currentWindowGen == startWindowGen {
            switch result {
            case let .success(image):
                let timestamp = now()
                accessCounter &+= 1
                cache[key] = CacheEntry(
                    image: image,
                    capturedAt: timestamp,
                    lastAccessedAt: timestamp,
                    accessSequence: accessCounter
                )
                recordStaleFallback(image, for: key.windowID, capturedAt: timestamp, at: timestamp)
                evictLRUIfNeeded()
                finalImage = image

            case let .failure(error):
                var fallbackImage: CGImage?
                if let captureError = error as? ScreenCaptureError {
                    switch captureError {
                    case .permissionDenied:
                        lastPermissionDeniedAt = now()
                        OpenStageLog.capture.warning("ScreenCaptureKit thumbnail capture denied by TCC.")
                    case let .windowNotFound(wid):
                        OpenStageLog.capture.debug("ScreenCaptureKit window \(wid.rawValue) not found for thumbnail.")
                        let currentDate = now()
                        if let stale = staleFallbackByWindowID[wid],
                           currentDate.timeIntervalSince(stale.capturedAt) <= configuration.staleTTL {
                            fallbackImage = stale.image
                        }
                    case let .captureFailed(wid, underlying):
                        OpenStageLog.capture.debug("ScreenCaptureKit thumbnail failed for \(wid.rawValue): \(underlying)")
                        let currentDate = now()
                        if let stale = staleFallbackByWindowID[wid],
                           currentDate.timeIntervalSince(stale.capturedAt) <= configuration.staleTTL {
                            fallbackImage = stale.image
                        }
                    }
                } else if !(error is CancellationError) {
                    OpenStageLog.capture.debug("Unexpected thumbnail capture error: \(error.localizedDescription)")
                }
                finalImage = fallbackImage
            }
        } else {
            finalImage = nil
        }

        for waiter in waiters {
            waiter.continuation.resume(returning: finalImage)
        }
    }

    private func recordStaleFallback(
        _ image: CGImage,
        for windowID: WindowID,
        capturedAt: Date,
        at currentDate: Date
    ) {
        accessCounter &+= 1
        staleFallbackByWindowID[windowID] = StaleFallbackEntry(
            image: image,
            capturedAt: capturedAt,
            accessSequence: accessCounter
        )
        pruneAndBoundStaleFallbacks(at: currentDate)
    }

    private func pruneAndBoundStaleFallbacks(at currentDate: Date) {
        let expiredKeys = staleFallbackByWindowID.compactMap { wid, entry in
            currentDate.timeIntervalSince(entry.capturedAt) > configuration.staleTTL ? wid : nil
        }
        for wid in expiredKeys {
            staleFallbackByWindowID.removeValue(forKey: wid)
        }
        while staleFallbackByWindowID.count > configuration.maxCacheEntries {
            guard let oldestKey = staleFallbackByWindowID.min(by: { $0.value.accessSequence < $1.value.accessSequence })?.key else {
                break
            }
            staleFallbackByWindowID.removeValue(forKey: oldestKey)
        }
    }

    private func evictLRUIfNeeded() {
        while cache.count > configuration.maxCacheEntries {
            guard let oldestKey = cache.min(by: { $0.value.accessSequence < $1.value.accessSequence })?.key else {
                break
            }
            cache.removeValue(forKey: oldestKey)
        }
    }
}
