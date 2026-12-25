import AVFoundation
import Foundation
import OpenStagePersistence
import os

// MARK: - Ambient Soundscape Protocol (`contracts/feature-005-contracts.md §4`)

public protocol AmbientSoundscapeSynthesizing: AnyObject, Sendable {
    var isPlaying: Bool { get }
    var activeKind: AmbientSoundscapeKind? { get }
    func play(kind: AmbientSoundscapeKind, volume: Double, fadeInSeconds: Double)
    func setVolume(_ volume: Double)
    func fadeOutAndStop(fadeOutSeconds: Double)
    func stopImmediately()
}

// MARK: - Sleep-Audio Mutual Exclusion Wrapper

/// Ensures starting Sleep breathing pacer or local sleep audio automatically fades out
/// any active daytime Deep Work ambient soundscape so audio streams never overlap.
public final class SleepAudioMutexGuide: SleepAudioGuiding, @unchecked Sendable {
    private let wrapped: any SleepAudioGuiding
    private let soundscape: any AmbientSoundscapeSynthesizing
    private let fadeOutSeconds: Double
    private let callbackLock: OSAllocatedUnfairLock<(@Sendable () -> Void)?>

    public init(
        wrapped: any SleepAudioGuiding,
        soundscape: any AmbientSoundscapeSynthesizing,
        fadeOutSeconds: Double = 1.2,
        onDidFadeOutSoundscape: (@Sendable () -> Void)? = nil
    ) {
        self.wrapped = wrapped
        self.soundscape = soundscape
        self.fadeOutSeconds = AmbientSoundscapeConfigRecord.clampFadeSeconds(fadeOutSeconds)
        self.callbackLock = OSAllocatedUnfairLock(initialState: onDidFadeOutSoundscape)
    }

    public func setOnDidFadeOutSoundscape(_ handler: (@Sendable () -> Void)?) {
        callbackLock.withLock { $0 = handler }
    }

    public var isPacerPlaying: Bool { wrapped.isPacerPlaying }
    public var isLocalTrackPlaying: Bool { wrapped.isLocalTrackPlaying }

    public func startPacer(pattern: BreathingPattern, volume: Double) {
        if soundscape.isPlaying {
            soundscape.fadeOutAndStop(fadeOutSeconds: fadeOutSeconds)
            callbackLock.withLock { $0 }?()
        }
        wrapped.startPacer(pattern: pattern, volume: volume)
    }

    public func updatePacerPhase(_ phase: BreathingPhaseKind) {
        wrapped.updatePacerPhase(phase)
    }

    public func stopPacer() {
        wrapped.stopPacer()
    }

    public func playLocalTrack(url: URL, volume: Double) throws {
        if soundscape.isPlaying {
            soundscape.fadeOutAndStop(fadeOutSeconds: fadeOutSeconds)
            callbackLock.withLock { $0 }?()
        }
        try wrapped.playLocalTrack(url: url, volume: volume)
    }

    public func stopLocalTrack() {
        wrapped.stopLocalTrack()
    }

    public func stopAll() {
        wrapped.stopAll()
    }
}

// MARK: - Headless Test Double

public final class NoOpAmbientSoundscapeSynthesizer: AmbientSoundscapeSynthesizing, @unchecked Sendable {
    private struct State: Sendable {
        var isPlaying: Bool = false
        var activeKind: AmbientSoundscapeKind? = nil
        var currentVolume: Double = 0.35
        var playCallCount: Int = 0
        var fadeOutCallCount: Int = 0
        var stopImmediatelyCallCount: Int = 0
        var lastFadeInSeconds: Double = 0
        var lastFadeOutSeconds: Double = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var isPlaying: Bool { state.withLock { $0.isPlaying } }
    public var activeKind: AmbientSoundscapeKind? { state.withLock { $0.activeKind } }
    public var currentVolume: Double { state.withLock { $0.currentVolume } }
    public var playCallCount: Int { state.withLock { $0.playCallCount } }
    public var fadeOutCallCount: Int { state.withLock { $0.fadeOutCallCount } }
    public var stopImmediatelyCallCount: Int { state.withLock { $0.stopImmediatelyCallCount } }
    public var lastFadeInSeconds: Double { state.withLock { $0.lastFadeInSeconds } }
    public var lastFadeOutSeconds: Double { state.withLock { $0.lastFadeOutSeconds } }

