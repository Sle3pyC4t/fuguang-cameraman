import AVFoundation
import Combine
import FuguangCore
import SwiftUI
@preconcurrency import UIKit

// MARK: - Studio ViewModel (Parent-Owned — Survives Darkroom Visits & Background Pauses!)

/// Lightweight `@MainActor` coordinator binding BOTH `QwenRealtimeSessionController` + `RealtimeAudioEngine`
/// (V5.2 Dual-Brain full-duplex audio+video+tools + `qwen3.8-max` Vision Critic) AND `FuguangAgentRuntime`
/// (DeepSeek fallback) over the shared `FuguangAgentHardwareBridge` without owning a duplicate `AVCaptureSession`.
@MainActor
public final class AgentStudioViewModel: ObservableObject {
    public enum IdleShootIntent: String, CaseIterable, Sendable {
        case solo = "拍自己"
        case partner = "帮人拍"
    }

    public let cameraEngine: CameraEngine
    public let dockKit: DockKitGimbalController
    public let voiceDirector: FuguangVoiceDirector
    public let realtimeAudio: RealtimeAudioEngine
    public let bridge: FuguangAgentHardwareBridge
    public let runtime: FuguangAgentRuntime
    public let realtimeController: QwenRealtimeSessionController
    public let settings: AppSettings
    public let deepSeekClient: DeepSeekClient
    public let photoExporter: PhotoExportActor
    public let persistenceStore: FuguangPersistenceStore

