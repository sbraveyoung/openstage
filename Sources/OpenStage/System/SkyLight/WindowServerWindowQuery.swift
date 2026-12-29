import CoreGraphics
import Foundation
import OpenStagePersistence

public struct WindowServerWindowInfo: Sendable, Equatable {
    public let windowID: WindowID
    public let pid: pid_t
    public let frame: CGRect
    public let layer: Int
    public let isOnscreen: Bool
    public let alpha: Double

    public init(
        windowID: WindowID,
        pid: pid_t,
        frame: CGRect,
        layer: Int,
        isOnscreen: Bool,
        alpha: Double
    ) {
        self.windowID = windowID
        self.pid = pid
        self.frame = frame
        self.layer = layer
        self.isOnscreen = isOnscreen
        self.alpha = alpha
    }
}

public enum WindowServerWindowQuery {
    public static func descriptions(for windowIDs: [WindowID]) -> [[String: Any]] {
        guard !windowIDs.isEmpty else { return [] }

        var seen = Set<CGWindowID>()
        seen.reserveCapacity(windowIDs.count)
        var uniqueIDs: [CGWindowID] = []
        uniqueIDs.reserveCapacity(windowIDs.count)

        for windowID in windowIDs {
            let raw = windowID.rawValue
            if raw != 0, seen.insert(raw).inserted {
                uniqueIDs.append(raw)
            }
        }
        guard !uniqueIDs.isEmpty else { return [] }

        // CGWindowListCreateDescriptionFromArray requires a CFArray of raw pointer-sized CGWindowID values,
        // not boxed NSNumber instances.
        var rawValues: [UnsafeRawPointer?] = uniqueIDs.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        var callbacks = CFArrayCallBacks()
        let cfArray: CFArray? = rawValues.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return nil }
            return CFArrayCreate(nil, base, buffer.count, &callbacks)
        }
        guard let cfArray else { return [] }

        return CGWindowListCreateDescriptionFromArray(cfArray) as? [[String: Any]] ?? []
    }

    public static func parseWindowInfo(_ info: [String: Any]) -> WindowServerWindowInfo? {
        guard let number = info[kCGWindowNumber as String] as? NSNumber else {
            return nil
        }
        let signedID = number.int64Value
        guard signedID > 0, let rawID = UInt32(exactly: signedID) else {
            return nil
        }

        let pid = pid_t((info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0)
        let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue ?? 0

        var frame = CGRect.zero
        if let boundsDict = info[kCGWindowBounds as String] as? NSDictionary {
            var parsedRect = CGRect.zero
            if CGRectMakeWithDictionaryRepresentation(boundsDict as CFDictionary, &parsedRect) {
                frame = parsedRect
            }
        }

        let isOnscreen = (info[kCGWindowIsOnscreen as String] as? NSNumber)?.boolValue ?? false
        let alpha = (info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1.0

        return WindowServerWindowInfo(
            windowID: WindowID(rawID),
            pid: pid,
            frame: frame,
            layer: layer,
            isOnscreen: isOnscreen,
            alpha: alpha
        )
    }

    public static func windowInfo(for windowID: WindowID) -> WindowServerWindowInfo? {
        guard windowID.rawValue != 0 else { return nil }
        return windowInfos(for: [windowID])[windowID]
    }

    public static func windowInfos(for windowIDs: [WindowID]) -> [WindowID: WindowServerWindowInfo] {
        guard !windowIDs.isEmpty else { return [:] }
        let rawDescriptions = descriptions(for: windowIDs)
        guard !rawDescriptions.isEmpty else { return [:] }

        var result: [WindowID: WindowServerWindowInfo] = [:]
        result.reserveCapacity(rawDescriptions.count)
        for info in rawDescriptions {
            if let entry = parseWindowInfo(info) {
                result[entry.windowID] = entry
            }
        }
        return result
    }

    public static func frame(for windowID: WindowID) -> CGRect? {
        guard windowID.rawValue != 0,
              let info = windowInfo(for: windowID),
              isUsableFrame(info.frame) else {
            return nil
        }
        return info.frame
    }

    public static func frames(for windowIDs: [WindowID]) -> [WindowID: CGRect] {
        guard !windowIDs.isEmpty else { return [:] }
        let infos = windowInfos(for: windowIDs)
        guard !infos.isEmpty else { return [:] }

        var result: [WindowID: CGRect] = [:]
        result.reserveCapacity(infos.count)
        for (windowID, info) in infos where isUsableFrame(info.frame) {
            result[windowID] = info.frame
        }
        return result
    }

    private static func isUsableFrame(_ frame: CGRect) -> Bool {
        !frame.isNull
            && !frame.isInfinite
            && frame.origin.x.isFinite
            && frame.origin.y.isFinite
            && frame.width > 0
            && frame.height > 0
    }
}
