import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import OpenStagePersistence
import os
@preconcurrency import ScreenCaptureKit
@preconcurrency import VideoToolbox

public enum RemoteCaptureEvent: Sendable, Equatable {
    case codecConfig(codec: String, avcC: Data, width: Int, height: Int, windowID: UInt32)
    case h264Keyframe(avccPayload: Data, timestampUs: UInt64)
    case h264Delta(avccPayload: Data, timestampUs: UInt64)
    case jpegFrame(data: Data, timestampUs: UInt64)
    case windowClosed
    case permissionMissing
    case failed(String)
}

public enum SingleWindowCaptureError: Error, Sendable, Equatable, LocalizedError {
    case permissionDenied
    case windowNotFound(UInt32)
    case failed(String)

    public var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "Screen Recording permission is required to capture this window."
        case let .windowNotFound(windowID):
            return "Target window \(windowID) is no longer available."
        case let .failed(reason):
            return "Single-window capture failed: \(reason)"
        }
    }
}

public protocol SingleWindowCaptureProviding: AnyObject, Sendable {
    func startCapture(
        windowID: UInt32,
        preset: RemoteVideoQualityPreset,
        preferJPEG: Bool,
        onEvent: @escaping @Sendable (RemoteCaptureEvent) -> Void
    ) async -> Result<Void, SingleWindowCaptureError>
    func stopCapture() async
    func requestKeyframe()
    func applyAdaptiveQualityTier(_ tier: RemoteAdaptiveQualityTier)
}

/// Deterministic no-op capture provider for headless tests and mock E2E runs.
public final class NoOpSingleWindowCaptureProvider: SingleWindowCaptureProviding, @unchecked Sendable {
    private struct State: Sendable {
        var startCount: Int = 0
        var stopCount: Int = 0
        var keyframeRequestCount: Int = 0
        var activeWindowID: UInt32?
        var lastPreset: RemoteVideoQualityPreset?
        var lastPreferJPEG: Bool = false
        var currentQualityTier: RemoteAdaptiveQualityTier = .high
        var appliedQualityTiers: [RemoteAdaptiveQualityTier] = []
        var stubError: SingleWindowCaptureError?
        var onEvent: (@Sendable (RemoteCaptureEvent) -> Void)?
    }

    private let lock: OSAllocatedUnfairLock<State>

    public init(stubError: SingleWindowCaptureError? = nil) {
        self.lock = OSAllocatedUnfairLock(initialState: State(stubError: stubError))
    }

    public var startCount: Int { lock.withLock { $0.startCount } }
    public var stopCount: Int { lock.withLock { $0.stopCount } }
    public var keyframeRequestCount: Int { lock.withLock { $0.keyframeRequestCount } }
    public var activeWindowID: UInt32? { lock.withLock { $0.activeWindowID } }
    public var lastPreset: RemoteVideoQualityPreset? { lock.withLock { $0.lastPreset } }
    public var lastPreferJPEG: Bool { lock.withLock { $0.lastPreferJPEG } }
    public var currentQualityTier: RemoteAdaptiveQualityTier { lock.withLock { $0.currentQualityTier } }
    public var appliedQualityTiers: [RemoteAdaptiveQualityTier] { lock.withLock { $0.appliedQualityTiers } }

    public func setStubError(_ error: SingleWindowCaptureError?) {
        lock.withLock { $0.stubError = error }
    }

    public func emit(_ event: RemoteCaptureEvent) {
        let handler = lock.withLock { $0.onEvent }
        handler?(event)
    }

    public func startCapture(
        windowID: UInt32,
        preset: RemoteVideoQualityPreset,
        preferJPEG: Bool,
        onEvent: @escaping @Sendable (RemoteCaptureEvent) -> Void
    ) async -> Result<Void, SingleWindowCaptureError> {
        let error = lock.withLock { state -> SingleWindowCaptureError? in
            if let err = state.stubError { return err }
            state.startCount += 1
            state.activeWindowID = windowID
            state.lastPreset = preset
            state.lastPreferJPEG = preferJPEG
            state.currentQualityTier = .high
            state.onEvent = onEvent
            return nil
        }
        if let error {
            return .failure(error)
        }
        return .success(())
    }

    public func stopCapture() async {
        lock.withLock { state in
            state.stopCount += 1
            state.activeWindowID = nil
            state.onEvent = nil
        }
    }