    public func play(kind: AmbientSoundscapeKind, volume: Double, fadeInSeconds: Double) {
        let clampedVol = AmbientSoundscapeConfigRecord.clampVolume(volume)
        let clampedFade = AmbientSoundscapeConfigRecord.clampFadeSeconds(fadeInSeconds)
        state.withLock {
            $0.isPlaying = true
            $0.activeKind = kind
            $0.currentVolume = clampedVol
            $0.playCallCount += 1
            $0.lastFadeInSeconds = clampedFade
        }
    }

    public func setVolume(_ volume: Double) {
        let clampedVol = AmbientSoundscapeConfigRecord.clampVolume(volume)
        state.withLock { $0.currentVolume = clampedVol }
    }

    public func fadeOutAndStop(fadeOutSeconds: Double) {
        let clampedFade = AmbientSoundscapeConfigRecord.clampFadeSeconds(fadeOutSeconds)
        state.withLock {
            $0.isPlaying = false
            $0.activeKind = nil
            $0.fadeOutCallCount += 1
            $0.lastFadeOutSeconds = clampedFade
        }
    }

    public func stopImmediately() {
        state.withLock {
            $0.isPlaying = false
            $0.activeKind = nil
            $0.stopImmediatelyCallCount += 1
        }
    }
}

// MARK: - Deterministic Pure-Math Offline DSP Core

/// Real-time safe offline synthesizer for Pink Noise (Paul Kellet 7-pole IIR),
/// Brown Noise (leaky integrator), and Gentle Rain (band-shaped rain sheet + stochastic damped droplets).
/// Guarantees finite samples bounded strictly in `[-1.0, 1.0]` with click-free fade envelopes.
public final class AmbientSoundscapeDSP: @unchecked Sendable {
    private struct DropletVoice {
        var phase: Double = 0
        var phaseStep: Double = 0
        var amplitude: Double = 0
        var decay: Double = 0.998
    }

    private struct Params: Sendable {
        var kind: AmbientSoundscapeKind
        var targetVolume: Double
        var targetEnvelope: Double
        var fadeDurationSeconds: Double
        var fadingOutToStop: Bool
    }

    private let paramLock: OSAllocatedUnfairLock<Params>

    // Audio-render-thread-only DSP state (no locks per sample)
    private var rngState: UInt64
    private var pinkB0: Double = 0
    private var pinkB1: Double = 0
    private var pinkB2: Double = 0
    private var pinkB3: Double = 0
    private var pinkB4: Double = 0
    private var pinkB5: Double = 0
    private var pinkB6: Double = 0
    private var brownIntegrator: Double = 0
    private var rainLP1: Double = 0
    private var rainLP2: Double = 0
    private var rainHPPrevIn: Double = 0
    private var rainHPPrevOut: Double = 0
    private var rainLFOPhase: Double = 0
    private var droplets: [DropletVoice] = Array(repeating: DropletVoice(), count: 4)
    private var nextDropletIndex: Int = 0

    private var currentVolume: Double
    private var currentEnvelope: Double = 0.0
    private var silentAfterFadeFlag = OSAllocatedUnfairLock(initialState: false)

    public init(
        kind: AmbientSoundscapeKind = .brownNoise,
        volume: Double = 0.35,
        fadeInSeconds: Double = 2.0,
        sampleRate: Double = 48_000,
        seed: UInt64 = 0x5EED_CAFE_1234_ABCD
    ) {
        let clampedVol = AmbientSoundscapeConfigRecord.clampVolume(volume)
        let clampedFade = AmbientSoundscapeConfigRecord.clampFadeSeconds(fadeInSeconds)
        self.paramLock = OSAllocatedUnfairLock(initialState: Params(
            kind: kind,
            targetVolume: clampedVol,
            targetEnvelope: 1.0,
            fadeDurationSeconds: clampedFade,
            fadingOutToStop: false
        ))
        self.currentVolume = clampedVol
        self.rngState = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
        _ = sampleRate
    }

    public var isSilentAfterFadeOut: Bool {
        silentAfterFadeFlag.withLock { $0 }
    }

