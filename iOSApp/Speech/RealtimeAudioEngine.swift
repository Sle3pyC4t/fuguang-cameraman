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

/// Full-duplex CoreAudio engine for `qwen3.8-omni-flash-realtime` (V5.0).
///
/// - Uses `AVAudioSession` `.playAndRecord` + `mode: .voiceChat` + `setVoiceProcessingEnabled(true)`
///   for Apple hardware AEC & far-field beamforming, forcing `.speaker` unless Bluetooth/wired earbuds are routed.
/// - Resamples mic input via `AVAudioConverter` into steady ~100ms (`3,200`-byte) 16 kHz mono Int16 PCM chunks.
/// - Schedules incoming 24 kHz mono Int16 PCM chunks as 24 kHz Float32 buffers on `AVAudioPlayerNode` for
///   click-free mixer resampling, with `< 20ms` `flushPlayback()` on barge-in.
@MainActor
public final class RealtimeAudioEngine: ObservableObject {

    @Published public private(set) var isRunning: Bool = false
    @Published public var isMuted: Bool = false {
        didSet {
            audioTapState.withLock { $0.isMuted = isMuted }
            if isMuted { micAudioLevel = 0.0 }
        }
    }
    @Published public private(set) var isPlayingRemoteAudio: Bool = false
    @Published public private(set) var micAudioLevel: Float = 0.0
    @Published public private(set) var lastErrorMessage: String?

    /// When `true` (`.publicSpace` policy), suppresses loudspeaker playback unless personal
    /// Bluetooth/wired earbuds are routed, keeping live subtitles visible silently.
    public var suppressLoudspeakerOutput: Bool = false {
        didSet {
            if suppressLoudspeakerOutput && !isPersonalHeadsetRouted() {
                flushPlayback()
            }
        }
    }

    /// Invoked off `@MainActor` with steady `3,200`-byte (~100ms) 16 kHz mono Int16 PCM chunks.
    public var onCapturedPCM16Chunk: (@Sendable (Data) -> Void)? {
        get { audioTapState.read(\.onChunk) }
        set { audioTapState.withLock { $0.onChunk = newValue } }
    }

    private nonisolated static let captureSampleRate: Double = 16_000.0
    private nonisolated static let playbackSampleRate: Double = 24_000.0
    private nonisolated static let captureChunkBytes: Int = 3_200
    private nonisolated static let levelPublishIntervalSeconds: TimeInterval = 1.0 / 15.0

    private struct AudioTapState {
        var isMuted: Bool = false
        var onChunk: (@Sendable (Data) -> Void)?
        var pcmAccumulator: Data = Data()
        var lastLevelPublishUptime: TimeInterval = 0.0
        var converter: AVAudioConverter?
        var targetFormat: AVAudioFormat?
    }

    private struct PlaybackState {
        var generation: UInt64 = 0
        var scheduledBufferCount: Int = 0
    }

    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let playbackFloat24kFormat: AVAudioFormat?
    private let audioTapState = LockedState(AudioTapState())
    private let playbackState = LockedState(PlaybackState())
    private let lifecycleObservers = LockedState<[NSObjectProtocol]>([])