    @Published public internal(set) var snapshot: AgentSessionSnapshot = .idle()
    @Published public private(set) var isRearCamera: Bool = true
    @Published public var idleShootIntent: IdleShootIntent = .partner
    @Published public internal(set) var isRealtimeConnected: Bool = false
    @Published public private(set) var isMicMuted: Bool = false
    @Published public internal(set) var shutterFlashOpacity: Double = 0.0
    @Published public internal(set) var visibleToolToast: String?
    @Published public internal(set) var recentCapturePopShot: CapturedAgentShot?
    @Published public var environmentPolicy: EnvironmentPolicy = .privateStudio {
        didSet {
            bridge.environmentPolicy = environmentPolicy
            realtimeAudio.suppressLoudspeakerOutput = (environmentPolicy == .publicSpace)
            var next = snapshot
            next.environmentPolicy = environmentPolicy
            snapshot = next
        }
    }
    @Published public var isSummaryPresented: Bool = false {
        didSet {
            if isSummaryPresented && !oldValue {
                // Ironclad VETO-2 guard: NEVER leak live mic/speaker audio over the Summary Gallery!
                stopRealtimeMediaPumps()
                restoreScreenBrightnessIfNeeded()
                if snapshot.isRunning {
                    hasPausedSessionToResume = true
                    let provider = activeSessionProvider
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        if provider == .qwenOmniRealtime {
                            await self.realtimeController.pause()
                        } else if provider == .deepseekFlash {
                            await self.runtime.pause()
                        }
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

    public var isUsingQwenRealtime: Bool {
        (activeSessionProvider ?? settings.agentBrainProvider) == .qwenOmniRealtime
    }

    public var hasActiveProviderCredentials: Bool {
        if settings.agentBrainProvider == .qwenOmniRealtime {
            return settings.hasQwenRealtimeCredentials
        }
        return settings.hasConfiguredAIKey
    }

    internal var isStudioModeActive: Bool = false
    internal var isSceneActive: Bool = true
    internal var activeSessionProvider: AgentBrainProvider?
    internal var previousPhase: AgentSessionPhase = .idle
    internal var previousCapturedCount: Int = 0
    internal var lastDisplayedToolToast: String?
    internal var savedScreenBrightness: CGFloat?
    internal var blindRearDimTask: Task<Void, Never>?
    internal var bargeInTask: Task<Void, Never>?
    internal var shutterFlashTask: Task<Void, Never>?
    internal var toolToastTask: Task<Void, Never>?
    internal var capturePopTask: Task<Void, Never>?
    internal var realtimeVideoPumpTask: Task<Void, Never>?
    internal var realtimeAudioUploadTask: Task<Void, Never>?
    internal var realtimeAudioContinuation: AsyncStream<Data>.Continuation?
    private var cancellables: Set<AnyCancellable> = []

    public init(
        cameraEngine: CameraEngine,
        dockKit: DockKitGimbalController,
        voiceDirector: FuguangVoiceDirector,
        realtimeAudio: RealtimeAudioEngine = RealtimeAudioEngine(),
        motionTracker: MotionGuidanceTracker,
        settings: AppSettings,
        deepSeekClient: DeepSeekClient,
        photoExporter: PhotoExportActor = .shared,
        persistenceStore: FuguangPersistenceStore
    ) {
        self.cameraEngine = cameraEngine
        self.dockKit = dockKit
        self.voiceDirector = voiceDirector
        self.realtimeAudio = realtimeAudio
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
        self.realtimeController = QwenRealtimeSessionController(bridge: hardwareBridge)
        self.isRearCamera = (cameraEngine.cameraPosition == .back)
        self.idleShootIntent = (cameraEngine.cameraPosition == .front) ? .solo : .partner

        wireCallbacks()
    }

    private func wireCallbacks() {
        bridge.onSnapshot = { [weak self] updated in
            self?.applyRuntimeSnapshot(updated)
        }

        bridge.onCaptureShutterGateChanged = { [weak self] gated in
            self?.realtimeAudio.isCaptureGated = gated
        }

        realtimeAudio.onPlaybackDrained = { [weak self] in
            guard let self else { return }
            Task { await self.realtimeController.notifyPlaybackDrained() }
        }

        voiceDirector.onRemoteTogglePause = { [weak self] in
            guard let self, self.isStudioModeActive else { return }
            Task { @MainActor in
                await self.togglePauseResume()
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
                if self.snapshot.isRunning || self.snapshot.phase == .paused {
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

        realtimeAudio.$isMuted
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] muted in
                self?.isMicMuted = muted
            }
            .store(in: &cancellables)
    }

    // MARK: - Studio Mode Entry / Exit / ScenePhase / Modal Sheets

    public func enterStudioMode() async {
        guard !isStudioModeActive else { return }
        isStudioModeActive = true
        isSceneActive = true
        bridge.environmentPolicy = environmentPolicy
        realtimeAudio.suppressLoudspeakerOutput = (environmentPolicy == .publicSpace)
        bridge.enterStudioSession(useRealtimeAudio: settings.agentBrainProvider == .qwenOmniRealtime)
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
        stopRealtimeMediaPumps()
        restoreScreenBrightnessIfNeeded()
        isListeningForBargeIn = false
        isPlanSheetExpanded = false
        isSummaryPresented = false
        isBlindRearDimmed = false
        hasPausedSessionToResume = false
        visibleToolToast = nil
        recentCapturePopShot = nil
        lastDisplayedToolToast = nil
        activeSessionProvider = nil
        await realtimeController.stop()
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
            if activeSessionProvider == .qwenOmniRealtime {
                stopRealtimeMediaPumps()
                if snapshot.isRunning {
                    hasPausedSessionToResume = true
                    await realtimeController.pause()
                }
            } else {
                if snapshot.isRunning {
                    hasPausedSessionToResume = true
                    await runtime.pause()
                }
                voiceDirector.deactivateStudioAudioSession()
            }
        } else {
            guard !isSceneActive else { return }
            isSceneActive = true
            let useRealtime = (activeSessionProvider ?? settings.agentBrainProvider) == .qwenOmniRealtime
            bridge.enterStudioSession(useRealtimeAudio: useRealtime)
            syncScreenSoftboxBrightness(mode: snapshot.studioLightMode, intensity: snapshot.studioLightIntensity)
            scheduleBlindRearDimTimerIfNeeded()
        }
    }

    public func handleModalSheetChanged(isPresented: Bool) async {
        guard isStudioModeActive else { return }
        if isPresented {
            restoreScreenBrightnessIfNeeded()
            if snapshot.isRunning {
                await togglePauseResume()
            } else if activeSessionProvider == .qwenOmniRealtime {
                stopRealtimeMediaPumps()
            }
        } else {
            syncScreenSoftboxBrightness(mode: snapshot.studioLightMode, intensity: snapshot.studioLightIntensity)
        }
    }

    // MARK: - Session Actions (Foolproof 1-Tap Launch, Instant Hero Capture & Zero-Leak Summary)

    /// Selects `拍自己` / `帮人拍` on the idle screen and immediately flips to the matching lens
    /// (`拍自己` -> front camera so the user sees themselves; `帮人拍` -> rear camera).
    /// Power users can still manually tap the top-right flip button afterward without clobbering intent.
    public func selectIdleShootIntent(_ intent: IdleShootIntent) async {
        noteUserInteraction()
        idleShootIntent = intent
        let desiredRear = (intent == .partner)
        if isRearCamera != desiredRear {
            await flipCamera()
        }
    }

    /// Foolproof 1-tap start respecting the user's selected `拍自己 | 帮人拍` pill (and auto-lens default)
    /// so desk-propped front selfies NEVER misclassify as `.handheldPhotographer` (`VETO-5`).
    public func startSelectedIdleShoot() async {
        let resolvedRole: ShootingRole
        let goal: String
        switch idleShootIntent {
        case .solo:
            resolvedRole = snapshot.actuatorMode.isGimbalConnected ? .soloGimbal : .soloPropped
            goal = "拍我自己，帮我调好光线和胶片质感，直接抓拍最自然好看的瞬间"
        case .partner:
            resolvedRole = .handheldPhotographer
            goal = "我拿着手机帮对方拍，请看画面快速调好参数并指挥我构图抓拍"
        }
        await startShoot(goal: goal, roleOverride: resolvedRole)
    }

    public func startShoot(
        goal: String?,
        roleOverride: ShootingRole? = nil,
        preserveSessionState: Bool = false
    ) async {
        let provider = settings.agentBrainProvider
        if provider == .qwenOmniRealtime {
            guard settings.hasQwenRealtimeCredentials else {
                showMissingKeyAlert = true
                return
            }
        } else {
            guard settings.hasConfiguredAIKey else {
                showMissingKeyAlert = true
                return
            }
        }

        showMissingKeyAlert = false
        bargeInTask?.cancel()
        stopRealtimeMediaPumps()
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

        bridge.roleOverride = roleOverride
        bridge.environmentPolicy = environmentPolicy
        let previousProvider = activeSessionProvider
        activeSessionProvider = provider

        if provider == .qwenOmniRealtime {
            if previousProvider == .deepseekFlash {
                await runtime.stop()
            }
            bridge.enterStudioSession(useRealtimeAudio: true)
            bridge.refreshThermalProfileForCurrentLens()
            await startQwenRealtimeShoot(goal: goal, preserveSessionState: preserveSessionState)
        } else {
            if previousProvider == .qwenOmniRealtime {
                await realtimeController.stop()
            }
            await settings.syncClient(deepSeekClient)
            bridge.enterStudioSession(useRealtimeAudio: false)
            bridge.refreshThermalProfileForCurrentLens()
            await runtime.startSession(initialGoal: goal)
        }
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func togglePauseResume() async {
        noteUserInteraction()
        if snapshot.isRunning {
            bargeInTask?.cancel()
            isListeningForBargeIn = false
            if activeSessionProvider == .qwenOmniRealtime {
                stopRealtimeMediaPumps()
                await realtimeController.pause()
            } else {
                await runtime.pause()
            }
            hasPausedSessionToResume = true
        } else if snapshot.phase == .paused {
            await resumePausedSession()
        }
    }

    public func resumePausedSession() async {
        noteUserInteraction()
        hasPausedSessionToResume = false
        if activeSessionProvider == .qwenOmniRealtime {
            let stillConnected = await realtimeController.isConnected
            if stillConnected {
                bridge.enterStudioSession(useRealtimeAudio: true)
                do {
                    realtimeAudio.suppressLoudspeakerOutput = (environmentPolicy == .publicSpace)
                    try await realtimeAudio.start()
                    let resumed = await realtimeController.resume()
                    if resumed {
                        startRealtimeAudioUploadPump()
                        startRealtimeVideoPump(intervalSeconds: max(settings.makeQwenRealtimeConfiguration().videoFrameIntervalSeconds, 2.0))
                    } else {
                        stopRealtimeMediaPumps()
                        await startShoot(goal: "继续刚才的拍摄", roleOverride: bridge.roleOverride, preserveSessionState: true)
                    }
                } catch {
                    stopRealtimeMediaPumps()
                    let friendly = (error as? LocalizedError)?.errorDescription ?? "恢复实时语音失败，请重试。"
                    var next = snapshot
                    next.phase = .error(friendly)
                    next.latestSubtitle = friendly
                    snapshot = next
                }
            } else {
                await startShoot(goal: "继续刚才的拍摄", roleOverride: bridge.roleOverride, preserveSessionState: true)
            }
        } else {
            bridge.enterStudioSession(useRealtimeAudio: false)
            await runtime.resume()
        }
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func toggleMicMute() {
        noteUserInteraction()
        guard activeSessionProvider == .qwenOmniRealtime else { return }
        realtimeAudio.isMuted.toggle()
        if !realtimeAudio.isMuted {
            realtimeAudio.flushPlayback()
        }
    }

    /// Deterministic Hero Shutter (`拍一张` — `VETO-2`): fires physical shutter immediately via
    /// `QwenRealtimeSessionController.triggerInstantCapture()` + Vision Critic so tapping NEVER feels dead!
    public func triggerHeroCapture() async {
        noteUserInteraction()
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        if activeSessionProvider == .qwenOmniRealtime {
            if snapshot.phase == .paused || !isRealtimeConnected {
                await resumePausedSession()
                guard isRealtimeConnected else { return }
            }
            realtimeAudio.flushPlayback()
            await realtimeController.triggerInstantCapture()
        } else {
            await sendQuickUtterance("我摆好了，立刻抓拍一张！")
        }
    }

    /// Opens the Summary Gallery while IMMEDIATELY pausing live mic/speaker audio (`VETO-2`).
    public func openSummarySafely() async {
        noteUserInteraction()
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        stopRealtimeMediaPumps()
        restoreScreenBrightnessIfNeeded()
        if snapshot.isRunning {
            hasPausedSessionToResume = true
            if activeSessionProvider == .qwenOmniRealtime {
                await realtimeController.pause()
            } else {
                await runtime.pause()
            }
        }
        isSummaryPresented = true
    }

    /// 1-Tap `收工 (N)` during active shoot (`VETO-2`): cleanly stops live audio/mic and opens Summary
    /// with all captured shots intact (or resets to idle if 0 shots were taken).
    public func wrapUpAndOpenSummary() async {
        noteUserInteraction()
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        stopRealtimeMediaPumps()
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

        // Clear activeSessionProvider BEFORE stop() so onConnectionStateChanged(false) never sets hasPausedSessionToResume!
        activeSessionProvider = nil
        await realtimeController.stop()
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

    public func triggerBargeInVoice() {
        noteUserInteraction()
        if activeSessionProvider == .qwenOmniRealtime {
            realtimeAudio.flushPlayback()
            if realtimeAudio.isMuted {
                realtimeAudio.isMuted = false
            }
            Task { await self.realtimeController.cancelActiveResponse() }
            return
        }

        bargeInTask?.cancel()
        voiceDirector.interrupt()

        bargeInTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if self.snapshot.isRunning {
                await self.runtime.pause()
                self.hasPausedSessionToResume = true
            }
            guard !Task.isCancelled else { return }

            self.isListeningForBargeIn = true
            defer { self.isListeningForBargeIn = false }

            let result = await self.voiceDirector.listenForReply(
                maxSeconds: 8.0,
                silenceEndpointSeconds: 1.2,
                playChime: true
            )
            guard !Task.isCancelled else { return }
            if let text = result.text, !text.isEmpty {
                self.hasPausedSessionToResume = false
                await self.runtime.injectUserUtterance(text)
            }
        }
    }

    public func sendQuickUtterance(_ text: String) async {
        noteUserInteraction()
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        if activeSessionProvider == .qwenOmniRealtime {
            if snapshot.phase == .paused || !isRealtimeConnected {
                let wasConnected = await realtimeController.isConnected
                await resumePausedSession()
                guard wasConnected, isRealtimeConnected else { return }
            }
            realtimeAudio.flushPlayback()
            await realtimeController.sendQuickText(text)
        } else {
            if snapshot.phase == .paused {
                await resumePausedSession()
            }
            await runtime.injectUserUtterance(text)
        }
    }

    public func continueRetake(instruction: String? = nil) async {
        noteUserInteraction()
        isSummaryPresented = false
        hasPausedSessionToResume = false
        if activeSessionProvider == .qwenOmniRealtime || settings.agentBrainProvider == .qwenOmniRealtime {
            let prompt = (instruction?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
                ? instruction
                : "我们再来补拍几张更好看的！"
            await startShoot(goal: prompt, roleOverride: bridge.roleOverride, preserveSessionState: true)
        } else {
            bridge.enterStudioSession(useRealtimeAudio: false)
            await runtime.continueRetake(instruction: instruction)
            scheduleBlindRearDimTimerIfNeeded()
        }
    }

    public func finishAndResetToIdle() async {
        noteUserInteraction()
        isSummaryPresented = false
        hasPausedSessionToResume = false
        stopRealtimeMediaPumps()
        restoreScreenBrightnessIfNeeded()
        toolToastTask?.cancel()
        capturePopTask?.cancel()
        visibleToolToast = nil
        recentCapturePopShot = nil
        lastDisplayedToolToast = nil
        activeSessionProvider = nil
        previousCapturedCount = 0
        await realtimeController.stop()
        await runtime.stop()
        bridge.clearSessionShotCache()
        await refreshIdleHardwareContext()
    }

    public func flipCamera() async {
        noteUserInteraction()
        await bridge.flipCameraForUser()
        if activeSessionProvider == .qwenOmniRealtime && isRealtimeConnected {
            await realtimeController.notifyCameraContextChanged()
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