    public func requestKeyframe() {
        lock.withLock { $0.keyframeRequestCount += 1 }
    }

    public func applyAdaptiveQualityTier(_ tier: RemoteAdaptiveQualityTier) {
        lock.withLock { s in
            s.currentQualityTier = tier
            s.appliedQualityTiers.append(tier)
        }
    }
}

/// Live single-window capture and hardware H.264/JPEG encoder backed by `ScreenCaptureKit`
/// (`SCContentFilter(desktopIndependentWindow:)`) and `VideoToolbox` (`VTCompressionSession`).
/// Never captures the full desktop.
public final class LiveSingleWindowCaptureProvider: NSObject, SingleWindowCaptureProviding, @unchecked Sendable {
    private struct EncoderBox: @unchecked Sendable {
        let value: VTCompressionSession
    }

    private struct StreamBox: @unchecked Sendable {
        let value: SCStream
    }

    private struct CaptureStopResult: @unchecked Sendable {
        let stream: SCStream?
        let encoder: VTCompressionSession?
    }

    private struct FrameSnapshot: @unchecked Sendable {
        let generation: UInt64
        let encoder: VTCompressionSession?
        let preferJPEG: Bool
        let preset: RemoteVideoQualityPreset
        let windowID: UInt32
        let width: Int
        let height: Int
        let forceKey: Bool
        let lastJPEGUptime: TimeInterval
        let onEvent: (@Sendable (RemoteCaptureEvent) -> Void)?
    }

    private struct ActiveSession: @unchecked Sendable {
        var generation: UInt64 = 0
        var stream: SCStream?
        var encoder: VTCompressionSession?
        var windowID: UInt32 = 0
        var width: Int = 0
        var height: Int = 0
        var sourceWindowFrame: CGRect = .zero
        var preset: RemoteVideoQualityPreset = .auto
        var qualityTier: RemoteAdaptiveQualityTier = .high
        var preferJPEG: Bool = false
        var forceNextKeyframe: Bool = true
        var lastCodecConfigAvcC: Data?
        var lastJPEGUptime: TimeInterval = 0
        var onEvent: (@Sendable (RemoteCaptureEvent) -> Void)?
        var testStreamConfigUpdater: (@Sendable (Int, Int, Int) async throws -> Void)?
        var testEncoderInvalidatedHook: (@Sendable (ObjectIdentifier) -> Void)?
        var testEncoderPropertyHook: (@Sendable (ObjectIdentifier, Int, Int) -> Void)?
    }

    private let outputQueue = DispatchQueue(label: "com.openstage.remote-window.capture", qos: .userInteractive)
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private let stateLock = OSAllocatedUnfairLock(initialState: ActiveSession())

    public override init() {
        super.init()
    }

    deinit {
        let stopped = stateLock.withLock { s -> CaptureStopResult in
            let oldStream = s.stream
            let oldEncoder = s.encoder
            s.stream = nil
            s.encoder = nil
            s.onEvent = nil
            s.generation &+= 1
            return CaptureStopResult(stream: oldStream, encoder: oldEncoder)
        }
        if let encoder = stopped.encoder {
            VTCompressionSessionInvalidate(encoder)
        }
        if let stream = stopped.stream {
            Task.detached(priority: .utility) {
                try? await stream.stopCapture()
            }
        }
    }

    public func startCapture(
        windowID: UInt32,
        preset: RemoteVideoQualityPreset,
        preferJPEG: Bool,
        onEvent: @escaping @Sendable (RemoteCaptureEvent) -> Void
    ) async -> Result<Void, SingleWindowCaptureError> {
        await stopCapture()

        let startGeneration = stateLock.withLock { s -> UInt64 in
            s.generation &+= 1
            return s.generation
        }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        } catch {
            let nsErr = error as NSError
            if nsErr.domain == SCStreamErrorDomain,
               nsErr.code == SCStreamError.userDeclined.rawValue
                || nsErr.code == SCStreamError.missingEntitlements.rawValue {
                return .failure(.permissionDenied)
            }
            return .failure(.failed(nsErr.localizedDescription))
        }

        guard let scWindow = content.windows.first(where: { $0.windowID == CGWindowID(windowID) }) else {
            return .failure(.windowNotFound(windowID))
        }

