@preconcurrency import AVFoundation
import Combine
import Foundation
import FuguangCore
#if canImport(UIKit)
import UIKit
#endif

public enum RealtimeAudioError: Error, LocalizedError, Sendable {
    case microphoneUnauthorized
    case audioSessionFailed(String)
    case invalidInputFormat
    case converterCreationFailed
    case engineStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .microphoneUnauthorized:
            return "未获得麦克风权限，请在“设置”中允许扶光使用麦克风。"
        case .audioSessionFailed(let reason):
            return "实时语音会话启动失败：\(reason)"
        case .invalidInputFormat:
            return "无法读取当前麦克风音频格式，请检查蓝牙或麦克风连接。"
        case .converterCreationFailed:
            return "无法初始化 16kHz 语音重采样器。"
        case .engineStartFailed(let reason):
            return "实时音频引擎启动失败：\(reason)"
        }
    }
}

/// Full-duplex CoreAudio engine for `qwen3.8-omni-flash-realtime` (V5.1).
///
/// - Uses `AVAudioSession` `.playAndRecord` + `mode: .voiceChat` + `setVoiceProcessingEnabled(true)`
///   for Apple hardware AEC & far-field beamforming, forcing `.speaker` unless Bluetooth/wired earbuds are routed.
/// - Installs an adaptive `format: nil` input tap handling multi-channel VPIO layouts, resamples to 16 kHz mono
///   Int16 PCM (`~100ms` / `3,200`-byte chunks), applies speaker-only residual echo gating and physical shutter gating,
///   and derives `micAudioLevel` strictly from post-conversion 16 kHz output (see `+CaptureDSP.swift`).
/// - Schedules incoming 24 kHz mono Int16 PCM chunks as 24 kHz Float32 buffers on `AVAudioPlayerNode` with
///   `< 20ms` `flushPlayback()` on barge-in and exact `onPlaybackDrained` notification.
@MainActor
public final class RealtimeAudioEngine: ObservableObject {

    @Published public internal(set) var isRunning: Bool = false
    @Published public var isMuted: Bool = false {
        didSet {
            audioTapState.withLock { $0.isMuted = isMuted }
            if isMuted { micAudioLevel = 0.0 }
        }
    }
    @Published public internal(set) var isPlayingRemoteAudio: Bool = false
    @Published public internal(set) var micAudioLevel: Float = 0.0
    @Published public internal(set) var lastErrorMessage: String?

    /// When `true` (`.publicSpace` policy), suppresses loudspeaker playback unless personal
    /// Bluetooth/wired earbuds are routed, keeping live subtitles visible silently.
    public var suppressLoudspeakerOutput: Bool = false {
        didSet {
            if suppressLoudspeakerOutput && !isPersonalHeadsetRouted() {
                flushPlayback()
            }
        }
    }

    /// Thread-safe physical shutter gate: when `true`, silences uplink PCM during camera shutter
    /// release and its trailing acoustic tail so shutter clicks never trigger cloud VAD barge-in.
    public nonisolated var isCaptureGated: Bool {
        get { audioTapState.read(\.isCaptureGated) }
        set { audioTapState.withLock { $0.isCaptureGated = newValue } }
    }

    /// Invoked off `@MainActor` with steady `3,200`-byte (~100ms) 16 kHz mono Int16 PCM chunks.
    public var onCapturedPCM16Chunk: (@Sendable (Data) -> Void)? {
        get { audioTapState.read(\.onChunk) }
        set { audioTapState.withLock { $0.onChunk = newValue } }
    }

    /// Invoked on `@MainActor` when all scheduled 24 kHz remote playback buffers finish draining naturally.
    public var onPlaybackDrained: (@MainActor @Sendable () -> Void)?

    internal nonisolated static let captureSampleRate: Double = 16_000.0
    internal nonisolated static let playbackSampleRate: Double = 24_000.0
    internal nonisolated static let captureChunkBytes: Int = 3_200
    internal nonisolated static let levelPublishIntervalSeconds: TimeInterval = 1.0 / 15.0
    internal nonisolated static let speakerOutputVolume: Float = 0.82
    internal nonisolated static let echoGateSilenceDBFS: Float = -28.0
    internal nonisolated static let echoGatePassDBFS: Float = -22.0
    internal nonisolated static let playbackTailGuardSeconds: TimeInterval = 0.25
    internal nonisolated static let converterWarningThrottleSeconds: TimeInterval = 3.0
    internal static let configDebounceNanoseconds: UInt64 = 150_000_000
    internal static let configRebuildWindowSeconds: TimeInterval = 5.0
    internal static let maxConfigRebuildsPerWindow: Int = 3
    internal static let diagnosticsHeartbeatNanoseconds: UInt64 = 10_000_000_000

