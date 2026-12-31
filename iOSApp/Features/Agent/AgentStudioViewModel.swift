import AVFoundation
import Combine
import FuguangCore
import SwiftUI
@preconcurrency import UIKit

// MARK: - Studio ViewModel (Parent-Owned — Survives Darkroom Visits & Background Pauses!)

/// Lightweight `@MainActor` coordinator binding BOTH `QwenRealtimeSessionController` + `RealtimeAudioEngine`
/// (V5.1 default full-duplex audio+video+tools) AND `FuguangAgentRuntime` (DeepSeek fallback) over the shared
/// `FuguangAgentHardwareBridge` without owning a duplicate `AVCaptureSession`.
@MainActor
public final class AgentStudioViewModel: ObservableObject {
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
    @Published public internal(set) var isRealtimeConnected: Bool = false
    @Published public private(set) var isMicMuted: Bool = false
    @Published public internal(set) var shutterFlashOpacity: Double = 0.0
    @Published public var environmentPolicy: EnvironmentPolicy = .privateStudio {
        didSet {
            bridge.environmentPolicy = environmentPolicy
            realtimeAudio.suppressLoudspeakerOutput = (environmentPolicy == .publicSpace)
            var next = snapshot
            next.environmentPolicy = environmentPolicy
            snapshot = next
        }
    }
    @Published public var isSummaryPresented: Bool = false
    @Published public var isPlanSheetExpanded: Bool = false
    @Published public var isListeningForBargeIn: Bool = false
    @Published public var isBlindRearDimmed: Bool = false
    @Published public var showDockKitNFCTip: Bool = false
    @Published public var hasPausedSessionToResume: Bool = false
    @Published public var showMissingKeyAlert: Bool = false

    public var isUsingQwenRealtime: Bool {
        (activeSessionProvider ?? settings.agentBrainProvider) == .qwenOmniRealtime
    }

    public var hasActiveProviderCredentials: Bool {
        if settings.agentBrainProvider == .qwenOmniRealtime {
            return settings.hasQwenRealtimeCredentials
        }
        return settings.hasAPIKey
    }

