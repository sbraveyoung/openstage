import AVFoundation
import Foundation
import os

// MARK: - Breathing Cadence & Local Audio Validation

public enum BreathingPhaseKind: String, Codable, Sendable, Equatable {
    case inhale
    case topUpInhale
    case exhale
}

public struct BreathingCadenceStep: Sendable, Equatable {
    public let kind: BreathingPhaseKind
    public let durationSeconds: Double

    public init(kind: BreathingPhaseKind, durationSeconds: Double) {
        self.kind = kind
        self.durationSeconds = durationSeconds
    }
}

public enum BreathingPattern: String, Codable, Sendable, CaseIterable, Identifiable {
    case physiologicalSigh
    case resonant46

    public var id: String { rawValue }

    public var steps: [BreathingCadenceStep] {
        switch self {
        case .physiologicalSigh:
            return [
                BreathingCadenceStep(kind: .inhale, durationSeconds: 2.0),
                BreathingCadenceStep(kind: .topUpInhale, durationSeconds: 1.0),
                BreathingCadenceStep(kind: .exhale, durationSeconds: 6.0)
            ]
        case .resonant46:
            return [
                BreathingCadenceStep(kind: .inhale, durationSeconds: 4.0),
                BreathingCadenceStep(kind: .exhale, durationSeconds: 6.0)
            ]
        }
    }

    public var cycleDurationSeconds: Double {
        steps.reduce(0) { $0 + $1.durationSeconds }
    }
}

public enum LocalSleepAudioValidator: Sendable {
    public static let supportedExtensions: Set<String> = ["mp3", "m4a", "wav", "aac", "caf"]

    public static func isSupportedExtension(_ url: URL) -> Bool {
        supportedExtensions.contains(url.pathExtension.lowercased())
    }

    public static func isPlayableLocalFile(_ path: String?) -> URL? {
        guard let raw = path?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let url = URL(fileURLWithPath: raw)
        guard isSupportedExtension(url),
              FileManager.default.isReadableFile(atPath: url.path) else {
            return nil
        }
        return url
    }
}

// MARK: - Protocol & Headless Double

public protocol SleepAudioGuiding: AnyObject, Sendable {
    var isPacerPlaying: Bool { get }
    var isLocalTrackPlaying: Bool { get }
    func startPacer(pattern: BreathingPattern, volume: Double)
    func updatePacerPhase(_ phase: BreathingPhaseKind)
    func stopPacer()
    func playLocalTrack(url: URL, volume: Double) throws
    func stopLocalTrack()
    func stopAll()
}

public final class NoOpSleepAudioGuide: SleepAudioGuiding, @unchecked Sendable {
    private struct State: Sendable {
        var pacerPlaying = false
        var localPlaying = false
        var lastPhase: BreathingPhaseKind?
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    public var isPacerPlaying: Bool { state.withLock { $0.pacerPlaying } }
    public var isLocalTrackPlaying: Bool { state.withLock { $0.localPlaying } }

    public func startPacer(pattern: BreathingPattern, volume: Double) {
        state.withLock { $0.pacerPlaying = true }
    }

    public func updatePacerPhase(_ phase: BreathingPhaseKind) {
        state.withLock { $0.lastPhase = phase }
    }

    public func stopPacer() {
        state.withLock { $0.pacerPlaying = false }
    }

    public func playLocalTrack(url: URL, volume: Double) throws {
        guard LocalSleepAudioValidator.isSupportedExtension(url) else {
            throw NSError(domain: "OpenStage.SleepAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unsupported audio extension."])
        }
        state.withLock { $0.localPlaying = true }
    }

    public func stopLocalTrack() {
        state.withLock { $0.localPlaying = false }
    }

    public func stopAll() {
        state.withLock {
            $0.pacerPlaying = false
            $0.localPlaying = false
        }
    }
}

// MARK: - Live Zero-Network AVAudioEngine Pacer + Local Track Player

/// Procedurally synthesizes gentle warm dual-harmonic breath swells (196 Hz / 293.66 Hz)
/// so users can close their eyes while practicing Physiological Sigh or 4-6 Resonant Breathing,
/// plus local offline `.mp3`/`.m4a`/`.wav` NSDR / pink-noise playback via `AVAudioPlayer`.
public final class LiveBreathingAudioEngine: SleepAudioGuiding, @unchecked Sendable {
    private final class SynthState: @unchecked Sendable {
        var phase1: Double = 0
        var phase2: Double = 0
        var currentGain: Double = 0
        var targetGain: Double = 0.0
        var targetFreq1: Double = 196.0
        var targetFreq2: Double = 293.66
        var currentFreq1: Double = 196.0
        var currentFreq2: Double = 293.66
        var masterVolume: Double = 0.35
    }

    private struct AudioEngineBox: @unchecked Sendable {
        let engine: AVAudioEngine
        let sourceNode: AVAudioSourceNode
    }

    private struct AudioPlayerBox: @unchecked Sendable {
        let player: AVAudioPlayer
    }

