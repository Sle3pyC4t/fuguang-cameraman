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


// MARK: - Photo Capture Delegate Adapter

internal final class PhotoCaptureDelegateAdapter: NSObject, AVCapturePhotoCaptureDelegate {
    let uniqueID: Int64
    internal let requestedRAW: Bool
    internal let requestedProRAW: Bool
    internal let gradingEngine: GradingEngine
    internal let telemetrySnapshot: CameraTelemetry
    internal let capabilitySnapshot: CameraCapabilityProfile
    internal let recipeSnapshot: ColorRecipe
    internal let virtualBlurSnapshot: Double
    internal let onComplete: (Int64, Result<CapturedPhoto, Error>) -> Void

    internal var capturedData: Data?
    internal var capturedIsRAW: Bool = false
    internal var previewCGImage: CGImage?
    internal var exifOrientation: Int32 = 1
    internal var depthImage: CIImage?
    internal var semanticMasks: SemanticMasks?
    internal var captureError: Error?
    internal var didFinish = false

    init(
        uniqueID: Int64,
        requestedRAW: Bool,
        requestedProRAW: Bool,
        gradingEngine: GradingEngine,
        telemetrySnapshot: CameraTelemetry,
        capabilitySnapshot: CameraCapabilityProfile,
        recipeSnapshot: ColorRecipe,
        virtualBlurSnapshot: Double,
        onComplete: @escaping (Int64, Result<CapturedPhoto, Error>) -> Void
    ) {
        self.uniqueID = uniqueID
        self.requestedRAW = requestedRAW
        self.requestedProRAW = requestedProRAW
        self.gradingEngine = gradingEngine
        self.telemetrySnapshot = telemetrySnapshot
        self.capabilitySnapshot = capabilitySnapshot
        self.recipeSnapshot = recipeSnapshot
        self.virtualBlurSnapshot = virtualBlurSnapshot
        self.onComplete = onComplete
        super.init()
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishProcessingPhoto photo: AVCapturePhoto,
        error: Error?
    ) {
        if let error = error {
            captureError = error
            return
        }

        let orientation = Self.extractExifOrientation(from: photo)
        exifOrientation = orientation

        if let data = photo.fileDataRepresentation() {
            if photo.isRawPhoto || capturedData == nil {
                capturedData = data
                capturedIsRAW = photo.isRawPhoto || requestedRAW
            }
        }

        if previewCGImage == nil {
            let rawPreview: CGImage? = photo.previewCGImageRepresentation() ?? photo.cgImageRepresentation()
            if let rawCG = rawPreview {
                // Bake EXIF orientation into the lightweight preview CGImage (P1-4 fix)
                // so viewfinder gallery thumbnails & BurstPickerView always display upright!
                previewCGImage = Self.makeUprightPreviewCGImage(
                    from: rawCG,
                    exifOrientation: orientation,
                    gradingEngine: gradingEngine
                ) ?? rawCG
            } else if let data = capturedData {
                // Fallback for formats where AVCapturePhoto omits previewCGImageRepresentation (e.g. RAW).
                previewCGImage = Self.makeUprightThumbnailFromData(data, maxPixelSize: 1024)
            }
        }

        if let depthData = photo.depthData {
            depthImage = Self.extractNormalizedBlurDepthMap(
                from: depthData,
                exifOrientation: orientation
            )
        }

        let extractedMasks = Self.extractSemanticMasks(
            from: photo,
            exifOrientation: orientation
        )
        if !extractedMasks.isEmpty {
            semanticMasks = extractedMasks
        }
    }

