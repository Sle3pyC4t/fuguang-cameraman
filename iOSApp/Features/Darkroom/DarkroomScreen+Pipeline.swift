@preconcurrency import CoreImage
import ImageIO
import FuguangCore
@preconcurrency import PhotosUI
import SwiftUI
@preconcurrency import UIKit

extension DarkroomScreen {

    // MARK: - Materialized Working Preview, Thumbnails, AI & Export Pipelines

    internal func applyDarkroomPreset(_ preset: UserPresetDTO) {
        viewModel.recipeHistory.append(viewModel.activeRecipe)
        viewModel.redoHistory.removeAll()
        viewModel.selectedPresetID = preset.id
        viewModel.selectedPresetBaseRecipe = preset.recipe
        viewModel.filterStrength = 1.0
        viewModel.activeRecipe = preset.recipe
        persistProjectSnapshot()
    }

    internal func loadInitialImagesAndMasks() async {
        guard scenePhase == .active else { return }

        // 1. Materialize ONE upright Display P3 <=1800px working CGImage (eliminates lazy 48MP RAW re-demosaic!)
        do {
            let working = try await photoExporter.prepareWorkingPreviewImage(
                imageData: input.imageData,
                isRAW: input.isRAW,
                maxDisplayDimension: 1800.0
            )
            let origCG = try await photoExporter.renderWorkingPreview(
                baseImage: working,
                recipe: .identity,
                masks: nil,
                depthData: nil,
                virtualApertureBlurRadius: 0.0
            )
            let materialized = CIImage(cgImage: origCG)
            viewModel.workingBaseCIImage = materialized
            viewModel.originalPreviewImage = UIImage(cgImage: origCG)
            startRealFilterThumbnailGeneration(from: materialized)
        } catch {
            // Preserve EXIF orientation cleanly on fallback decode!
            if let orientedCI = CIImage(data: input.imageData, options: [.applyOrientationProperty: true]) {
                viewModel.workingBaseCIImage = orientedCI
                if let fallbackCG = try? await photoExporter.renderWorkingPreview(
                    baseImage: orientedCI,
                    recipe: .identity,
                    masks: nil,
                    depthData: nil,
                    virtualApertureBlurRadius: 0.0
                ) {
                    let materialized = CIImage(cgImage: fallbackCG)
                    viewModel.workingBaseCIImage = materialized
                    viewModel.originalPreviewImage = UIImage(cgImage: fallbackCG)
                    startRealFilterThumbnailGeneration(from: materialized)
                }
            } else if let fallback = UIImage(data: input.imageData) {
                viewModel.originalPreviewImage = fallback
            }
        }

        // 2. Offline Vision mask extraction on the materialized upright <=1800px working CIImage
        if viewModel.resolvedMasks == nil || viewModel.resolvedMasks?.isEmpty == true {
            if let ci = viewModel.workingBaseCIImage {
                let extracted = await viewModel.visionMaskEngine.extractMasksAsync(from: ci)
                if !extracted.isEmpty {
                    viewModel.resolvedMasks = extracted
                }
            }
        }

        // 3. Initial graded preview
        schedulePreviewRender()
    }

    /// Generates actual 160px miniature previews of the current photo through every preset serially
    /// from ONE rasterized 160px CGImage (<120ms total, foreground-only, zero GPU contention).
    internal func startRealFilterThumbnailGeneration(from baseCIImage: CIImage) {
        viewModel.thumbnailTask?.cancel()
        viewModel.presetThumbnails = [:]
        let presetsSnapshot = persistenceStore.presets
        let exporter = photoExporter

        viewModel.thumbnailTask = Task { @MainActor in
            guard scenePhase == .active else { return }
            let extent = baseCIImage.extent
            let longest = max(extent.width, extent.height, 1.0)
            let scale = min(160.0 / longest, 1.0)
            var scaled = (scale < 1.0)
                ? baseCIImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                : baseCIImage
            if scaled.extent.origin != .zero {
                scaled = scaled.transformed(
                    by: CGAffineTransform(translationX: -scaled.extent.origin.x, y: -scaled.extent.origin.y)
                )
            }

            // Rasterize tiny 160px base once so preset renders never touch 1800px pixels
            let tinyBase: CIImage
            if let tinyCG = try? await exporter.renderWorkingPreview(
                baseImage: scaled,
                recipe: .identity,
                masks: nil,
                depthData: nil,
                virtualApertureBlurRadius: 0.0
            ) {
                tinyBase = CIImage(cgImage: tinyCG)
            } else {
                tinyBase = scaled
            }

            for preset in presetsSnapshot {
                guard !Task.isCancelled, scenePhase == .active else { return }
                let previewRecipe = preset.recipe.ignoringGeometry()
                if let cg = try? await exporter.renderWorkingPreview(
                    baseImage: tinyBase,
                    recipe: previewRecipe,
                    masks: nil,
                    depthData: nil,
                    virtualApertureBlurRadius: 0.0
                ) {
                    guard !Task.isCancelled, scenePhase == .active else { return }
                    viewModel.presetThumbnails[preset.id] = UIImage(cgImage: cg)
                }
            }
        }
    }

