import AudioToolbox
import AVFoundation
import Combine
import Foundation
import FuguangCore
#if canImport(MediaPlayer)
import MediaPlayer
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Studio voice director & hands-free VAD listener for the V6.0 Route-A Autonomous Agent.
///
/// - Streams Bailian `qwen3-tts-flash` SSE 24kHz PCM via `StreamingPCMPlayer` (with `AVSpeechSynthesizer` fallback).
/// - Enforces loudspeaker output (unless Bluetooth/wired earbuds are routed), respects `.publicSpace` courtesy,
///   pauses `StreamingPCMPlayer` before `SpeechCommandRecognizer` opens the mic, and filters post-TTS tail echo.
@MainActor
public final class FuguangVoiceDirector: NSObject, ObservableObject {

    public enum VoiceState: Equatable, Sendable { case idle, speaking, listening }

    // MARK: - Published State

    @Published public private(set) var state: VoiceState = .idle
    @Published public private(set) var isStudioSessionActive: Bool = false
    @Published public private(set) var currentUtterance: String?
    @Published public internal(set) var liveTranscript: String = ""

    public let speechRecognizer: SpeechCommandRecognizer
    public var environmentPolicy: EnvironmentPolicy = .privateStudio
    public var onRemoteTogglePause: (() -> Void)?
    /// Fired whenever the V6.3 always-on passive studio microphone hears a settled user utterance.
    public var onPassiveUserSpeech: ((String) -> Void)?
    public var speechRate: Float = 0.52
    public var pitchMultiplier: Float = 1.0

    // MARK: - Private / Internal State

    private static let postTTSAcousticGuardNs: UInt64 = 350_000_000
    private static let shortComfortCues: [String] = ["咔嚓，我看一眼…", "抓到了，我看一眼…"]

    private let synthesizer = AVSpeechSynthesizer()
    private let cloudTTSClient = QwenTTSClient()
    internal let pcmPlayer = StreamingPCMPlayer()
    private var cloudTTSConfig: QwenRealtimeConfiguration?
    private var cloudTTSAPIKey: String?
    private var activeCloudTTSTask: Task<CloudTTSSpeakResult, Never>?
    private var speakContinuation: CheckedContinuation<Bool, Never>?
    private var activeUtteranceID: ObjectIdentifier?
    private var speakTimeoutTask: Task<Void, Never>?
    internal var backgroundSpeakTask: Task<Void, Never>?
    internal var isAlwaysOnListeningEnabled: Bool = false
    internal var isExplicitMicOwnerActive: Bool = false
    internal var passiveListenTask: Task<Void, Never>?
    internal var passiveListenGeneration: UInt64 = 0
    private var interruptGeneration: UInt64 = 0
    private var needsSessionReactivation: Bool = false
    private var lastSpokenText: String?
    private var comfortCueIndex: Int = 0
    private lazy var preferredVoice: AVSpeechSynthesisVoice? = Self.bestChineseVoice()
    private let lifecycleObservers = LockedState<[NSObjectProtocol]>([])
    #if canImport(MediaPlayer)
    private var remoteCommandTargets: [Any] = []
    #endif

    private enum CloudTTSSpeakResult { case completed, interrupted, failed(Error) }

    // MARK: - Init

    public init(speechRecognizer: SpeechCommandRecognizer) {
        self.speechRecognizer = speechRecognizer
        super.init()
        synthesizer.delegate = self
        #if os(iOS)
        synthesizer.usesApplicationAudioSession = true
        #endif
        registerLifecycleObservers()
    }