    internal struct AudioTapState {
        var isMuted: Bool = false
        var isCaptureGated: Bool = false
        var isHeadsetRouted: Bool = false
        var isPlayingRemoteAudio: Bool = false
        var lastPlaybackActivityUptime: TimeInterval = 0.0
        var onChunk: (@Sendable (Data) -> Void)?
        var pcmAccumulator: Data = Data()
        var lastLevelPublishUptime: TimeInterval = 0.0
        var lastConverterWarningUptime: TimeInterval = 0.0
        var converter: AVAudioConverter?
        var targetFormat: AVAudioFormat?
        var windowAudioChunksSent: Int = 0
        var windowPeakRMS: Float = 0.0
        var windowConverterErrors: Int = 0
        var windowEchoGatedFrames: Int = 0
        var windowPlaybackChunks: Int = 0
    }

    internal struct PlaybackState {
        var generation: UInt64 = 0
        var scheduledBufferCount: Int = 0
    }

    internal let audioEngine = AVAudioEngine()
    internal let playerNode = AVAudioPlayerNode()
    internal let playbackFloat24kFormat: AVAudioFormat?
    internal let audioTapState = LockedState(AudioTapState())
    internal let playbackState = LockedState(PlaybackState())
    internal let lifecycleObservers = LockedState<[NSObjectProtocol]>([])

    internal var isPlayerAttached: Bool = false
    internal var isTapInstalled: Bool = false
    internal var isReconfiguring: Bool = false
    internal var lastGraphConfigureUptime: TimeInterval = 0.0
    internal var engineStartGeneration: UInt64 = 0
    internal var configRebuildTimestamps: [TimeInterval] = []
    internal var pendingConfigRebuildTask: Task<Void, Never>?
    internal var diagnosticsHeartbeatTask: Task<Void, Never>?