    public func configure(kind: AmbientSoundscapeKind, volume: Double, fadeInSeconds: Double) {
        let clampedVol = AmbientSoundscapeConfigRecord.clampVolume(volume)
        let clampedFade = AmbientSoundscapeConfigRecord.clampFadeSeconds(fadeInSeconds)
        silentAfterFadeFlag.withLock { $0 = false }
        paramLock.withLock {
            $0.kind = kind
            $0.targetVolume = clampedVol
            $0.targetEnvelope = 1.0
            $0.fadeDurationSeconds = clampedFade
            $0.fadingOutToStop = false
        }
    }

    public func setVolume(_ volume: Double) {
        let clampedVol = AmbientSoundscapeConfigRecord.clampVolume(volume)
        paramLock.withLock { $0.targetVolume = clampedVol }
    }

    public func beginFadeOut(seconds: Double) {
        let clampedFade = AmbientSoundscapeConfigRecord.clampFadeSeconds(seconds)
        paramLock.withLock {
            $0.targetEnvelope = 0.0
            $0.fadeDurationSeconds = clampedFade
            $0.fadingOutToStop = true
        }
    }

    /// Renders `frameCount` mono samples into `output` (all finite and bounded within `[-1.0, 1.0]`).
    public func render(into output: UnsafeMutablePointer<Float>, frameCount: Int, sampleRate: Double) {
        guard frameCount > 0 else { return }
        let sr = max(8_000.0, sampleRate.isFinite ? sampleRate : 48_000.0)
        let params = paramLock.withLock { $0 }
        let envStep = 1.0 / max(1.0, params.fadeDurationSeconds * sr)
        let volSmoothing = min(0.01, 40.0 / sr)
        let brownAlpha = min(0.06, 850.0 / sr)
        let rainLPCoeff = min(0.35, (2.0 * Double.pi * 1650.0) / (sr + 2.0 * Double.pi * 1650.0))
        let rainDropletProb = 9.0 / sr
        let lfoStep = (2.0 * Double.pi * 0.09) / sr
        let twoPi = 2.0 * Double.pi

        var env = currentEnvelope
        var vol = currentVolume

        for frame in 0..<frameCount {
            if env < params.targetEnvelope {
                env = min(params.targetEnvelope, env + envStep)
            } else if env > params.targetEnvelope {
                env = max(params.targetEnvelope, env - envStep)
            }
            vol += (params.targetVolume - vol) * volSmoothing

            let white = nextWhiteSample()
            let raw: Double
            switch params.kind {
            case .pinkNoise:
                raw = nextPinkSample(white: white)
            case .brownNoise:
                raw = nextBrownSample(white: white, alpha: brownAlpha)
            case .gentleRain:
                raw = nextGentleRainSample(
                    white: white,
                    lpCoeff: rainLPCoeff,
                    dropletProb: rainDropletProb,
                    lfoStep: lfoStep,
                    sampleRate: sr,
                    twoPi: twoPi
                )
            }

            let shaped = tanh(raw * 0.85) * env * vol * 0.42
            let sample = shaped.isFinite ? Float(min(max(shaped, -1.0), 1.0)) : 0.0
            output[frame] = sample
        }

        currentEnvelope = env
        currentVolume = vol

        if params.fadingOutToStop && env <= 0.0005 {
            silentAfterFadeFlag.withLock { $0 = true }
        }
    }

    @inline(__always)
    private func nextUniform() -> Double {
        // xorshift64* deterministic fast PRNG suitable for audio render threads.
        var x = rngState
        x ^= x >> 12
        x ^= x << 25
        x ^= x >> 27
        rngState = x
        let mixed = x &* 0x2545_F491_4F6C_DD1D
        return Double(mixed >> 11) * (1.0 / Double(1 << 53))
    }

    @inline(__always)
    private func nextWhiteSample() -> Double {
        nextUniform() * 2.0 - 1.0
    }

    @inline(__always)
    private func nextPinkSample(white: Double) -> Double {
        // Paul Kellet's refined 7-stage IIR approximation to -3dB/octave pink noise.
        pinkB0 = 0.99886 * pinkB0 + white * 0.0555179
        pinkB1 = 0.99332 * pinkB1 + white * 0.0750759
        pinkB2 = 0.96900 * pinkB2 + white * 0.1538520
        pinkB3 = 0.86650 * pinkB3 + white * 0.3104856
        pinkB4 = 0.55000 * pinkB4 + white * 0.5329522
        pinkB5 = -0.7616 * pinkB5 - white * 0.0168980
        let pink = (pinkB0 + pinkB1 + pinkB2 + pinkB3 + pinkB4 + pinkB5 + pinkB6 + white * 0.5362) * 0.16
        pinkB6 = white * 0.115926
        return pink
    }

