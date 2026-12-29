import AVFoundation
import Combine
import FuguangCore
import SwiftUI
@preconcurrency import UIKit

// MARK: - Studio ViewModel (Parent-Owned — Survives Darkroom Visits & Background Pauses!)

/// Lightweight `@MainActor` coordinator binding BOTH `QwenRealtimeSessionController` + `RealtimeAudioEngine`
/// (V5.0 default full-duplex audio+video+tools) AND `FuguangAgentRuntime` (DeepSeek fallback) over the shared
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

    @Published public private(set) var snapshot: AgentSessionSnapshot = .idle()
    @Published public private(set) var isRearCamera: Bool = true
    @Published public private(set) var isRealtimeConnected: Bool = false
    @Published public private(set) var isMicMuted: Bool = false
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

    private var isStudioModeActive: Bool = false
    private var activeSessionProvider: AgentBrainProvider?
    private var previousPhase: AgentSessionPhase = .idle
    private var blindRearDimTask: Task<Void, Never>?
    private var bargeInTask: Task<Void, Never>?
    private var dockKitTipTask: Task<Void, Never>?
    private var realtimeVideoPumpTask: Task<Void, Never>?
    private var realtimeAudioUploadTask: Task<Void, Never>?
    private var realtimeAudioContinuation: AsyncStream<Data>.Continuation?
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

        // Reflect DockKit connect/disconnect live in idle state without polling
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

        // Track cameraPosition alone (0Hz idle — avoids 4Hz CameraEngine.telemetry SwiftUI redraws!)
        cameraEngine.$cameraPosition
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] pos in
                self?.isRearCamera = (pos == .back)
            }
            .store(in: &cancellables)

        // Mirror RealtimeAudioEngine mute state only (0Hz idle — 15Hz micAudioLevel lives in RealtimeMicLevelLeaf!)
        realtimeAudio.$isMuted
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] muted in
                self?.isMicMuted = muted
            }
            .store(in: &cancellables)
    }

    private func configureRealtimeCallbacks() async {
        let callbacks = QwenRealtimeCallbacks(
            onAudioDelta: { [weak self] pcm24k in
                await MainActor.run { [weak self] in
                    self?.realtimeAudio.enqueuePlaybackPCM16_24kHz(pcm24k)
                }
            },
            onBargeInFlushAudio: { [weak self] in
                await MainActor.run { [weak self] in
                    self?.realtimeAudio.flushPlayback()
                }
            },
            onConnectionStateChanged: { [weak self] connected in
                await MainActor.run { [weak self] in
                    self?.isRealtimeConnected = connected
                }
            }
        )
        await realtimeController.setCallbacks(callbacks)
    }

    // MARK: - Studio Mode Entry / Exit / ScenePhase

    public func enterStudioMode() async {
        guard !isStudioModeActive else { return }
        isStudioModeActive = true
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
        stopRealtimeMediaPumps()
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
            blindRearDimTask?.cancel()
            bargeInTask?.cancel()
            isListeningForBargeIn = false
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
            let useRealtime = (activeSessionProvider ?? settings.agentBrainProvider) == .qwenOmniRealtime
            bridge.enterStudioSession(useRealtimeAudio: useRealtime)
            scheduleBlindRearDimTimerIfNeeded()
        }
    }

    // MARK: - Session Actions (Dual-Brain: Qwen-Omni Realtime & DeepSeek Fallback)

    public func startShoot(goal: String?, roleOverride: ShootingRole? = nil) async {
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

        bridge.roleOverride = roleOverride
        bridge.environmentPolicy = environmentPolicy
        activeSessionProvider = provider

        if provider == .qwenOmniRealtime {
            await runtime.stop()
            bridge.enterStudioSession(useRealtimeAudio: true)
            bridge.refreshThermalProfileForCurrentLens()
            await startQwenRealtimeShoot(goal: goal)
        } else {
            await realtimeController.stop()
            await settings.syncClient(deepSeekClient)
            bridge.enterStudioSession(useRealtimeAudio: false)
            bridge.refreshThermalProfileForCurrentLens()
            await runtime.startSession(initialGoal: goal)
        }
        scheduleBlindRearDimTimerIfNeeded()
    }

    private func startQwenRealtimeShoot(goal: String?) async {
        await configureRealtimeCallbacks()
        let config = settings.makeQwenRealtimeConfiguration()
        let key = settings.qwenAPIKey

        do {
            realtimeAudio.isMuted = false
            realtimeAudio.suppressLoudspeakerOutput = (environmentPolicy == .publicSpace)
            try await realtimeAudio.start()
            startRealtimeAudioUploadPump()
            try await realtimeController.startSession(
                configuration: config,
                apiKey: key,
                initialGoal: goal
            )
            startRealtimeVideoPump(intervalSeconds: config.videoFrameIntervalSeconds)
        } catch {
            stopRealtimeMediaPumps()
            await realtimeController.stop()
            let friendly = (error as? LocalizedError)?.errorDescription ?? "启动通义实时摄影师失败，请稍后重试。"
            var next = snapshot
            next.phase = .error(friendly)
            next.latestSubtitle = friendly
            snapshot = next
            FuguangLog.error("AgentStudioViewModel Qwen Realtime launch failed", error: error, category: .agent)
        }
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
                    try await realtimeAudio.start()
                    startRealtimeAudioUploadPump()
                    await realtimeController.resume()
                    startRealtimeVideoPump(intervalSeconds: settings.makeQwenRealtimeConfiguration().videoFrameIntervalSeconds)
                } catch {
                    stopRealtimeMediaPumps()
                    let friendly = (error as? LocalizedError)?.errorDescription ?? "恢复实时语音失败，请重试。"
                    var next = snapshot
                    next.phase = .error(friendly)
                    next.latestSubtitle = friendly
                    snapshot = next
                }
            } else {
                await startShoot(goal: "继续刚才的拍摄", roleOverride: bridge.roleOverride)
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

    public func triggerBargeInVoice() {
        noteUserInteraction()
        if activeSessionProvider == .qwenOmniRealtime {
            // Full-duplex hardware AEC barge-in: immediately flush speaker playback and open mic!
            realtimeAudio.flushPlayback()
            if realtimeAudio.isMuted {
                realtimeAudio.isMuted = false
            }
            return
        }

        bargeInTask?.cancel()
        voiceDirector.interrupt()

        bargeInTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Pause runtime BEFORE opening mic so runLoop cannot advance and hijack TTS/mic mid-sentence!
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
            realtimeAudio.flushPlayback()
            await realtimeController.sendQuickText(text)
        } else {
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
            await startShoot(goal: prompt, roleOverride: bridge.roleOverride)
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
        activeSessionProvider = nil
        await realtimeController.stop()
        await runtime.stop()
        await refreshIdleHardwareContext()
    }

    public func flipCamera() async {
        noteUserInteraction()
        await bridge.flipCameraForUser()
        await refreshIdleHardwareContext()
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func setPreferredLens(rear: Bool) async {
        noteUserInteraction()
        let desired: AVCaptureDevice.Position = rear ? .back : .front
        guard cameraEngine.cameraPosition != desired else { return }
        await bridge.flipCameraForUser()
        await refreshIdleHardwareContext()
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

    // MARK: - Realtime Media Pumps (FIFO 16kHz Audio + 1 FPS JPEG Video)

    private func startRealtimeAudioUploadPump() {
        realtimeAudioContinuation?.finish()
        realtimeAudioUploadTask?.cancel()

        let stream = AsyncStream<Data>(bufferingPolicy: .bufferingNewest(8)) { continuation in
            self.realtimeAudioContinuation = continuation
            self.realtimeAudio.onCapturedPCM16Chunk = { chunk in
                continuation.yield(chunk)
            }
        }

        let controller = self.realtimeController
        realtimeAudioUploadTask = Task.detached(priority: .userInitiated) {
            for await pcmChunk in stream {
                if Task.isCancelled { break }
                _ = await controller.sendAudioPCM16(pcmChunk)
            }
        }
    }

    private func startRealtimeVideoPump(intervalSeconds: Double) {
        realtimeVideoPumpTask?.cancel()
        let clampedInterval = min(max(intervalSeconds, 0.5), 5.0)
        let sleepNanos = UInt64(clampedInterval * 1_000_000_000)

        realtimeVideoPumpTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: sleepNanos)
                guard !Task.isCancelled, let self else { break }
                guard self.isStudioModeActive,
                      self.activeSessionProvider == .qwenOmniRealtime,
                      self.snapshot.isRunning else {
                    continue
                }
                if self.snapshot.phase == .capturing { continue }
                if let jpeg = await self.bridge.captureRealtimeVideoFrameJPEG() {
                    _ = await self.realtimeController.sendVideoFrameJPEG(jpeg)
                }
            }
        }
    }

    private func stopRealtimeMediaPumps() {
        realtimeAudio.onCapturedPCM16Chunk = nil
        realtimeAudioContinuation?.finish()
        realtimeAudioContinuation = nil
        realtimeAudioUploadTask?.cancel()
        realtimeAudioUploadTask = nil
        realtimeVideoPumpTask?.cancel()
        realtimeVideoPumpTask = nil
        realtimeAudio.stop()
    }

    // MARK: - Internal Helpers

    private func applyRuntimeSnapshot(_ updated: AgentSessionSnapshot) {
        let oldPhase = previousPhase
        previousPhase = updated.phase
        snapshot = updated

        // Auto-collapse checklist overlay during active camera moves or shutter capture
        if updated.phase == .capturing || updated.phase == .movingCamera {
            if isPlanSheetExpanded {
                withAnimation(.easeOut(duration: 0.16)) {
                    isPlanSheetExpanded = false
                }
            }
        }

        // Auto-open wrap gallery & silence live mic when the Agent finishes the shoot
        if updated.phase == .finished && oldPhase != .finished && isStudioModeActive {
            stopRealtimeMediaPumps()
            isBlindRearDimmed = false
            isSummaryPresented = true
        }

        if updated.phase.isError && activeSessionProvider == .qwenOmniRealtime {
            stopRealtimeMediaPumps()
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