    public init() {
        self.playbackFloat24kFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Self.playbackSampleRate,
            channels: 1,
            interleaved: false
        )
        registerObservers()
    }

    deinit {
        pendingConfigRebuildTask?.cancel()
        diagnosticsHeartbeatTask?.cancel()
        let tokens = lifecycleObservers.withLock { current -> [NSObjectProtocol] in
            let copy = current
            current = []
            return copy
        }
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }

    // MARK: - Lifecycle

    public func start() async throws {
        if isRunning { return }
        lastErrorMessage = nil
        engineStartGeneration &+= 1
        let startGen = engineStartGeneration

        guard await ensureMicrophonePermission() else {
            let err = RealtimeAudioError.microphoneUnauthorized
            lastErrorMessage = err.localizedDescription
            throw err
        }
        guard startGen == engineStartGeneration, !Task.isCancelled else { return }

        FuguangSoundEngine.shared.setSuppressedForSpeech(true)
        do {
            try activateVoiceChatAudioSession()
            try configureAndStartEngineGraph(resetEngine: false)
            isRunning = true
            configRebuildTimestamps.removeAll(keepingCapacity: true)
            startDiagnosticsHeartbeat()
            let inputNode = audioEngine.inputNode
            let hwFormat = inputNode.outputFormat(forBus: 0)
            let headset = isPersonalHeadsetRouted()
            FuguangLog.info(
                "RealtimeAudioEngine started (vpio=\(inputNode.isVoiceProcessingEnabled), hw=\(Int(hwFormat.sampleRate))Hz/\(hwFormat.channelCount)ch, headset=\(headset), vol=\(String(format: "%.2f", audioEngine.mainMixerNode.outputVolume)))",
                category: .voice
            )
        } catch {
            teardownEngineGraph(deactivateSession: true, resetEngine: true)
            lastErrorMessage = error.localizedDescription
            FuguangLog.error("RealtimeAudioEngine start failed", error: error, category: .voice)
            throw error
        }
    }

    public func stop() {
        engineStartGeneration &+= 1
        pendingConfigRebuildTask?.cancel()
        pendingConfigRebuildTask = nil
        diagnosticsHeartbeatTask?.cancel()
        diagnosticsHeartbeatTask = nil
        guard isRunning || isTapInstalled || isPlayerAttached else { return }
        teardownEngineGraph(deactivateSession: true, resetEngine: true)
        isRunning = false
        isPlayingRemoteAudio = false
        micAudioLevel = 0.0
        configRebuildTimestamps.removeAll(keepingCapacity: false)
        FuguangLog.info("RealtimeAudioEngine stopped", category: .voice)
    }

    // MARK: - 24 kHz Remote Audio Playback & Instant Barge-In Flush

    /// Schedules a 24 kHz mono Int16 PCM chunk on `playerNode`.
    /// Returns `true` ONLY when a buffer was actually scheduled for audible playback, and `false`
    /// when dropped (e.g. `.publicSpace` loudspeaker suppression without headset, engine stopped, or empty).
    @discardableResult
    public func enqueuePlaybackPCM16_24kHz(_ pcmData: Data) -> Bool {
        guard isRunning, !pcmData.isEmpty, let format = playbackFloat24kFormat else { return false }
        if suppressLoudspeakerOutput && !isPersonalHeadsetRouted() {
            return false
        }
        let sampleCount = pcmData.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return false }

        let frameCount = AVAudioFrameCount(sampleCount)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let floatChannel = buffer.floatChannelData?[0] else { return false }
        buffer.frameLength = frameCount

        pcmData.withUnsafeBytes { rawBytes in
            let stride = MemoryLayout<Int16>.size
            let scale: Float = 1.0 / 32_768.0
            for i in 0..<sampleCount {
                let rawSample = rawBytes.loadUnaligned(fromByteOffset: i * stride, as: Int16.self)
                floatChannel[i] = Float(Int16(littleEndian: rawSample)) * scale
            }
        }

        if !audioEngine.isRunning {
            guard isTapInstalled && isPlayerAttached else {
                scheduleDebouncedConfigRecovery()
                return false
            }
            do {
                try audioEngine.start()
            } catch {
                FuguangLog.warning("RealtimeAudioEngine restart before playback failed", error: error, category: .voice)
                scheduleDebouncedConfigRecovery()
                return false
            }
        }
        if !playerNode.isPlaying { playerNode.play() }

        let now = ProcessInfo.processInfo.systemUptime
        let activeGen = playbackState.withLock { state -> UInt64 in
            state.scheduledBufferCount += 1
            return state.generation
        }
        audioTapState.withLock { state in
            state.isPlayingRemoteAudio = true
            state.lastPlaybackActivityUptime = now
            state.windowPlaybackChunks += 1
        }
        if !isPlayingRemoteAudio { isPlayingRemoteAudio = true }

        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            guard let self = self else { return }
            let drained = self.playbackState.withLock { state -> Bool in
                guard state.generation == activeGen else { return false }
                state.scheduledBufferCount = max(0, state.scheduledBufferCount - 1)
                return state.scheduledBufferCount == 0
            }
            if drained {
                let drainTime = ProcessInfo.processInfo.systemUptime
                self.audioTapState.withLock { state in
                    state.isPlayingRemoteAudio = false
                    state.lastPlaybackActivityUptime = drainTime
                }
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    if self.playbackState.read({ $0.scheduledBufferCount == 0 }) {
                        let wasPlaying = self.isPlayingRemoteAudio
                        if wasPlaying {
                            self.isPlayingRemoteAudio = false
                        }
                        if self.isRunning && wasPlaying {
                            self.onPlaybackDrained?()
                        }
                    }
                }
            }
        }
        return true
    }

    public func flushPlayback() {
        let now = ProcessInfo.processInfo.systemUptime
        playbackState.withLock { state in
            state.generation &+= 1
            state.scheduledBufferCount = 0
        }
        audioTapState.withLock { state in
            if state.isPlayingRemoteAudio {
                state.isPlayingRemoteAudio = false
                // Shorten post-barge-in room reverb tail to 80ms so user's opening syllable passes cleanly.
                state.lastPlaybackActivityUptime = now - (Self.playbackTailGuardSeconds - 0.08)
            }
        }
        if isPlayerAttached {
            playerNode.stop()
            playerNode.reset()
            if isRunning && audioEngine.isRunning {
                playerNode.play()
            }
        }
        if isPlayingRemoteAudio { isPlayingRemoteAudio = false }
    }

    // MARK: - Private Audio Session & Engine Graph

    private func ensureMicrophonePermission() async -> Bool {
        #if os(iOS)
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted: return true
            case .denied: return false
            case .undetermined: return await AVAudioApplication.requestRecordPermission()
            @unknown default: return false
            }
        } else {
            return await withCheckedContinuation { continuation in
                AVAudioSession.sharedInstance().requestRecordPermission { continuation.resume(returning: $0) }
            }
        }
        #else
        return true
        #endif
    }

    internal func activateVoiceChatAudioSession() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.defaultToSpeaker, .allowBluetooth]
            )
            try session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true)
            enforceSpeakerRouteIfNoHeadset()
            syncRouteStateForTapAndMixer()
        } catch {
            throw RealtimeAudioError.audioSessionFailed(error.localizedDescription)
        }
        #else
        syncRouteStateForTapAndMixer()
        #endif
    }

    internal func isPersonalHeadsetRouted() -> Bool {
        #if os(iOS)
        return AVAudioSession.sharedInstance().currentRoute.outputs.contains { output in
            switch output.portType {
            case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .headphones, .usbAudio: return true
            default: return false
            }
        }
        #else
        return false
        #endif
    }

    internal func enforceSpeakerRouteIfNoHeadset() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        guard !isPersonalHeadsetRouted() else { return }
        if session.currentRoute.outputs.contains(where: { $0.portType == .builtInSpeaker }) {
            return
        }
        do {
            try session.overrideOutputAudioPort(.speaker)
        } catch {
            FuguangLog.warning("RealtimeAudioEngine speaker route override failed", error: error, category: .voice)
        }
        #endif
    }

    internal func syncRouteStateForTapAndMixer() {
        let headset = isPersonalHeadsetRouted()
        audioTapState.withLock { $0.isHeadsetRouted = headset }
        audioEngine.mainMixerNode.outputVolume = headset ? 1.0 : Self.speakerOutputVolume
    }

    internal func configureAndStartEngineGraph(resetEngine: Bool) throws {
        teardownEngineGraph(deactivateSession: false, resetEngine: resetEngine)

        let inputNode = audioEngine.inputNode
        if !inputNode.isVoiceProcessingEnabled {
            do {
                try inputNode.setVoiceProcessingEnabled(true)
            } catch {
                FuguangLog.warning("Voice processing AEC unavailable; continuing with standard I/O", error: error, category: .voice)
            }
        }

        guard let playbackFormat = playbackFloat24kFormat else {
            throw RealtimeAudioError.converterCreationFailed
        }
        audioEngine.attach(playerNode)
        isPlayerAttached = true
        audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: playbackFormat)
        syncRouteStateForTapAndMixer()

        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw RealtimeAudioError.invalidInputFormat
        }
        guard let target16kFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.captureSampleRate,
            channels: 1,
            interleaved: true
        ) else {
            throw RealtimeAudioError.converterCreationFailed
        }

        audioTapState.withLock { state in
            state.converter = nil
            state.targetFormat = target16kFormat
            state.pcmAccumulator = Data()
            state.pcmAccumulator.reserveCapacity(Self.captureChunkBytes * 2)
            state.lastLevelPublishUptime = 0.0
            state.lastConverterWarningUptime = 0.0
            state.windowAudioChunksSent = 0
            state.windowPeakRMS = 0.0
            state.windowConverterErrors = 0
            state.windowEchoGatedFrames = 0
            state.windowPlaybackChunks = 0
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak self] buffer, _ in
            self?.processCapturedInputBuffer(buffer)
        }
        isTapInstalled = true

        audioEngine.prepare()
        do {
            try audioEngine.start()
            playerNode.play()
            lastGraphConfigureUptime = ProcessInfo.processInfo.systemUptime
        } catch {
            throw RealtimeAudioError.engineStartFailed(error.localizedDescription)
        }
    }

    internal func teardownEngineGraph(deactivateSession: Bool, resetEngine: Bool) {
        playbackState.withLock { state in
            state.generation &+= 1
            state.scheduledBufferCount = 0
        }
        if isTapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            isTapInstalled = false
        }
        if isPlayerAttached {
            playerNode.stop()
            playerNode.reset()
            audioEngine.detach(playerNode)
            isPlayerAttached = false
        }
        if audioEngine.isRunning { audioEngine.stop() }
        if resetEngine { audioEngine.reset() }

        audioTapState.withLock { state in
            state.converter = nil
            state.targetFormat = nil
            state.isPlayingRemoteAudio = false
            state.pcmAccumulator.removeAll(keepingCapacity: false)
        }

        if deactivateSession {
            #if os(iOS)
            do {
                let session = AVAudioSession.sharedInstance()
                try session.overrideOutputAudioPort(.none)
                try session.setActive(false, options: .notifyOthersOnDeactivation)
            } catch {
                FuguangLog.warning("RealtimeAudioEngine session deactivation failed", error: error, category: .voice)
            }
            #endif
            FuguangSoundEngine.shared.setSuppressedForSpeech(false)
        }
    }

    // MARK: - Debounced Route, Interruption & Configuration Recovery

    internal func scheduleDebouncedConfigRecovery() {
        guard isRunning, !isReconfiguring else { return }
        let elapsedSinceConfig = ProcessInfo.processInfo.systemUptime - lastGraphConfigureUptime
        if elapsedSinceConfig < 0.45 && audioEngine.isRunning {
            return
        }

        pendingConfigRebuildTask?.cancel()
        pendingConfigRebuildTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.configDebounceNanoseconds)
            guard !Task.isCancelled, let self = self, self.isRunning, !self.isReconfiguring else { return }
            self.performConfigRecovery()
        }
    }

    private func performConfigRecovery() {
        let now = ProcessInfo.processInfo.systemUptime
        configRebuildTimestamps.removeAll { (now - $0) > Self.configRebuildWindowSeconds }
        guard configRebuildTimestamps.count < Self.maxConfigRebuildsPerWindow else {
            FuguangLog.warning(
                "RealtimeAudioEngine suppressed config rebuild (hit cap \(Self.maxConfigRebuildsPerWindow) in \(Int(Self.configRebuildWindowSeconds))s)",
                category: .voice
            )
            return
        }
        configRebuildTimestamps.append(now)

        let elapsedSinceConfig = now - lastGraphConfigureUptime
        if elapsedSinceConfig < 0.45 && isTapInstalled && isPlayerAttached {
            if !audioEngine.isRunning {
                do {
                    audioEngine.prepare()
                    try audioEngine.start()
                    if !playerNode.isPlaying { playerNode.play() }
                    syncRouteStateForTapAndMixer()
                    FuguangLog.info("RealtimeAudioEngine resumed engine after VPIO init without full rebuild", category: .voice)
                    return
                } catch {
                    FuguangLog.warning("RealtimeAudioEngine lightweight VPIO resume failed; reconnecting graph", error: error, category: .voice)
                }
            } else {
                return
            }
        }

        isReconfiguring = true
        defer { isReconfiguring = false }
        FuguangLog.info("RealtimeAudioEngine reconnecting graph after route/configuration change", category: .voice)
        do {
            try configureAndStartEngineGraph(resetEngine: false)
        } catch {
            FuguangLog.warning("RealtimeAudioEngine lightweight reconnect failed; retrying with reset", error: error, category: .voice)
            do {
                try configureAndStartEngineGraph(resetEngine: true)
            } catch {
                FuguangLog.error("RealtimeAudioEngine graph rebuild failed", error: error, category: .voice)
                lastErrorMessage = error.localizedDescription
                stop()
            }
        }
    }

    private func handleAudioInterruptionEnded() {
        guard isRunning, !isReconfiguring else { return }
        isReconfiguring = true
        defer { isReconfiguring = false }
        do {
            try activateVoiceChatAudioSession()
            try configureAndStartEngineGraph(resetEngine: false)
            FuguangLog.info("RealtimeAudioEngine recovered after audio interruption", category: .voice)
        } catch {
            FuguangLog.error("RealtimeAudioEngine interruption recovery failed", error: error, category: .voice)
            lastErrorMessage = error.localizedDescription
            stop()
        }
    }

    private func registerObservers() {
        let center = NotificationCenter.default
        var tokens: [NSObjectProtocol] = []

        tokens.append(
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: audioEngine, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.scheduleDebouncedConfigRecovery() }
            }
        )

        #if os(iOS)
        tokens.append(
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self = self, self.isRunning else { return }
                    if self.suppressLoudspeakerOutput && !self.isPersonalHeadsetRouted() {
                        self.flushPlayback()
                    } else {
                        self.enforceSpeakerRouteIfNoHeadset()
                    }
                    self.syncRouteStateForTapAndMixer()
                }
            }
        )
        tokens.append(
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] notification in
                let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let type = typeRaw.flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
                Task { @MainActor [weak self] in
                    guard let self = self, self.isRunning else { return }
                    if type == .began {
                        self.flushPlayback()
                        if self.audioEngine.isRunning { self.audioEngine.pause() }
                    } else if type == .ended {
                        self.handleAudioInterruptionEnded()
                    }
                }
            }
        )
        #endif

        lifecycleObservers.withLock { $0 = tokens }
    }
}
