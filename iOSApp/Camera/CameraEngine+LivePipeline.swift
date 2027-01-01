@preconcurrency import AVFoundation
import Combine
import CoreGraphics
@preconcurrency import CoreImage
import CoreImage.CIFilterBuiltins
@preconcurrency import CoreMedia
@preconcurrency import CoreVideo
import Foundation
import ImageIO
import FuguangCore
#if canImport(UIKit)
@preconcurrency import UIKit
#endif


extension CameraEngine {

    // MARK: - Format, Recipe, Filter Intensity & Preset Controls

    /// Returns the effective recipe currently rendered in preview (`activeRecipe` scaled by `filterIntensity`).
    public func activeEffectiveRecipe() -> ColorRecipe {
        activeRecipe.interpolated(strength: filterIntensity)
    }

    /// Selects capture photo encoding format (`.heif`, `.raw`, `.proRAW`), validating hardware support.
    public func setCaptureFormat(_ format: CapturePhotoFormat) {
        let resolved: CapturePhotoFormat
        if format == .proRAW && !capabilities.supportsProRAW {
            resolved = .heif
        } else {
            resolved = format
        }
        captureFormat = resolved
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedCaptureFormat = resolved
            self.refreshEffectiveCaptureFormatOnSessionQueue()
        }
    }

    /// Updates pinned presets exposed in both viewfinder strip and hardware Camera Control picker.
    public func setPinnedPresets(_ presets: [UserPresetDTO], selectedPresetID: UUID? = nil) {
        let effectivePresets = presets.isEmpty ? UserPresetDTO.builtInPresets : presets
        if let selectedPresetID = selectedPresetID {
            activePresetID = selectedPresetID
        }
        let targetSelectedID = selectedPresetID ?? activePresetID

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedPinnedPresets = effectivePresets
            self.cachedSelectedPresetID = targetSelectedID
            // P0-1 fix: only mutate AVCaptureSession.controls once session & controls delegate are configured.
            guard self.isSessionConfigured else { return }
            self.cameraControlManager.updatePinnedPresets(
                effectivePresets,
                selectedPresetID: targetSelectedID,
                on: self.session
            )
        }
    }

    /// Applies a live `ColorRecipe` at optional `intensity` (`0...1`, default `1.0`) to 60fps Metal preview
    /// and subsequent captures.
    public func setLiveRecipe(
        _ recipe: ColorRecipe,
        presetID: UUID? = nil,
        intensity: Double = 1.0
    ) {
        let sanitized = recipe.clamped()
        let clampedIntensity = intensity.isFinite ? min(max(intensity, 0.0), 1.0) : 1.0
        let effective = sanitized.interpolated(strength: clampedIntensity)

        activeRecipe = sanitized
        filterIntensity = clampedIntensity
        activePresetID = presetID
        previewRenderer.updateRecipe(effective)
        updateLiveMaskDemand()

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedRecipe = effective
            self.cachedSelectedPresetID = presetID
            guard self.isSessionConfigured else { return }
            if let presetID = presetID {
                self.cameraControlManager.syncSelectedPreset(id: presetID)
            }
        }
    }

    /// Smoothly morphs the 60fps Metal preview into `recipe` over `duration` seconds (`0.45s` optical develop)
    /// entirely off `@MainActor`, while updating `activeRecipe` and capture `cachedRecipe` for WYSIWYG output.
    public func animateLivePreviewRecipe(
        to recipe: ColorRecipe,
        presetID: UUID? = nil,
        intensity: Double = 1.0,
        duration: TimeInterval = 0.45
    ) {
        let sanitized = recipe.clamped()
        let clampedIntensity = intensity.isFinite ? min(max(intensity, 0.0), 1.0) : 1.0
        let effective = sanitized.interpolated(strength: clampedIntensity)

        activeRecipe = sanitized
        filterIntensity = clampedIntensity
        activePresetID = presetID
        previewRenderer.animateRecipe(to: effective, duration: duration)
        updateLiveMaskDemand()

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedRecipe = effective
            self.cachedSelectedPresetID = presetID
            guard self.isSessionConfigured else { return }
            if let presetID = presetID {
                self.cameraControlManager.syncSelectedPreset(id: presetID)
            }
        }
    }

    /// Smoothly scales the active filter look between `0.0` (Original) and `1.0` (Full Recipe) at 60fps.
    public func setFilterIntensity(_ intensity: Double) {
        let clamped = intensity.isFinite ? min(max(intensity, 0.0), 1.0) : 1.0
        filterIntensity = clamped
        let effective = activeRecipe.interpolated(strength: clamped)
        previewRenderer.updateRecipe(effective)
        updateLiveMaskDemand()

        sessionQueue.async { [weak self] in
            self?.cachedRecipe = effective
        }
    }

    /// Applies a `UserPresetDTO` to live preview and synchronizes Camera Control picker selection safely.
    public func applyPreset(_ preset: UserPresetDTO) {
        setLiveRecipe(preset.recipe, presetID: preset.id, intensity: 1.0)
    }


    // MARK: - Live Preview Frame Snapshot for DeepSeek AI Director & Preset Thumbnails

    /// Maximum acceptable age (seconds) for cached preview frames sent to AI vision pipelines.
    private nonisolated static let maxPreviewFrameAgeSeconds: TimeInterval = 1.5

    /// Returns `true` once the active lens (`cameraPosition`) has delivered a fresh live preview frame
    /// within `maxAgeSeconds` (used after `switchCamera(to:)` to wait for ISP warm-up before AI reads).
    public func hasFreshPreviewFrameForCurrentCamera(maxAgeSeconds: TimeInterval = 1.5) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        guard let frame = latestFrameStore.snapshotWithMetadata() else { return false }
        return frame.cameraPosition == cameraPosition && (now - frame.timestamp) <= maxAgeSeconds
    }

    /// Captures the latest live viewfinder frame downscaled to `maxEdge` (default `640px`), mirrored for
    /// front camera and rotated upright for physical gravity orientation (fast GPU downscale before readback).
    public func captureCurrentPreviewCGImage(maxEdge: CGFloat = 640) -> CGImage? {
        let now = ProcessInfo.processInfo.systemUptime
        guard let frame = latestFrameStore.snapshotWithMetadata(),
              frame.cameraPosition == cameraPosition,
              (now - frame.timestamp) <= Self.maxPreviewFrameAgeSeconds else {
            return nil
        }
        let isFront = (cameraPosition == .front)
        let physicalOrient = physicalOrientation
        let engine = gradingEngine
        return Self.renderOrientedPreviewCGImage(
            from: frame.pixelBuffer,
            maxEdge: maxEdge,
            isFrontCamera: isFront,
            physicalOrientation: physicalOrient,
            gradingEngine: engine
        )
    }

    /// Samples the latest live preview frame as a 16×16 grayscale luminance grid entirely OFF `@MainActor`
    /// (`0ms` main-thread stall) for visual pose-change and settle detection during `wait_for_ready`.
    public func capturePreviewGrayscale16x16() async -> [UInt8]? {
        let now = ProcessInfo.processInfo.systemUptime
        guard let frame = latestFrameStore.snapshotWithMetadata(),
              frame.cameraPosition == cameraPosition,
              (now - frame.timestamp) <= Self.maxPreviewFrameAgeSeconds else {
            return nil
        }
        let isFront = (cameraPosition == .front)
        let physicalOrient = physicalOrientation
        let engine = gradingEngine
        let bufferBox = SendablePixelBufferBox(pixelBuffer: frame.pixelBuffer)

        return await Task.detached(priority: .utility) {
            autoreleasepool {
                guard let cgImage = Self.renderOrientedPreviewCGImage(
                    from: bufferBox.pixelBuffer,
                    maxEdge: 64,
                    isFrontCamera: isFront,
                    physicalOrientation: physicalOrient,
                    gradingEngine: engine
                ) else { return nil }
                let size = 16
                var pixels = [UInt8](repeating: 0, count: size * size)
                guard let ctx = CGContext(
                    data: &pixels,
                    width: size,
                    height: size,
                    bitsPerComponent: 8,
                    bytesPerRow: size,
                    space: CGColorSpaceCreateDeviceGray(),
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                ) else { return nil }
                ctx.interpolationQuality = .low
                ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))
                return pixels
            }
        }.value
    }

    /// GPU-downscales the latest portrait `CVPixelBuffer` to `preset.maxEdge` (default `512px`),
    /// mirrors front-camera frames, rotates upright via `GradingEngine.orientPortraitFrameForAI`,
    /// optionally overlays the V2.4 golden subject-selection box (`annotatedSelection`) on the AI copy only,
    /// and encodes JPEG entirely OFF `@MainActor` (`62.5ms -> 0ms` main-thread cost — #137 Section 2 #2).
    public func captureCurrentPreviewForAI(
        preset: ImageEncodingPreset = .viewfinder,
        annotatedSelection: UserSubjectSelection? = nil
    ) async throws -> EncodedImageResult {
        let now = ProcessInfo.processInfo.systemUptime
        guard let frame = latestFrameStore.snapshotWithMetadata(),
              frame.cameraPosition == cameraPosition,
              (now - frame.timestamp) <= Self.maxPreviewFrameAgeSeconds else {
            throw CameraEngineError.previewFrameUnavailable
        }
        let isFront = (cameraPosition == .front)
        let physicalOrient = physicalOrientation
        let engine = gradingEngine
        let selectionSnapshot = annotatedSelection?.clamped()
        let bufferBox = SendablePixelBufferBox(pixelBuffer: frame.pixelBuffer)

        return try await Task.detached(priority: .userInitiated) {
            try autoreleasepool {
                guard let cgImage = Self.renderOrientedPreviewCGImage(
                    from: bufferBox.pixelBuffer,
                    maxEdge: CGFloat(preset.maxEdge),
                    isFrontCamera: isFront,
                    physicalOrientation: physicalOrient,
                    gradingEngine: engine,
                    annotatedSelection: selectionSnapshot
                ) else {
                    throw CameraEngineError.previewFrameUnavailable
                }
                return try ImageEncoder.encode(cgImage: cgImage, preset: preset)
            }
        }.value
    }

    internal nonisolated static func renderOrientedPreviewCGImage(
        from pixelBuffer: CVPixelBuffer,
        maxEdge: CGFloat,
        isFrontCamera: Bool,
        physicalOrientation: CameraInterfaceOrientation,
        gradingEngine: GradingEngine,
        annotatedSelection: UserSubjectSelection? = nil
    ) -> CGImage? {
        autoreleasepool {
            var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
            guard !ciImage.extent.isEmpty, !ciImage.extent.isInfinite else { return nil }
            if ciImage.extent.origin != .zero {
                ciImage = ciImage.transformed(
                    by: CGAffineTransform(translationX: -ciImage.extent.origin.x, y: -ciImage.extent.origin.y)
                )
            }

            // 1. GPU-downscale BEFORE createCGImage readback (eliminates 62.5ms 12MP readback stall!).
            let longestEdge = max(ciImage.extent.width, ciImage.extent.height)
            if maxEdge > 1.0 && longestEdge > maxEdge {
                let scale = maxEdge / longestEdge
                ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }

            // 2. Mirror horizontally in portrait screen space for front selfie camera BEFORE upright rotation
            //    so both rear & front frames share identical screen-edge orientation for orientPortraitFrameForAI.
            if isFrontCamera && !ciImage.extent.isEmpty {
                let width = ciImage.extent.width
                ciImage = ciImage.transformed(
                    by: CGAffineTransform(scaleX: -1.0, y: 1.0)
                        .concatenating(CGAffineTransform(translationX: width, y: 0.0))
                )
            }

            // 3. Rotate upright for DeepSeek Vision using physical gravity orientation (Portrait-Lock-immune!).
            ciImage = GradingEngine.orientPortraitFrameForAI(
                ciImage,
                physicalOrientation: physicalOrientation
            )

            // 4. Optional V2.4 visual subject prompt: paint crisp amber-gold target box on the <=512px AI copy
            //    (live 60fps preview & saved photos remain 100% untouched!).
            if let selection = annotatedSelection {
                ciImage = GradingEngine.annotateSubjectSelection(
                    on: ciImage,
                    selection: selection
                )
            }

            return try? gradingEngine.createCGImage(from: ciImage)
        }
    }



    internal func updateLiveMaskDemand() {
        let local = activeEffectiveRecipe().local
        let needsMasks = thermalDegradationLevel == .none && (
            virtualApertureBlurRadius > 0.1
            || local.backgroundBlurRadius > 0.1
            || abs(local.subjectExposure) > 0.01
            || abs(local.subjectWarmth) > 5.0
            || abs(local.backgroundExposure) > 0.01
        )

        analysisState.withLock { $0.shouldRunLiveMasks = needsMasks }

        if !needsMasks {
            previewRenderer.updateMasks(nil)
        }
    }

}