    @inline(__always)
    private func nextBrownSample(white: Double, alpha: Double) -> Double {
        // Leaky integrator for warm low-frequency Brownian rumble with zero DC drift.
        brownIntegrator = (brownIntegrator * 0.996) + (white * alpha)
        if brownIntegrator > 1.5 { brownIntegrator = 1.5 }
        if brownIntegrator < -1.5 { brownIntegrator = -1.5 }
        return brownIntegrator * 1.9
    }

    @inline(__always)
    private func nextGentleRainSample(
        white: Double,
        lpCoeff: Double,
        dropletProb: Double,
        lfoStep: Double,
        sampleRate: Double,
        twoPi: Double
    ) -> Double {
        // Continuous soft rain bed: pink noise through gentle bandpass + slow breeze modulation
        let pink = nextPinkSample(white: white)
        let hpOut = 0.985 * (rainHPPrevOut + pink - rainHPPrevIn)
        rainHPPrevIn = pink
        rainHPPrevOut = hpOut

        rainLP1 += (hpOut - rainLP1) * lpCoeff
        rainLP2 += (rainLP1 - rainLP2) * lpCoeff

        rainLFOPhase += lfoStep
        if rainLFOPhase >= twoPi { rainLFOPhase -= twoPi }
        let breezeMod = 0.86 + 0.14 * sin(rainLFOPhase)
        let sheet = rainLP2 * 1.75 * breezeMod

        // Stochastic damped droplet resonances
        if nextUniform() < dropletProb {
            let freq = 900.0 + nextUniform() * 1700.0
            let decayMs = 0.016 + nextUniform() * 0.036
            droplets[nextDropletIndex] = DropletVoice(
                phase: 0,
                phaseStep: (twoPi * freq) / sampleRate,
                amplitude: 0.10 + nextUniform() * 0.18,
                decay: exp(-1.0 / (decayMs * sampleRate))
            )
            nextDropletIndex = (nextDropletIndex + 1) % droplets.count
        }

        var dropSum = 0.0
        for idx in 0..<droplets.count where droplets[idx].amplitude > 0.0004 {
            dropSum += sin(droplets[idx].phase) * droplets[idx].amplitude
            droplets[idx].phase += droplets[idx].phaseStep
            if droplets[idx].phase >= twoPi { droplets[idx].phase -= twoPi }
            droplets[idx].amplitude *= droplets[idx].decay
        }

        return sheet + dropSum
    }
}

// MARK: - Live Zero-Network AVAudioEngine Soundscape Synthesizer

/// Procedurally generates offline Pink Noise, Brown Noise, and Gentle Rain via `AVAudioEngine` + `AVAudioSourceNode`,
/// with graceful headless/no-output handling and automatic recovery on audio hardware unplug events.
public final class LiveAmbientSoundscapeEngine: AmbientSoundscapeSynthesizing, @unchecked Sendable {
    private struct EngineBox: @unchecked Sendable {
        let engine: AVAudioEngine
        let sourceNode: AVAudioSourceNode
        let configObserver: NSObjectProtocol
    }

    private struct State: Sendable {
        var engineBox: EngineBox?
        var isPlaying: Bool = false
        var activeKind: AmbientSoundscapeKind?
        var fadeOutTask: Task<Void, Never>?
    }

    private let dsp = AmbientSoundscapeDSP()
    private let stateLock = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    deinit {
        stopImmediately()
    }

    public var isPlaying: Bool {
        stateLock.withLock { $0.isPlaying }
    }

    public var activeKind: AmbientSoundscapeKind? {
        stateLock.withLock { $0.activeKind }
    }