    internal var isStudioModeActive: Bool = false
    internal var isSceneActive: Bool = true
    internal var activeSessionProvider: AgentBrainProvider?
    private var previousPhase: AgentSessionPhase = .idle
    private var previousCapturedCount: Int = 0
    internal var savedScreenBrightness: CGFloat?
    private var blindRearDimTask: Task<Void, Never>?
    private var bargeInTask: Task<Void, Never>?
    private var dockKitTipTask: Task<Void, Never>?
    internal var shutterFlashTask: Task<Void, Never>?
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
        dockKitTipTask?.cancel()
        shutterFlashTask?.cancel()
        stopRealtimeMediaPumps()
        restoreScreenBrightnessIfNeeded()
        isListeningForBargeIn = false
        isPlanSheetExpanded = false
        isSummaryPresented = false
        isBlindRearDimmed = false
        hasPausedSessionToResume = false
        showDockKitNFCTip = false
        activeSessionProvider = nil
        await realtimeController.stop()
        await runtime.stop()
        await bridge.exitStudioSession()
        await refreshIdleHardwareContext()
    }

    public func handleScenePhaseChanged(_ phase: ScenePhase) async {
        guard isStudioModeActive else { return }
        if phase != .active {
            // Deduplicate `.inactive` -> `.background` transitions so teardown runs strictly once!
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

    /// Pauses live audio/video cleanly when Settings or another modal sheet opens so testConnection never collides.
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

    // MARK: - Session Actions (Dual-Brain: Qwen-Omni Realtime & DeepSeek Fallback)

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
            guard settings.hasAPIKey else {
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

    /// 1-tap escape hatch for silent obedience & quiet cafés: attaches fresh frame and nudges immediate shutter/advance.
    public func sendReadyAndShoot() async {
        await sendQuickUtterance("我摆好了，直接拍吧！")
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
        activeSessionProvider = nil
        previousCapturedCount = 0
        await realtimeController.stop()
        await runtime.stop()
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

    public func setPreferredLens(rear: Bool) async {
        noteUserInteraction()
        let desired: AVCaptureDevice.Position = rear ? .back : .front
        guard cameraEngine.cameraPosition != desired else { return }
        await flipCamera()
    }

    public func toggleDockKitTipIfUndocked() {
        noteUserInteraction()
        guard !snapshot.actuatorMode.isGimbalConnected else { return }
        withAnimation(.snappy(duration: 0.2)) {
            showDockKitNFCTip.toggle()
        }
        dockKitTipTask?.cancel()
        if showDockKitNFCTip {
            dockKitTipTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 4_500_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.2)) {
                    self?.showDockKitNFCTip = false
                }
            }
        }
    }

    public func noteUserInteraction() {
        if isBlindRearDimmed {
            withAnimation(.easeOut(duration: 0.2)) {
                isBlindRearDimmed = false
            }
        }
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func makeDarkroomInput(for shot: CapturedAgentShot) async -> DarkroomSessionInput? {
        if let localID = shot.phAssetLocalID, !localID.isEmpty {
            if let loaded = try? await photoExporter.loadAssetForDarkroom(localIdentifier: localID) {
                let existing = persistenceStore.fetchProject(phAssetLocalID: localID)
                var input = DarkroomSessionInput.fromLoadedAsset(loaded, existingProject: existing)
                if input.initialRecipe.isIdentity && !shot.recipe.isIdentity {
                    input = DarkroomSessionInput(
                        phAssetLocalID: loaded.phAssetLocalID,
                        imageData: loaded.imageData,
                        isRAW: loaded.isRAW,
                        isProRAW: loaded.isRAW,
                        initialRecipe: shot.recipe
                    )
                }
                return input
            }
        }
        if let data = shot.thumbnailData, !data.isEmpty {
            return DarkroomSessionInput(
                phAssetLocalID: shot.phAssetLocalID,
                imageData: data,
                isRAW: false,
                isProRAW: false,
                initialRecipe: shot.recipe
            )
        }
        return nil
    }

    // MARK: - Internal Helpers (Snapshot Sync, Softbox Brightness, Shutter Flash)

    private func applyRuntimeSnapshot(_ updated: AgentSessionSnapshot) {
        let oldPhase = previousPhase
        let oldCount = previousCapturedCount
        previousPhase = updated.phase
        previousCapturedCount = updated.capturedCount
        snapshot = updated

        syncScreenSoftboxBrightness(mode: updated.studioLightMode, intensity: updated.studioLightIntensity)

        if updated.capturedCount > oldCount && isStudioModeActive {
            triggerAgentShutterFlash()
        }

        if updated.phase == .capturing || updated.phase == .movingCamera {
            if isPlanSheetExpanded {
                withAnimation(.easeOut(duration: 0.16)) {
                    isPlanSheetExpanded = false
                }
            }
        }

        if updated.phase == .finished && oldPhase != .finished && isStudioModeActive {
            stopRealtimeMediaPumps()
            restoreScreenBrightnessIfNeeded()
            isBlindRearDimmed = false
            isSummaryPresented = true
        }

        if activeSessionProvider == .qwenOmniRealtime {
            if updated.phase.isError {
                stopRealtimeMediaPumps()
            } else if updated.phase == .paused && !isRealtimeConnected {
                stopRealtimeMediaPumps()
                hasPausedSessionToResume = true
            }
        }

        if !updated.isRunning {
            blindRearDimTask?.cancel()
            isBlindRearDimmed = false
        } else if !oldPhase.isRunning {
            scheduleBlindRearDimTimerIfNeeded()
        }
    }

    private func refreshIdleHardwareContext() async {
        let ctx = await bridge.currentShootingContext()
        isRearCamera = ctx.3
        var next = snapshot
        next.actuatorMode = ctx.0
        next.shootingRole = ctx.1
        next.environmentPolicy = ctx.2
        next.isRearCameraBlindMode = ctx.3 && (ctx.1 == .soloGimbal || ctx.1 == .soloPropped)
        snapshot = next
    }

    private func scheduleBlindRearDimTimerIfNeeded() {
        blindRearDimTask?.cancel()
        guard isStudioModeActive,
              snapshot.isRunning,
              snapshot.isRearCameraBlindMode else {
            isBlindRearDimmed = false
            return
        }
        blindRearDimTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 45_000_000_000)
            guard !Task.isCancelled, let self else { return }
            guard self.isStudioModeActive,
                  self.snapshot.isRunning,
                  self.snapshot.isRearCameraBlindMode else { return }
            withAnimation(.easeInOut(duration: 0.35)) {
                self.isBlindRearDimmed = true
            }
        }
    }
}
