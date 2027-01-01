import AVFoundation
import Combine
import FuguangCore
import SwiftUI
@preconcurrency import UIKit

// MARK: - V6.0 Route-A Studio ViewModel (Unified Function-Calling Agent + Streaming Human Voice)

/// Parent-owned `@MainActor` coordinator binding `FuguangAgentRuntime` (powered by Alibaba Cloud Bailian
/// `qwen3-vl-plus` Function Calling or DeepSeek V4.1 Flash fallback) and `FuguangVoiceDirector`
/// (streaming `qwen3-tts-flash` 24kHz PCM human voice via `StreamingPCMPlayer`) over the shared
/// `FuguangAgentHardwareBridge` without owning a duplicate `AVCaptureSession`.
@MainActor
public final class AgentStudioViewModel: ObservableObject {
    public enum IdleShootIntent: String, CaseIterable, Sendable {
        case solo = "拍自己"
        case partner = "帮人拍"
    }

    public let cameraEngine: CameraEngine
    public let dockKit: DockKitGimbalController
    public let voiceDirector: FuguangVoiceDirector
    public let bridge: FuguangAgentHardwareBridge
    public let runtime: FuguangAgentRuntime
    public let settings: AppSettings
    public let deepSeekClient: DeepSeekClient
    public let photoExporter: PhotoExportActor
    public let persistenceStore: FuguangPersistenceStore

    @Published public internal(set) var snapshot: AgentSessionSnapshot = .idle()
    @Published public private(set) var isRearCamera: Bool = true
    @Published public var idleShootIntent: IdleShootIntent = .partner
    @Published public internal(set) var shutterFlashOpacity: Double = 0.0
    @Published public internal(set) var visibleToolToast: String?
    @Published public internal(set) var recentCapturePopShot: CapturedAgentShot?
    @Published public var environmentPolicy: EnvironmentPolicy = .privateStudio {
        didSet {
            bridge.environmentPolicy = environmentPolicy
            var next = snapshot
            next.environmentPolicy = environmentPolicy
            snapshot = next
        }
    }
    @Published public var isSummaryPresented: Bool = false {
        didSet {
            if isSummaryPresented && !oldValue {
                // Ironclad VETO-2 guard: NEVER leak live voice or mic audio over the Summary Gallery!
                bargeInTask?.cancel()
                isListeningForBargeIn = false
                voiceDirector.setAlwaysOnListeningEnabled(false)
                voiceDirector.interrupt()
                restoreScreenBrightnessIfNeeded()
                if snapshot.isRunning {
                    hasPausedSessionToResume = true
                    Task { @MainActor [weak self] in
                        await self?.runtime.pause()
                    }
                }
            }
        }
    }
    @Published public var isPlanSheetExpanded: Bool = false
    @Published public var isListeningForBargeIn: Bool = false
    @Published public var isBlindRearDimmed: Bool = false
    @Published public var hasPausedSessionToResume: Bool = false
    @Published public var showMissingKeyAlert: Bool = false

    public var hasActiveProviderCredentials: Bool {
        if settings.agentBrainProvider == .qwenOmniRealtime {
            return settings.hasQwenRealtimeCredentials
        }
        return settings.hasConfiguredAIKey
    }