    func photoOutput(
        _ output: AVCapturePhotoOutput,
        didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings,
        error: Error?
    ) {
        guard !didFinish else { return }
        didFinish = true

        if let error = error ?? captureError {
            onComplete(uniqueID, .failure(CameraEngineError.photoCaptureFailed(error.localizedDescription)))
            return
        }

        guard let imageData = capturedData, !imageData.isEmpty else {
            onComplete(uniqueID, .failure(CameraEngineError.photoCaptureFailed("Empty photo data representation.")))
            return
        }

        let result = CapturedPhoto(
            imageData: imageData,
            isRAW: capturedIsRAW,
            isProRAW: capturedIsRAW && requestedProRAW,
            previewCGImage: previewCGImage,
            exifOrientation: exifOrientation,
            depthDataImage: depthImage,
            semanticMasks: semanticMasks,
            telemetry: telemetrySnapshot,
            capabilities: capabilitySnapshot,
            appliedRecipe: recipeSnapshot,
            virtualApertureBlurRadius: virtualBlurSnapshot
        )
        onComplete(uniqueID, .success(result))
    }

    internal static func extractExifOrientation(from photo: AVCapturePhoto) -> Int32 {
        if let number = photo.metadata[kCGImagePropertyOrientation as String] as? NSNumber {
            return number.int32Value
        }
        if let rawInt = photo.metadata[kCGImagePropertyOrientation as String] as? Int {
            return Int32(rawInt)
        }
        return 1
    }

    internal static func makeUprightPreviewCGImage(
        from rawCG: CGImage,
        exifOrientation: Int32,
        gradingEngine: GradingEngine
    ) -> CGImage? {
        guard exifOrientation >= 2 && exifOrientation <= 8 else {
            return rawCG
        }
        return autoreleasepool {
            let oriented = orientAuxiliaryImage(CIImage(cgImage: rawCG), exifOrientation: exifOrientation)
            return try? gradingEngine.createCGImage(from: oriented)
        }
    }

