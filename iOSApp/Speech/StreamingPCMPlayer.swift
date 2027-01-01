import AVFoundation
import Foundation
import FuguangCore

/// Streaming 24 kHz mono Int16 -> Float32 PCM audio player for V6.0 Route-A `qwen3-tts-flash` SSE.
///
/// - Arm64-safe `loadUnaligned` decoding with 1-byte carry across fragmented SSE network chunks.
/// - `.dataPlayedBack` completion callbacks with bounded safety timeout so `.AVAudioEngineConfigurationChange`
///   can NEVER deadlock `awaitPlaybackDrained()`.
/// - Lightweight `pauseEngine()` between speech turns so only ONE `AVAudioEngine` runs when STT opens the mic.
/// - `< 20ms` instant `flush()` barge-in cutoff and full Media loudness with soft-knee gain limiting.
@MainActor
public final class StreamingPCMPlayer {

    public private(set) var isPlaying: Bool = false

    private nonisolated static let sampleRate: Double = 24_000.0
    private nonisolated static let speakerOutputVolume: Float = 1.0
    private nonisolated static let speakerSoftLimiterGain: Float = 1.65
    private nonisolated static let headsetSoftLimiterGain: Float = 1.25

    private struct PlaybackState {
        var generation: UInt64 = 0
        var scheduledBufferCount: Int = 0
        var scheduledFrames: Int64 = 0
        var peakRMS: Float = 0.0
        var maxAbs: Float = 0.0
        var appliedGain: Float = 1.0
    }

    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let pcmFloatFormat: AVAudioFormat?
    private let playbackState = LockedState(PlaybackState())
    private let configObserver = LockedState<NSObjectProtocol?>(nil)

    private var isGraphConfigured: Bool = false
    private var trailingByte: UInt8?
    private var drainContinuations: [CheckedContinuation<Bool, Never>] = []
    private var drainTimeoutTask: Task<Void, Never>?