    internal var isStudioModeActive: Bool = false
    internal var isSceneActive: Bool = true
    internal var previousPhase: AgentSessionPhase = .idle
    internal var previousCapturedCount: Int = 0
    internal var lastDisplayedToolToast: String?
    internal var savedScreenBrightness: CGFloat?
    internal var blindRearDimTask: Task<Void, Never>?
    internal var bargeInTask: Task<Void, Never>?
    internal var shutterFlashTask: Task<Void, Never>?
    internal var toolToastTask: Task<Void, Never>?
    internal var capturePopTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    public init(
        cameraEngine: CameraEngine,
        dockKit: DockKitGimbalController,
        voiceDirector: FuguangVoiceDirector,
        motionTracker: MotionGuidanceTracker,
        settings: AppSettings,
        deepSeekClient: DeepSeekClient,
        photoExporter: PhotoExportActor = .shared,
        persistenceStore: FuguangPersistenceStore
    ) {
        self.cameraEngine = cameraEngine
        self.dockKit = dockKit
        self.voiceDirector = voiceDirector
        self.settings = settings
        self.deepSeekClient = deepSeekClient
        self.photoExporter = photoExporter
        self.persistenceStore = persistenceStore

        let hardwareBridge = FuguangAgentHardwareBridge(
            cameraEngine: cameraEngine,
            dockKit: dockKit,
            voiceDirector: voiceDirector,
            motionTracker: motionTracker,
            photoExporter: photoExporter,
            persistenceStore: persistenceStore
        )
        self.bridge = hardwareBridge
        self.runtime = FuguangAgentRuntime(client: deepSeekClient, bridge: hardwareBridge)
        self.isRearCamera = (cameraEngine.cameraPosition == .back)
        self.idleShootIntent = (cameraEngine.cameraPosition == .front) ? .solo : .partner

        wireCallbacks()
    }

    private func wireCallbacks() {
        bridge.onSnapshot = { [weak self] updated in
            self?.applyRuntimeSnapshot(updated)
        }

        voiceDirector.onRemoteTogglePause = { [weak self] in
            guard let self, self.isStudioModeActive else { return }
            Task { @MainActor in
                await self.togglePauseResume()
            }
        }

        voiceDirector.onPassiveUserSpeech = { [weak self] text in
            guard let self,
                  self.isStudioModeActive,
                  self.isSceneActive,
                  !self.isSummaryPresented,
                  !self.isListeningForBargeIn,
                  self.snapshot.isRunning else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            self.noteUserInteraction()
            FuguangLog.info("Always-on mic barge-in: \"\(trimmed)\"", category: .agent)
            Task { @MainActor [weak self] in
                await self?.runtime.injectUserUtterance(trimmed)
            }
        }

        dockKit.onAccessoryCameraFlipPressed = { [weak self] in
            guard let self, self.isStudioModeActive else { return }
            Task { @MainActor in
                await self.flipCamera()
            }
        }

        dockKit.onAccessoryShutterPressed = { [weak self] in
            guard let self, self.isStudioModeActive else { return }
            Task { @MainActor in
                if self.snapshot.isRunning {
                    await self.triggerHeroCapture()
                } else if self.snapshot.phase == .paused {
                    await self.togglePauseResume()
                } else {
                    await self.startShoot(goal: nil, roleOverride: .soloGimbal)
                }
            }
        }

        dockKit.$isConnected
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.isStudioModeActive, !self.snapshot.isRunning else { return }
                Task { @MainActor in
                    await self.refreshIdleHardwareContext()
                }
            }
            .store(in: &cancellables)