    internal func schedulePreviewRender() {
        viewModel.renderTask?.cancel()
        guard scenePhase == .active else { return }

        let currentRecipe = viewModel.activeRecipe.clamped()
        let masks = viewModel.resolvedMasks
        let baseCI = viewModel.workingBaseCIImage
        let imageData = input.imageData
        let isRAW = input.isRAW
        let depthData = input.depthDataImage
        let blur = input.virtualApertureBlurRadius
        let exporter = photoExporter

        viewModel.renderTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 35_000_000)
            guard !Task.isCancelled, scenePhase == .active else { return }

            viewModel.isRenderingPreview = true
            defer { viewModel.isRenderingPreview = false }

            do {
                let cg: CGImage
                if let baseCI {
                    cg = try await exporter.renderWorkingPreview(
                        baseImage: baseCI,
                        recipe: currentRecipe,
                        masks: masks,
                        depthData: depthData,
                        virtualApertureBlurRadius: blur
                    )
                } else {
                    cg = try await exporter.renderPreviewCGImage(
                        imageData: imageData,
                        isRAW: isRAW,
                        recipe: currentRecipe,
                        masks: masks,
                        depthData: depthData,
                        virtualApertureBlurRadius: blur,
                        maxDisplayDimension: 1800.0
                    )
                }
                guard !Task.isCancelled, scenePhase == .active else { return }
                self.viewModel.gradedPreviewImage = UIImage(cgImage: cg)
            } catch {
                guard !Task.isCancelled else { return }
                self.viewModel.errorBanner = error.localizedDescription
            }
        }
    }

    // MARK: - V3.0 Master Contact Sheet (`一拍三境 · 大师印相灯箱`)

    internal func generateAndPresentMasterContactSheet() async {
        guard scenePhase == .active else { return }

        if !settings.hasConfiguredAIKey {
            withAnimation(.snappy) {
                showMissingKeyPrompt = true
            }
            return
        }

        viewModel.contactSheetTask?.cancel()
        viewModel.contactSheetGeneration &+= 1
        let myGen = viewModel.contactSheetGeneration
        viewModel.isGeneratingContactSheet = true
        if showMasterContactSheet {
            viewModel.contactSheetImages = [:]
        }
        viewModel.errorBanner = nil
        showMissingKeyPrompt = false

        let client = deepSeekClient
        let exporter = photoExporter
        let baseCI = viewModel.workingBaseCIImage
        let rawImageData = input.imageData
        let isRAW = input.isRAW
        let telemetry = input.telemetry ?? CameraTelemetry()
        let currentRecipe = viewModel.activeRecipe.clamped()
        let masks = viewModel.resolvedMasks
        let depthData = input.depthDataImage
        let blur = input.virtualApertureBlurRadius

        let maskNames: [String] = {
            guard let masks else { return [] }
            var names: [String] = []
            if masks.subjectMask != nil { names.append("subject") }
            if masks.backgroundMask != nil { names.append("background") }
            if masks.skyMask != nil { names.append("sky") }
            if masks.skinMask != nil { names.append("skin") }
            return names
        }()

        let task = Task { @MainActor in
            defer {
                if viewModel.contactSheetGeneration == myGen {
                    viewModel.isGeneratingContactSheet = false
                }
            }

            await settings.syncClient(client)
            guard !Task.isCancelled, viewModel.contactSheetGeneration == myGen, scenePhase == .active else { return }

            let uploadBytes: Data
            if let baseCI,
               let encoded = try? await exporter.makeAIUploadJPEG(from: baseCI, preset: .darkroom) {
                uploadBytes = encoded.jpegData
            } else {
                uploadBytes = rawImageData
            }

            guard !Task.isCancelled, viewModel.contactSheetGeneration == myGen, scenePhase == .active else { return }

            do {
                let sheet = try await client.generateMasterContactSheet(
                    imageData: uploadBytes,
                    telemetry: telemetry,
                    masks: maskNames,
                    baseRecipe: currentRecipe
                )
                guard !Task.isCancelled, viewModel.contactSheetGeneration == myGen, scenePhase == .active else { return }

                viewModel.contactSheetResult = sheet
                viewModel.contactSheetImages = [:]
                showMasterContactSheet = true

                // Render all 3 variants in parallel on GPU directly from already-materialized `workingBaseCIImage` (zero 48MP re-demosaic!)
                let variants = sheet.variants
                let renderSource: CIImage? = baseCI.map { ci in
                    let longest = max(ci.extent.width, ci.extent.height, 1.0)
                    let scale = min(1200.0 / longest, 1.0)
                    return scale < 1.0 ? ci.transformed(by: CGAffineTransform(scaleX: scale, y: scale)) : ci
                }

                await withTaskGroup(of: (String, UIImage?).self) { group in
                    for variant in variants {
                        let variantID = variant.id
                        let variantRecipe = variant.recipe.clamped()
                        group.addTask {
                            guard !Task.isCancelled else { return (variantID, nil) }
                            do {
                                let cg: CGImage
                                if let renderSource {
                                    cg = try await exporter.renderWorkingPreview(
                                        baseImage: renderSource,
                                        recipe: variantRecipe,
                                        masks: masks,
                                        depthData: depthData,
                                        virtualApertureBlurRadius: blur
                                    )
                                } else {
                                    cg = try await exporter.renderPreviewCGImage(
                                        imageData: rawImageData,
                                        isRAW: isRAW,
                                        recipe: variantRecipe,
                                        masks: masks,
                                        depthData: depthData,
                                        virtualApertureBlurRadius: blur,
                                        maxDisplayDimension: 1200.0
                                    )
                                }
                                return (variantID, UIImage(cgImage: cg))
                            } catch {
                                return (variantID, nil)
                            }
                        }
                    }

                    for await (variantID, rendered) in group {
                        guard !Task.isCancelled, viewModel.contactSheetGeneration == myGen, scenePhase == .active else { return }
                        if let rendered {
                            viewModel.contactSheetImages[variantID] = rendered
                        }
                    }
                }
            } catch let dsError as DeepSeekError where dsError == .cancelled {
                // Cancelled cleanly
            } catch {
                if viewModel.contactSheetGeneration == myGen {
                    viewModel.errorBanner = error.localizedDescription
                }
            }
        }
        viewModel.contactSheetTask = task
        await task.value
    }

    internal func applyMasterPrintVariant(_ variant: MasterPrintVariant) {
        viewModel.recipeHistory.append(viewModel.activeRecipe)
        viewModel.redoHistory.removeAll()
        viewModel.selectedPresetID = nil
        viewModel.selectedPresetBaseRecipe = nil
        viewModel.activeRecipe = variant.recipe.clamped()
        persistProjectSnapshot()
        showMasterContactSheet = false
        showToast("✓ 已选用「\(variant.title)」")
    }

    internal func exportMasterPrintVariantLossless(_ variant: MasterPrintVariant) async {
        viewModel.isExporting = true
        viewModel.errorBanner = nil
        defer { viewModel.isExporting = false }

        do {
            _ = try await photoExporter.saveAsNewCopy(
                imageData: input.imageData,
                isRAW: input.isRAW,
                recipe: variant.recipe.clamped(),
                masks: viewModel.resolvedMasks,
                depthData: input.depthDataImage,
                virtualApertureBlurRadius: input.virtualApertureBlurRadius,
                format: .heic
            )
            showToast("✓ 已无损保存「\(variant.title)」")
        } catch let exportError as PhotoExportError {
            if case .photoLibraryUnauthorized = exportError {
                if showMasterContactSheet {
                    showMasterContactSheet = false
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        showPhotosPermissionAlert = true
                    }
                } else {
                    showPhotosPermissionAlert = true
                }
            }
            viewModel.errorBanner = exportError.localizedDescription
        } catch {
            viewModel.errorBanner = error.localizedDescription
        }
    }

    internal func submitNaturalLanguageInstruction(_ instruction: String) async {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if !settings.hasConfiguredAIKey {
            withAnimation(.snappy) {
                showMissingKeyPrompt = true
            }
            return
        }

        viewModel.isGeneratingAI = true
        viewModel.errorBanner = nil
        showMissingKeyPrompt = false
        defer { viewModel.isGeneratingAI = false }

        await settings.syncClient(deepSeekClient)

        let priorHistory = viewModel.chatHistory
        let hasCompletedInitialGrading = priorHistory.contains {
            $0.role == .assistant && $0.resultingRecipe != nil
        }
        let userTurn = ChatTurnDTO(role: .user, text: trimmed)
        viewModel.chatHistory.append(userTurn)

        do {
            let newRecipe: ColorRecipe
            if !hasCompletedInitialGrading {
                // Encode fast AI JPEG directly from materialized workingBaseCIImage (avoids re-decoding 75MB ProRAW!)
                let uploadBytes: Data
                if let baseCI = viewModel.workingBaseCIImage,
                   let encoded = try? await photoExporter.makeAIUploadJPEG(from: baseCI, preset: .darkroom) {
                    uploadBytes = encoded.jpegData
                } else {
                    uploadBytes = input.imageData
                }

                newRecipe = try await deepSeekClient.generateColorRecipe(
                    imageData: uploadBytes,
                    telemetry: input.telemetry,
                    userIntent: trimmed,
                    enableThinking: settings.enableDarkroomThinking
                )
            } else {
                newRecipe = try await deepSeekClient.refineColorRecipe(
                    currentRecipe: viewModel.activeRecipe,
                    conversationHistory: priorHistory,
                    userIntent: trimmed,
                    enableThinking: settings.enableDarkroomThinking
                )
            }

            viewModel.recipeHistory.append(viewModel.activeRecipe)
            viewModel.redoHistory.removeAll()
            viewModel.selectedPresetID = nil
            viewModel.selectedPresetBaseRecipe = nil
            viewModel.activeRecipe = newRecipe.clamped()

            let replyText = newRecipe.explanation.isEmpty
                ? "已调整为「\(newRecipe.styleName)」。"
                : newRecipe.explanation
            viewModel.chatHistory.append(
                ChatTurnDTO(
                    role: .assistant,
                    text: replyText,
                    resultingRecipe: viewModel.activeRecipe
                )
            )
            persistProjectSnapshot()
        } catch {
            viewModel.chatHistory.removeAll { $0.id == userTurn.id }
            viewModel.errorBanner = error.localizedDescription
        }
    }

    internal func toggleVoiceRefinement() {
        if speechRecognizer.isListening {
            Task {
                let spoken = await speechRecognizer.stopListening()
                showVoiceOverlay = false
                if !spoken.isEmpty {
                    await submitNaturalLanguageInstruction(spoken)
                }
            }
        } else {
            showVoiceOverlay = true
            Task {
                do {
                    try await speechRecognizer.startListening()
                } catch let speechError as SpeechRecognizerError {
                    showVoiceOverlay = false
                    if case .unauthorized = speechError {
                        showMicPermissionAlert = true
                    } else {
                        viewModel.errorBanner = speechError.localizedDescription
                    }
                } catch {
                    showVoiceOverlay = false
                    viewModel.errorBanner = error.localizedDescription
                }
            }
        }
    }


    internal func attachPendingAssetLocalIDIfNeeded() async {
        guard (viewModel.activeAssetLocalID == nil || viewModel.activeAssetLocalID?.isEmpty == true),
              let saveTask = input.pendingAssetSaveTask else {
            return
        }
        if let resolvedID = await saveTask.value, !resolvedID.isEmpty {
            viewModel.activeAssetLocalID = resolvedID
        }
    }

    internal func exportNonDestructive() async {
        // Ensure any in-flight shutter save finishes before deciding whether to save a new original
        if (viewModel.activeAssetLocalID == nil || viewModel.activeAssetLocalID?.isEmpty == true),
           let saveTask = input.pendingAssetSaveTask {
            if let resolvedID = await saveTask.value, !resolvedID.isEmpty {
                viewModel.activeAssetLocalID = resolvedID
            }
        }

        // Short-circuit unmodified originals already persisted in Apple Photos (avoids lossy 48MP re-encode!)
        if viewModel.activeRecipe.isIdentity, let existingID = viewModel.activeAssetLocalID, !existingID.isEmpty, viewModel.recipeHistory.isEmpty {
            showToast("✓ 已保存原图在相册")
            return
        }

        viewModel.isExporting = true
        viewModel.errorBanner = nil
        defer { viewModel.isExporting = false }

        do {
            let localID: String
            if let existingID = viewModel.activeAssetLocalID, !existingID.isEmpty {
                localID = existingID
            } else {
                localID = try await photoExporter.saveOriginalPhoto(
                    imageData: input.imageData,
                    isRAW: input.isRAW
                )
                viewModel.activeAssetLocalID = localID
            }

            if !viewModel.activeRecipe.isIdentity || !viewModel.recipeHistory.isEmpty {
                _ = try await photoExporter.applyNonDestructiveEdit(
                    toAssetLocalID: localID,
                    sourceImageData: input.imageData,
                    isRAW: input.isRAW,
                    recipe: viewModel.activeRecipe,
                    masks: viewModel.resolvedMasks,
                    depthData: input.depthDataImage,
                    virtualApertureBlurRadius: input.virtualApertureBlurRadius
                )
            }
            persistProjectSnapshot()
            showToast("✓ 已保存到相册")
        } catch let exportError as PhotoExportError {
            if case .photoLibraryUnauthorized = exportError {
                if showMasterContactSheet {
                    showMasterContactSheet = false
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        showPhotosPermissionAlert = true
                    }
                } else {
                    showPhotosPermissionAlert = true
                }
            }
            viewModel.errorBanner = exportError.localizedDescription
        } catch {
            viewModel.errorBanner = error.localizedDescription
        }
    }

    internal func exportAsNewCopy(format: GradingExportFormat) async {
        viewModel.isExporting = true
        viewModel.errorBanner = nil
        defer { viewModel.isExporting = false }

        do {
            _ = try await photoExporter.saveAsNewCopy(
                imageData: input.imageData,
                isRAW: input.isRAW,
                recipe: viewModel.activeRecipe,
                masks: viewModel.resolvedMasks,
                depthData: input.depthDataImage,
                virtualApertureBlurRadius: input.virtualApertureBlurRadius,
                format: format
            )
            showToast("✓ 已另存为新照片")
        } catch let exportError as PhotoExportError {
            if case .photoLibraryUnauthorized = exportError {
                if showMasterContactSheet {
                    showMasterContactSheet = false
                    Task { @MainActor in
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        showPhotosPermissionAlert = true
                    }
                } else {
                    showPhotosPermissionAlert = true
                }
            }
            viewModel.errorBanner = exportError.localizedDescription
        } catch {
            viewModel.errorBanner = error.localizedDescription
        }
    }

    internal func saveCurrentRecipeAsPreset() {
        let name = presetNameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = name.isEmpty ? "我的滤镜" : name
        let thumbData = viewModel.gradedPreviewImage?.jpegData(compressionQuality: 0.65)
        var savedRecipe = viewModel.activeRecipe.clamped()
        savedRecipe.styleName = resolvedName

        let inheritedDNA: FilmDNARecipe? = savedRecipe.film.lutID.flatMap { lutID in
            persistenceStore.presets.first { $0.filmDNA?.lutID == lutID }?.filmDNA
        }

        let dto = UserPresetDTO(
            name: resolvedName,
            recipe: savedRecipe,
            thumbnailData: thumbData,
            isPinnedToViewfinder: pinNewPresetToViewfinder,
            filmDNA: inheritedDNA
        )
        persistenceStore.savePreset(dto)
        showToast(pinNewPresetToViewfinder ? "✓ 已存为常用滤镜" : "✓ 已存入全部滤镜")
    }

    internal func replacePhotoFromPicker(_ item: PhotosPickerItem) async {
        defer { pickedPhotoItem = nil }
        guard let onReplacePhoto else { return }

        if let localID = item.itemIdentifier, !localID.isEmpty {
            do {
                let loaded = try await photoExporter.loadAssetForDarkroom(localIdentifier: localID)
                let existing = persistenceStore.fetchProject(phAssetLocalID: localID)
                onReplacePhoto(DarkroomSessionInput.fromLoadedAsset(loaded, existingProject: existing))
                return
            } catch {
                // Fall back to transferable image bytes
            }
        }

        if let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty {
            let detectedRAW = Self.detectIsRAWData(data)
            onReplacePhoto(DarkroomSessionInput(
                phAssetLocalID: item.itemIdentifier,
                imageData: data,
                isRAW: detectedRAW,
                isProRAW: detectedRAW
            ))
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

    internal func persistProjectSnapshot() {
        guard let assetID = viewModel.activeAssetLocalID, !assetID.isEmpty else { return }
        let existing = persistenceStore.fetchProject(phAssetLocalID: assetID)
        let dto = PhotoProjectDTO(
            id: existing?.id ?? input.id,
            phAssetLocalID: assetID,
            createdAt: existing?.createdAt ?? Date(),
            updatedAt: Date(),
            telemetry: input.telemetry ?? existing?.telemetry,
            currentRecipe: viewModel.activeRecipe.clamped(),
            recipeHistory: viewModel.recipeHistory,
            chatHistory: viewModel.chatHistory
        )
        persistenceStore.saveProject(dto)
    }

}
