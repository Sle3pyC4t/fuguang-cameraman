import Foundation
import FuguangCore
import SwiftUI
@preconcurrency import UIKit

extension AgentStudioViewModel {

    // MARK: - Realtime Callbacks & Session Startup

    internal func configureRealtimeCallbacks() async {
        let callbacks = QwenRealtimeCallbacks(
            onAudioDelta: { [weak self] pcm24k in
                await MainActor.run { [weak self] in
                    self?.realtimeAudio.enqueuePlaybackPCM16_24kHz(pcm24k) ?? false
                }
            },
            onBargeInFlushAudio: { [weak self] in
                await MainActor.run { [weak self] in
                    self?.realtimeAudio.flushPlayback()
                }
            },
            onConnectionStateChanged: { [weak self] connected in
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.isRealtimeConnected = connected
                    if !connected && self.activeSessionProvider == .qwenOmniRealtime {
                        self.stopRealtimeMediaPumps()
                        if self.snapshot.phase != .idle && self.snapshot.phase != .finished {
                            self.hasPausedSessionToResume = true
                        }
                    }
                }
            }
        )
        await realtimeController.setCallbacks(callbacks)
    }

    internal func startQwenRealtimeShoot(goal: String?, preserveSessionState: Bool) async {
        await configureRealtimeCallbacks()
        let config = settings.makeQwenRealtimeConfiguration()
        let key = settings.qwenAPIKey

        do {
            realtimeAudio.isMuted = false
            realtimeAudio.isCaptureGated = false
            realtimeAudio.suppressLoudspeakerOutput = (environmentPolicy == .publicSpace)
            try await realtimeAudio.start()
            // Handshake + Turn 1 seed BEFORE starting mic upload pump so pre-connect tap clicks never trigger false barge-in!
            try await realtimeController.startSession(
                configuration: config,
                apiKey: key,
                initialGoal: goal,
                preserveSessionState: preserveSessionState
            )
            startRealtimeAudioUploadPump()
            startRealtimeVideoPump(intervalSeconds: max(config.videoFrameIntervalSeconds, 2.0))
        } catch {
            stopRealtimeMediaPumps()
            await realtimeController.stop()
            let friendly = (error as? LocalizedError)?.errorDescription ?? "启动实时摄影师失败，请稍后重试。"
            var next = snapshot
            next.phase = .error(friendly)
            next.latestSubtitle = friendly
            snapshot = next
            FuguangLog.error("AgentStudioViewModel Qwen Realtime launch failed", error: error, category: .agent)
        }
    }

    // MARK: - Realtime Media Pumps (FIFO 16kHz Audio + Throttled 0.5 FPS Video)

    internal func startRealtimeAudioUploadPump() {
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

    internal func startRealtimeVideoPump(intervalSeconds: Double) {
        realtimeVideoPumpTask?.cancel()
        let clampedInterval = min(max(intervalSeconds, 2.0), 5.0)
        let sleepNanos = UInt64(clampedInterval * 1_000_000_000)

        realtimeVideoPumpTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: sleepNanos)
                guard !Task.isCancelled, let self else { break }
                guard self.isStudioModeActive,
                      self.activeSessionProvider == .qwenOmniRealtime,
                      self.isRealtimeConnected,
                      self.snapshot.isRunning,
                      !self.realtimeAudio.isPlayingRemoteAudio else {
                    continue
                }
                switch self.snapshot.phase {
                case .speaking, .capturing, .movingCamera, .scanning:
                    continue
                default:
                    break
                }
                if let jpeg = await self.bridge.captureRealtimeVideoFrameJPEG() {
                    _ = await self.realtimeController.sendVideoFrameJPEG(jpeg)
                }
            }
        }
    }

    internal func stopRealtimeMediaPumps() {
        realtimeAudio.onCapturedPCM16Chunk = nil
        realtimeAudio.isCaptureGated = false
        realtimeAudioContinuation?.finish()
        realtimeAudioContinuation = nil
        realtimeAudioUploadTask?.cancel()
        realtimeAudioUploadTask = nil
        realtimeVideoPumpTask?.cancel()
        realtimeVideoPumpTask = nil
        realtimeAudio.stop()
    }

    // MARK: - Snapshot Synchronization, Black-Curtain Shutter Blink, Tool Toast & Polaroid Pop-In

    internal func applyRuntimeSnapshot(_ updated: AgentSessionSnapshot) {
        let oldPhase = previousPhase
        let oldCount = previousCapturedCount
        previousPhase = updated.phase
        previousCapturedCount = updated.capturedCount
        snapshot = updated

        syncScreenSoftboxBrightness(mode: updated.studioLightMode, intensity: updated.studioLightIntensity)

        if let toast = updated.activeToolToast?.trimmingCharacters(in: .whitespacesAndNewlines),
           !toast.isEmpty,
           toast != lastDisplayedToolToast {
            lastDisplayedToolToast = toast
            presentLiveToolToast(toast)
        }

        if updated.capturedCount > oldCount && isStudioModeActive {
            triggerAgentShutterFlash()
            if let latest = updated.capturedShots.last {
                presentPolaroidCapturePop(latest)
            }
        } else if let popped = recentCapturePopShot,
                  let refreshed = updated.capturedShots.first(where: { $0.shotID == popped.shotID }),
                  (refreshed.verdictReason != popped.verdictReason || refreshed.criticScore != popped.criticScore || refreshed.verdictPassed != popped.verdictPassed) {
            // Live-update the Polaroid pop-in once Vision Critic verdict returns!
            presentPolaroidCapturePop(refreshed)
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

    internal func refreshIdleHardwareContext() async {
        let ctx = await bridge.currentShootingContext()
        var next = snapshot
        next.actuatorMode = ctx.actuator
        next.shootingRole = ctx.role
        next.environmentPolicy = ctx.policy
        next.isRearCameraBlindMode = ctx.isRearCamera && (ctx.role == .soloGimbal || ctx.role == .soloPropped)
        snapshot = next
    }

    internal func scheduleBlindRearDimTimerIfNeeded() {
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

    /// Apple-Camera-style 90ms pure-black curtain shutter blink (100% legible over white walls AND dark rooms).
    internal func triggerAgentShutterFlash() {
        shutterFlashTask?.cancel()
        if settings.enableHaptics {
            FuguangHapticsEngine.shared.playShutterMechanicalRelease()
        }
        shutterFlashOpacity = 0.78
        shutterFlashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 90_000_000)
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.11)) {
                self.shutterFlashOpacity = 0.0
            }
        }
    }

    private func presentLiveToolToast(_ message: String) {
        toolToastTask?.cancel()
        if settings.enableHaptics {
            FuguangHapticsEngine.shared.playFilmRollDetent()
        }
        withAnimation(.snappy(duration: 0.22)) {
            visibleToolToast = message
        }
        toolToastTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.24)) {
                if self.visibleToolToast == message {
                    self.visibleToolToast = nil
                }
            }
        }
    }

    private func presentPolaroidCapturePop(_ shot: CapturedAgentShot) {
        capturePopTask?.cancel()
        withAnimation(.spring(response: 0.28, dampingFraction: 0.80)) {
            recentCapturePopShot = shot
        }
        capturePopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 3_400_000_000)
            guard !Task.isCancelled, let self else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                if self.recentCapturePopShot?.shotID == shot.shotID {
                    self.recentCapturePopShot = nil
                }
            }
        }
    }

    // MARK: - Winner-Only Photos Save, Quick Film Look Preview & Full-Res Darkroom Input

    public func saveSelectedShotsToPhotos(
        _ shots: [CapturedAgentShot]
    ) async -> (savedIDs: Set<String>, permissionDenied: Bool) {
        let result = await bridge.saveSelectedShotsToPhotos(shots)
        if !result.savedIDs.isEmpty {
            var updatedRecipes: [String: ColorRecipe] = [:]
            for shot in shots where result.savedIDs[shot.shotID] != nil {
                updatedRecipes[shot.shotID] = shot.recipe
            }
            await realtimeController.markShotsSaved(
                savedIDs: result.savedIDs,
                updatedRecipes: updatedRecipes
            )

            var updated = snapshot
            updated.capturedShots = updated.capturedShots.map { existing in
                var copy = existing
                if let savedID = result.savedIDs[existing.shotID] {
                    copy.phAssetLocalID = savedID
                }
                if let recipe = updatedRecipes[existing.shotID] {
                    copy.recipe = recipe
                }
                return copy
            }
            snapshot = updated
        }
        return (Set(result.savedIDs.keys), result.permissionDenied)
    }

    public func renderQuickLookJPEG(for shot: CapturedAgentShot, recipe: ColorRecipe) async -> Data? {
        await bridge.renderQuickLookJPEG(for: shot, recipe: recipe, maxEdge: 960)
    }

    public func makeDarkroomInput(
        for shot: CapturedAgentShot,
        customRecipe: ColorRecipe? = nil,
        autoLaunchContactSheet: Bool = false
    ) async -> DarkroomSessionInput? {
        let resolvedRecipe = customRecipe ?? shot.recipe

        if let fullRes = await bridge.loadFullResolutionData(for: shot), !fullRes.data.isEmpty {
            return DarkroomSessionInput(
                phAssetLocalID: shot.phAssetLocalID,
                imageData: fullRes.data,
                isRAW: fullRes.isRAW,
                isProRAW: fullRes.isRAW,
                initialRecipe: resolvedRecipe,
                autoLaunchContactSheet: autoLaunchContactSheet
            )
        }

        if let localID = shot.phAssetLocalID, !localID.isEmpty {
            if let loaded = try? await photoExporter.loadAssetForDarkroom(localIdentifier: localID) {
                let existing = persistenceStore.fetchProject(phAssetLocalID: localID)
                var input = DarkroomSessionInput.fromLoadedAsset(loaded, existingProject: existing)
                let recipe = (customRecipe != nil) ? resolvedRecipe : (input.initialRecipe.isIdentity ? resolvedRecipe : input.initialRecipe)
                input = DarkroomSessionInput(
                    phAssetLocalID: loaded.phAssetLocalID,
                    imageData: loaded.imageData,
                    isRAW: loaded.isRAW,
                    isProRAW: loaded.isRAW,
                    initialRecipe: recipe,
                    autoLaunchContactSheet: autoLaunchContactSheet
                )
                return input
            }
        }

        if let data = shot.thumbnailData, !data.isEmpty {
            return DarkroomSessionInput(
                phAssetLocalID: shot.phAssetLocalID,
                imageData: data,
                isRAW: false,
                isProRAW: false,
                initialRecipe: resolvedRecipe,
                autoLaunchContactSheet: autoLaunchContactSheet
            )
        }
        return nil
    }

    // MARK: - Front Screen Softbox Brightness Control

    internal var activeWindowScreen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { ($0 as? UIWindowScene)?.screen }
            .first
    }

    internal func syncScreenSoftboxBrightness(mode: StudioLightMode, intensity: Double) {
        if mode == .screenRing && intensity > 0.05 && isStudioModeActive && isSceneActive {
            guard let screen = activeWindowScreen else { return }
            if savedScreenBrightness == nil {
                savedScreenBrightness = screen.brightness
            }
            let target = CGFloat(min(max(0.75 + 0.25 * intensity, 0.75), 1.0))
            if abs(screen.brightness - target) > 0.02 {
                screen.brightness = target
            }
        } else {
            restoreScreenBrightnessIfNeeded()
        }
    }

    internal func restoreScreenBrightnessIfNeeded() {
        guard let original = savedScreenBrightness else { return }
        savedScreenBrightness = nil
        activeWindowScreen?.brightness = original
    }
}
