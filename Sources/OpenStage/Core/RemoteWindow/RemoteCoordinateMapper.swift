import CoreGraphics
import Foundation

/// Normalized pointer coordinate strictly within `[0, 1] × [0, 1]`.
public struct RemotePointerPoint: Sendable, Equatable {
    public let nx: Double
    public let ny: Double

    public init?(nx: Double, ny: Double) {
        guard nx.isFinite, ny.isFinite else { return nil }
        self.nx = min(1.0, max(0.0, nx))
        self.ny = min(1.0, max(0.0, ny))
    }
}

/// Client-side pinch-zoom and pan transform applied to the aspect-fitted video canvas.
public struct RemoteViewportTransform: Sendable, Equatable {
    public static let minScale: Double = 1.0
    public static let maxScale: Double = 4.0

    public let scale: Double
    public let offsetX: Double
    public let offsetY: Double

    public init(scale: Double = 1.0, offsetX: Double = 0.0, offsetY: Double = 0.0) {
        let safeScale = scale.isFinite ? min(Self.maxScale, max(Self.minScale, scale)) : 1.0
        self.scale = safeScale
        self.offsetX = offsetX.isFinite ? offsetX : 0.0
        self.offsetY = offsetY.isFinite ? offsetY : 0.0
    }

    public static let identity = RemoteViewportTransform()
}

/// Pure coordinate projection between mobile viewport touches and live Quartz window bounds.
public enum RemoteCoordinateMapper: Sendable {
    public static let maxScrollDelta: Double = 1200.0
    public static let defaultTrackpadGain: Double = 1.35

    /// Maps a client pointer event into normalized `[0, 1]` coordinates relative to the unzoomed
    /// aspect-fitted canvas rectangle, inverting any active zoom/pan transform.
    public static func normalizeViewportPoint(
        clientX: Double,
        clientY: Double,
        canvasRect: CGRect,
        viewport: RemoteViewportTransform = .identity
    ) -> RemotePointerPoint? {
        guard clientX.isFinite,
              clientY.isFinite,
              canvasRect.width >= 1,
              canvasRect.height >= 1,
              canvasRect.origin.x.isFinite,
              canvasRect.origin.y.isFinite else {
            return nil
        }
        let scale = viewport.scale
        let localX = (clientX - Double(canvasRect.origin.x) - viewport.offsetX) / scale
        let localY = (clientY - Double(canvasRect.origin.y) - viewport.offsetY) / scale
        return RemotePointerPoint(
            nx: localX / Double(canvasRect.width),
            ny: localY / Double(canvasRect.height)
        )
    }

    /// Maps normalized `[0, 1]` coordinates strictly inside live Quartz window bounds
    /// `[minX, maxX - 1] × [minY, maxY - 1]` so pointer injection never exits the target window.
    public static func mapToQuartzPoint(
        nx: Double,
        ny: Double,
        windowFrame: CGRect
    ) -> CGPoint? {
        guard let normalized = RemotePointerPoint(nx: nx, ny: ny),
              windowFrame.origin.x.isFinite,
              windowFrame.origin.y.isFinite,
              windowFrame.width.isFinite,
              windowFrame.height.isFinite,
              windowFrame.width >= 1,
              windowFrame.height >= 1 else {
            return nil
        }
        let maxXOffset = max(0.0, Double(windowFrame.width) - 1.0)
        let maxYOffset = max(0.0, Double(windowFrame.height) - 1.0)
        let x = Double(windowFrame.origin.x) + normalized.nx * maxXOffset
        let y = Double(windowFrame.origin.y) + normalized.ny * maxYOffset
        let clampedX = min(Double(windowFrame.origin.x) + maxXOffset, max(Double(windowFrame.origin.x), x))
        let clampedY = min(Double(windowFrame.origin.y) + maxYOffset, max(Double(windowFrame.origin.y), y))
        return CGPoint(x: clampedX, y: clampedY)
    }

    /// Rejects non-finite deltas and clamps scroll magnitudes to `[-1200, 1200]`.
    public static func clampScrollDelta(_ delta: Double) -> Double? {
        guard delta.isFinite else { return nil }
        return min(maxScrollDelta, max(-maxScrollDelta, delta))
    }

    /// Advances a normalized virtual trackpad cursor by relative touch deltas `(deltaX, deltaY)`
    /// scaled by `gain` against `canvasSize`, clamping strictly into `[0, 1] × [0, 1]`.
    public static func advanceTrackpadCursor(
        current: RemotePointerPoint,
        deltaX: Double,
        deltaY: Double,
        canvasSize: CGSize,
        gain: Double = defaultTrackpadGain
    ) -> RemotePointerPoint? {
        guard deltaX.isFinite,
              deltaY.isFinite,
              gain.isFinite,
              gain > 0,
              canvasSize.width.isFinite,
              canvasSize.height.isFinite,
              canvasSize.width >= 1,
              canvasSize.height >= 1 else {
            return nil
        }
        let nextNX = current.nx + (deltaX * gain) / Double(canvasSize.width)
        let nextNY = current.ny + (deltaY * gain) / Double(canvasSize.height)
        return RemotePointerPoint(nx: nextNX, ny: nextNY)
    }

    /// Computes an ergonomic portrait-proportioned window frame anchored at `originalFrame.origin`
    /// (`width = min(max(460, round(height * 0.52)), originalWidth)`), never widening narrow windows.
    public static func ergonomicPhoneFitFrame(for originalFrame: CGRect) -> CGRect? {
        guard originalFrame.origin.x.isFinite,
              originalFrame.origin.y.isFinite,
              originalFrame.width.isFinite,
              originalFrame.height.isFinite,
              originalFrame.width >= 80,
              originalFrame.height >= 60 else {
            return nil
        }
        let desiredWidth = max(460.0, (Double(originalFrame.height) * 0.52).rounded())
        let fittedWidth = min(desiredWidth, Double(originalFrame.width))
        return CGRect(
            x: originalFrame.origin.x,
            y: originalFrame.origin.y,
            width: CGFloat(fittedWidth),
            height: originalFrame.height
        )
    }
}