    internal static func makeUprightThumbnailFromData(_ data: Data, maxPixelSize: Int) -> CGImage? {
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else {
            return nil
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    internal static func orientAuxiliaryImage(_ image: CIImage, exifOrientation: Int32) -> CIImage {
        let oriented = (exifOrientation >= 1 && exifOrientation <= 8)
            ? image.oriented(forExifOrientation: exifOrientation)
            : image
        guard !oriented.extent.isEmpty, oriented.extent.origin != .zero else {
            return oriented
        }
        return oriented.transformed(
            by: CGAffineTransform(translationX: -oriented.extent.origin.x, y: -oriented.extent.origin.y)
        )
    }

    /// Converts `AVDepthData` (disparity in diopters = 1/meters) into an upright, EXIF-oriented,
    /// normalized `[0, 1]` blur weight map where near foreground = `0.0` (sharp) and far background = `1.0` (blur).
    internal static func extractNormalizedBlurDepthMap(
        from depthData: AVDepthData,
        exifOrientation: Int32
    ) -> CIImage? {
        let converted = depthData.converting(toDepthDataType: kCVPixelFormatType_DisparityFloat32)
        let srcBuffer = converted.depthDataMap
        let width = CVPixelBufferGetWidth(srcBuffer)
        let height = CVPixelBufferGetHeight(srcBuffer)
        guard width > 0, height > 0 else { return nil }

        CVPixelBufferLockBaseAddress(srcBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(srcBuffer, .readOnly) }
        guard let srcBase = CVPixelBufferGetBaseAddress(srcBuffer) else { return nil }
        let srcBytesPerRow = CVPixelBufferGetBytesPerRow(srcBuffer)

        var minDisparity = Float.greatestFiniteMagnitude
        var maxDisparity = -Float.greatestFiniteMagnitude
        var finiteCount = 0

        for y in 0..<height {
            let row = srcBase.advanced(by: y * srcBytesPerRow).assumingMemoryBound(to: Float32.self)
            for x in 0..<width {
                let value = row[x]
                if value.isFinite {
                    if value < minDisparity { minDisparity = value }
                    if value > maxDisparity { maxDisparity = value }
                    finiteCount += 1
                }
            }
        }

        let range = maxDisparity - minDisparity
        guard finiteCount > 0, range > 1e-4 else { return nil }

        var dstBufferRef: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_OneComponent32Float,
            nil,
            &dstBufferRef
        )
        guard status == kCVReturnSuccess, let dstBuffer = dstBufferRef else { return nil }

        CVPixelBufferLockBaseAddress(dstBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(dstBuffer, []) }
        guard let dstBase = CVPixelBufferGetBaseAddress(dstBuffer) else { return nil }
        let dstBytesPerRow = CVPixelBufferGetBytesPerRow(dstBuffer)

        for y in 0..<height {
            let srcRow = srcBase.advanced(by: y * srcBytesPerRow).assumingMemoryBound(to: Float32.self)
            let dstRow = dstBase.advanced(by: y * dstBytesPerRow).assumingMemoryBound(to: Float32.self)
            for x in 0..<width {
                let value = srcRow[x]
                if value.isFinite {
                    let normalizedDisparity = min(max((value - minDisparity) / range, 0.0), 1.0)
                    dstRow[x] = 1.0 - normalizedDisparity
                } else {
                    dstRow[x] = 0.0
                }
            }
        }

        let rawBlurImage = CIImage(cvPixelBuffer: dstBuffer)
        guard !rawBlurImage.extent.isEmpty else { return nil }
        return orientAuxiliaryImage(rawBlurImage, exifOrientation: exifOrientation)
    }

    /// Extracts upright EXIF-oriented portrait effects matte and semantic segmentation mattes.
    internal static func extractSemanticMasks(
        from photo: AVCapturePhoto,
        exifOrientation: Int32
    ) -> SemanticMasks {
        let portraitImage = photo.portraitEffectsMatte.map {
            orientAuxiliaryImage(CIImage(cvPixelBuffer: $0.mattingImage), exifOrientation: exifOrientation)
        }
        let skinImage = photo.semanticSegmentationMatte(for: .skin).map {
            orientAuxiliaryImage(CIImage(cvPixelBuffer: $0.mattingImage), exifOrientation: exifOrientation)
        }
        let hairImage = photo.semanticSegmentationMatte(for: .hair).map {
            orientAuxiliaryImage(CIImage(cvPixelBuffer: $0.mattingImage), exifOrientation: exifOrientation)
        }

        let dynamicSkyType = AVSemanticSegmentationMatte.MatteType(rawValue: "AVSemanticSegmentationMatteTypeSky")
        let skyImage = photo.semanticSegmentationMatte(for: dynamicSkyType).map {
            orientAuxiliaryImage(CIImage(cvPixelBuffer: $0.mattingImage), exifOrientation: exifOrientation)
        }

        var subjectImage: CIImage? = portraitImage
        if subjectImage == nil {
            if let skin = skinImage, let hair = hairImage {
                let maxFilter = CIFilter.maximumCompositing()
                maxFilter.inputImage = skin
                maxFilter.backgroundImage = hair
                subjectImage = maxFilter.outputImage ?? skin
            } else {
                subjectImage = skinImage ?? hairImage
            }
        }

        let backgroundImage = subjectImage.map { VisionMaskEngine.invertMask($0, extent: $0.extent) }

        return SemanticMasks(
            subjectMask: subjectImage,
            backgroundMask: backgroundImage,
            skyMask: skyImage,
            skinMask: skinImage,
            hairMask: hairImage
        )
    }
}


extension CameraEngine {

    // MARK: - Still & Burst Photo Capture

    /// Captures a single full-resolution photo (Apple ProRAW / Bayer RAW / HEIF) along with
    /// upright preview, depth data, semantic mattes (when supported), and live optical telemetry.
    public func capturePhoto() async throws -> CapturedPhoto {
        guard authorizationStatus == .authorized else {
            throw CameraEngineError.unauthorized
        }
        guard isSessionRunning else {
            throw CameraEngineError.sessionNotRunning
        }

        latestCaptureSequence &+= 1
        let captureSeq = latestCaptureSequence

        isCapturingPhoto = true
        defer { isCapturingPhoto = false }

        FuguangHapticsEngine.shared.playShutterMechanicalRelease()

        let captured = try await performSinglePhotoCapture()
        if captureSeq >= latestCommittedCaptureSequence {
            latestCommittedCaptureSequence = captureSeq
            lastCapturedPhoto = captured
        }

        // Consumer Autopilot silent post-capture recovery: gently glide exposure/WB back to Auto
        // so the next scene starts clean without any manual unlock button.
        if isSilentAutoRecoveryEnabled && isHardwareLockedByAI {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 450_000_000)
                guard let self = self, self.isSilentAutoRecoveryEnabled, self.isHardwareLockedByAI else { return }
                await self.resetToAutomatic()
            }
        }