// MARK: - AVCaptureVideoDataOutputSampleBufferDelegate (60fps Preview + 5fps Analysis)

extension CameraEngine: AVCaptureVideoDataOutputSampleBufferDelegate {

    public nonisolated func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // 1. Zero-copy 60fps handoff to MetalPreviewRenderer and timestamped latest frame buffer.
        let now = ProcessInfo.processInfo.systemUptime
        let framePosition = (connection.inputPorts.first?.input as? AVCaptureDeviceInput)?.device.position
            ?? cachedCameraPosition
        latestFrameStore.store(pixelBuffer, cameraPosition: framePosition, timestamp: now)
        previewRenderer.enqueueFrame(pixelBuffer)

        // 2. Throttled 5fps (2fps in V4.0 Studio mode or under moderate thermal load, disabled under severe/background/suspended) Histogram + Vision masks (#112 P0-B).
        let (shouldDispatch, runMasks) = analysisState.withLock { state -> (Bool, Bool) in
            let tier = state.currentThermalTier
            let studioMode = state.isStudioThermalProfileActive
            let minInterval: TimeInterval = (tier == .none && !studioMode) ? 0.20 : 0.50
            let masksEnabled = state.shouldRunLiveMasks && (tier == .none) && !studioMode
            let canDispatch = state.isAppActiveForAnalysis
                && !state.isAnalysisSuspendedFlag
                && (tier < .severe)
                && !state.isAnalysisInFlight
                && ((now - state.lastAnalysisTimestamp) >= minInterval)
            if canDispatch {
                state.isAnalysisInFlight = true
                state.lastAnalysisTimestamp = now
            }
            return (canDispatch, masksEnabled)
        }

