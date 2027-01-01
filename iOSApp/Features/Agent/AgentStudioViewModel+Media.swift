import Foundation
import FuguangCore
import SwiftUI
@preconcurrency import UIKit

extension AgentStudioViewModel {

    // MARK: - Winner-Only Photos Save, Quick Film Look & Full-Res Darkroom Input

    public func saveSelectedShotsToPhotos(
        _ shots: [CapturedAgentShot]
    ) async -> (savedIDs: Set<String>, permissionDenied: Bool) {
        let result = await bridge.saveSelectedShotsToPhotos(shots)
        if !result.savedIDs.isEmpty {
            var updatedRecipes: [String: ColorRecipe] = [:]
            for shot in shots where result.savedIDs[shot.shotID] != nil {
                updatedRecipes[shot.shotID] = shot.recipe
            }
            await runtime.markShotsSaved(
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
                let baseInput = DarkroomSessionInput.fromLoadedAsset(loaded, existingProject: existing)
                let recipe = (customRecipe != nil) ? resolvedRecipe : (baseInput.initialRecipe.isIdentity ? resolvedRecipe : baseInput.initialRecipe)
                return DarkroomSessionInput(
                    phAssetLocalID: loaded.phAssetLocalID,
                    imageData: loaded.imageData,
                    isRAW: loaded.isRAW,
                    isProRAW: loaded.isRAW,
                    initialRecipe: recipe,
                    autoLaunchContactSheet: autoLaunchContactSheet
                )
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

    // MARK: - Internal Snapshot Sync, Cloud TTS Routing, Shutter Blink & Softbox

    internal func syncVoiceDirectorCloudTTS() {
        if settings.usesBailianForDarkroom {
            voiceDirector.configureCloudTTS(
                configuration: settings.makeQwenRealtimeConfiguration(),
                apiKey: settings.qwenAPIKey
            )
        } else {
            voiceDirector.configureCloudTTS(configuration: nil, apiKey: nil)
        }
    }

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
            voiceDirector.setAlwaysOnListeningEnabled(false)
            restoreScreenBrightnessIfNeeded()
            isBlindRearDimmed = false
            isSummaryPresented = true
        }

        if !updated.isRunning {
            if oldPhase.isRunning {
                voiceDirector.setAlwaysOnListeningEnabled(false)
            }
            blindRearDimTask?.cancel()
            isBlindRearDimmed = false
        } else if !oldPhase.isRunning {
            if isStudioModeActive && isSceneActive && !isSummaryPresented {
                voiceDirector.setAlwaysOnListeningEnabled(true)
            }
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

    private func triggerAgentShutterFlash() {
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
        withAnimation(FuguangMotion.opticalSnap) {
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

    private var activeWindowScreen: UIScreen? {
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