    /// Configures Bailian `qwen3-tts-flash` SSE natural human voice playback.
    /// Passing `nil` or an empty API key cleanly disables cloud TTS and uses Apple `AVSpeechSynthesizer`.
    public func configureCloudTTS(configuration: QwenRealtimeConfiguration?, apiKey: String?) {
        let trimmedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if let configuration = configuration, !trimmedKey.isEmpty, configuration.isConfigured {
            cloudTTSConfig = configuration
            cloudTTSAPIKey = trimmedKey
        } else {
            cloudTTSConfig = nil
            cloudTTSAPIKey = nil
        }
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

    // MARK: - Studio Audio Session (True Half-Duplex: .playback for TTS, .playAndRecord ONLY for STT)

    public func activateStudioAudioSession() {
        activatePlaybackAudioSession(logSession: true)
        isStudioSessionActive = true
        needsSessionReactivation = false
        speechRecognizer.isStudioAudioSessionManaged = true
        FuguangSoundEngine.shared.setSuppressedForSpeech(true)
        pcmPlayer.syncOutputVolumeForCurrentRoute()
        registerRemotePauseCommand()
    }

    /// Engages iPhone's full dual-speaker stereo media amplifier (`.playback` + `.spokenAudio`) for loud TTS.
    internal func activatePlaybackAudioSession(logSession: Bool = false) {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [])
            try session.setActive(true)
            if logSession {
                let rt = StreamingPCMPlayer.currentAudioRouteTelemetry()
                FuguangLog.info("AVAudioSession active: cat=\(rt.cat), mode=\(session.mode.rawValue), out=\(rt.port), sysVol=\(String(format: "%.2f", rt.sysVol))", category: .voice)
            }
        } catch {
            FuguangLog.warning("Playback audio session activation failed", error: error, category: .voice)
        }
        #endif
        pcmPlayer.syncOutputVolumeForCurrentRoute()
    }

    /// Switches `AVAudioSession` into `.playAndRecord` ONLY while `SpeechCommandRecognizer` is capturing mic input.
    internal func activateRecordingAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
            enforceSpeakerRouteIfNoHeadset()
        } catch {
            FuguangLog.warning("Recording audio session activation failed", error: error, category: .voice)
        }
        #endif
    }

    public func deactivateStudioAudioSession() {
        isAlwaysOnListeningEnabled = false
        interrupt()
        pcmPlayer.stop()
        unregisterRemotePauseCommand()
        speechRecognizer.isStudioAudioSessionManaged = false
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            if session.category == .playAndRecord { try session.overrideOutputAudioPort(.none) }
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            FuguangLog.warning("Studio audio session deactivation failed", error: error, category: .voice)
        }
        #endif
        isStudioSessionActive = false
        needsSessionReactivation = false
        FuguangSoundEngine.shared.setSuppressedForSpeech(false)
    }

    public var shouldEmitSpokenAudio: Bool {
        environmentPolicy == .privateStudio || isPersonalHeadsetRouted()
    }

    private func ensureStudioSessionReady() {
        guard isStudioSessionActive else { return }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if needsSessionReactivation || session.category != .playback {
            activatePlaybackAudioSession()
            needsSessionReactivation = false
        } else {
            do { try session.setActive(true) } catch {
                FuguangLog.warning("Studio audio session re-activation failed", error: error, category: .voice)
            }
        }
        #endif
        FuguangSoundEngine.shared.setSuppressedForSpeech(true)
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

    private func enforceSpeakerRouteIfNoHeadset() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        guard session.category == .playAndRecord, !isPersonalHeadsetRouted(),
              !session.currentRoute.outputs.contains(where: { $0.portType == .builtInSpeaker }) else { return }
        do { try session.overrideOutputAudioPort(.speaker) } catch {
            FuguangLog.warning("Speaker output route override failed", error: error, category: .voice)
        }
        #endif
    }

    // MARK: - Speak & Concurrent Narration

    @discardableResult
    public func speak(_ text: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        backgroundSpeakTask?.cancel()
        backgroundSpeakTask = nil
        return await performSpeak(trimmed)
    }

    private func performSpeak(_ trimmed: String) async -> Bool {
        interruptGeneration &+= 1
        let generation = interruptGeneration

        pauseAlwaysOnListening(cancelMic: true)
        if speechRecognizer.isListening { speechRecognizer.cancelListening() }
        activeCloudTTSTask?.cancel()
        activeCloudTTSTask = nil
        pcmPlayer.flush()
        finishActiveSpeech(completed: false)
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }

        guard shouldEmitSpokenAudio else {
            state = .speaking
            currentUtterance = trimmed
            let readingPauseSeconds = min(max(Double(trimmed.count) * 0.05, 0.55), 1.8)
            try? await Task.sleep(nanoseconds: UInt64(readingPauseSeconds * 1_000_000_000))
            if generation == interruptGeneration {
                if state == .speaking { state = .idle }
                if currentUtterance == trimmed { currentUtterance = nil }
                resumeAlwaysOnListeningIfEligible()
            }
            return generation == interruptGeneration && !Task.isCancelled
        }

        ensureStudioSessionReady()
        lastSpokenText = trimmed
        state = .speaking
        currentUtterance = trimmed

        if let config = cloudTTSConfig, let apiKey = cloudTTSAPIKey, !apiKey.isEmpty {
            let cloudResult = await speakWithCloudTTS(trimmed, configuration: config, apiKey: apiKey, generation: generation)
            switch cloudResult {
            case .completed:
                if generation == interruptGeneration {
                    if state == .speaking { state = .idle }
                    if currentUtterance == trimmed { currentUtterance = nil }
                    resumeAlwaysOnListeningIfEligible()
                }
                return true
            case .interrupted:
                if generation == interruptGeneration {
                    if state == .speaking { state = .idle }
                    if currentUtterance == trimmed { currentUtterance = nil }
                }
                return false
            case .failed(let error):
                FuguangLog.warning("QwenTTS failed; falling back to Apple AVSpeechSynthesizer", error: error, category: .voice)
                guard generation == interruptGeneration, !Task.isCancelled, shouldEmitSpokenAudio else {
                    if generation == interruptGeneration {
                        if state == .speaking { state = .idle }
                        if currentUtterance == trimmed { currentUtterance = nil }
                    }
                    return false
                }
            }
        }

        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = preferredVoice
        utterance.rate = min(max(speechRate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        utterance.pitchMultiplier = min(max(pitchMultiplier, 0.5), 2.0)
        utterance.volume = 1.0
        utterance.preUtteranceDelay = 0.0
        utterance.postUtteranceDelay = 0.05

        let utteranceID = ObjectIdentifier(utterance)
        let safetyTimeout = max(4.0, Double(trimmed.count) * 0.34 + 3.0)

        let completed: Bool = await withTaskCancellationHandler {
            await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                guard generation == interruptGeneration, !Task.isCancelled else {
                    continuation.resume(returning: false)
                    return
                }
                speakContinuation = continuation
                activeUtteranceID = utteranceID
                speakTimeoutTask?.cancel()
                speakTimeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(safetyTimeout * 1_000_000_000))
                    guard !Task.isCancelled, let self = self, self.activeUtteranceID == utteranceID else { return }
                    self.finishActiveSpeech(completed: true)
                }
                synthesizer.speak(utterance)
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self = self, self.interruptGeneration == generation else { return }
                self.interrupt()
            }
        }

        if generation == interruptGeneration {
            if state == .speaking { state = .idle }
            if currentUtterance == trimmed { currentUtterance = nil }
            if completed { resumeAlwaysOnListeningIfEligible() }
        }
        return completed && generation == interruptGeneration
    }

    private func speakWithCloudTTS(
        _ text: String,
        configuration: QwenRealtimeConfiguration,
        apiKey: String,
        generation: UInt64
    ) async -> CloudTTSSpeakResult {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let stream = cloudTTSClient.streamSpeechPCM24k(text: text, configuration: configuration, apiKey: apiKey)

        let task = Task<CloudTTSSpeakResult, Never> { @MainActor [weak self] in
            guard let self = self else { return .interrupted }
            do {
                try self.pcmPlayer.prepareForStreaming()
                var firstChunkMs: Int?
                var totalBytes = 0

                for try await chunk in stream {
                    guard generation == self.interruptGeneration, !Task.isCancelled, self.shouldEmitSpokenAudio else {
                        if generation == self.interruptGeneration { self.pcmPlayer.flush(); self.pcmPlayer.pauseEngine() }
                        return .interrupted
                    }
                    guard !chunk.isEmpty else { continue }
                    if firstChunkMs == nil {
                        firstChunkMs = max(1, Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1000.0).rounded()))
                    }
                    totalBytes += chunk.count
                    self.pcmPlayer.enqueuePCM16_24kHz(chunk)
                }

                guard generation == self.interruptGeneration, !Task.isCancelled, self.shouldEmitSpokenAudio else {
                    if generation == self.interruptGeneration { self.pcmPlayer.flush(); self.pcmPlayer.pauseEngine() }
                    return .interrupted
                }
                guard totalBytes > 0 else {
                    if generation == self.interruptGeneration { self.pcmPlayer.pauseEngine() }
                    return .failed(QwenTTSError.emptyAudioResponse)
                }

                let drained = await self.pcmPlayer.awaitPlaybackDrained()
                let totalMs = max(1, Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1000.0).rounded()))
                let pcmMs = totalBytes / 48
                if drained && generation == self.interruptGeneration {
                    let m = self.pcmPlayer.lastPlaybackMetrics()
                    let rt = StreamingPCMPlayer.currentAudioRouteTelemetry()
                    let snippet = String(text.prefix(45))
                    FuguangLog.info("QwenTTS played (\(text.count)c, pcm=\(pcmMs)ms, ttfb=\(firstChunkMs ?? totalMs)ms, total=\(totalMs)ms, cat=\(rt.cat), route=\(rt.port), sysVol=\(String(format: "%.2f", rt.sysVol)), gain=\(String(format: "%.2f", m.gain))x, rms=\(String(format: "%.3f", m.peakRMS)), max=\(String(format: "%.3f", m.maxAbs))) \"\(snippet)\"", category: .voice)
                    return .completed
                }
                return .interrupted
            } catch QwenTTSError.cancelled {
                if generation == self.interruptGeneration { self.pcmPlayer.flush(); self.pcmPlayer.pauseEngine() }
                return .interrupted
            } catch is CancellationError {
                if generation == self.interruptGeneration { self.pcmPlayer.flush(); self.pcmPlayer.pauseEngine() }
                return .interrupted
            } catch {
                if generation == self.interruptGeneration { self.pcmPlayer.flush(); self.pcmPlayer.pauseEngine() }
                return (generation != self.interruptGeneration || Task.isCancelled) ? .interrupted : .failed(error)
            }
        }
        activeCloudTTSTask = task

        let result = await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
            Task { @MainActor [weak self] in
                guard let self = self, self.interruptGeneration == generation else { return }
                self.pcmPlayer.flush()
                self.pcmPlayer.pauseEngine()
            }
        }
        if interruptGeneration == generation { activeCloudTTSTask = nil }
        return result
    }

    /// Starts non-blocking narration concurrent with physical hardware motion (gimbal sweep/pan or optics change).
    /// Guaranteed to settle via `awaitOngoingSpeech()` before any microphone capture opens.
    public func speakWhileActing(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        backgroundSpeakTask?.cancel()
        backgroundSpeakTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            _ = await self.performSpeak(trimmed)
        }
    }

    /// Waits for any in-flight `speakWhileActing` narration to finish cleanly.
    public func awaitOngoingSpeech() async {
        if let task = backgroundSpeakTask {
            await task.value
            backgroundSpeakTask = nil
        }
    }

    /// Plays a brief post-shutter local comfort line (`"咔嚓，先放松，我看一眼…"`) non-blockingly so the user
    /// never stands frozen in dead air while the 1024px frame uploads for self-critique.
    public func playShortComfortCue() {
        let line = Self.shortComfortCues[comfortCueIndex % Self.shortComfortCues.count]
        comfortCueIndex &+= 1
        speakWhileActing(line)
    }

    /// Plays a crisp subtle system chime when opening the microphone (especially valuable in Blind Rear 48MP mode).
    public func playListeningChime() {
        guard shouldEmitSpokenAudio else { return }
        AudioServicesPlaySystemSound(1113)
    }

    private func finishActiveSpeech(completed: Bool) {
        speakTimeoutTask?.cancel()
        speakTimeoutTask = nil
        activeUtteranceID = nil
        if let continuation = speakContinuation {
            speakContinuation = nil
            continuation.resume(returning: completed)
        }
    }

    private func handleUtteranceEnded(id: ObjectIdentifier, finished: Bool) {
        guard activeUtteranceID == id else { return }
        finishActiveSpeech(completed: finished)
    }

    // MARK: - Listen (VAD + 350ms Guard + Tail-Echo Filter)

    /// Drains narration, pauses `StreamingPCMPlayer`, and switches `AVAudioSession` into `.playAndRecord`
    /// right before `SpeechCommandRecognizer` opens the microphone.
    public func prepareForMicrophoneCapture() async {
        if backgroundSpeakTask != nil { await awaitOngoingSpeech() }
        activeCloudTTSTask?.cancel()
        activeCloudTTSTask = nil
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            finishActiveSpeech(completed: false)
        }
        pcmPlayer.flush()
        pcmPlayer.pauseEngine()
        if isStudioSessionActive { activateRecordingAudioSession() }
    }

    public func listenForReply(
        maxSeconds: Double = 12.0,
        silenceEndpointSeconds: Double = 1.4,
        playChime: Bool = true,
        noSpeechTimeoutSeconds: Double? = nil
    ) async -> (text: String?, timedOut: Bool, interrupted: Bool) {
        let generation = interruptGeneration
        setExplicitMicOwnerActive(true)
        defer { setExplicitMicOwnerActive(false) }

        await prepareForMicrophoneCapture()
        guard generation == interruptGeneration, !Task.isCancelled else {
            return (nil, false, true)
        }

        // 350ms acoustic guard after TTS so reverberant loudspeaker tails never get transcribed.
        try? await Task.sleep(nanoseconds: Self.postTTSAcousticGuardNs)
        guard generation == interruptGeneration, !Task.isCancelled else {
            return (nil, false, true)
        }

        if playChime { playListeningChime() }

        if isStudioSessionActive { activateRecordingAudioSession() }
        speechRecognizer.isStudioAudioSessionManaged = isStudioSessionActive
        liveTranscript = ""

        do {
            try await speechRecognizer.startListening()
        } catch {
            restoreAfterListening()
            return (nil, true, false)
        }
        guard speechRecognizer.isListening else {
            restoreAfterListening()
            let interrupted = (generation != interruptGeneration) || Task.isCancelled
            return (nil, !interrupted, interrupted)
        }

        state = .listening
        let safeMax = max(1.0, min(maxSeconds.isFinite ? maxSeconds : 12.0, 60.0))
        let safeSilence = max(0.5, min(silenceEndpointSeconds.isFinite ? silenceEndpointSeconds : 1.4, 5.0))
        let safeNoSpeechTimeout = noSpeechTimeoutSeconds.map { max(1.0, min($0.isFinite ? $0 : 3.5, safeMax)) }
        let startedAt = ProcessInfo.processInfo.systemUptime
        var lastTranscript = ""
        var lastChangeAt = startedAt

        func finishSTT(_ text: String?, timedOut: Bool, interrupted: Bool) -> (String?, Bool, Bool) {
            let elapsedMs = max(0, Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1000.0).rounded()))
            FuguangLog.info("STT exit: heard=\"\(text ?? "")\", timedOut=\(timedOut), interrupted=\(interrupted), elapsed=\(elapsedMs)ms", category: .voice)
            return (text, timedOut, interrupted)
        }

        while true {
            try? await Task.sleep(nanoseconds: 100_000_000)
            let now = ProcessInfo.processInfo.systemUptime

            if generation != interruptGeneration || Task.isCancelled {
                let partial = filterTailEcho(speechRecognizer.transcript)
                speechRecognizer.cancelListening()
                restoreAfterListening()
                return finishSTT(partial, timedOut: false, interrupted: true)
            }

            let rawCurrent = speechRecognizer.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            let filteredCurrent = filterTailEcho(rawCurrent) ?? ""

            if filteredCurrent != lastTranscript {
                lastTranscript = filteredCurrent
                lastChangeAt = now
                liveTranscript = filteredCurrent
            }

            if !speechRecognizer.isListening {
                restoreAfterListening()
                return finishSTT(filteredCurrent.isEmpty ? nil : filteredCurrent, timedOut: filteredCurrent.isEmpty, interrupted: false)
            }

            if !filteredCurrent.isEmpty && (now - lastChangeAt) >= safeSilence {
                let finalRaw = await speechRecognizer.stopListening()
                restoreAfterListening()
                let resolved = filterTailEcho(finalRaw) ?? (filteredCurrent.isEmpty ? nil : filteredCurrent)
                return finishSTT(resolved, timedOut: resolved == nil, interrupted: false)
            }

            if let noSpeechLimit = safeNoSpeechTimeout, lastTranscript.isEmpty, (now - startedAt) >= noSpeechLimit {
                speechRecognizer.cancelListening()
                restoreAfterListening()
                return finishSTT(nil, timedOut: true, interrupted: false)
            }

            if (now - startedAt) >= safeMax {
                if filteredCurrent.isEmpty {
                    speechRecognizer.cancelListening()
                    restoreAfterListening()
                    return finishSTT(nil, timedOut: true, interrupted: false)
                }
                let finalRaw = await speechRecognizer.stopListening()
                restoreAfterListening()
                let resolved = filterTailEcho(finalRaw) ?? filteredCurrent
                return finishSTT(resolved, timedOut: false, interrupted: false)
            }
        }
    }

    public func restoreSpeakerRouteAfterListening() { restoreAfterListening() }

    private func restoreAfterListening() {
        if state == .listening { state = .idle }
        if isStudioSessionActive {
            FuguangSoundEngine.shared.setSuppressedForSpeech(true)
            activatePlaybackAudioSession()
        }
    }

    public func sanitizeHeardTranscript(_ raw: String) -> String? {
        VoiceEchoFilter.sanitizeHeardTranscript(raw, lastSpokenText: lastSpokenText)
    }

    private func filterTailEcho(_ raw: String) -> String? { sanitizeHeardTranscript(raw) }

    public func interrupt() {
        interruptGeneration &+= 1
        pauseAlwaysOnListening(cancelMic: true)
        backgroundSpeakTask?.cancel(); backgroundSpeakTask = nil
        activeCloudTTSTask?.cancel(); activeCloudTTSTask = nil
        pcmPlayer.flush()
        pcmPlayer.pauseEngine()
        if synthesizer.isSpeaking || synthesizer.isPaused { synthesizer.stopSpeaking(at: .immediate) }
        finishActiveSpeech(completed: false)
        if speechRecognizer.isListening { speechRecognizer.cancelListening() }
        currentUtterance = nil
        state = .idle
    }

    // MARK: - AirPods / Remote Play-Pause Control

    private func registerRemotePauseCommand() {
        #if canImport(MediaPlayer) && os(iOS)
        unregisterRemotePauseCommand()
        let center = MPRemoteCommandCenter.shared()
        center.togglePlayPauseCommand.isEnabled = true
        let toggleTarget = center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onRemoteTogglePause?() }
            return .success
        }
        center.pauseCommand.isEnabled = true
        let pauseTarget = center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in self?.onRemoteTogglePause?() }
            return .success
        }
        remoteCommandTargets = [toggleTarget, pauseTarget]
        #endif
    }

    private func unregisterRemotePauseCommand() {
        #if canImport(MediaPlayer) && os(iOS)
        guard !remoteCommandTargets.isEmpty else { return }
        let center = MPRemoteCommandCenter.shared()
        for target in remoteCommandTargets {
            center.togglePlayPauseCommand.removeTarget(target)
            center.pauseCommand.removeTarget(target)
        }
        remoteCommandTargets = []
        #endif
    }

    private static func bestChineseVoice() -> AVSpeechSynthesisVoice? {
        func score(_ voice: AVSpeechSynthesisVoice) -> Int {
            let lang = voice.language.lowercased()
            if lang == "zh-cn" || lang.hasPrefix("zh-hans") { return 100 + voice.quality.rawValue }
            return lang.hasPrefix("zh") ? (10 + voice.quality.rawValue) : -1
        }
        return AVSpeechSynthesisVoice.speechVoices()
            .map { ($0, score($0)) }.filter { $0.1 >= 0 }.max { $0.1 < $1.1 }?.0
            ?? AVSpeechSynthesisVoice(language: "zh-CN")
    }

    private func registerLifecycleObservers() {
        let center = NotificationCenter.default
        var tokens: [NSObjectProtocol] = []
        #if canImport(UIKit)
        let willResignName = UIApplication.willResignActiveNotification
        #else
        let willResignName = Notification.Name("UIApplicationWillResignActiveNotification")
        #endif
        tokens.append(center.addObserver(forName: willResignName, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.interrupt()
                self.needsSessionReactivation = true
            }
        })
        #if os(iOS)
        tokens.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] notification in
            let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = typeRaw.flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.needsSessionReactivation = true
                if type == .began { self.interrupt() } else if type == .ended { self.resumeAlwaysOnListeningIfEligible() }
            }
        })
        tokens.append(center.addObserver(forName: AVAudioSession.routeChangeNotification, object: AVAudioSession.sharedInstance(), queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, self.isStudioSessionActive else { return }
                if !self.shouldEmitSpokenAudio {
                    self.activeCloudTTSTask?.cancel()
                    self.activeCloudTTSTask = nil
                    self.pcmPlayer.flush()
                    self.pcmPlayer.pauseEngine()
                } else {
                    self.enforceSpeakerRouteIfNoHeadset()
                }
                self.pcmPlayer.syncOutputVolumeForCurrentRoute()
            }
        })
        #endif
        lifecycleObservers.withLock { $0 = tokens }
    }
}

extension FuguangVoiceDirector: AVSpeechSynthesizerDelegate {
    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.handleUtteranceEnded(id: id, finished: true) }
    }
    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in self?.handleUtteranceEnded(id: id, finished: false) }
    }
}
