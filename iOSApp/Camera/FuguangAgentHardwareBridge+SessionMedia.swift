import CoreGraphics
@preconcurrency import CoreImage
import Foundation
import FuguangCore

extension FuguangAgentHardwareBridge {

    internal struct CachedSessionShotEntry: Sendable {
        let fileURL: URL
        let isRAW: Bool
        let virtualApertureBlurRadius: Double
    }

    private static var sessionShotsCacheDirectory: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("fuguang-session-shots", isDirectory: true)
    }

    // MARK: - V5.2 Action Toasts & Film LUT Helpers

    internal func emitActionToast(_ message: String, lookLabel: String? = nil) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let lookLabel = lookLabel {
            let cleanLook = lookLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            activeLookLabel = cleanLook.isEmpty ? nil : cleanLook
        }
        activeToolToast = trimmed
        activeToolToastTimestamp = ProcessInfo.processInfo.systemUptime
        emitTransientSnapshot { snapshot in
            snapshot.activeLookLabel = activeLookLabel
            snapshot.activeToolToast = trimmed
        }
    }

    internal func applyFilmLUT(idOrName raw: String) -> (note: String, lookLabel: String?)? {
        let lower = raw.lowercased()
        if lower.isEmpty || lower == "none" || lower == "original" || lower == "identity" || raw == "原图" {
            cameraEngine.animateLivePreviewRecipe(
                to: .identity,
                presetID: UserPresetDTO.originalPresetID,
                intensity: 1.0,
                duration: 0.45
            )
            activeLookLabel = nil
            return ("原图", "")
        }

        let catalog = (persistenceStore?.presets ?? []) + UserPresetDTO.builtInPresets
        if let matchedPreset = catalog.first(where: { preset in
            preset.recipe.film.lutID?.lowercased() == lower
                || preset.filmDNA?.lutID.lowercased() == lower
                || preset.name.lowercased() == lower
        }) {
            if let dna = matchedPreset.filmDNA {
                _ = FilmLUTEngine.compileAndRegisterFilmDNA(dna)
            }
            cameraEngine.animateLivePreviewRecipe(
                to: matchedPreset.recipe,
                presetID: matchedPreset.id,
                intensity: 1.0,
                duration: 0.45
            )
            let friendly = Self.friendlyFilmLabel(lutID: lower, fallbackName: matchedPreset.name)
            activeLookLabel = friendly
            return (friendly, friendly)
        }

        if FilmLUTEngine.isLUTRegistered(id: raw) {
            let friendly = Self.friendlyFilmLabel(lutID: lower, fallbackName: raw)
            let recipe = ColorRecipe(
                styleName: friendly,
                film: FilmAdjustments(
                    grainAmount: 0.08,
                    grainSize: 1.0,
                    halationAmount: 0.0,
                    vignetteIntensity: 0.06,
                    lutID: raw,
                    lutIntensity: 0.92
                )
            )
            cameraEngine.animateLivePreviewRecipe(
                to: recipe,
                presetID: nil,
                intensity: 1.0,
                duration: 0.45
            )
            activeLookLabel = friendly
            return (friendly, friendly)
        }
        return nil
    }

    internal static func friendlyFilmLabel(lutID: String, fallbackName: String) -> String {
        switch lutID.lowercased() {
        case "kodak_portra_400": return "柯达暖调"
        case "fuji_classic_chrome": return "富士经典"
        case "ricoh_positive": return "理光街拍"
        case "leica_monochrom": return "高级黑白"
        case "cinestill_800t": return "电影夜景"
        default: return fallbackName
        }
    }

    // MARK: - V5.2 Session Full-Res Temp Cache & Honest Winner-Only Photos Save

    /// Persists full-resolution captured bytes to a per-session temporary cache so Darkroom, Share,
    /// and winner-only Photos saving work cleanly WITHOUT polluting Apple Photos with rejected shots.
    internal func cacheSessionPhotoToTemp(_ photo: CapturedPhoto) async {
        guard !photo.imageData.isEmpty else { return }
        let shotID = photo.id.uuidString
        let imageData = photo.imageData
        let isRAW = photo.isRAW
        let blurRadius = photo.virtualApertureBlurRadius
        let directory = Self.sessionShotsCacheDirectory
        let fileURL = directory.appendingPathComponent("\(shotID).dat")

        let written: Bool = await Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try imageData.write(to: fileURL, options: .atomic)
                return true
            } catch {
                FuguangLog.warning("Failed to cache session shot to temp storage", error: error, category: .storage)
                return false
            }
        }.value

        if written {
            cachedSessionShots[shotID] = CachedSessionShotEntry(
                fileURL: fileURL,
                isRAW: isRAW,
                virtualApertureBlurRadius: blurRadius
            )
        }
    }

    /// Removes all temporary full-resolution session shot files cleanly when leaving or resetting Studio.
    public func clearSessionShotCache() {
        cachedSessionShots.removeAll(keepingCapacity: false)
        let directory = Self.sessionShotsCacheDirectory
        Task.detached(priority: .utility) {
            do {
                if FileManager.default.fileExists(atPath: directory.path) {
                    try FileManager.default.removeItem(at: directory)
                }
            } catch {
                FuguangLog.warning("Failed to clean session shot temp cache", error: error, category: .storage)
            }
        }
    }

    /// Loads full-resolution photo bytes for Darkroom editing or sharing, preferring the per-session
    /// temp cache and falling back to PhotoKit when already saved to Apple Photos.
    public func loadFullResolutionData(for shot: CapturedAgentShot) async -> (data: Data, isRAW: Bool)? {
        if let entry = cachedSessionShots[shot.shotID] {
            let fileURL = entry.fileURL
            let isRAW = entry.isRAW
            let loaded: Data? = await Task.detached(priority: .userInitiated) {
                try? Data(contentsOf: fileURL, options: .mappedIfSafe)
            }.value
            if let data = loaded, !data.isEmpty {
                return (data, isRAW)
            }
        }

        if let localID = shot.phAssetLocalID, !localID.isEmpty {
            do {
                let asset = try await photoExporter.loadAssetForDarkroom(localIdentifier: localID)
                return (asset.imageData, asset.isRAW)
            } catch {
                FuguangLog.warning("Fallback PhotoKit load failed for session shot", error: error, category: .storage)
            }
        }
        return nil
    }

    /// Saves ONLY the user's selected winning shots cleanly to Apple Photos (with reversible
    /// `PHAdjustmentData` grading when a non-identity recipe is active).
    public func saveSelectedShotsToPhotos(
        _ shots: [CapturedAgentShot]
    ) async -> (savedIDs: [String: String], permissionDenied: Bool) {
        guard !shots.isEmpty else { return ([:], false) }

        do {
            try await photoExporter.ensurePhotoLibraryAuthorization()
        } catch PhotoExportError.photoLibraryUnauthorized {
            return ([:], true)
        } catch {
            FuguangLog.warning("Photo library authorization check failed", error: error, category: .storage)
            return ([:], true)
        }

        var savedIDs: [String: String] = [:]
        for shot in shots {
            let recipe = shot.recipe.clamped()
            let blurRadius = cachedSessionShots[shot.shotID]?.virtualApertureBlurRadius ?? 0.0

            // If already persisted to Apple Photos, update its non-destructive edit in-place so
            // post-save Quick Film Look switches (e.g. 黑白 / 富士经典 / 原片) persist cleanly without duplicates!
            if let existingID = shot.phAssetLocalID, !existingID.isEmpty {
                do {
                    if !recipe.isIdentity || blurRadius > 0.05 {
                        let cached = await loadFullResolutionData(for: shot)
                        _ = try await photoExporter.applyNonDestructiveEdit(
                            toAssetLocalID: existingID,
                            sourceImageData: cached?.data,
                            isRAW: cached?.isRAW ?? false,
                            recipe: recipe,
                            virtualApertureBlurRadius: blurRadius
                        )
                    } else {
                        try await photoExporter.revertToOriginal(assetLocalID: existingID)
                    }
                    savedIDs[shot.shotID] = existingID
                    onPhotoPersisted?(shot)
                    continue
                } catch PhotoExportError.photoLibraryUnauthorized {
                    return (savedIDs, true)
                } catch PhotoExportError.assetNotFound {
                    FuguangLog.warning("Existing PHAsset missing; saving fresh copy", category: .storage)
                } catch {
                    FuguangLog.warning("Failed to update existing PHAsset recipe", error: error, category: .storage)
                    continue
                }
            }

            let sourceData: Data
            let isRAW: Bool

            if let full = await loadFullResolutionData(for: shot) {
                sourceData = full.data
                isRAW = full.isRAW
            } else if let preview = shot.thumbnailData, !preview.isEmpty {
                sourceData = preview
                isRAW = false
            } else {
                continue
            }

            do {
                let localID = try await photoExporter.saveOriginalPhoto(imageData: sourceData, isRAW: isRAW)
                if !recipe.isIdentity || blurRadius > 0.05 {
                    _ = try await photoExporter.applyNonDestructiveEdit(
                        toAssetLocalID: localID,
                        sourceImageData: sourceData,
                        isRAW: isRAW,
                        recipe: recipe,
                        virtualApertureBlurRadius: blurRadius
                    )
                }
                savedIDs[shot.shotID] = localID

                var persistedShot = shot
                persistedShot.phAssetLocalID = localID
                onPhotoPersisted?(persistedShot)
            } catch PhotoExportError.photoLibraryUnauthorized {
                return (savedIDs, true)
            } catch {
                FuguangLog.warning("Failed to save selected winner shot to Photos", error: error, category: .storage)
            }
        }

        return (savedIDs, false)
    }

    /// Renders a crisp `960px` WYSIWYG graded JPEG preview for instant 1-tap film look switching in Summary.
    public func renderQuickLookJPEG(
        for shot: CapturedAgentShot,
        recipe: ColorRecipe,
        maxEdge: CGFloat = 960
    ) async -> Data? {
        let clamped = recipe.clamped()
        if clamped.isIdentity, let original = shot.originalUnfilteredData, !original.isEmpty {
            return original
        }

        let sourceData: Data
        let isRAW: Bool
        let blurRadius = cachedSessionShots[shot.shotID]?.virtualApertureBlurRadius ?? 0.0

        if let full = await loadFullResolutionData(for: shot) {
            sourceData = full.data
            isRAW = full.isRAW
        } else if let original = shot.originalUnfilteredData, !original.isEmpty {
            sourceData = original
            isRAW = false
        } else {
            return shot.thumbnailData
        }

        do {
            let cgImage = try await photoExporter.renderPreviewCGImage(
                imageData: sourceData,
                isRAW: isRAW,
                recipe: clamped,
                virtualApertureBlurRadius: blurRadius,
                maxDisplayDimension: maxEdge
            )
            let edge = Int(maxEdge.rounded())
            return try await Task.detached(priority: .userInitiated) {
                try autoreleasepool {
                    try ImageEncoder.encode(cgImage: cgImage, maxEdge: edge, jpegQuality: 0.78).jpegData
                }
            }.value
        } catch {
            FuguangLog.warning("Quick film look preview render failed", error: error, category: .grading)
            return nil
        }
    }
}