    private var isPlayerAttached: Bool = false
    private var isTapInstalled: Bool = false
    private var isReconfiguring: Bool = false
    private var lastGraphConfigureUptime: TimeInterval = 0.0
    private var engineStartGeneration: UInt64 = 0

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
            try configureAndStartEngineGraph()
            isRunning = true
            FuguangLog.info("RealtimeAudioEngine started (16kHz in / 24kHz out, voiceChat AEC)", category: .voice)
        } catch {
            teardownEngineGraph(deactivateSession: true)
            lastErrorMessage = error.localizedDescription
            FuguangLog.error("RealtimeAudioEngine start failed", error: error, category: .voice)
            throw error
        }
    }

    public func stop() {
        engineStartGeneration &+= 1
        teardownEngineGraph(deactivateSession: true)
        isRunning = false
        isPlayingRemoteAudio = false
        micAudioLevel = 0.0
        FuguangLog.info("RealtimeAudioEngine stopped", category: .voice)
    }

    // MARK: - 24 kHz Remote Audio Playback & Instant Barge-In Flush

    public func enqueuePlaybackPCM16_24kHz(_ pcmData: Data) {
        guard isRunning, !pcmData.isEmpty, let format = playbackFloat24kFormat else { return }
        if suppressLoudspeakerOutput && !isPersonalHeadsetRouted() {
            return
        }
        let sampleCount = pcmData.count / MemoryLayout<Int16>.size
        guard sampleCount > 0 else { return }

        let frameCount = AVAudioFrameCount(sampleCount)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let floatChannel = buffer.floatChannelData?[0] else { return }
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
            do {
                try audioEngine.start()
            } catch {
                FuguangLog.warning("RealtimeAudioEngine restart before playback failed", error: error, category: .voice)
                return
            }
        }
        if !playerNode.isPlaying { playerNode.play() }

        let activeGen = playbackState.withLock { state -> UInt64 in
            state.scheduledBufferCount += 1
            return state.generation
        }
        if !isPlayingRemoteAudio { isPlayingRemoteAudio = true }

        playerNode.scheduleBuffer(buffer) { [weak self] in
            guard let self = self else { return }
            let drained = self.playbackState.withLock { state -> Bool in
                guard state.generation == activeGen else { return false }
                state.scheduledBufferCount = max(0, state.scheduledBufferCount - 1)
                return state.scheduledBufferCount == 0
            }
            if drained {
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    if self.playbackState.read({ $0.scheduledBufferCount == 0 }) && self.isPlayingRemoteAudio {
                        self.isPlayingRemoteAudio = false
                    }
                }
            }
        }
    }

    public func flushPlayback() {
        playbackState.withLock { state in
            state.generation &+= 1
            state.scheduledBufferCount = 0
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

    private func activateVoiceChatAudioSession() throws {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP]
            )
            try session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true)
            enforceSpeakerRouteIfNoHeadset()
        } catch {
            throw RealtimeAudioError.audioSessionFailed(error.localizedDescription)
        }
        #endif
    }

    private func isPersonalHeadsetRouted() -> Bool {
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

    private func enforceSpeakerRouteIfNoHeadset() {
        #if os(iOS)
        guard !isPersonalHeadsetRouted() else { return }
        do {
            try AVAudioSession.sharedInstance().overrideOutputAudioPort(.speaker)
        } catch {
            FuguangLog.warning("RealtimeAudioEngine speaker route override failed", error: error, category: .voice)
        }
        #endif
    }

    private func configureAndStartEngineGraph() throws {
        teardownEngineGraph(deactivateSession: false)

        let inputNode = audioEngine.inputNode
        do {
            try inputNode.setVoiceProcessingEnabled(true)
        } catch {
            FuguangLog.warning("Voice processing AEC unavailable; continuing with standard I/O", error: error, category: .voice)
        }

        guard let playbackFormat = playbackFloat24kFormat else {
            throw RealtimeAudioError.converterCreationFailed
        }
        audioEngine.attach(playerNode)
        isPlayerAttached = true
        audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: playbackFormat)

        let hwFormat = inputNode.outputFormat(forBus: 0)
        guard hwFormat.sampleRate > 0, hwFormat.channelCount > 0 else {
            throw RealtimeAudioError.invalidInputFormat
        }
        guard let target16kFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: Self.captureSampleRate,
            channels: 1,
            interleaved: true
        ), let converter = AVAudioConverter(from: hwFormat, to: target16kFormat) else {
            throw RealtimeAudioError.converterCreationFailed
        }

        audioTapState.withLock { state in
            state.converter = converter
            state.targetFormat = target16kFormat
            state.pcmAccumulator = Data()
            state.pcmAccumulator.reserveCapacity(Self.captureChunkBytes * 2)
            state.lastLevelPublishUptime = 0.0
        }

        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: hwFormat) { [weak self] buffer, _ in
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

    private func teardownEngineGraph(deactivateSession: Bool) {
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
        audioEngine.reset()

        audioTapState.withLock { state in
            state.converter = nil
            state.targetFormat = nil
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

    // MARK: - Off-Main 16 kHz PCM16 Resampling & Chunking

    private nonisolated func processCapturedInputBuffer(_ inputBuffer: AVAudioPCMBuffer) {
        let rms = Self.computeNormalizedAudioLevel(from: inputBuffer)
        let now = ProcessInfo.processInfo.systemUptime

        let (chunksToEmit, shouldPublishLevel, callback): ([Data], Bool, (@Sendable (Data) -> Void)?) =
            audioTapState.withLock { state in
                if state.isMuted { return ([], false, nil) }

                let publishLevel = (now - state.lastLevelPublishUptime) >= Self.levelPublishIntervalSeconds
                if publishLevel { state.lastLevelPublishUptime = now }

                guard let targetFormat = state.targetFormat,
                      inputBuffer.frameLength > 0 else { return ([], publishLevel, nil) }

                let activeConverter: AVAudioConverter
                if let existing = state.converter, existing.inputFormat == inputBuffer.format {
                    activeConverter = existing
                } else if let rebuilt = AVAudioConverter(from: inputBuffer.format, to: targetFormat) {
                    state.converter = rebuilt
                    activeConverter = rebuilt
                } else {
                    return ([], publishLevel, nil)
                }

                let ratio = Self.captureSampleRate / max(inputBuffer.format.sampleRate, 1.0)
                let cap = max(1, AVAudioFrameCount(ceil(Double(inputBuffer.frameLength) * ratio)) + 16)
                guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: cap) else {
                    return ([], publishLevel, nil)
                }

                var providedInput = false
                var convertError: NSError?
                let status = activeConverter.convert(to: outputBuffer, error: &convertError) { _, outStatus in
                    if providedInput { outStatus.pointee = .noDataNow; return nil }
                    providedInput = true
                    outStatus.pointee = .haveData
                    return inputBuffer
                }

                guard status != .error, convertError == nil, outputBuffer.frameLength > 0,
                      let int16Data = outputBuffer.int16ChannelData?[0] else {
                    return ([], publishLevel, nil)
                }

                let byteCount = Int(outputBuffer.frameLength) * MemoryLayout<Int16>.size
                state.pcmAccumulator.append(
                    UnsafeBufferPointer(start: UnsafeRawPointer(int16Data).assumingMemoryBound(to: UInt8.self), count: byteCount)
                )

                var readyChunks: [Data] = []
                while state.pcmAccumulator.count >= Self.captureChunkBytes {
                    readyChunks.append(Data(state.pcmAccumulator.prefix(Self.captureChunkBytes)))
                    state.pcmAccumulator.removeFirst(Self.captureChunkBytes)
                }
                return (readyChunks, publishLevel, state.onChunk)
            }

        if let callback = callback {
            for chunk in chunksToEmit { callback(chunk) }
        }
        if shouldPublishLevel {
            Task { @MainActor [weak self] in
                guard let self = self, self.isRunning, !self.isMuted else { return }
                self.micAudioLevel = rms
            }
        }
    }

    private nonisolated static func computeNormalizedAudioLevel(from buffer: AVAudioPCMBuffer) -> Float {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0.0 }
        var sumSquares: Float = 0.0
        if let floatChannel = buffer.floatChannelData?[0] {
            for i in 0..<frameLength { sumSquares += floatChannel[i] * floatChannel[i] }
        } else if let int16Channel = buffer.int16ChannelData?[0] {
            let scale: Float = 1.0 / 32_768.0
            for i in 0..<frameLength {
                let s = Float(int16Channel[i]) * scale
                sumSquares += s * s
            }
        } else {
            return 0.0
        }
        return min(max(sqrt(sumSquares / Float(frameLength)) * 5.0, 0.0), 1.0)
    }

    // MARK: - Route, Interruption & Configuration Recovery

    private func handleEngineConfigurationChange() {
        guard isRunning, !isReconfiguring else { return }
        // Ignore the asynchronous self-triggered config notification posted by `setVoiceProcessingEnabled(true)`.
        let elapsedSinceConfig = ProcessInfo.processInfo.systemUptime - lastGraphConfigureUptime
        if audioEngine.isRunning && elapsedSinceConfig < 0.45 {
            return
        }
        isReconfiguring = true
        defer { isReconfiguring = false }
        FuguangLog.info("RealtimeAudioEngine rebuilding graph after route/configuration change", category: .voice)
        do {
            try activateVoiceChatAudioSession()
            try configureAndStartEngineGraph()
        } catch {
            FuguangLog.error("RealtimeAudioEngine graph rebuild failed", error: error, category: .voice)
            lastErrorMessage = error.localizedDescription
            stop()
        }
    }

    private func registerObservers() {
        let center = NotificationCenter.default
        var tokens: [NSObjectProtocol] = []

        tokens.append(
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: audioEngine, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in self?.handleEngineConfigurationChange() }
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
                        self.handleEngineConfigurationChange()
                    }
                }
            }
        )
        #endif

        lifecycleObservers.withLock { $0 = tokens }
    }
}