    public init() {
        self.pcmFloatFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.sampleRate,
            channels: 1,
            interleaved: false
        )
        registerConfigObserver()
    }

    deinit {
        drainTimeoutTask?.cancel()
        if let token = configObserver.withLock({ current -> NSObjectProtocol? in
            let copy = current
            current = nil
            return copy
        }) {
            NotificationCenter.default.removeObserver(token)
        }
    }

    /// Ensures the engine graph is connected and running before scheduling streaming chunks.
    public func prepareForStreaming() throws {
        trailingByte = nil
        let initialGain: Float = isPersonalHeadsetRouted() ? Self.headsetSoftLimiterGain : Self.speakerSoftLimiterGain
        playbackState.withLock { state in
            state.peakRMS = 0.0
            state.maxAbs = 0.0
            state.appliedGain = initialGain
        }
        try ensureEngineRunning()
        syncOutputVolumeForCurrentRoute()
    }

    /// Returns loudness diagnostics for the current/most-recent streaming utterance.
    public func lastPlaybackMetrics() -> (peakRMS: Float, maxAbs: Float, gain: Float, mixerVol: Float) {
        let s = playbackState.read { ($0.peakRMS, $0.maxAbs, $0.appliedGain) }
        return (s.0, s.1, s.2, audioEngine.mainMixerNode.outputVolume)
    }

    /// Returns current active audio session category, output route port name, and system volume (`0.0...1.0`).
    public static func currentAudioRouteTelemetry() -> (cat: String, port: String, sysVol: Float) {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        let port = session.currentRoute.outputs.first?.portType.rawValue ?? "none"
        return (session.category.rawValue, port, session.outputVolume)
        #else
        return ("AVAudioSessionCategoryPlayback", "macos", 1.0)
        #endif
    }

    /// Enqueues a 24 kHz mono little-endian Int16 PCM chunk for click-free streaming playback.
    @discardableResult
    public func enqueuePCM16_24kHz(_ rawData: Data) -> Bool {
        guard !rawData.isEmpty, let format = pcmFloatFormat else { return false }

        let alignedData: Data
        if let carry = trailingByte {
            var combined = Data(capacity: 1 + rawData.count)
            combined.append(carry)
            combined.append(rawData)
            trailingByte = nil
            alignedData = combined
        } else {
            alignedData = rawData
        }

        let sampleCount = alignedData.count / MemoryLayout<Int16>.size
        if alignedData.count % MemoryLayout<Int16>.size != 0 { trailingByte = alignedData.last }
        guard sampleCount > 0 else { return false }

        let frameCount = AVAudioFrameCount(sampleCount)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let floatChannel = buffer.floatChannelData?[0] else { return false }
        buffer.frameLength = frameCount

        let gain: Float = isPersonalHeadsetRouted() ? Self.headsetSoftLimiterGain : Self.speakerSoftLimiterGain
        var sumSquares: Float = 0.0
        var chunkMaxAbs: Float = 0.0
        alignedData.withUnsafeBytes { rawBytes in
            let stride = MemoryLayout<Int16>.size
            let scale: Float = 1.0 / 32_768.0
            for i in 0..<sampleCount {
                let rawSample = rawBytes.loadUnaligned(fromByteOffset: i * stride, as: Int16.self)
                let boosted = Float(Int16(littleEndian: rawSample)) * scale * gain
                let magnitude = abs(boosted)
                let limited: Float = magnitude > 0.85
                    ? copysignf(0.85 + 0.15 * tanhf((magnitude - 0.85) / 0.15), boosted)
                    : boosted
                floatChannel[i] = limited
                sumSquares += limited * limited
                let absVal = abs(limited)
                if absVal > chunkMaxAbs { chunkMaxAbs = absVal }
            }
        }
        let chunkRMS = sqrtf(sumSquares / Float(sampleCount))

        do {
            try ensureEngineRunning()
        } catch {
            FuguangLog.warning("StreamingPCMPlayer engine start failed", error: error, category: .voice)
            return false
        }
        if !playerNode.isPlaying { playerNode.play() }

        let activeGen = playbackState.withLock { state -> UInt64 in
            state.scheduledBufferCount += 1
            state.scheduledFrames += Int64(sampleCount)
            if chunkRMS > state.peakRMS { state.peakRMS = chunkRMS }
            if chunkMaxAbs > state.maxAbs { state.maxAbs = chunkMaxAbs }
            state.appliedGain = gain
            return state.generation
        }
        if !isPlaying { isPlaying = true }

        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self = self else { return }
            let drained = self.playbackState.withLock { state -> Bool in
                guard state.generation == activeGen else { return false }
                state.scheduledBufferCount = max(0, state.scheduledBufferCount - 1)
                if state.scheduledBufferCount == 0 {
                    state.scheduledFrames = 0
                    return true
                }
                return false
            }
            if drained {
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    if self.playbackState.read({ $0.scheduledBufferCount == 0 }) {
                        self.drainTimeoutTask?.cancel()
                        self.drainTimeoutTask = nil
                        self.isPlaying = false
                        self.resumeAllDrainContinuations(completed: true)
                    }
                }
            }
        }
        return true
    }

    /// Suspends until all currently scheduled buffers finish acoustic playout (`false` if flushed/stopped/timed out).
    @discardableResult
    public func awaitPlaybackDrained() async -> Bool {
        let snapshot = playbackState.read { ($0.generation, $0.scheduledBufferCount, $0.scheduledFrames) }
        if snapshot.1 == 0 {
            isPlaying = false
            pauseEngine()
            return true
        }

        let waitGen = snapshot.0
        let expectedSeconds = Double(snapshot.2) / Self.sampleRate
        let safetyTimeout = max(2.5, expectedSeconds + 2.5)

        drainTimeoutTask?.cancel()
        drainTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(safetyTimeout * 1_000_000_000))
            guard !Task.isCancelled, let self = self else { return }
            let stillPending = self.playbackState.read { $0.generation == waitGen && $0.scheduledBufferCount > 0 }
            if stillPending {
                FuguangLog.warning("StreamingPCMPlayer drain safety timeout (\(String(format: "%.1f", safetyTimeout))s); flushing", category: .voice)
                self.flush()
            }
        }

        let completed: Bool = await withCheckedContinuation { continuation in
            if playbackState.read({ $0.scheduledBufferCount == 0 }) {
                isPlaying = false
                continuation.resume(returning: true)
                return
            }
            drainContinuations.append(continuation)
        }

        drainTimeoutTask?.cancel()
        drainTimeoutTask = nil
        pauseEngine()
        return completed
    }

    /// Lightweight pause of `AVAudioEngine` without detaching `playerNode` (`<1ms` resume on next utterance)
    /// so `SpeechCommandRecognizer`'s `AVAudioEngine` never collides with a concurrently running playback engine.
    public func pauseEngine() {
        if audioEngine.isRunning {
            audioEngine.pause()
        }
    }

    /// Instant `< 20ms` barge-in cutoff without tearing down the shared audio session.
    public func flush() {
        trailingByte = nil
        drainTimeoutTask?.cancel()
        drainTimeoutTask = nil
        playbackState.withLock { state in
            state.generation &+= 1
            state.scheduledBufferCount = 0
            state.scheduledFrames = 0
        }
        if isGraphConfigured {
            playerNode.stop()
            playerNode.reset()
        }
        isPlaying = false
        resumeAllDrainContinuations(completed: false)
    }

    /// Idempotent full teardown of the player graph (called when exiting Studio session).
    public func stop() {
        flush()
        guard isGraphConfigured || audioEngine.isRunning else { return }
        if audioEngine.isRunning { audioEngine.stop() }
        if isGraphConfigured {
            audioEngine.detach(playerNode)
            isGraphConfigured = false
        }
        audioEngine.reset()
    }

    /// Keeps full Media loudness (`1.0`) on both speaker and personal headsets (gain limiting runs per-sample).
    public func syncOutputVolumeForCurrentRoute() {
        audioEngine.mainMixerNode.outputVolume = isPersonalHeadsetRouted() ? 1.0 : Self.speakerOutputVolume
    }

    private func ensureEngineRunning() throws {
        guard let format = pcmFloatFormat else {
            throw NSError(domain: "StreamingPCMPlayer", code: -1, userInfo: [NSLocalizedDescriptionKey: "Unavailable 24kHz Float32 format"])
        }
        if !isGraphConfigured {
            audioEngine.attach(playerNode)
            audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: format)
            isGraphConfigured = true
        }
        syncOutputVolumeForCurrentRoute()
        if !audioEngine.isRunning {
            audioEngine.prepare()
            do {
                try audioEngine.start()
            } catch {
                // Recover cleanly from `.playAndRecord <-> .playback` hardware sample-rate / channel format switches.
                audioEngine.stop()
                audioEngine.detach(playerNode)
                audioEngine.reset()
                audioEngine.attach(playerNode)
                audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: format)
                syncOutputVolumeForCurrentRoute()
                audioEngine.prepare()
                try audioEngine.start()
            }
        }
    }

    private func resumeAllDrainContinuations(completed: Bool) {
        guard !drainContinuations.isEmpty else { return }
        let waiters = drainContinuations
        drainContinuations.removeAll(keepingCapacity: false)
        for waiter in waiters { waiter.resume(returning: completed) }
    }

    private func isPersonalHeadsetRouted() -> Bool {
        #if os(iOS)
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains {
            [.bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .headphones, .usbAudio].contains($0.portType)
        }
        #else
        return false
        #endif
    }

    private func registerConfigObserver() {
        let token = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: audioEngine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isGraphConfigured else { return }
                self.syncOutputVolumeForCurrentRoute()
                // CoreAudio drops in-flight playerNode buffers on config change; flush immediately so
                // `awaitPlaybackDrained()` never hangs waiting for a lost `.dataPlayedBack` callback.
                if self.isPlaying {
                    self.flush()
                }
            }
        }
        configObserver.withLock { $0 = token }
    }
}