        cameraEngine.$cameraPosition
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] pos in
                self?.isRearCamera = (pos == .back)
            }
            .store(in: &cancellables)
    }

    // MARK: - Studio Mode Entry / Exit / ScenePhase / Modal Sheets

    public func enterStudioMode() async {
        guard !isStudioModeActive else { return }
        isStudioModeActive = true
        isSceneActive = true
        bridge.environmentPolicy = environmentPolicy
        syncVoiceDirectorCloudTTS()
        bridge.enterStudioSession(useRealtimeAudio: false)
        await refreshIdleHardwareContext()
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func exitStudioMode() async {
        guard isStudioModeActive else { return }
        isStudioModeActive = false
        blindRearDimTask?.cancel()
        bargeInTask?.cancel()
        shutterFlashTask?.cancel()
        toolToastTask?.cancel()
        capturePopTask?.cancel()
        restoreScreenBrightnessIfNeeded()
        isListeningForBargeIn = false
        isPlanSheetExpanded = false
        isSummaryPresented = false
        isBlindRearDimmed = false
        hasPausedSessionToResume = false
        visibleToolToast = nil
        recentCapturePopShot = nil
        lastDisplayedToolToast = nil
        voiceDirector.setAlwaysOnListeningEnabled(false)
        voiceDirector.interrupt()
        await runtime.stop()
        await bridge.exitStudioSession()
        await refreshIdleHardwareContext()
    }

    public func handleScenePhaseChanged(_ phase: ScenePhase) async {
        guard isStudioModeActive else { return }
        if phase != .active {
            guard isSceneActive else { return }
            isSceneActive = false
            blindRearDimTask?.cancel()
            bargeInTask?.cancel()
            isListeningForBargeIn = false
            restoreScreenBrightnessIfNeeded()
            voiceDirector.setAlwaysOnListeningEnabled(false)
            if snapshot.isRunning {
                hasPausedSessionToResume = true
                await runtime.pause()
            }
            voiceDirector.deactivateStudioAudioSession()
        } else {
            guard !isSceneActive else { return }
            isSceneActive = true
            syncVoiceDirectorCloudTTS()
            bridge.enterStudioSession(useRealtimeAudio: false)
            syncScreenSoftboxBrightness(mode: snapshot.studioLightMode, intensity: snapshot.studioLightIntensity)
            scheduleBlindRearDimTimerIfNeeded()
        }
    }

    public func handleModalSheetChanged(isPresented: Bool) async {
        guard isStudioModeActive else { return }
        if isPresented {
            restoreScreenBrightnessIfNeeded()
            voiceDirector.setAlwaysOnListeningEnabled(false)
            voiceDirector.interrupt()
            if snapshot.isRunning {
                await togglePauseResume()
            }
        } else {
            syncVoiceDirectorCloudTTS()
            syncScreenSoftboxBrightness(mode: snapshot.studioLightMode, intensity: snapshot.studioLightIntensity)
        }
    }

    // MARK: - Session Actions (Pure Route-A Function-Calling Agent + Streaming Voice)

    /// Selects `拍自己` / `帮人拍` on the idle screen and immediately flips to the matching lens.
    /// Power users can still manually flip via the top-right lens button without clobbering intent.
    public func selectIdleShootIntent(_ intent: IdleShootIntent) async {
        noteUserInteraction()
        idleShootIntent = intent
        let desiredRear = (intent == .partner)
        if isRearCamera != desiredRear {
            await flipCamera()
        }
    }

    public func startSelectedIdleShoot() async {
        let resolvedRole: ShootingRole
        let goal: String
        switch idleShootIntent {
        case .solo:
            resolvedRole = snapshot.actuatorMode.isGimbalConnected ? .soloGimbal : .soloPropped
            goal = "拍我自己，请观察真实光线和背景，亲自调好相机并带我拍出好看的照片"
        case .partner:
            resolvedRole = .handheldPhotographer
            goal = "我拿着手机帮对方拍，请看画面调好相机并简短指挥我构图抓拍"
        }
        await startShoot(goal: goal, roleOverride: resolvedRole)
    }

    public func startShoot(
        goal: String?,
        roleOverride: ShootingRole? = nil,
        preserveSessionState: Bool = false
    ) async {
        guard hasActiveProviderCredentials else {
            showMissingKeyAlert = true
            return
        }

        showMissingKeyAlert = false
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        isPlanSheetExpanded = false
        isSummaryPresented = false
        hasPausedSessionToResume = false
        isBlindRearDimmed = false
        if !preserveSessionState {
            previousCapturedCount = 0
            recentCapturePopShot = nil
            visibleToolToast = nil
            lastDisplayedToolToast = nil
            bridge.clearSessionShotCache()
        }

        FuguangLog.info(
            "User startShoot (intent=\(idleShootIntent.rawValue), rear=\(isRearCamera), provider=\(settings.agentBrainProvider.rawValue), voice=\(settings.qwenVoice))",
            category: .agent
        )
        bridge.roleOverride = roleOverride
        bridge.environmentPolicy = environmentPolicy
        await settings.syncClient(deepSeekClient)
        syncVoiceDirectorCloudTTS()
        bridge.enterStudioSession(useRealtimeAudio: false)
        bridge.refreshThermalProfileForCurrentLens()
        voiceDirector.setAlwaysOnListeningEnabled(true)
        await runtime.startSession(initialGoal: goal, preserveSessionState: preserveSessionState)
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func togglePauseResume() async {
        noteUserInteraction()
        if snapshot.isRunning {
            bargeInTask?.cancel()
            isListeningForBargeIn = false
            voiceDirector.setAlwaysOnListeningEnabled(false)
            voiceDirector.interrupt()
            await runtime.pause()
            hasPausedSessionToResume = true
        } else if snapshot.phase == .paused {
            await resumePausedSession()
        }
    }

    public func resumePausedSession() async {
        noteUserInteraction()
        hasPausedSessionToResume = false
        await settings.syncClient(deepSeekClient)
        syncVoiceDirectorCloudTTS()
        bridge.enterStudioSession(useRealtimeAudio: false)
        voiceDirector.setAlwaysOnListeningEnabled(true)
        await runtime.resume()
        scheduleBlindRearDimTimerIfNeeded()
    }

    /// Deterministic Sculpted Shutter Orb (`拍一张`): snaps immediately via `runtime.triggerUserInstantCapture()`
    /// and hands the `448px` photo straight to `qwen3-vl-plus` for honest review & next-shot direction.
    public func triggerHeroCapture() async {
        noteUserInteraction()
        FuguangLog.info("User tapped shutter orb (phase=\(String(describing: snapshot.phase)))", category: .agent)
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        voiceDirector.interrupt()
        if snapshot.phase == .paused {
            await resumePausedSession()
        }
        await runtime.triggerUserInstantCapture()
    }

    /// Opens the Summary Gallery while IMMEDIATELY stopping TTS/mic audio (`VETO-2`).
    public func openSummarySafely() async {
        noteUserInteraction()
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        voiceDirector.setAlwaysOnListeningEnabled(false)
        voiceDirector.interrupt()
        restoreScreenBrightnessIfNeeded()
        if snapshot.isRunning {
            hasPausedSessionToResume = true
            await runtime.pause()
        }
        isSummaryPresented = true
    }

    /// 1-Tap `收工` during active shoot (`VETO-2`): interrupts voice, stops runtime cleanly preserving
    /// all captured shots, and opens Summary immediately (or resets to idle if 0 shots).
    public func wrapUpAndOpenSummary() async {
        noteUserInteraction()
        FuguangLog.info("User tapped wrapUp (shots=\(snapshot.capturedCount))", category: .agent)
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        voiceDirector.setAlwaysOnListeningEnabled(false)
        voiceDirector.interrupt()
        restoreScreenBrightnessIfNeeded()
        hasPausedSessionToResume = false
        isBlindRearDimmed = false

        guard snapshot.capturedCount > 0 else {
            await finishAndResetToIdle()
            return
        }

        let preservedShots = snapshot.capturedShots
        let preservedTopIDs = snapshot.topShotIDs
        let preservedPlan = snapshot.shootPlan
        let preservedWrap = snapshot.wrapSummary

        await runtime.stop()

        var finalSnap = snapshot
        finalSnap.phase = .finished
        finalSnap.capturedShots = preservedShots
        finalSnap.topShotIDs = preservedTopIDs
        finalSnap.shootPlan = preservedPlan
        finalSnap.wrapSummary = preservedWrap
        snapshot = finalSnap
        previousPhase = .finished
        isSummaryPresented = true
    }

    /// Instant `< 20ms` barge-in (or immediate tap-to-finish when already listening):
    /// cancels `QwenTTS` stream & flushes `StreamingPCMPlayer`, opens live STT with a `3.5s`
    /// no-speech timeout, and feeds spoken guidance directly into `FuguangAgentRuntime`.
    public func triggerBargeInVoice() {
        noteUserInteraction()

        let wasListening = isListeningForBargeIn || (snapshot.phase == .listening && voiceDirector.speechRecognizer.isListening)
        let wasRunning = snapshot.isRunning
        FuguangLog.info("User barge-in tap (wasListening=\(wasListening), wasRunning=\(wasRunning))", category: .agent)

        if wasListening {
            if voiceDirector.speechRecognizer.isListening {
                Task { @MainActor [weak self] in
                    _ = await self?.voiceDirector.speechRecognizer.stopListening()
                }
            } else {
                bargeInTask?.cancel()
                voiceDirector.interrupt()
                isListeningForBargeIn = false
                if hasPausedSessionToResume && !isSummaryPresented && snapshot.phase == .paused {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        self.hasPausedSessionToResume = false
                        await self.runtime.resume()
                    }
                }
            }
            return
        }

        bargeInTask?.cancel()
        voiceDirector.interrupt()

        let startedAt = ProcessInfo.processInfo.systemUptime
        bargeInTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if wasRunning {
                await self.runtime.pause()
                self.hasPausedSessionToResume = true
            }
            guard !Task.isCancelled else { return }

            self.isListeningForBargeIn = true
            defer { self.isListeningForBargeIn = false }

            let result = await self.voiceDirector.listenForReply(
                maxSeconds: 7.0,
                silenceEndpointSeconds: 1.0,
                playChime: true,
                noSpeechTimeoutSeconds: 3.5
            )
            let elapsedMs = max(0, Int(((ProcessInfo.processInfo.systemUptime - startedAt) * 1000.0).rounded()))
            FuguangLog.info(
                "Barge-in end (heard=\"\(result.text ?? "")\", timedOut=\(result.timedOut), elapsed=\(elapsedMs)ms)",
                category: .agent
            )
            guard !Task.isCancelled else { return }
            if let text = result.text, !text.isEmpty {
                self.hasPausedSessionToResume = false
                await self.runtime.injectUserUtterance(text)
            } else if wasRunning && !self.isSummaryPresented && self.snapshot.phase == .paused {
                self.hasPausedSessionToResume = false
                await self.runtime.resume()
            }
        }
    }

    public func sendQuickUtterance(_ text: String) async {
        noteUserInteraction()
        FuguangLog.info("User quick utterance: \"\(text)\"", category: .agent)
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        voiceDirector.interrupt()
        if snapshot.phase == .paused {
            await resumePausedSession()
        }
        await runtime.injectUserUtterance(text)
    }

    public func continueRetake(instruction: String? = nil) async {
        noteUserInteraction()
        isSummaryPresented = false
        hasPausedSessionToResume = false
        await settings.syncClient(deepSeekClient)
        syncVoiceDirectorCloudTTS()
        bridge.enterStudioSession(useRealtimeAudio: false)
        voiceDirector.setAlwaysOnListeningEnabled(true)
        let hasHistory = !(await runtime.conversationMessages.isEmpty)
        if hasHistory {
            await runtime.continueRetake(instruction: instruction)
        } else {
            let prompt = (instruction?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? instruction
                : "我们再来补拍几张更好看的！"
            await runtime.startSession(initialGoal: prompt, preserveSessionState: true)
        }
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func finishAndResetToIdle() async {
        noteUserInteraction()
        isSummaryPresented = false
        hasPausedSessionToResume = false
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        restoreScreenBrightnessIfNeeded()
        toolToastTask?.cancel()
        capturePopTask?.cancel()
        visibleToolToast = nil
        recentCapturePopShot = nil
        lastDisplayedToolToast = nil
        previousCapturedCount = 0
        voiceDirector.setAlwaysOnListeningEnabled(false)
        voiceDirector.interrupt()
        await runtime.stop()
        bridge.clearSessionShotCache()
        var reset = snapshot
        reset.capturedShots = []
        reset.topShotIDs = []
        reset.shootPlan = nil
        reset.wrapSummary = nil
        reset.activeLookLabel = nil
        reset.activeToolToast = nil
        snapshot = reset
        await refreshIdleHardwareContext()
    }

    public func flipCamera() async {
        noteUserInteraction()
        await bridge.flipCameraForUser()
        if snapshot.isRunning || snapshot.phase == .paused {
            await runtime.notifyCameraContextChanged()
        } else {
            await refreshIdleHardwareContext()
        }
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func noteUserInteraction() {
        if isBlindRearDimmed {
            withAnimation(.easeOut(duration: 0.2)) {
                isBlindRearDimmed = false
            }
        }
        scheduleBlindRearDimTimerIfNeeded()
    }
}
