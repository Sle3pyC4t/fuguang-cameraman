import AVFoundation
import Combine
import FuguangCore
import SwiftUI
@preconcurrency import UIKit

// MARK: - Studio ViewModel (Parent-Owned — Survives Darkroom Visits & Background Pauses!)

/// Lightweight `@MainActor` coordinator binding `FuguangAgentRuntime` + `FuguangAgentHardwareBridge`
/// to `AgentStudioView` without owning a duplicate `AVCaptureSession`.
@MainActor
public final class AgentStudioViewModel: ObservableObject {
    public let cameraEngine: CameraEngine
    public let dockKit: DockKitGimbalController
    public let voiceDirector: FuguangVoiceDirector
    public let bridge: FuguangAgentHardwareBridge
    public let runtime: FuguangAgentRuntime
    public let settings: AppSettings
    public let deepSeekClient: DeepSeekClient
    public let photoExporter: PhotoExportActor
    public let persistenceStore: FuguangPersistenceStore

    @Published public private(set) var snapshot: AgentSessionSnapshot = .idle()
    @Published public private(set) var isRearCamera: Bool = true
    @Published public var environmentPolicy: EnvironmentPolicy = .privateStudio {
        didSet {
            bridge.environmentPolicy = environmentPolicy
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

    private var isStudioModeActive: Bool = false
    private var previousPhase: AgentSessionPhase = .idle
    private var blindRearDimTask: Task<Void, Never>?
    private var bargeInTask: Task<Void, Never>?
    private var dockKitTipTask: Task<Void, Never>?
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
    }

    // MARK: - Studio Mode Entry / Exit / ScenePhase

    public func enterStudioMode() async {
        guard !isStudioModeActive else { return }
        isStudioModeActive = true
        bridge.environmentPolicy = environmentPolicy
        bridge.enterStudioSession()
        await refreshIdleHardwareContext()
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func exitStudioMode() async {
        guard isStudioModeActive else { return }
        isStudioModeActive = false
        blindRearDimTask?.cancel()
        bargeInTask?.cancel()
        dockKitTipTask?.cancel()
        isListeningForBargeIn = false
        isPlanSheetExpanded = false
        isSummaryPresented = false
        isBlindRearDimmed = false
        hasPausedSessionToResume = false
        showDockKitNFCTip = false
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
            if snapshot.isRunning {
                hasPausedSessionToResume = true
                await runtime.pause()
            }
            voiceDirector.deactivateStudioAudioSession()
        } else {
            bridge.enterStudioSession()
            scheduleBlindRearDimTimerIfNeeded()
        }
    }

    // MARK: - Session Actions

    public func startShoot(goal: String?, roleOverride: ShootingRole? = nil) async {
        guard settings.hasAPIKey else {
            showMissingKeyAlert = true
            return
        }
        await settings.syncClient(deepSeekClient)
        bargeInTask?.cancel()
        isListeningForBargeIn = false
        isPlanSheetExpanded = false
        isSummaryPresented = false
        hasPausedSessionToResume = false
        isBlindRearDimmed = false

        bridge.roleOverride = roleOverride
        bridge.environmentPolicy = environmentPolicy
        bridge.enterStudioSession()
        bridge.refreshThermalProfileForCurrentLens()

        await runtime.startSession(initialGoal: goal)
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func togglePauseResume() async {
        noteUserInteraction()
        if snapshot.isRunning {
            bargeInTask?.cancel()
            isListeningForBargeIn = false
            await runtime.pause()
            hasPausedSessionToResume = true
        } else if snapshot.phase == .paused {
            hasPausedSessionToResume = false
            bridge.enterStudioSession()
            await runtime.resume()
            scheduleBlindRearDimTimerIfNeeded()
        }
    }

    public func resumePausedSession() async {
        noteUserInteraction()
        hasPausedSessionToResume = false
        bridge.enterStudioSession()
        await runtime.resume()
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func triggerBargeInVoice() {
        noteUserInteraction()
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
        await runtime.injectUserUtterance(text)
    }

    public func continueRetake(instruction: String? = nil) async {
        noteUserInteraction()
        isSummaryPresented = false
        hasPausedSessionToResume = false
        bridge.enterStudioSession()
        await runtime.continueRetake(instruction: instruction)
        scheduleBlindRearDimTimerIfNeeded()
    }

    public func finishAndResetToIdle() async {
        noteUserInteraction()
        isSummaryPresented = false
        hasPausedSessionToResume = false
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

        // Auto-open wrap gallery when the Agent finishes the shoot
        if updated.phase == .finished && oldPhase != .finished && isStudioModeActive {
            isBlindRearDimmed = false
            isSummaryPresented = true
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