    public func play(kind: AmbientSoundscapeKind, volume: Double, fadeInSeconds: Double) {
        let clampedVol = AmbientSoundscapeConfigRecord.clampVolume(volume)
        let clampedFade = AmbientSoundscapeConfigRecord.clampFadeSeconds(fadeInSeconds)

        // Cancel any pending fade-out teardown and reuse running engine smoothly if active.
        let alreadyRunning: Bool = stateLock.withLock { state in
            state.fadeOutTask?.cancel()
            state.fadeOutTask = nil
            if let box = state.engineBox, box.engine.isRunning {
                state.isPlaying = true
                state.activeKind = kind
                return true
            }
            return false
        }
        if alreadyRunning {
            dsp.configure(kind: kind, volume: clampedVol, fadeInSeconds: clampedFade)
            return
        }

        stopImmediately()
        dsp.configure(kind: kind, volume: clampedVol, fadeInSeconds: clampedFade)

        let engine = AVAudioEngine()
        let format = engine.outputNode.inputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            OpenStageLog.app.warning("Skipping ambient soundscape playback: no audio output device available.")
            return
        }

        let sampleRate = max(8_000.0, format.sampleRate)
        let dspRef = dsp

        let sourceNode = AVAudioSourceNode { _, _, frameCount, audioBufferList -> OSStatus in
            let count = Int(frameCount)
            guard count > 0 else { return noErr }
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let firstPtr = abl.first?.mData?.assumingMemoryBound(to: Float.self) else {
                return noErr
            }
            dspRef.render(into: firstPtr, frameCount: count, sampleRate: sampleRate)
            if abl.count > 1 {
                for index in 1..<abl.count {
                    if let ptr = abl[index].mData?.assumingMemoryBound(to: Float.self) {
                        ptr.update(from: firstPtr, count: count)
                    }
                }
            }
            return noErr
        }

        engine.attach(sourceNode)
        engine.connect(sourceNode, to: engine.mainMixerNode, format: format)

        let observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let self else { return }
            OpenStageLog.app.info("Audio output configuration changed; stopping ambient soundscape cleanly.")
            self.stopImmediately()
        }

        do {
            try engine.start()
            let box = EngineBox(engine: engine, sourceNode: sourceNode, configObserver: observer)
            stateLock.withLock {
                $0.engineBox = box
                $0.isPlaying = true
                $0.activeKind = kind
            }
        } catch {
            NotificationCenter.default.removeObserver(observer)
            OpenStageLog.app.warning("Ambient soundscape engine failed to start: \(error.localizedDescription)")
        }
    }

    public func setVolume(_ volume: Double) {
        dsp.setVolume(volume)
    }

    public func fadeOutAndStop(fadeOutSeconds: Double) {
        let clampedFade = AmbientSoundscapeConfigRecord.clampFadeSeconds(fadeOutSeconds)
        let shouldFade: Bool = stateLock.withLock { state in
            guard state.engineBox != nil else {
                state.isPlaying = false
                state.activeKind = nil
                return false
            }
            state.fadeOutTask?.cancel()
            state.isPlaying = false
            state.activeKind = nil
            return true
        }
        guard shouldFade else { return }
        dsp.beginFadeOut(seconds: clampedFade)
        let waitMillis = Int(((clampedFade + 0.15) * 1000.0).rounded())
        let task = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(waitMillis))
            guard let self, !Task.isCancelled else { return }
            self.tearDownEngineOnly()
        }
        stateLock.withLock { $0.fadeOutTask = task }
    }

    public func stopImmediately() {
        let (box, task) = stateLock.withLock { state -> (EngineBox?, Task<Void, Never>?) in
            let prevBox = state.engineBox
            let prevTask = state.fadeOutTask
            state.engineBox = nil
            state.fadeOutTask = nil
            state.isPlaying = false
            state.activeKind = nil
            return (prevBox, prevTask)
        }
        task?.cancel()
        if let box {
            NotificationCenter.default.removeObserver(box.configObserver)
            box.engine.stop()
            box.engine.detach(box.sourceNode)
        }
    }

    private func tearDownEngineOnly() {
        let box = stateLock.withLock { state -> EngineBox? in
            guard !state.isPlaying else { return nil }
            let prevBox = state.engineBox
            state.engineBox = nil
            state.fadeOutTask = nil
            return prevBox
        }
        if let box {
            NotificationCenter.default.removeObserver(box.configObserver)
            box.engine.stop()
            box.engine.detach(box.sourceNode)
        }
    }
}
