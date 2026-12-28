@preconcurrency import AVFoundation
@preconcurrency import AVKit
import ImageIO
import FuguangCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

extension ViewfinderScreen {

    // MARK: - Actions & Pipelines

    internal func refreshCachedGalleryThumbnail() {
        guard let captured = cameraEngine.lastCapturedPhoto else { return }
        if let cg = captured.previewCGImage {
            cachedGalleryThumbnail = UIImage(cgImage: cg)
        } else if !captured.imageData.isEmpty, let img = UIImage(data: captured.imageData) {
            cachedGalleryThumbnail = img
        }
    }

    /// Zero-Freeze Darkroom Open: opens IMMEDIATELY (<16ms) from in-memory capture bytes without
    /// blocking on `pendingPhotoSave`, passing `pendingAssetSaveTask` so Darkroom attaches `phAssetLocalID` async!
    internal func openLatestOrPhotosInDarkroom() async {
        guard let captured = cameraEngine.lastCapturedPhoto else {
            showPhotosPicker = true
            return
        }

        let matchingLocalID: String? = (latestSavedAsset?.photoID == captured.id) ? latestSavedAsset?.localID : nil
        let pendingSaveTask: Task<String?, Never>? = (matchingLocalID == nil && pendingPhotoSave?.photoID == captured.id)
            ? pendingPhotoSave?.task
            : nil

        let existing = matchingLocalID.flatMap { persistenceStore.fetchProject(phAssetLocalID: $0) }

        if !captured.imageData.isEmpty {
            presentFullScreenCover(.darkroom(DarkroomSessionInput.fromCapturedPhoto(
                captured,
                phAssetLocalID: matchingLocalID,
                existingProject: existing,
                pendingAssetSaveTask: pendingSaveTask
            )))
            return
        }

        // Raw bytes were already released AFTER PhotoKit save completed — load from PhotoKit!
        if let localID = matchingLocalID {
            do {
                let loaded = try await photoExporter.loadAssetForDarkroom(localIdentifier: localID)
                presentFullScreenCover(.darkroom(DarkroomSessionInput.fromLoadedAsset(loaded, existingProject: existing)))
                return
            } catch {
                showPhotosPicker = true
                return
            }
        }

        showPhotosPicker = true
    }

    internal func selectFilterPreset(_ preset: UserPresetDTO) {
        let wasDifferentPreset = (cameraEngine.activePresetID != preset.id) || (activeCinemaLook != nil)
        activeCinemaLook = nil
        cinemaWhisperTask?.cancel()
        cinemaWhisperText = nil

        if preset.recipe.isIdentity {
            isLiveCinemaLookDismissedForScene = false
            cameraEngine.animateLivePreviewRecipe(to: .identity, presetID: preset.id, intensity: 1.0, duration: 0.30)
            if wasDifferentPreset {
                FuguangHapticsEngine.shared.playFilmRollDetent()
            }
            withAnimation(.snappy(duration: 0.2)) {
                showFilterIntensitySlider = false
            }
        } else if !wasDifferentPreset {
            withAnimation(.snappy(duration: 0.2)) {
                showFilterIntensitySlider.toggle()
            }
        } else {
            cameraEngine.animateLivePreviewRecipe(to: preset.recipe, presetID: preset.id, intensity: 1.0, duration: 0.28)
            FuguangHapticsEngine.shared.playFilmRollDetent()
            withAnimation(.snappy(duration: 0.2)) {
                showFilterIntensitySlider = false
            }
        }
    }

    internal func openFilmDNAExtractorSheet() {
        let engine = cameraEngine
        if let cg = engine.captureCurrentPreviewCGImage(maxEdge: 640) {
            presetLibrarySampleImage = UIImage(cgImage: cg)
        }
        presentModalSheet(.filmDNAExtractor)
    }

    internal func loadNewlyExtractedFilmRoll(_ preset: UserPresetDTO) {
        activeCinemaLook = nil
        activeOpticalIntent = preset.filmDNA?.preferredOpticalIntent
        cinemaWhisperTask?.cancel()
        cameraEngine.animateLivePreviewRecipe(to: preset.recipe, presetID: preset.id, intensity: 1.0, duration: 0.38)
        withAnimation(.snappy(duration: 0.2)) {
            showFilterIntensitySlider = false
        }
        flashCinemaWhisper("已装卷「\(preset.name)」")
    }
    internal func openPresetLibraryHalfSheet() {
        presentModalSheet(.presetLibrary)
        let engine = cameraEngine
        Task { @MainActor in
            if let cg = engine.captureCurrentPreviewCGImage(maxEdge: 640) {
                presetLibrarySampleImage = UIImage(cgImage: cg)
            }
        }
    }
    internal func triggerSingleCapture() {
        guard !cameraEngine.isCapturingPhoto,
              !cameraEngine.isCapturingBurst,
              cameraEngine.authorizationStatus == .authorized else {
            return
        }

        if countdownRemaining != nil {
            cancelCountdown()
            return
        }

        if selfTimer != .off {
            startSelfTimerCountdown(seconds: selfTimer.rawValue)
            return
        }

        performImmediateSingleCapture()
    }

