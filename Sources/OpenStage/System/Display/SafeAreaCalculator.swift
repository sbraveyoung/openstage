import CoreGraphics
import Foundation

/// Computed display geometry in both CoreGraphics/AX (top-left origin) and AppKit (bottom-left origin) spaces.
public struct DisplaySafeArea: Sendable, Equatable {
    public let cgFrame: CGRect
    public let cgVisibleFrame: CGRect
    public let cgSafeArea: CGRect
    public let appKitFrame: CGRect
    public let appKitVisibleFrame: CGRect
    public let appKitSafeArea: CGRect
    public let menuBarHeight: CGFloat
    public let dockInsets: DisplayEdgeInsets

    public init(
        cgFrame: CGRect,
        cgVisibleFrame: CGRect,
        cgSafeArea: CGRect,
        appKitFrame: CGRect,
        appKitVisibleFrame: CGRect,
        appKitSafeArea: CGRect,
        menuBarHeight: CGFloat,
        dockInsets: DisplayEdgeInsets
    ) {
        self.cgFrame = cgFrame
        self.cgVisibleFrame = cgVisibleFrame
        self.cgSafeArea = cgSafeArea
        self.appKitFrame = appKitFrame
        self.appKitVisibleFrame = appKitVisibleFrame
        self.appKitSafeArea = appKitSafeArea
        self.menuBarHeight = menuBarHeight
        self.dockInsets = dockInsets
    }
}

/// Pure geometry calculator converting AppKit `NSScreen` frames to CG/AX coordinates and applying
/// Menu Bar, Dock, and user spacing outer-inset safe areas.
public enum SafeAreaCalculator: Sendable {
    public static func toCGCoordinates(_ appKitRect: CGRect, primaryDisplayHeight: CGFloat) -> CGRect {
        CGRect(
            x: appKitRect.origin.x,
            y: primaryDisplayHeight - (appKitRect.origin.y + appKitRect.size.height),
            width: appKitRect.size.width,
            height: appKitRect.size.height
        )
    }

    public static func toAppKitCoordinates(_ cgRect: CGRect, primaryDisplayHeight: CGFloat) -> CGRect {
        CGRect(
            x: cgRect.origin.x,
            y: primaryDisplayHeight - (cgRect.origin.y + cgRect.size.height),
            width: cgRect.size.width,
            height: cgRect.size.height
        )
    }

    public static func compute(
        appKitFrame: CGRect,
        appKitVisibleFrame: CGRect,
        primaryDisplayHeight: CGFloat,
        spacing: DisplaySpacingRule = .zero
    ) -> DisplaySafeArea {
        let clampedVisible = appKitVisibleFrame.intersection(appKitFrame)
        let effectiveVisible = (clampedVisible.isNull || clampedVisible.isEmpty) ? appKitFrame : clampedVisible

        let menuBarHeight = max(0, appKitFrame.maxY - effectiveVisible.maxY)
        let dockInsets = DisplayEdgeInsets(
            top: 0,
            left: max(0, effectiveVisible.minX - appKitFrame.minX),
            bottom: max(0, effectiveVisible.minY - appKitFrame.minY),
            right: max(0, appKitFrame.maxX - effectiveVisible.maxX)
        )

        let cgFrame = toCGCoordinates(appKitFrame, primaryDisplayHeight: primaryDisplayHeight)
        let cgVisibleFrame = toCGCoordinates(effectiveVisible, primaryDisplayHeight: primaryDisplayHeight)

        let insets = spacing.outerInsets
        let rawWidth = cgVisibleFrame.width - insets.left - insets.right
        let rawHeight = cgVisibleFrame.height - insets.top - insets.bottom
        let safeWidth = max(0, rawWidth)
        let safeHeight = max(0, rawHeight)
        let safeX = min(cgVisibleFrame.maxX, cgVisibleFrame.minX + insets.left)
        let safeY = min(cgVisibleFrame.maxY, cgVisibleFrame.minY + insets.top)

        let cgSafeArea = CGRect(x: safeX, y: safeY, width: safeWidth, height: safeHeight)
        let appKitSafeArea = toAppKitCoordinates(cgSafeArea, primaryDisplayHeight: primaryDisplayHeight)

        return DisplaySafeArea(
            cgFrame: cgFrame,
            cgVisibleFrame: cgVisibleFrame,
            cgSafeArea: cgSafeArea,
            appKitFrame: appKitFrame,
            appKitVisibleFrame: effectiveVisible,
            appKitSafeArea: appKitSafeArea,
            menuBarHeight: menuBarHeight,
            dockInsets: dockInsets
        )
    }
}
