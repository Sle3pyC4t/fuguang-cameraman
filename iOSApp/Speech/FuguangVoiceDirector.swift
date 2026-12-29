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

/// Full-room authoritative studio voice & hands-free VAD listener for the V4.0 Autonomous Agent.
///
/// Production invariants (V4.0):
/// - **Zero Earpiece Trap**: Explicitly calls `overrideOutputAudioPort(.speaker)` whenever no Bluetooth
///   headset/AirPods output is active, re-verifying on `AVAudioSession.routeChangeNotification`.
/// - **Public-Space Courtesy**: When `environmentPolicy == .publicSpace` and no Bluetooth earbuds/headphones
///   are routed, suppresses loudspeaker TTS cleanly (showing visual subtitles only).
/// - **Anti-Echo Pipeline**: Stops mic before TTS, enforces a `350ms` post-TTS acoustic guard before opening
///   the mic, and strips short tail-echo overlaps matching the last 8 characters of just-spoken TTS.
/// - **Concurrent Speech (`speakWhileActing`)**: Allows narration while the gimbal moves or optics switch,
///   draining automatically before microphone capture starts.
/// - **Blind Rear Hands-Free Control**: Registers `MPRemoteCommandCenter` play/pause hook (AirPods stem
///   squeeze / wired mic button) while the studio session is active and cleans up on deactivation.
@MainActor
public final class FuguangVoiceDirector: NSObject, ObservableObject {

    public enum VoiceState: Equatable, Sendable {
        case idle
        case speaking
        case listening
    }

    // MARK: - Published State

    @Published public private(set) var state: VoiceState = .idle
    @Published public private(set) var isStudioSessionActive: Bool = false
    /// Text currently being spoken (drives far-field studio subtitles).
    @Published public private(set) var currentUtterance: String?
    /// Live partial transcript while listening.
    @Published public private(set) var liveTranscript: String = ""

    public let speechRecognizer: SpeechCommandRecognizer

    /// Controls loudspeaker output in private rooms vs silent subtitles (or earbuds-only) in public spaces.
    public var environmentPolicy: EnvironmentPolicy = .privateStudio

    /// Fired when the user squeezes AirPods / presses remote play-pause during Blind Rear sessions.
    public var onRemoteTogglePause: (() -> Void)?

    /// Confident studio speaking rate (`AVSpeechUtteranceDefaultSpeechRate` is `0.5`).
    public var speechRate: Float = 0.52
    public var pitchMultiplier: Float = 1.0

    // MARK: - Private

    private static let postTTSAcousticGuardNs: UInt64 = 350_000_000
    private static let shortComfortCues: [String] = [
        "咔嚓，先放松，我看一眼…",
        "抓到了！先别走，我看看成片…",
        "拍好了，我瞄一眼效果…"
    ]

    private let synthesizer = AVSpeechSynthesizer()
    private var speakContinuation: CheckedContinuation<Bool, Never>?
    private var activeUtteranceID: ObjectIdentifier?
    private var speakTimeoutTask: Task<Void, Never>?
    private var backgroundSpeakTask: Task<Void, Never>?
    private var interruptGeneration: UInt64 = 0
    private var needsSessionReactivation: Bool = false
    private var lastSpokenText: String?
    private var comfortCueIndex: Int = 0
    private lazy var preferredVoice: AVSpeechSynthesisVoice? = Self.bestChineseVoice()
    private let lifecycleObservers = LockedState<[NSObjectProtocol]>([])
    #if canImport(MediaPlayer)
    private var remoteCommandTargets: [Any] = []
    #endif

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

    // MARK: - Studio Audio Session