        guard shouldDispatch else { return }

        let bufferBox = SendablePixelBufferBox(pixelBuffer: pixelBuffer)
        analysisQueue.async { [weak self] in
            guard let self = self else { return }
            defer {
                self.analysisState.withLock { $0.isAnalysisInFlight = false }
            }

            // Re-verify active foreground state immediately before GPU work to guarantee zero background Metal crashes (#112 P0-B).
            let canRunGPUWork = self.analysisState.read { state in
                state.isAppActiveForAnalysis && !state.isAnalysisSuspendedFlag && state.currentThermalTier < .severe
            }
            guard canRunGPUWork else { return }

            let stats = autoreleasepool {
                self.histogramAnalyzer.analyze(pixelBuffer: bufferBox.pixelBuffer)
            }

            let (updatedTelemetry, manualLocked, baselineLuma) = self.telemetryState.withLock { state -> (CameraTelemetry, Bool, Float?) in
                state.latestHistogram = stats
                let updated = CameraTelemetry(
                    iso: state.latestTelemetry.iso,
                    shutterSeconds: state.latestTelemetry.shutterSeconds,
                    aperture: state.latestTelemetry.aperture,
                    evBias: state.latestTelemetry.evBias,
                    exposureTargetOffset: state.latestTelemetry.exposureTargetOffset,
                    zoomFactor: state.latestTelemetry.zoomFactor,
                    equivalentFocalLengthMM: state.latestTelemetry.equivalentFocalLengthMM,
                    kelvin: state.latestTelemetry.kelvin,
                    tint: state.latestTelemetry.tint,
                    focusLensPosition: state.latestTelemetry.focusLensPosition,
                    highlightClipPct: stats.highlightClipPct,
                    shadowClipPct: stats.shadowClipPct,
                    meanLuma: stats.meanLuma
                )
                state.latestTelemetry = updated
                return (updated, state.lockedIsManualExposure, state.lockedBaselineMeanLuma)
            }

            if runMasks {
                let stillActiveForMasks = self.analysisState.read { state in
                    state.isAppActiveForAnalysis && !state.isAnalysisSuspendedFlag && state.currentThermalTier == .none
                }
                if stillActiveForMasks {
                    let masks = autoreleasepool {
                        let ciImage = CIImage(cvPixelBuffer: bufferBox.pixelBuffer)
                        return self.visionMaskEngine.extractMasks(
                            from: ciImage,
                            mode: .automatic,
                            featherRadius: 3.0
                        )
                    }
                    self.previewRenderer.updateMasks(masks.isEmpty ? nil : masks)
                }
            }

            let ambientShifted = self.computeAmbientLightShift(
                manualLocked: manualLocked,
                baselineLuma: baselineLuma,
                currentLuma: stats.meanLuma,
                exposureOffset: updatedTelemetry.exposureTargetOffset
            )

            let publishNow = ProcessInfo.processInfo.systemUptime
            let shouldPublishTelemetry = self.telemetryState.withLock { state -> Bool in
                let shouldPublish = (publishNow - state.lastTelemetryPublishTime) >= Self.telemetryPublishIntervalSeconds
                if shouldPublish {
                    state.lastTelemetryPublishTime = publishNow
                }
                return shouldPublish
            }

            Task { @MainActor [weak self] in
                guard let self = self else { return }
                self.histogramStats = stats
                if shouldPublishTelemetry && self.telemetry != updatedTelemetry {
                    self.telemetry = updatedTelemetry
                }
                if ambientShifted && self.isSilentAutoRecoveryEnabled {
                    if self.isAmbientLightChangedWarning {
                        self.isAmbientLightChangedWarning = false
                    }
                    self.triggerSilentAmbientRecoveryIfNeeded()
                } else if self.isAmbientLightChangedWarning != ambientShifted {
                    self.isAmbientLightChangedWarning = ambientShifted
                }
            }
        }
    }
}