    internal func startSelfTimerCountdown(seconds: Int) {
        countdownTask?.cancel()
        isSubjectSelectionMode = false
        pendingCandidates = []
        activeHiddenFrame = nil
        cancelVerificationAndResetRound()
        cancelInFlightDirectorAnalysis()
        motionTracker.clearGuidance()
        countdownRemaining = seconds
        countdownTask = Task { @MainActor in
            for remaining in stride(from: seconds, through: 1, by: -1) {
                guard !Task.isCancelled else { return }
                countdownRemaining = remaining
                if settings.enableHaptics {
                    UIImpactFeedbackGenerator(style: remaining == 1 ? .medium : .light).impactOccurred()
                }
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
            guard !Task.isCancelled else { return }
            countdownRemaining = nil
            countdownTask = nil
            performImmediateSingleCapture()
        }
    }

    internal func cancelCountdown() {
        countdownTask?.cancel()
        countdownTask = nil
        countdownRemaining = nil
    }

    internal func performImmediateSingleCapture() {
        guard !cameraEngine.isCapturingPhoto, !cameraEngine.isCapturingBurst else { return }

        captureSequence &+= 1
        activeHiddenFrame = nil
        isLiveCinemaLookDismissedForScene = false
        clearSubjectAlignmentState()
        cancelVerificationAndResetRound()
        cancelInFlightDirectorAnalysis()
        motionTracker.clearGuidance()
        motionTracker.recordShotCaptured()
        Task {
            await directorCoordinator.recordShutterCaptured()
        }

        if cameraEngine.cameraPosition == .front && cameraEngine.flashMode == .on {
            frontScreenFlashOpacity = 0.96
            Task {
                try? await Task.sleep(nanoseconds: 220_000_000)
                withAnimation(.easeOut(duration: 0.16)) {
                    frontScreenFlashOpacity = 0.0
                }
            }
        } else {
            withAnimation(.easeIn(duration: 0.05)) { shutterFlashOpacity = 0.65 }
            Task {
                try? await Task.sleep(nanoseconds: 70_000_000)
                withAnimation(.easeOut(duration: 0.14)) { shutterFlashOpacity = 0.0 }
            }
        }

        Task {
            do {
                let photo = try await cameraEngine.capturePhoto()
                refreshCachedGalleryThumbnail()

                // Track background PhotoKit save so Darkroom opens in <16ms and attaches phAssetLocalID asynchronously!
                let saveTask = Task<String?, Never> { @MainActor in
                    do {
                        let exported = try await photoExporter.saveCapturedPhoto(photo)
                        latestSavedAsset = (photoID: photo.id, localID: exported.phAssetLocalID)
                        let project = PhotoProjectDTO(
                            id: photo.id,
                            phAssetLocalID: exported.phAssetLocalID,
                            telemetry: photo.telemetry,
                            currentRecipe: exported.appliedRecipe
                        )
                        persistenceStore.saveProject(project)
                        cameraEngine.releaseRawDataForLastCapturedPhoto()
                        return exported.phAssetLocalID
                    } catch let exportError as PhotoExportError {
                        if case .photoLibraryUnauthorized = exportError {
                            showPhotosPermissionAlert = true
                        }
                        flashToast(exportError.localizedDescription)
                        return nil
                    } catch {
                        flashToast(error.localizedDescription)
                        return nil
                    }
                }
                pendingPhotoSave = (photoID: photo.id, task: saveTask)
                _ = await saveTask.value
                if pendingPhotoSave?.photoID == photo.id {
                    pendingPhotoSave = nil
                }
            } catch {
                flashToast(error.localizedDescription)
            }
        }
    }

    internal func triggerBurstCapture() {
        guard !cameraEngine.isCapturingBurst,
              !cameraEngine.isCapturingPhoto,
              cameraEngine.authorizationStatus == .authorized else {
            return
        }
        captureSequence &+= 1
        cancelCountdown()
        activeHiddenFrame = nil
        isLiveCinemaLookDismissedForScene = false
        clearSubjectAlignmentState()
        cancelVerificationAndResetRound()
        cancelInFlightDirectorAnalysis()
        motionTracker.clearGuidance()
        motionTracker.recordShotCaptured()
        Task {
            await directorCoordinator.recordShutterCaptured()
        }
        Task {
            do {
                let frames = try await cameraEngine.captureBurst(count: 5, intervalSeconds: 0.16)
                if frames.count >= 2 {
                    presentFullScreenCover(.burst)
                } else if let single = frames.first {
                    let exported = try? await photoExporter.saveCapturedPhoto(single)
                    if let localID = exported?.phAssetLocalID {
                        latestSavedAsset = (photoID: single.id, localID: localID)
                    }
                    presentFullScreenCover(.darkroom(DarkroomSessionInput.fromCapturedPhoto(
                        single,
                        phAssetLocalID: exported?.phAssetLocalID
                    )))
                }
            } catch {
                flashToast(error.localizedDescription)
            }
        }
    }
    internal func openPickedPhotoInDarkroom(_ item: PhotosPickerItem) async {
        defer { selectedPhotoPickerItem = nil }

        if let localID = item.itemIdentifier, !localID.isEmpty {
            do {
                let loaded = try await photoExporter.loadAssetForDarkroom(localIdentifier: localID)
                let existing = persistenceStore.fetchProject(phAssetLocalID: localID)
                presentFullScreenCover(.darkroom(DarkroomSessionInput.fromLoadedAsset(loaded, existingProject: existing)))
                return
            } catch {
                // Fall back to Transferable bytes below if full PhotoKit read fails.
            }
        }

        if let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty {
            let isRAW = Self.detectIsRAWData(data)
            presentFullScreenCover(.darkroom(DarkroomSessionInput(
                phAssetLocalID: item.itemIdentifier,
                imageData: data,
                isRAW: isRAW,
                isProRAW: isRAW
            )))
        }
    }

    private nonisolated static func detectIsRAWData(_ data: Data) -> Bool {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let uti = CGImageSourceGetType(source) as String? else {
            return false
        }
        let lower = uti.lowercased()
        return lower.contains("raw") || lower.contains("dng")
    }

    internal func cycleCaptureFormat() {
        if cameraEngine.capabilities.supportsProRAW {
            let next: CapturePhotoFormat = (cameraEngine.captureFormat == .heif) ? .proRAW : .heif
            cameraEngine.setCaptureFormat(next)
            settings.preferProRAW = (next == .proRAW)
        } else {
            let next: CapturePhotoFormat = (cameraEngine.captureFormat == .heif) ? .raw : .heif
            cameraEngine.setCaptureFormat(next)
            settings.preferProRAW = (next == .raw)
        }
    }

    internal func syncCaptureFormatPreference() {
        if settings.preferProRAW {
            cameraEngine.setCaptureFormat(cameraEngine.capabilities.supportsProRAW ? .proRAW : .raw)
        } else {
            cameraEngine.setCaptureFormat(.heif)
        }
    }

    internal func showFocusReticle(at point: CGPoint, locked: Bool) {
        withAnimation(.spring(response: 0.22, dampingFraction: 0.78)) {
            focusReticlePoint = point
        }
        scheduleFocusReticleAutoHide(locked: locked)
    }

    internal func scheduleFocusReticleAutoHide(locked: Bool) {
        focusReticleHideTask?.cancel()
        let durationNs: UInt64 = locked ? 2_800_000_000 : 2_000_000_000
        focusReticleHideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: durationNs)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                focusReticlePoint = nil
                isAdjustingExposureDrag = false
            }
        }
    }

    internal func presentMissingKeyBanner() {
        withAnimation(.snappy) {
            showMissingKeyBanner = true
        }
        missingKeyDismissTask?.cancel()
        missingKeyDismissTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                showMissingKeyBanner = false
            }
        }
    }

    internal func dismissMissingKeyBanner() {
        missingKeyDismissTask?.cancel()
        missingKeyDismissTask = nil
        withAnimation(.easeOut(duration: 0.18)) {
            showMissingKeyBanner = false
        }
    }

    internal func flashToast(_ message: String) {
        directorErrorToast = message
        Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            if directorErrorToast == message {
                directorErrorToast = nil
            }
        }
    }
}
