import ApplicationServices
import CoreGraphics
import Darwin
import Foundation
import OpenStagePersistence

public protocol WindowServerFocusing: Sendable {
    var isAvailable: Bool { get }
    @discardableResult
    func focusWindow(pid: pid_t, windowID: WindowID) -> Bool
}

/// Exact 8-byte C ABI layout matching legacy `ProcessSerialNumber` without importing deprecated Carbon declarations.
private struct SLPSProcessSerialNumber {
    var highLongOfPSN: UInt32 = 0
    var lowLongOfPSN: UInt32 = 0
}

/// Focuses a target process/window via `_SLPSSetFrontProcessWithOptions` ONLY.
///
/// `SLPSPostEventRecordTo` MUST NOT be used here:
/// - Injecting synthetic `0x01`/`0x02` (`kCGSEventLeftMouseDown`/`Up`) events with zeroed `0x20..<0x30`
///   coordinates synthesizes a click at `(0, 0)` (top-left resize corner), causing AppKit's
///   `NSClickGestureRecognizer` to register a double-click expand animation when focused twice within ~500ms.
/// - Filling `0x20..<0x30` with `0xFF` (`NaN`) triggers `!qIsNaN(value)` assertions/crashes in Qt6 apps (e.g. WeChat).
/// Multi-window key-window promotion is handled separately via best-effort AX `kAXMain`/`kAXFocusedWindow`/`kAXRaise`.
public final class LiveWindowServerFocus: WindowServerFocusing, @unchecked Sendable {
    public static let shared = LiveWindowServerFocus()

    private static let applicationServicesPath =
        "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices"
    private static let skyLightPath =
        "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
    private static let userGeneratedFrontProcessFlag: UInt32 = 0x200

    private typealias GetProcessForPIDFn = @convention(c) (
        pid_t,
        UnsafeMutableRawPointer
    ) -> OSStatus
    private typealias SLPSSetFrontProcessWithOptionsFn = @convention(c) (
        UnsafeMutableRawPointer,
        UInt32,
        UInt32
    ) -> Int32

    private struct ResolvedSymbols: @unchecked Sendable {
        // System framework handles are intentionally retained for process lifetime (never dlclosed)
        // because they live in the dyld shared cache and back the global `LiveWindowServerFocus.shared` singleton.
        let applicationServicesHandle: UnsafeMutableRawPointer?
        let skyLightHandle: UnsafeMutableRawPointer?
        let getProcessForPID: (@Sendable (pid_t, UnsafeMutableRawPointer) -> OSStatus)?
        let setFrontProcess: (@Sendable (UnsafeMutableRawPointer, UInt32, UInt32) -> Int32)?
    }

    private let symbols: ResolvedSymbols

    public var isAvailable: Bool {
        symbols.getProcessForPID != nil && symbols.setFrontProcess != nil
    }

    public init() {
        let appServicesHandle = dlopen(Self.applicationServicesPath, RTLD_LAZY | RTLD_LOCAL)
        if appServicesHandle == nil {
            let reason = dlerror().map { String(cString: $0) } ?? "unknown dlopen error"
            OpenStageLog.skylight.error("Failed to dlopen ApplicationServices for WindowServer focus: \(reason)")
        }

        let skyLightHandle = dlopen(Self.skyLightPath, RTLD_LAZY | RTLD_LOCAL)
        if skyLightHandle == nil {
            let reason = dlerror().map { String(cString: $0) } ?? "unknown dlopen error"
            OpenStageLog.skylight.error("Failed to dlopen SkyLight for WindowServer focus: \(reason)")
        }

        let getProcessForPIDFn: GetProcessForPIDFn? = appServicesHandle.flatMap {
            Self.resolve($0, name: "GetProcessForPID")
        }
        let setFrontProcessFn: SLPSSetFrontProcessWithOptionsFn? = skyLightHandle.flatMap {
            Self.resolve($0, name: "_SLPSSetFrontProcessWithOptions")
        }

        let getProcessForPID: (@Sendable (pid_t, UnsafeMutableRawPointer) -> OSStatus)?
        if let getProcessForPIDFn {
            getProcessForPID = { pid, psnPtr in getProcessForPIDFn(pid, psnPtr) }
        } else {
            getProcessForPID = nil
        }

        let setFrontProcess: (@Sendable (UnsafeMutableRawPointer, UInt32, UInt32) -> Int32)?
        if let setFrontProcessFn {
            setFrontProcess = { psnPtr, wid, flags in setFrontProcessFn(psnPtr, wid, flags) }
        } else {
            setFrontProcess = nil
        }

        self.symbols = ResolvedSymbols(
            applicationServicesHandle: appServicesHandle,
            skyLightHandle: skyLightHandle,
            getProcessForPID: getProcessForPID,
            setFrontProcess: setFrontProcess
        )
    }

    internal init(
        getProcessForPID: (@Sendable (pid_t, UnsafeMutableRawPointer) -> OSStatus)?,
        setFrontProcess: (@Sendable (UnsafeMutableRawPointer, UInt32, UInt32) -> Int32)?
    ) {
        self.symbols = ResolvedSymbols(
            applicationServicesHandle: nil,
            skyLightHandle: nil,
            getProcessForPID: getProcessForPID,
            setFrontProcess: setFrontProcess
        )
    }

    @discardableResult
    public func focusWindow(pid: pid_t, windowID: WindowID) -> Bool {
        guard pid > 0,
              pid != ProcessInfo.processInfo.processIdentifier,
              windowID.rawValue != 0 else {
            return false
        }

        guard let getProcessForPID = symbols.getProcessForPID,
              let setFrontProcess = symbols.setFrontProcess else {
            return false
        }

        var psn = SLPSProcessSerialNumber()
        return withUnsafeMutableBytes(of: &psn) { psnBuffer -> Bool in
            guard let psnPtr = psnBuffer.baseAddress else {
                return false
            }
            guard getProcessForPID(pid, psnPtr) == 0 else {
                return false
            }
            return setFrontProcess(psnPtr, windowID.rawValue, Self.userGeneratedFrontProcessFlag) == CGError.success.rawValue
        }
    }

    private static func resolve<Fn>(_ handle: UnsafeMutableRawPointer, name: String) -> Fn? {
        guard let sym = dlsym(handle, name) else { return nil }
        return unsafeBitCast(sym, to: Fn.self)
    }
}