        return captured
    }

    /// Captures a bounded burst sequence (`2...6` frames) stored into `burstBuffer`
    /// for AI multi-shot selection via `DeepSeekClient.selectBestBurstShot`.
    public func captureBurst(
        count: Int = 5,
        intervalSeconds: TimeInterval = 0.18
    ) async throws -> [CapturedPhoto] {
        guard authorizationStatus == .authorized else {
            throw CameraEngineError.unauthorized
        }
        guard isSessionRunning else {
            throw CameraEngineError.sessionNotRunning
        }
        guard !isCapturingBurst else {
            throw CameraEngineError.captureInProgress
        }

        let targetCount = min(max(count, 2), 6)
        let safeIntervalNs = UInt64(max(0.05, min(intervalSeconds, 1.0)) * 1_000_000_000)

        isCapturingBurst = true
        burstBuffer = []
        defer { isCapturingBurst = false }

        var frames: [CapturedPhoto] = []
        frames.reserveCapacity(targetCount)

        for index in 0..<targetCount {
            if Task.isCancelled { break }
            latestCaptureSequence &+= 1
            let frameSeq = latestCaptureSequence
            let frame = try await performSinglePhotoCapture(forceFastHEIFForBurst: true)
            frames.append(frame)
            burstBuffer = frames
            if frameSeq >= latestCommittedCaptureSequence {
                latestCommittedCaptureSequence = frameSeq
                lastCapturedPhoto = frame
            }

            if index + 1 < targetCount {
                try? await Task.sleep(nanoseconds: safeIntervalNs)
            }
        }

        guard !frames.isEmpty else {
            throw CameraEngineError.photoCaptureFailed("No burst frames captured.")
        }
        return frames
    }

    /// Clears in-memory burst frames after selection to reclaim RAM promptly.
    public func clearBurstBuffer() {
        burstBuffer = []
    }

    /// Releases heavy raw image bytes (`~75MB` ProRAW) and auxiliary buffers from `lastCapturedPhoto`
    /// once PhotoKit persistence finishes, preserving the lightweight preview thumbnail and metadata (#109 P1-18).
    public func releaseRawDataForLastCapturedPhoto() {
        guard let current = lastCapturedPhoto, !current.imageData.isEmpty else { return }
        lastCapturedPhoto = CapturedPhoto(
            id: current.id,
            capturedAt: current.capturedAt,
            imageData: Data(),
            isRAW: current.isRAW,
            isProRAW: current.isProRAW,
            previewCGImage: current.previewCGImage,
            exifOrientation: current.exifOrientation,
            depthDataImage: nil,
            semanticMasks: nil,
            telemetry: current.telemetry,
            capabilities: current.capabilities,
            appliedRecipe: current.appliedRecipe,
            virtualApertureBlurRadius: current.virtualApertureBlurRadius
        )
    }


    // MARK: - Single Photo Capture Plumbing

    internal func performSinglePhotoCapture(forceFastHEIFForBurst: Bool = false) async throws -> CapturedPhoto {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self = self else {
                    continuation.resume(throwing: CameraEngineError.sessionNotRunning)
                    return
                }
                guard self.session.isRunning, let device = self.activeDevice else {
                    continuation.resume(throwing: CameraEngineError.sessionNotRunning)
                    return
                }

                let desiredFormat: CapturePhotoFormat = forceFastHEIFForBurst ? .heif : self.cachedCaptureFormat
                let settingsResult = self.makePhotoSettings(
                    for: desiredFormat,
                    device: device,
                    allowFlash: !forceFastHEIFForBurst
                )
                let settings = settingsResult.settings

                let physicalOrient = self.getPhysicalOrientation()

                // P1-5 & V2.3 Portrait-Lock-Immune Capture: prefer RotationCoordinator's hardware-exact gravity
                // capture angle, falling back to physical gravity orientation, and safely mirror front captures!
                if let photoConnection = self.photoOutput.connection(with: .video) {
                    let fallbackAngle = Self.videoRotationAngle(
                        for: physicalOrient,
                        position: self.cachedCameraPosition
                    )
                    let targetAngle = self.rotationCoordinator?.videoRotationAngleForHorizonLevelCapture ?? fallbackAngle
                    if photoConnection.isVideoRotationAngleSupported(targetAngle) {
                        photoConnection.videoRotationAngle = targetAngle
                    } else if photoConnection.isVideoRotationAngleSupported(fallbackAngle) {
                        photoConnection.videoRotationAngle = fallbackAngle
                    }
                    if photoConnection.isVideoMirroringSupported {
                        photoConnection.automaticallyAdjustsVideoMirroring = false
                        photoConnection.isVideoMirrored = (self.cachedCameraPosition == .front && self.cachedMirrorFrontPhotos)
                    }
                }

                let caps = self.buildCapabilityProfile(for: device)
                let telemetrySnapshot = self.snapshotHardwareTelemetry(from: device, capabilities: caps)

                var captureRecipe = self.cachedRecipe
                if self.cachedCaptureAspectRatio != .ratio4x3 {
                    captureRecipe.geometry.aspectRatio = self.cachedCaptureAspectRatio.exportAspectRatioPreset(
                        for: physicalOrient
                    )
                }

                let engine = self
                let adapter = PhotoCaptureDelegateAdapter(
                    uniqueID: settings.uniqueID,
                    requestedRAW: settingsResult.isRAW,
                    requestedProRAW: settingsResult.isProRAW,
                    gradingEngine: engine.gradingEngine,
                    telemetrySnapshot: telemetrySnapshot,
                    capabilitySnapshot: caps,
                    recipeSnapshot: captureRecipe,
                    virtualBlurSnapshot: engine.cachedVirtualBlurRadius
                ) { [weak engine] finishedID, result in
                    if let activeEngine = engine {
                        activeEngine.sessionState.withLock { state in
                            state.inFlightPhotoCaptures.removeValue(forKey: finishedID)
                        }
                    }
                    continuation.resume(with: result)
                }

                engine.sessionState.withLock { state in
                    state.inFlightPhotoCaptures[settings.uniqueID] = adapter
                }
                engine.photoOutput.capturePhoto(with: settings, delegate: adapter)
            }
        }
    }

    internal nonisolated func resolveEffectiveCaptureFormat(
        requested: CapturePhotoFormat,
        device: AVCaptureDevice
    ) -> CapturePhotoFormat {
        if requested == .proRAW,
           photoOutput.isAppleProRAWEnabled,
           photoOutput.availableRawPhotoPixelFormatTypes.contains(where: {
               AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
           }) {
            return .proRAW
        }

        let isAtNativeRawZoom = abs(Double(device.videoZoomFactor) - 1.0) < 0.001
        if requested == .raw,
           isAtNativeRawZoom,
           photoOutput.availableRawPhotoPixelFormatTypes.contains(where: {
               AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
           }) {
            return .raw
        }

        return .heif
    }

    internal nonisolated func refreshEffectiveCaptureFormatOnSessionQueue() {
        guard let device = activeDevice else { return }
        let resolved = resolveEffectiveCaptureFormat(requested: cachedCaptureFormat, device: device)
        Task { @MainActor [weak self] in
            if self?.effectiveCaptureFormat != resolved {
                self?.effectiveCaptureFormat = resolved
            }
        }
    }

    internal nonisolated func makePhotoSettings(
        for format: CapturePhotoFormat,
        device: AVCaptureDevice,
        allowFlash: Bool = true
    ) -> (settings: AVCapturePhotoSettings, isRAW: Bool, isProRAW: Bool) {
        let supportedDimensions = device.activeFormat.supportedMaxPhotoDimensions
        let isMaxPhotoDimValid = supportedDimensions.contains(where: {
            $0.width == photoOutput.maxPhotoDimensions.width
                && $0.height == photoOutput.maxPhotoDimensions.height
        })

        let effectiveAllowFlash = allowFlash && device.torchMode != .on && !device.isTorchActive

        // 1. Apple ProRAW (iPhone 18 Pro)
        if format == .proRAW,
           photoOutput.isAppleProRAWEnabled,
           let proRAWFormat = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
               AVCapturePhotoOutput.isAppleProRAWPixelFormat($0)
           }) {
            let settings = AVCapturePhotoSettings(rawPixelFormatType: proRAWFormat)
            settings.photoQualityPrioritization = .quality
            if isMaxPhotoDimValid {
                settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
            }
            applyConfiguredFlashMode(to: settings, allowFlash: effectiveAllowFlash)
            attachThumbnailPreviewFormat(to: settings)
            return (settings, true, true)
        }

        // 2. Bayer RAW (iPhone 16 / fallback): requires `.speed` AND raw videoZoomFactor == 1.0.
        let isAtNativeRawZoom = abs(Double(device.videoZoomFactor) - 1.0) < 0.001
        if format == .raw,
           isAtNativeRawZoom,
           let bayerRAWFormat = photoOutput.availableRawPhotoPixelFormatTypes.first(where: {
               AVCapturePhotoOutput.isBayerRAWPixelFormat($0)
           }) {
            let settings = AVCapturePhotoSettings(rawPixelFormatType: bayerRAWFormat)
            settings.photoQualityPrioritization = .speed
            applyConfiguredFlashMode(to: settings, allowFlash: effectiveAllowFlash)
            attachThumbnailPreviewFormat(to: settings)
            return (settings, true, false)
        }

        // 3. Processed High-Efficiency HEIF (supports Depth + Portrait & Semantic Mattes)
        let settings: AVCapturePhotoSettings
        if photoOutput.availablePhotoCodecTypes.contains(.hevc) {
            settings = AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
        } else {
            settings = AVCapturePhotoSettings()
        }

        settings.photoQualityPrioritization = .quality
        applyConfiguredFlashMode(to: settings, allowFlash: effectiveAllowFlash)
        attachThumbnailPreviewFormat(to: settings)

        if photoOutput.isDepthDataDeliveryEnabled {
            settings.isDepthDataDeliveryEnabled = true
            settings.embedsDepthDataInPhoto = true
            if photoOutput.isPortraitEffectsMatteDeliveryEnabled {
                settings.isPortraitEffectsMatteDeliveryEnabled = true
                settings.embedsPortraitEffectsMatteInPhoto = true
            }
            if !photoOutput.enabledSemanticSegmentationMatteTypes.isEmpty {
                settings.enabledSemanticSegmentationMatteTypes = photoOutput.enabledSemanticSegmentationMatteTypes
                settings.embedsSemanticSegmentationMattesInPhoto = true
            }
        } else if isMaxPhotoDimValid {
            settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
        }

        return (settings, false, false)
    }

    internal nonisolated func applyConfiguredFlashMode(
        to settings: AVCapturePhotoSettings,
        allowFlash: Bool
    ) {
        let desired: AVCaptureDevice.FlashMode = allowFlash ? cachedFlashMode.avFlashMode : .off
        if photoOutput.supportedFlashModes.contains(desired) {
            settings.flashMode = desired
        } else if photoOutput.supportedFlashModes.contains(.off) {
            settings.flashMode = .off
        }
    }

    internal nonisolated func attachThumbnailPreviewFormat(to settings: AVCapturePhotoSettings) {
        if let previewType = settings.availablePreviewPhotoPixelFormatTypes.first {
            settings.previewPhotoFormat = [
                kCVPixelBufferPixelFormatTypeKey as String: previewType,
                kCVPixelBufferWidthKey as String: 1024,
                kCVPixelBufferHeightKey as String: 1024
            ]
        }
    }

}