    private struct EngineState: Sendable {
        var engineBox: AudioEngineBox?
        var playerBox: AudioPlayerBox?
        var pacerPlaying = false
        var localPlaying = false
    }

    private let synth = SynthState()
    private let synthLock = OSAllocatedUnfairLock(initialState: ())
    private let stateLock = OSAllocatedUnfairLock(initialState: EngineState())

    public init() {}

    deinit {
        stopAll()
    }

    public var isPacerPlaying: Bool { stateLock.withLock { $0.pacerPlaying } }
    public var isLocalTrackPlaying: Bool {
        stateLock.withLock { $0.playerBox?.player.isPlaying ?? false }
    }

    public func startPacer(pattern: BreathingPattern, volume: Double) {
        stopPacer()
        let clampedVolume = min(max(0.0, volume), 1.0)
        synthLock.withLock { _ in
            synth.masterVolume = clampedVolume
            synth.targetGain = 0.55
            synth.targetFreq1 = 196.0
            synth.targetFreq2 = 293.66
        }

        let engine = AVAudioEngine()
        let format = engine.outputNode.inputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate > 0 else {
            OpenStageLog.app.warning("Skipping breathing audio pacer: output format unavailable.")
            return
        }
        let sampleRate = max(8_000.0, format.sampleRate)
        let synthRef = synth
        let lockRef = synthLock

        let node = AVAudioSourceNode { _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            let twoPi = 2.0 * Double.pi
            // Snapshot target parameters once per render buffer (avoid per-frame locking on RT thread).
            let (tGain, tFreq1, tFreq2, masterVol) = lockRef.withLock { _ in
                (synthRef.targetGain, synthRef.targetFreq1, synthRef.targetFreq2, synthRef.masterVolume)
            }
            var gain = synthRef.currentGain
            var freq1 = synthRef.currentFreq1
            var freq2 = synthRef.currentFreq2
            var p1 = synthRef.phase1
            var p2 = synthRef.phase2
            for frame in 0..<Int(frameCount) {
                gain += (tGain - gain) * 0.0008
                freq1 += (tFreq1 - freq1) * 0.0005
                freq2 += (tFreq2 - freq2) * 0.0005

                p1 += twoPi * freq1 / sampleRate
                p2 += twoPi * freq2 / sampleRate
                if p1 > twoPi { p1 -= twoPi }
                if p2 > twoPi { p2 -= twoPi }

                let tone = 0.68 * sin(p1) + 0.32 * sin(p2)
                let sample = Float(tone * gain * masterVol * 0.16)
                for buffer in abl {
                    let ptr = buffer.mData?.assumingMemoryBound(to: Float.self)
                    ptr?[frame] = sample
                }
            }
            synthRef.currentGain = gain
            synthRef.currentFreq1 = freq1
            synthRef.currentFreq2 = freq2
            synthRef.phase1 = p1
            synthRef.phase2 = p2
            return noErr
        }

        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        do {
            try engine.start()
            let box = AudioEngineBox(engine: engine, sourceNode: node)
            stateLock.withLock {
                $0.engineBox = box
                $0.pacerPlaying = true
            }
        } catch {
            OpenStageLog.app.warning("Failed to start breathing audio pacer: \(error.localizedDescription)")
        }
    }

    public func updatePacerPhase(_ phase: BreathingPhaseKind) {
        synthLock.withLock { _ in
            switch phase {
            case .inhale:
                synth.targetFreq1 = 220.0
                synth.targetFreq2 = 329.63
                synth.targetGain = 0.72
            case .topUpInhale:
                synth.targetFreq1 = 246.94
                synth.targetFreq2 = 369.99
                synth.targetGain = 0.88
            case .exhale:
                synth.targetFreq1 = 174.61
                synth.targetFreq2 = 261.63
                synth.targetGain = 0.25
            }
        }
    }

    public func stopPacer() {
        let tornDown = stateLock.withLock { state -> AudioEngineBox? in
            let prev = state.engineBox
            state.engineBox = nil
            state.pacerPlaying = false
            return prev
        }
        if let box = tornDown {
            box.engine.stop()
            box.engine.detach(box.sourceNode)
        }
    }

    public func playLocalTrack(url: URL, volume: Double) throws {
        guard LocalSleepAudioValidator.isSupportedExtension(url) else {
            throw NSError(domain: "OpenStage.SleepAudio", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unsupported audio file type."])
        }
        stopLocalTrack()
        let player = try AVAudioPlayer(contentsOf: url)
        player.volume = Float(min(max(0.0, volume), 1.0))
        player.prepareToPlay()
        player.play()
        let box = AudioPlayerBox(player: player)
        stateLock.withLock {
            $0.playerBox = box
            $0.localPlaying = true
        }
    }

    public func stopLocalTrack() {
        let old = stateLock.withLock { state -> AudioPlayerBox? in
            let prev = state.playerBox
            state.playerBox = nil
            state.localPlaying = false
            return prev
        }
        old?.player.stop()
    }

    public func stopAll() {
        stopPacer()
        stopLocalTrack()
    }
}