    /// Activates the full-room `.playAndRecord` studio audio session, forces loudspeaker output when no
    /// Bluetooth headset is connected, suppresses `FuguangSoundEngine`, and enables AirPods remote pause.
    public func activateStudioAudioSession() {
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .voiceChat,
                options: [.defaultToSpeaker, .allowBluetooth, .allowBluetoothA2DP]
            )
            try session.setActive(true)
            enforceSpeakerRouteIfNoHeadset()
        } catch {
            FuguangLog.warning("Studio audio session activation failed", error: error, category: .voice)
        }
        #endif
        isStudioSessionActive = true
        needsSessionReactivation = false
        speechRecognizer.isStudioAudioSessionManaged = true
        FuguangSoundEngine.shared.setSuppressedForSpeech(true)
        registerRemotePauseCommand()
    }

    /// Stops speech/listening, removes AirPods remote handlers, deactivates audio session, and restores micro-sounds.
    public func deactivateStudioAudioSession() {
        interrupt()
        unregisterRemotePauseCommand()
        speechRecognizer.isStudioAudioSessionManaged = false
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        do {
            try session.overrideOutputAudioPort(.none)
            try session.setActive(false, options: .notifyOthersOnDeactivation)
        } catch {
            FuguangLog.warning("Studio audio session deactivation failed", error: error, category: .voice)
        }
        #endif
        isStudioSessionActive = false
        needsSessionReactivation = false
        FuguangSoundEngine.shared.setSuppressedForSpeech(false)
    }

    /// True when TTS audio should actually be spoken aloud (always in `.privateStudio`; only over
    /// connected Bluetooth earbuds/headphones in `.publicSpace`).
    public var shouldEmitSpokenAudio: Bool {
        if environmentPolicy == .privateStudio {
            return true
        }
        return isPersonalHeadsetRouted()
    }

    private func ensureStudioSessionReady() {
        guard isStudioSessionActive else { return }
        #if os(iOS)
        let session = AVAudioSession.sharedInstance()
        if needsSessionReactivation || session.category != .playAndRecord {
            activateStudioAudioSession()
        } else {
            do {
                try session.setActive(true)
            } catch {
                FuguangLog.warning("Studio audio session re-activation failed", error: error, category: .voice)
            }
            enforceSpeakerRouteIfNoHeadset()
        }
        #endif
        FuguangSoundEngine.shared.setSuppressedForSpeech(true)
    }

    private func isPersonalHeadsetRouted() -> Bool {
        #if os(iOS)
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        return outputs.contains { output in
            switch output.portType {
            case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE, .headphones, .usbAudio:
                return true
            default:
                return false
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
            FuguangLog.warning("Speaker output route override failed", error: error, category: .voice)
        }
        #endif
    }

    // MARK: - Speak & Concurrent Narration

    /// Speaks `text` on loudspeaker/earbuds (or displays quiet subtitle briefly in `.publicSpace` without earbuds).
    /// Returns `false` if interrupted (barge-in / cancellation), `true` when finished.
    @discardableResult
    public func speak(_ text: String) async -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        // Cancel any prior concurrent narration before taking the speaker.
        backgroundSpeakTask?.cancel()
        backgroundSpeakTask = nil
        return await performSpeak(trimmed)
    }

    private func performSpeak(_ trimmed: String) async -> Bool {
        // Zero echo-loop: microphone must be OFF before TTS begins.
        if speechRecognizer.isListening {
            speechRecognizer.cancelListening()
        }
        finishActiveSpeech(completed: false)
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }

        let generation = interruptGeneration

        // Public-space silent fallback when no earbuds are connected: display subtitle cleanly without blaring.
        guard shouldEmitSpokenAudio else {
            state = .speaking
            currentUtterance = trimmed
            let readingPauseSeconds = min(max(Double(trimmed.count) * 0.05, 0.55), 1.8)
            try? await Task.sleep(nanoseconds: UInt64(readingPauseSeconds * 1_000_000_000))
            if state == .speaking { state = .idle }
            if currentUtterance == trimmed { currentUtterance = nil }
            return generation == interruptGeneration && !Task.isCancelled
        }

        ensureStudioSessionReady()
        lastSpokenText = trimmed

        let utterance = AVSpeechUtterance(string: trimmed)
        utterance.voice = preferredVoice
        utterance.rate = min(max(speechRate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
        utterance.pitchMultiplier = min(max(pitchMultiplier, 0.5), 2.0)
        utterance.volume = 1.0
        utterance.preUtteranceDelay = 0.0
        utterance.postUtteranceDelay = 0.05

        let utteranceID = ObjectIdentifier(utterance)
        let safetyTimeout = max(4.0, Double(trimmed.count) * 0.34 + 3.0)

        state = .speaking
        currentUtterance = trimmed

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
                self?.interrupt()
            }
        }

        if state == .speaking {
            state = .idle
        }
        if currentUtterance == trimmed {
            currentUtterance = nil
        }
        return completed && generation == interruptGeneration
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

    /// Hands-free reply capture with silence-endpoint VAD, `350ms` post-TTS guard, and tail-echo filtering.
    public func listenForReply(
        maxSeconds: Double = 12.0,
        silenceEndpointSeconds: Double = 1.4,
        playChime: Bool = true
    ) async -> (text: String?, timedOut: Bool, interrupted: Bool) {
        let generation = interruptGeneration

        // Ensure concurrent speech finished or stopped cleanly before touching the microphone.
        if backgroundSpeakTask != nil {
            await awaitOngoingSpeech()
        }
        guard generation == interruptGeneration, !Task.isCancelled else {
            return (nil, false, true)
        }
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
            finishActiveSpeech(completed: false)
        }

        // 350ms acoustic guard after TTS so reverberant loudspeaker tails never get transcribed.
        try? await Task.sleep(nanoseconds: Self.postTTSAcousticGuardNs)
        guard generation == interruptGeneration, !Task.isCancelled else {
            return (nil, false, true)
        }

        if playChime {
            playListeningChime()
        }

        ensureStudioSessionReady()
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
        let startedAt = ProcessInfo.processInfo.systemUptime
        var lastTranscript = ""
        var lastChangeAt = startedAt

        while true {
            try? await Task.sleep(nanoseconds: 100_000_000)
            let now = ProcessInfo.processInfo.systemUptime

            if generation != interruptGeneration || Task.isCancelled {
                let partial = filterTailEcho(speechRecognizer.transcript)
                speechRecognizer.cancelListening()
                restoreAfterListening()
                return (partial, false, true)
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
                return (filteredCurrent.isEmpty ? nil : filteredCurrent, filteredCurrent.isEmpty, false)
            }

            if !filteredCurrent.isEmpty && (now - lastChangeAt) >= safeSilence {
                let finalRaw = await speechRecognizer.stopListening()
                restoreAfterListening()
                let resolved = filterTailEcho(finalRaw) ?? (filteredCurrent.isEmpty ? nil : filteredCurrent)
                return (resolved, resolved == nil, false)
            }

            if (now - startedAt) >= safeMax {
                if filteredCurrent.isEmpty {
                    speechRecognizer.cancelListening()
                    restoreAfterListening()
                    return (nil, true, false)
                }
                let finalRaw = await speechRecognizer.stopListening()
                restoreAfterListening()
                let resolved = filterTailEcho(finalRaw) ?? filteredCurrent
                return (resolved, false, false)
            }
        }
    }

    /// Re-enforces loudspeaker routing (when no personal headset is connected) and studio sound suppression
    /// after direct microphone usage (e.g. `runDualTriggerWaitForReady`).
    public func restoreSpeakerRouteAfterListening() {
        restoreAfterListening()
    }

    private func restoreAfterListening() {
        if state == .listening {
            state = .idle
        }
        if isStudioSessionActive {
            FuguangSoundEngine.shared.setSuppressedForSpeech(true)
            enforceSpeakerRouteIfNoHeadset()
        }
    }

    /// Rejects short accidental transcriptions matching the tail of the just-spoken TTS line
    /// via `FuguangCore.VoiceEchoFilter`.
    public func sanitizeHeardTranscript(_ raw: String) -> String? {
        VoiceEchoFilter.sanitizeHeardTranscript(raw, lastSpokenText: lastSpokenText)
    }

    private func filterTailEcho(_ raw: String) -> String? {
        sanitizeHeardTranscript(raw)
    }

    // MARK: - Interrupt

    /// Instantly stops TTS, concurrent narration, and any in-flight listening (user barge-in / pause / stop).
    public func interrupt() {
        interruptGeneration &+= 1
        backgroundSpeakTask?.cancel()
        backgroundSpeakTask = nil
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
        finishActiveSpeech(completed: false)
        if speechRecognizer.isListening {
            speechRecognizer.cancelListening()
        }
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
            Task { @MainActor [weak self] in
                self?.onRemoteTogglePause?()
            }
            return .success
        }
        center.pauseCommand.isEnabled = true
        let pauseTarget = center.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.onRemoteTogglePause?()
            }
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

    // MARK: - Voice & Text Normalization Helpers

    private static func bestChineseVoice() -> AVSpeechSynthesisVoice? {
        let voices = AVSpeechSynthesisVoice.speechVoices()
        func score(_ voice: AVSpeechSynthesisVoice) -> Int {
            let lang = voice.language.lowercased()
            let langScore: Int
            if lang == "zh-cn" || lang.hasPrefix("zh-hans") {
                langScore = 100
            } else if lang.hasPrefix("zh") {
                langScore = 10
            } else {
                return -1
            }
            return langScore + voice.quality.rawValue
        }
        return voices
            .map { ($0, score($0)) }
            .filter { $0.1 >= 0 }
            .max { $0.1 < $1.1 }?
            .0 ?? AVSpeechSynthesisVoice(language: "zh-CN")
    }

    // MARK: - Lifecycle & Audio Route Observers

    private func registerLifecycleObservers() {
        let center = NotificationCenter.default
        var tokens: [NSObjectProtocol] = []

        #if canImport(UIKit)
        let willResignName = UIApplication.willResignActiveNotification
        #else
        let willResignName = Notification.Name("UIApplicationWillResignActiveNotification")
        #endif

        tokens.append(
            center.addObserver(forName: willResignName, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.interrupt()
                    self.needsSessionReactivation = true
                }
            }
        )

        #if os(iOS)
        tokens.append(
            center.addObserver(
                forName: AVAudioSession.interruptionNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] notification in
                let typeRaw = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                let interruptionType = typeRaw.flatMap { AVAudioSession.InterruptionType(rawValue: $0) }
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    if interruptionType == .began {
                        self.interrupt()
                    }
                    self.needsSessionReactivation = true
                }
            }
        )

        tokens.append(
            center.addObserver(
                forName: AVAudioSession.routeChangeNotification,
                object: AVAudioSession.sharedInstance(),
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self = self, self.isStudioSessionActive else { return }
                    self.enforceSpeakerRouteIfNoHeadset()
                }
            }
        )
        #endif

        lifecycleObservers.withLock { $0 = tokens }
    }
}

// MARK: - AVSpeechSynthesizerDelegate

extension FuguangVoiceDirector: AVSpeechSynthesizerDelegate {

    public nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.handleUtteranceEnded(id: id, finished: true)
        }
    }

    public nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            self?.handleUtteranceEnded(id: id, finished: false)
        }
    }
}