        let stillCurrent = stateLock.withLock { $0.generation == startGeneration }
        guard stillCurrent else {
            return .failure(.failed("Capture start superseded."))
        }

        let pixelSize = Self.evenScaledPixelSize(
            windowFrame: scWindow.frame,
            maxEdge: preset.maxEdgePx
        )
        let filter = SCContentFilter(desktopIndependentWindow: scWindow)
        let config = SCStreamConfiguration()
        config.width = pixelSize.width
        config.height = pixelSize.height
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, preferJPEG ? preset.jpegFallbackFPS : preset.targetFPS)))
        config.queueDepth = 3
        config.showsCursor = true
        config.ignoreShadowsSingleWindow = true
        config.scalesToFit = true
        config.preservesAspectRatio = true

        var createdEncoder: VTCompressionSession?
        var useJPEG = preferJPEG
        if !preferJPEG {
            createdEncoder = Self.createH264Encoder(
                width: pixelSize.width,
                height: pixelSize.height,
                preset: preset
            )
            if createdEncoder == nil {
                useJPEG = true
            }
        }

        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        do {
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: outputQueue)
        } catch {
            if let createdEncoder { VTCompressionSessionInvalidate(createdEncoder) }
            return .failure(.failed(error.localizedDescription))
        }

        let resolvedUseJPEG = useJPEG
        let resolvedEncoder = createdEncoder.map(EncoderBox.init(value:))
        let streamBox = StreamBox(value: stream)
        let installed = stateLock.withLock { s -> Bool in
            guard s.generation == startGeneration else { return false }
            s.stream = streamBox.value
            s.encoder = resolvedEncoder?.value
            s.windowID = windowID
            s.width = pixelSize.width
            s.height = pixelSize.height
            s.sourceWindowFrame = scWindow.frame
            s.preset = preset
            s.qualityTier = .high
            s.preferJPEG = resolvedUseJPEG
            s.forceNextKeyframe = true
            s.lastCodecConfigAvcC = nil
            s.lastJPEGUptime = 0
            s.onEvent = onEvent
            return true
        }
        guard installed else {
            if let createdEncoder { VTCompressionSessionInvalidate(createdEncoder) }
            return .failure(.failed("Capture start superseded."))
        }

        do {
            try await stream.startCapture()
        } catch {
            await stopIfGenerationMatches(startGeneration, fallbackStream: stream, fallbackEncoder: createdEncoder)
            let nsErr = error as NSError
            if nsErr.domain == SCStreamErrorDomain,
               nsErr.code == SCStreamError.userDeclined.rawValue
                || nsErr.code == SCStreamError.missingEntitlements.rawValue {
                return .failure(.permissionDenied)
            }
            return .failure(.failed(nsErr.localizedDescription))
        }

        return .success(())
    }

    private func stopIfGenerationMatches(
        _ expectedGeneration: UInt64,
        fallbackStream: SCStream,
        fallbackEncoder: VTCompressionSession?
    ) async {
        let shouldStopCurrent = stateLock.withLock { $0.generation == expectedGeneration }
        if shouldStopCurrent {
            await stopCapture()
            return
        }
        if let fallbackEncoder {
            await invalidateEncoderOnOutputQueue(fallbackEncoder)
        }
        try? await fallbackStream.stopCapture()
    }

    private func invalidateCompressionSession(_ encoder: VTCompressionSession, completeFrames: Bool) {
        if completeFrames {
            VTCompressionSessionCompleteFrames(encoder, untilPresentationTimeStamp: .invalid)
        }
        VTCompressionSessionInvalidate(encoder)
        let hook = stateLock.withLock { $0.testEncoderInvalidatedHook }
        hook?(ObjectIdentifier(encoder as AnyObject))
    }

    private func invalidateEncoderOnOutputQueue(_ encoder: VTCompressionSession) async {
        let box = EncoderBox(value: encoder)
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            outputQueue.async {
                self.invalidateCompressionSession(box.value, completeFrames: true)
                cont.resume()
            }
        }
    }

    public func stopCapture() async {
        let stopped = stateLock.withLock { s -> CaptureStopResult in
            s.generation &+= 1
            let oldStream = s.stream
            let oldEncoder = s.encoder
            s.stream = nil
            s.encoder = nil
            s.windowID = 0
            s.width = 0
            s.height = 0
            s.lastCodecConfigAvcC = nil
            s.forceNextKeyframe = true
            s.onEvent = nil
            s.testStreamConfigUpdater = nil
            return CaptureStopResult(stream: oldStream, encoder: oldEncoder)
        }
        if let encoder = stopped.encoder {
            await invalidateEncoderOnOutputQueue(encoder)
        }
        if let stream = stopped.stream {
            try? await stream.stopCapture()
        }
    }

    public func requestKeyframe() {
        stateLock.withLock { $0.forceNextKeyframe = true }
    }

    func installSyntheticSessionForTesting(
        windowFrame: CGRect,
        preset: RemoteVideoQualityPreset = .auto,
        preferJPEG: Bool = false,
        onUpdateConfig: @escaping @Sendable (Int, Int, Int) async throws -> Void,
        onEncoderInvalidated: (@Sendable (ObjectIdentifier) -> Void)? = nil,
        onEncoderPropertyUpdated: (@Sendable (ObjectIdentifier, Int, Int) -> Void)? = nil
    ) -> ObjectIdentifier? {
        let pixelSize = Self.evenScaledPixelSize(
            windowFrame: windowFrame,
            maxEdge: RemoteAdaptiveQualityTier.high.resolvedMaxEdgePx(for: preset)
        )
        let encoder: VTCompressionSession? = preferJPEG
            ? nil
            : Self.createH264Encoder(width: pixelSize.width, height: pixelSize.height, preset: preset)
        let encoderBox = encoder.map(EncoderBox.init(value:))
        let encoderID = encoder.map { ObjectIdentifier($0 as AnyObject) }
        stateLock.withLock { s in
            s.generation &+= 1
            s.stream = nil
            s.encoder = encoderBox?.value
            s.windowID = 42
            s.width = pixelSize.width
            s.height = pixelSize.height
            s.sourceWindowFrame = windowFrame
            s.preset = preset
            s.qualityTier = .high
            s.preferJPEG = (encoderBox == nil) ? true : preferJPEG
            s.forceNextKeyframe = true
            s.lastCodecConfigAvcC = nil
            s.testStreamConfigUpdater = onUpdateConfig
            s.testEncoderInvalidatedHook = onEncoderInvalidated
            s.testEncoderPropertyHook = onEncoderPropertyUpdated
        }
        return encoderID
    }

    func debugSessionSnapshotForTesting() -> (
        generation: UInt64,
        qualityTier: RemoteAdaptiveQualityTier,
        width: Int,
        height: Int,
        encoderID: ObjectIdentifier?,
        preferJPEG: Bool
    ) {
        stateLock.withLock { s in
            (
                generation: s.generation,
                qualityTier: s.qualityTier,
                width: s.width,
                height: s.height,
                encoderID: s.encoder.map { ObjectIdentifier($0 as AnyObject) },
                preferJPEG: s.preferJPEG
            )
        }
    }

    func flushOutputQueueForTesting() async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            outputQueue.async {
                cont.resume()
            }
        }
    }

    func holdOutputQueueForTesting(_ body: @escaping @Sendable () -> Void) {
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        outputQueue.async {
            entered.signal()
            release.wait()
        }
        entered.wait()
        body()
        release.signal()
    }

    public func applyAdaptiveQualityTier(_ tier: RemoteAdaptiveQualityTier) {
        struct UpdatePlan: @unchecked Sendable {
            let generation: UInt64
            let stream: SCStream?
            let testUpdater: (@Sendable (Int, Int, Int) async throws -> Void)?
            let preset: RemoteVideoQualityPreset
            let previousTier: RemoteAdaptiveQualityTier
            let preferJPEG: Bool
            let sourceWindowFrame: CGRect
            let width: Int
            let height: Int
        }
        let plan = stateLock.withLock { s -> UpdatePlan? in
            guard (s.stream != nil || s.testStreamConfigUpdater != nil),
                  s.preset == .auto,
                  s.qualityTier != tier else { return nil }
            let prev = s.qualityTier
            s.qualityTier = tier
            s.forceNextKeyframe = true
            return UpdatePlan(
                generation: s.generation,
                stream: s.stream,
                testUpdater: s.testStreamConfigUpdater,
                preset: s.preset,
                previousTier: prev,
                preferJPEG: s.preferJPEG,
                sourceWindowFrame: s.sourceWindowFrame,
                width: s.width,
                height: s.height
            )
        }
        guard let plan else { return }
        let targetFPS = tier.resolvedTargetFPS(for: plan.preset)
        let targetBitrateKbps = tier.resolvedBitrateKbps(for: plan.preset)
        let pixelSize = Self.evenScaledPixelSize(
            windowFrame: plan.sourceWindowFrame,
            maxEdge: tier.resolvedMaxEdgePx(for: plan.preset)
        )
        let sizeChanged = (plan.width != pixelSize.width || plan.height != pixelSize.height)

        let streamBox = plan.stream.map(StreamBox.init(value:))
        let testUpdater = plan.testUpdater
        guard streamBox != nil || testUpdater != nil else { return }
        let config = SCStreamConfiguration()
        config.width = pixelSize.width
        config.height = pixelSize.height
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(max(1, plan.preferJPEG ? plan.preset.jpegFallbackFPS : targetFPS)))
        config.queueDepth = 3
        config.showsCursor = true
        config.ignoreShadowsSingleWindow = true
        config.scalesToFit = true
        config.preservesAspectRatio = true
        struct ConfigBox: @unchecked Sendable { let value: SCStreamConfiguration }
        let cfgBox = ConfigBox(value: config)

        if sizeChanged, !plan.preferJPEG {
            // Update SCStream first; only recreate/swap VTCompressionSession on success,
            // and revert qualityTier if updateConfiguration fails so frames never drop on mismatch.
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self,
                      self.stateLock.withLock({ $0.generation == plan.generation && $0.qualityTier == tier }) else {
                    return
                }
                do {
                    if let streamBox {
                        try await streamBox.value.updateConfiguration(cfgBox.value)
                    } else if let testUpdater {
                        try await testUpdater(cfgBox.value.width, cfgBox.value.height, targetFPS)
                    }
                } catch {
                    self.stateLock.withLock { s in
                        if s.generation == plan.generation, s.qualityTier == tier {
                            s.qualityTier = plan.previousTier
                        }
                    }
                    return
                }
                self.outputQueue.async { [weak self] in
                    guard let self else { return }
                    let detached = self.stateLock.withLock { s -> (proceed: Bool, oldEncoder: EncoderBox?) in
                        guard s.generation == plan.generation, s.qualityTier == tier else {
                            return (false, nil)
                        }
                        let currentEncoder = s.encoder.map(EncoderBox.init(value:))
                        s.encoder = nil
                        return (true, currentEncoder)
                    }
                    guard detached.proceed else { return }
                    if let old = detached.oldEncoder?.value {
                        self.invalidateCompressionSession(old, completeFrames: true)
                    }
                    let replacement = Self.createH264Encoder(
                        width: pixelSize.width,
                        height: pixelSize.height,
                        preset: plan.preset,
                        maxEdgeOverride: tier.resolvedMaxEdgePx(for: plan.preset),
                        targetFPSOverride: targetFPS,
                        targetBitrateKbpsOverride: targetBitrateKbps
                    )
                    let box = replacement.map(EncoderBox.init(value:))
                    let installed = self.stateLock.withLock { s -> Bool in
                        guard s.generation == plan.generation, s.qualityTier == tier else { return false }
                        s.encoder = box?.value
                        s.width = pixelSize.width
                        s.height = pixelSize.height
                        s.lastCodecConfigAvcC = nil
                        s.forceNextKeyframe = true
                        if box == nil {
                            s.preferJPEG = true
                        }
                        return true
                    }
                    if !installed, let replacement {
                        self.invalidateCompressionSession(replacement, completeFrames: false)
                    }
                }
            }
        } else {
            outputQueue.async { [weak self] in
                guard let self,
                      let activeEncoder = self.stateLock.withLock({ s -> EncoderBox? in
                          guard s.generation == plan.generation,
                                s.qualityTier == tier,
                                let encoder = s.encoder else {
                              return nil
                          }
                          return EncoderBox(value: encoder)
                      }) else {
                    return
                }
                VTSessionSetProperty(activeEncoder.value, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: targetFPS))
                VTSessionSetProperty(activeEncoder.value, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: max(15, targetFPS * 2)))
                VTSessionSetProperty(activeEncoder.value, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: targetBitrateKbps * 1000))
                let propHook = self.stateLock.withLock { $0.testEncoderPropertyHook }
                propHook?(ObjectIdentifier(activeEncoder.value as AnyObject), targetFPS, targetBitrateKbps)
            }
            Task.detached(priority: .userInitiated) { [weak self] in
                guard let self,
                      self.stateLock.withLock({ $0.generation == plan.generation && $0.qualityTier == tier }) else {
                    return
                }
                do {
                    if let streamBox {
                        try await streamBox.value.updateConfiguration(cfgBox.value)
                    } else if let testUpdater {
                        try await testUpdater(cfgBox.value.width, cfgBox.value.height, targetFPS)
                    }
                } catch {
                    self.stateLock.withLock { s in
                        if s.generation == plan.generation, s.qualityTier == tier {
                            s.qualityTier = plan.previousTier
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private static func evenScaledPixelSize(windowFrame: CGRect, maxEdge: Int) -> (width: Int, height: Int) {
        let srcW = max(2.0, Double(windowFrame.width))
        let srcH = max(2.0, Double(windowFrame.height))
        let maxDim = Double(max(320, maxEdge))
        let scale = min(2.0, maxDim / max(srcW, srcH))
        let rawW = max(16, Int((srcW * scale).rounded()))
        let rawH = max(16, Int((srcH * scale).rounded()))
        return (rawW & ~1, rawH & ~1)
    }

    private static func createH264Encoder(
        width: Int,
        height: Int,
        preset: RemoteVideoQualityPreset,
        maxEdgeOverride: Int? = nil,
        targetFPSOverride: Int? = nil,
        targetBitrateKbpsOverride: Int? = nil
    ) -> VTCompressionSession? {
        _ = maxEdgeOverride
        let targetFPS = targetFPSOverride ?? preset.targetFPS
        let targetBitrateKbps = targetBitrateKbpsOverride ?? preset.targetBitrateKbps
        let encoderSpec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true
        ]
        var session: VTCompressionSession?
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &session
        )
        guard status == noErr, let session else {
            return nil
        }

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: targetFPS))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: max(15, targetFPS * 2)))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 2.0))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: targetBitrateKbps * 1000))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowTemporalCompression, value: kCFBooleanTrue)
        VTCompressionSessionPrepareToEncodeFrames(session)
        return session
    }

    private func handleSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else {
            return
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let timestampUs: UInt64 = pts.isNumeric && pts.seconds.isFinite && pts.seconds >= 0
            ? UInt64((pts.seconds * 1_000_000.0).rounded())
            : UInt64((ProcessInfo.processInfo.systemUptime * 1_000_000.0).rounded())

        let snapshot = stateLock.withLock { s -> FrameSnapshot in
            let force = s.forceNextKeyframe
            if force { s.forceNextKeyframe = false }
            return FrameSnapshot(
                generation: s.generation,
                encoder: s.encoder,
                preferJPEG: s.preferJPEG,
                preset: s.preset,
                windowID: s.windowID,
                width: s.width,
                height: s.height,
                forceKey: force,
                lastJPEGUptime: s.lastJPEGUptime,
                onEvent: s.onEvent
            )
        }
        guard let onEvent = snapshot.onEvent else { return }
        let capturedGen = snapshot.generation

        if snapshot.preferJPEG || snapshot.encoder == nil {
            let nowUptime = ProcessInfo.processInfo.systemUptime
            let minInterval = 1.0 / Double(max(1, snapshot.preset.jpegFallbackFPS))
            guard nowUptime - snapshot.lastJPEGUptime >= minInterval else { return }
            stateLock.withLock { s in
                if s.generation == capturedGen {
                    s.lastJPEGUptime = nowUptime
                }
            }
            let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            if let jpegData = ciContext.jpegRepresentation(
                of: ciImage,
                colorSpace: colorSpace,
                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.65]
            ) {
                onEvent(.jpegFrame(data: jpegData, timestampUs: timestampUs))
            }
            return
        }

        guard let encoder = snapshot.encoder else { return }
        let bufW = CVPixelBufferGetWidth(pixelBuffer)
        let bufH = CVPixelBufferGetHeight(pixelBuffer)
        if snapshot.width > 0, snapshot.height > 0, (bufW != snapshot.width || bufH != snapshot.height) {
            stateLock.withLock { s in
                if s.generation == capturedGen {
                    s.forceNextKeyframe = true
                }
            }
            return
        }
        let frameProps: CFDictionary? = snapshot.forceKey
            ? ([kVTEncodeFrameOptionKey_ForceKeyFrame: kCFBooleanTrue] as CFDictionary)
            : nil
        let capturedWindowID = snapshot.windowID
        let capturedW = snapshot.width
        let capturedH = snapshot.height

        _ = VTCompressionSessionEncodeFrame(
            encoder,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: pts.isValid ? pts : CMTime(value: Int64(timestampUs), timescale: 1_000_000),
            duration: .invalid,
            frameProperties: frameProps,
            infoFlagsOut: nil
        ) { [weak self] status, _, encodedSample in
            guard let self, status == noErr, let encodedSample else { return }
            let stillActive = self.stateLock.withLock { $0.generation == capturedGen }
            guard stillActive else { return }

            let isKey = Self.isKeyframe(encodedSample)
            if isKey,
               let formatDesc = CMSampleBufferGetFormatDescription(encodedSample),
               let avcC = Self.extractAVCCAtom(from: formatDesc) {
                let shouldEmitConfig = self.stateLock.withLock { s -> Bool in
                    guard s.generation == capturedGen else { return false }
                    if s.lastCodecConfigAvcC != avcC {
                        s.lastCodecConfigAvcC = avcC
                        return true
                    }
                    return false
                }
                if shouldEmitConfig {
                    let codec = Self.codecString(from: avcC)
                    onEvent(.codecConfig(codec: codec, avcC: avcC, width: capturedW, height: capturedH, windowID: capturedWindowID))
                }
            }

            guard let avccPayload = Self.copyBlockBufferBytes(from: encodedSample), !avccPayload.isEmpty else {
                return
            }
            if isKey {
                onEvent(.h264Keyframe(avccPayload: avccPayload, timestampUs: timestampUs))
            } else {
                onEvent(.h264Delta(avccPayload: avccPayload, timestampUs: timestampUs))
            }
        }
    }

    private static func isKeyframe(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
              let first = attachments.first else {
            return true
        }
        let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
        return !notSync
    }

    private static func extractAVCCAtom(from formatDescription: CMFormatDescription) -> Data? {
        guard let extensions = CMFormatDescriptionGetExtensions(formatDescription) as? [CFString: Any],
              let atoms = extensions[kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] as? [String: Any],
              let avcC = atoms["avcC"] as? Data,
              avcC.count >= 4 else {
            return nil
        }
        return avcC
    }

    private static func codecString(from avcC: Data) -> String {
        guard avcC.count >= 4 else { return "avc1.4d002a" }
        let s = avcC.startIndex
        return String(format: "avc1.%02x%02x%02x", avcC[s + 1], avcC[s + 2], avcC[s + 3])
    }

    private static func copyBlockBufferBytes(from sampleBuffer: CMSampleBuffer) -> Data? {
        guard let blockBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return nil }
        let length = CMBlockBufferGetDataLength(blockBuffer)
        guard length > 0 else { return nil }
        var data = Data(count: length)
        let copyStatus = data.withUnsafeMutableBytes { rawBuffer -> OSStatus in
            guard let base = rawBuffer.baseAddress else { return -1 }
            return CMBlockBufferCopyDataBytes(blockBuffer, atOffset: 0, dataLength: length, destination: base)
        }
        return copyStatus == kCMBlockBufferNoErr ? data : nil
    }
}

extension LiveSingleWindowCaptureProvider: SCStreamOutput, SCStreamDelegate {
    public func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, CMSampleBufferDataIsReady(sampleBuffer) else { return }
        handleSampleBuffer(sampleBuffer)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) {
        let onEvent = stateLock.withLock { s -> (@Sendable (RemoteCaptureEvent) -> Void)? in
            guard let current = s.stream, current === stream else { return nil }
            let cb = s.onEvent
            s.stream = nil
            s.onEvent = nil
            return cb
        }
        let nsErr = error as NSError
        if nsErr.domain == SCStreamErrorDomain,
           nsErr.code == SCStreamError.userDeclined.rawValue
            || nsErr.code == SCStreamError.missingEntitlements.rawValue {
            onEvent?(.permissionMissing)
        } else {
            onEvent?(.windowClosed)
        }
    }
}
