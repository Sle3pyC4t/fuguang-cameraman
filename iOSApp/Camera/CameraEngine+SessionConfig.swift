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

    // MARK: - Private Session Configuration (Runs on `sessionQueue`)

    internal func configureAndStartOnSessionQueue() {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.isPausedForOverlay = false
            if !self.isSessionConfigured {
                let success = self.configureSessionOnSessionQueue(position: self.cachedCameraPosition)
                guard success else { return }
            }
            if !self.session.isRunning {
                self.session.startRunning()
            }
            let running = self.session.isRunning
            Task { @MainActor [weak self] in
                self?.isSessionRunning = running
            }
        }
    }

    internal nonisolated func configureSessionOnSessionQueue(position: AVCaptureDevice.Position) -> Bool {
        session.beginConfiguration()
        defer { session.commitConfiguration() }

        // Keep audio session under app control so SpeechCommandRecognizer does not kill camera video.
        session.automaticallyConfiguresApplicationAudioSession = false
        session.sessionPreset = .photo

        guard let device = discoverBestCameraDevice(position: position) else {
            publishErrorOnMain(CameraEngineError.noCameraAvailable.localizedDescription)
            return false
        }

        do {
            let input = try AVCaptureDeviceInput(device: device)
            if let existingInput = activeVideoInput {
                session.removeInput(existingInput)
            }
            guard session.canAddInput(input) else {
                publishErrorOnMain(CameraEngineError.configurationFailed("Cannot add video input.").localizedDescription)
                return false
            }
            session.addInput(input)
            activeVideoInput = input
            activeDevice = device
            rotationCoordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        } catch {
            FuguangLog.error("AVCaptureSession input configuration failed", error: error, category: .camera)
            publishErrorOnMain(CameraEngineError.configurationFailed(error.localizedDescription).localizedDescription)
            return false
        }

        // Video Data Output (60fps zero-copy CVPixelBuffer -> MetalPreviewRenderer + 5fps analysis)
        if !session.outputs.contains(videoOutput) {
            videoOutput.alwaysDiscardsLateVideoFrames = true
            videoOutput.videoSettings = [
                kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)
            ]
            videoOutput.setSampleBufferDelegate(self, queue: videoQueue)
            if session.canAddOutput(videoOutput) {
                session.addOutput(videoOutput)
            }
        }
        configureVideoConnectionOrientation()

        // Photo Output (Apple ProRAW / Bayer RAW / HEIF + Depth + Portrait & Semantic Mattes)
        if !session.outputs.contains(photoOutput) {
            if session.canAddOutput(photoOutput) {
                session.addOutput(photoOutput)
            }
        }
        configurePhotoOutputCapabilities(for: device)

        // Compute dynamic zoom coordinate anchor and initial 1.0x main lens zoom.
        let mainRawZoom = computeMainCameraRawZoomFactor(for: device)
        setMainCameraRawZoomFactor(mainRawZoom)
        if position == .back && mainRawZoom > 1.01 {
            do {
                try device.lockForConfiguration()
                let initialRaw = clampRawZoom(mainRawZoom, for: device)
                device.videoZoomFactor = initialRaw
                device.unlockForConfiguration()
            } catch {
                FuguangLog.warning("Initial main-lens zoom lockForConfiguration failed", error: error, category: .camera)
            }
        }

        // Dynamically probe hardware capabilities (no hardcoded device model strings).
        let probedCapabilities = buildCapabilityProfile(for: device)
        setCachedCapabilities(probedCapabilities)

        // Configure iPhone 16 / 18 Pro Camera Control sliders & pickers inside this configuration block.
        cameraControlManager.configureControls(
            on: session,
            device: device,
            capabilities: probedCapabilities,
            pinnedPresets: cachedPinnedPresets,
            selectedPresetID: cachedSelectedPresetID,
            currentAperture: device.lensAperture,
            alreadyInConfiguration: true
        )

        attachKVOObservers(to: device)
        isSessionConfigured = true

        let initialTelemetry = snapshotHardwareTelemetry(from: device, capabilities: probedCapabilities)
        telemetryState.withLock { $0.latestTelemetry = initialTelemetry }

        let effectiveFmt = resolveEffectiveCaptureFormat(requested: cachedCaptureFormat, device: device)
        let flashSupported = photoOutput.supportedFlashModes.contains(.on)
            || photoOutput.supportedFlashModes.contains(.auto)

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            self.capabilities = probedCapabilities
            self.telemetry = initialTelemetry
            self.effectiveCaptureFormat = effectiveFmt
            self.isFlashSupported = flashSupported
            if !probedCapabilities.supportsProRAW && self.captureFormat == .proRAW {
                self.captureFormat = .heif
            }
        }
        return true
    }

    internal nonisolated func reconfigureDeviceOnSessionQueue(position: AVCaptureDevice.Position) {
        detachKVOObservers()
        latestFrameStore.clear()
        _ = configureSessionOnSessionQueue(position: position)
        if !isPausedForOverlay && !session.isRunning {
            session.startRunning()
        }
        let running = session.isRunning
        Task { @MainActor [weak self] in
            self?.isSessionRunning = running
        }
    }

    /// Dynamic hardware discovery — never inspects device model identifier strings.
    internal nonisolated func discoverBestCameraDevice(position: AVCaptureDevice.Position) -> AVCaptureDevice? {
        let preferredTypes: [AVCaptureDevice.DeviceType]
        if position == .back {
            preferredTypes = [
                .builtInTripleCamera,
                .builtInDualWideCamera,
                .builtInDualCamera,
                .builtInWideAngleCamera
            ]
        } else {
            preferredTypes = [
                .builtInTrueDepthCamera,
                .builtInWideAngleCamera
            ]
        }

        let discovery = AVCaptureDevice.DiscoverySession(
            deviceTypes: preferredTypes,
            mediaType: .video,
            position: position
        )
        for deviceType in preferredTypes {
            if let match = discovery.devices.first(where: { $0.deviceType == deviceType }) {
                return match
            }
        }
        return discovery.devices.first
    }

    /// Locks `videoOutput` permanently at `90°` Portrait (zero mid-session reconfiguration on phone rotation!)
    /// and initializes `photoOutput` fallback angle & mirroring inside session configuration.
    internal nonisolated func configureVideoConnectionOrientation() {
        if let videoConnection = videoOutput.connection(with: .video),
           videoConnection.isVideoRotationAngleSupported(90.0) {
            videoConnection.videoRotationAngle = 90.0
        }

        if let photoConnection = photoOutput.connection(with: .video) {
            let fallbackAngle = Self.videoRotationAngle(
                for: getPhysicalOrientation(),
                position: cachedCameraPosition
            )
            if photoConnection.isVideoRotationAngleSupported(fallbackAngle) {
                photoConnection.videoRotationAngle = fallbackAngle
            } else if photoConnection.isVideoRotationAngleSupported(90.0) {
                photoConnection.videoRotationAngle = 90.0
            }
            if photoConnection.isVideoMirroringSupported {
                photoConnection.automaticallyAdjustsVideoMirroring = false
                photoConnection.isVideoMirrored = (cachedCameraPosition == .front && cachedMirrorFrontPhotos)
            }
        }
    }

    /// Computes exact clockwise `AVCaptureConnection.videoRotationAngle` for rear and front iPhone sensors
    /// across `.portrait`, `.landscapeRight` (Dynamic Island left / USB-C right), and `.landscapeLeft`.
    internal nonisolated static func videoRotationAngle(
        for orientation: CameraInterfaceOrientation,
        position: AVCaptureDevice.Position
    ) -> CGFloat {
        switch (position, orientation) {
        case (.front, .portrait):
            return 90.0
        case (.front, .landscapeRight):
            return 180.0
        case (.front, .landscapeLeft):
            return 0.0
        case (_, .portrait):
            return 90.0
        case (_, .landscapeRight):
            return 0.0
        case (_, .landscapeLeft):
            return 180.0
        }
    }

    internal nonisolated func configurePhotoOutputCapabilities(for device: AVCaptureDevice) {
        photoOutput.maxPhotoQualityPrioritization = .quality

        if let maxDim = device.activeFormat.supportedMaxPhotoDimensions.max(by: {
            Int64($0.width) * Int64($0.height) < Int64($1.width) * Int64($1.height)
        }) {
            photoOutput.maxPhotoDimensions = maxDim
        }

        // P0-4 fix: unconditionally sync `isAppleProRAWEnabled` so switching to a non-ProRAW front
        // camera never leaves `isAppleProRAWEnabled = true` on an unsupported device!
        photoOutput.isAppleProRAWEnabled = photoOutput.isAppleProRAWSupported

        if photoOutput.isDepthDataDeliverySupported {
            photoOutput.isDepthDataDeliveryEnabled = true
            photoOutput.isPortraitEffectsMatteDeliveryEnabled = photoOutput.isPortraitEffectsMatteDeliverySupported
            let dynamicSkyType = AVSemanticSegmentationMatte.MatteType(rawValue: "AVSemanticSegmentationMatteTypeSky")
            let desiredMattes: [AVSemanticSegmentationMatte.MatteType] = [.skin, .hair, .teeth, .glasses, dynamicSkyType]
            let supportedMattes = desiredMattes.filter {
                photoOutput.availableSemanticSegmentationMatteTypes.contains($0)
            }
            photoOutput.enabledSemanticSegmentationMatteTypes = supportedMattes
        } else {
            photoOutput.isDepthDataDeliveryEnabled = false
            photoOutput.isPortraitEffectsMatteDeliveryEnabled = false
            photoOutput.enabledSemanticSegmentationMatteTypes = []
        }
    }

    // MARK: - Dynamic Capability Probing (No Hardcoded Device Strings)

    internal nonisolated func computeMainCameraRawZoomFactor(for device: AVCaptureDevice) -> Double {
        let constituents = device.constituentDevices
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
        if constituents.first?.deviceType == .builtInUltraWideCamera, let firstSwitch = switchOvers.first, firstSwitch > 1.0 {
            return firstSwitch
        }
        return 1.0
    }

    internal nonisolated func activeConstituentDevice(for device: AVCaptureDevice) -> AVCaptureDevice {
        if let primary = device.activePrimaryConstituent {
            return primary
        }
        let constituents = device.constituentDevices
        guard !constituents.isEmpty else { return device }
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
        let rawZoom = Double(device.videoZoomFactor)
        var index = 0
        for factor in switchOvers where rawZoom >= factor - 0.01 {
            index += 1
        }
        return constituents[min(index, constituents.count - 1)]
    }

    internal nonisolated func buildCapabilityProfile(for device: AVCaptureDevice) -> CameraCapabilityProfile {
        let format = device.activeFormat
        let activePhysical = activeConstituentDevice(for: device)
        let mainRawZoom = getMainCameraRawZoomFactor()

        let physicalApertureCaps = VariableApertureBridge.probeCapabilities(
            for: activePhysical,
            format: activePhysical.activeFormat
        )
        let allowVirtualFallback = device.constituentDevices.isEmpty
            || activePhysical.deviceType == .builtInWideAngleCamera
        let resolvedApertureCaps: VariableApertureCapabilities
        if physicalApertureCaps.isSupported {
            resolvedApertureCaps = physicalApertureCaps
        } else if allowVirtualFallback {
            let virtualApertureCaps = VariableApertureBridge.probeCapabilities(
                for: device,
                format: format
            )
            resolvedApertureCaps = virtualApertureCaps.isSupported ? virtualApertureCaps : physicalApertureCaps
        } else {
            resolvedApertureCaps = physicalApertureCaps
        }

        let zoomFactors = deriveAvailableDisplayZoomFactors(for: device, mainRawZoom: mainRawZoom)

        let minDurationSec = max(1e-6, format.minExposureDuration.seconds.isFinite ? format.minExposureDuration.seconds : (1.0 / 80_000.0))
        let rawMaxDurationSec = format.maxExposureDuration.seconds.isFinite ? format.maxExposureDuration.seconds : 1.0
        let handheldMaxDurationSec = min(max(rawMaxDurationSec, minDurationSec), 1.0)

        let hasOIS = activePhysical.deviceType != .builtInUltraWideCamera
            && activePhysical.position == .back

        let baseFocalMM = estimateMainEquivalentFocalLengthMM(for: device)

        return CameraCapabilityProfile.fromDynamicProbe(
            deviceClass: "\(device.localizedName) [\(activePhysical.deviceType.rawValue)]",
            availableZoomFactors: zoomFactors,
            minISO: format.minISO,
            maxISO: format.maxISO,
            minShutterSeconds: minDurationSec,
            maxShutterSeconds: handheldMaxDurationSec,
            minExposureTargetBias: device.minExposureTargetBias,
            maxExposureTargetBias: device.maxExposureTargetBias,
            maxWhiteBalanceGain: max(device.maxWhiteBalanceGain, 1.0),
            minLensAperture: resolvedApertureCaps.minAperture,
            maxLensAperture: resolvedApertureCaps.maxAperture,
            currentLensAperture: resolvedApertureCaps.currentAperture,
            supportsCustomApertureExposure: resolvedApertureCaps.isSupported,
            probedApertureStops: resolvedApertureCaps.supportedStops,
            supportsProRAW: photoOutput.isAppleProRAWSupported,
            hasOpticalImageStabilization: hasOIS,
            baseEquivalentFocalLengthMM: baseFocalMM
        )
    }

    internal nonisolated func deriveAvailableDisplayZoomFactors(
        for device: AVCaptureDevice,
        mainRawZoom: Double
    ) -> [Double] {
        let constituents = device.constituentDevices
        let switchOvers = device.virtualDeviceSwitchOverVideoZoomFactors.map { $0.doubleValue }
        // P0-2 fix: bound zoom stops strictly by `maxAvailableVideoZoomFactor` (which drops when depth is enabled).
        let maxRawZoom = min(
            Double(device.maxAvailableVideoZoomFactor),
            Double(device.activeFormat.videoMaxZoomFactor),
            mainRawZoom * 16.0
        )
        let minRawZoom = Double(device.minAvailableVideoZoomFactor)
        let maxDisplayZoom = max(1.0, maxRawZoom / mainRawZoom)
        let minDisplayZoom = min(1.0, minRawZoom / mainRawZoom)

        let maxPhotoPixels = device.activeFormat.supportedMaxPhotoDimensions
            .map { Int64($0.width) * Int64($0.height) }
            .max() ?? 0
        let supports48MPInSensorCrop = maxPhotoPixels >= 40_000_000

        var stops: [Double] = []

        if constituents.first?.deviceType == .builtInUltraWideCamera {
            let uwDisplay = (1.0 / mainRawZoom * 10.0).rounded() / 10.0
            stops.append(uwDisplay)
        }

        stops.append(1.0)

        if (supports48MPInSensorCrop || maxDisplayZoom >= 2.0) && 2.0 <= maxDisplayZoom + 0.01 {
            stops.append(2.0)
        }

        let teleSwitchStartIndex = (constituents.first?.deviceType == .builtInUltraWideCamera) ? 1 : 0
        if switchOvers.count > teleSwitchStartIndex {
            for rawFactor in switchOvers[teleSwitchStartIndex...] {
                let teleDisplay = ((rawFactor / mainRawZoom) * 10.0).rounded() / 10.0
                if teleDisplay > 1.0 && teleDisplay <= maxDisplayZoom + 0.01 {
                    stops.append(teleDisplay)
                    let doubleTele = teleDisplay * 2.0
                    if supports48MPInSensorCrop && doubleTele <= maxDisplayZoom + 0.01 {
                        stops.append(doubleTele)
                    }
                }
            }
        }

        let clampedSorted = stops
            .map { min(max($0, minDisplayZoom), maxDisplayZoom) }
            .sorted()

        var unique: [Double] = []
        for zoom in clampedSorted {
            if let last = unique.last, abs(zoom - last) < 0.05 {
                continue
            }
            unique.append(zoom)
        }
        return unique.isEmpty ? [1.0] : unique
    }

    internal nonisolated func estimateMainEquivalentFocalLengthMM(for device: AVCaptureDevice) -> Double {
        let wideDevice = device.constituentDevices.first(where: { $0.deviceType == .builtInWideAngleCamera }) ?? device
        let fovDegrees = Double(wideDevice.activeFormat.videoFieldOfView)
        guard fovDegrees.isFinite, fovDegrees > 10.0, fovDegrees < 130.0 else {
            return 24.0
        }
        let radians = fovDegrees * .pi / 180.0
        let focal = 36.0 / (2.0 * tan(radians * 0.5))
        return min(max(focal.rounded(), 18.0), 35.0)
    }


    // MARK: - Live Hardware KVO Telemetry

    internal nonisolated func attachKVOObservers(to device: AVCaptureDevice) {
        detachKVOObservers()

        let handleUpdate: @Sendable (AVCaptureDevice) -> Void = { [weak self] dev in
            self?.handleDeviceTelemetryMutation(dev)
        }

        let observations = [
            device.observe(\.iso, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.exposureDuration, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.lensAperture, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.exposureTargetBias, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.exposureTargetOffset, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.videoZoomFactor, options: [.new]) { [weak self] dev, _ in
                if let self = self {
                    self.sessionQueue.async { [weak self] in
                        guard let self = self, self.cachedCaptureFormat == .raw else { return }
                        self.refreshEffectiveCaptureFormatOnSessionQueue()
                    }
                }
                handleUpdate(dev)
            },
            device.observe(\.deviceWhiteBalanceGains, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.lensPosition, options: [.new]) { dev, _ in handleUpdate(dev) },
            device.observe(\.activePrimaryConstituent, options: [.new]) { [weak self] dev, _ in
                self?.sessionQueue.async { [weak self] in
                    self?.refreshCapabilitiesIfNeededOnSessionQueue(for: dev)
                    self?.refreshEffectiveCaptureFormatOnSessionQueue()
                }
                handleUpdate(dev)
            }
        ]
        sessionState.withLock { $0.kvoObservations = observations }
    }

    internal nonisolated func detachKVOObservers() {
        let observations = sessionState.withLock { state -> [NSKeyValueObservation] in
            let copy = state.kvoObservations
            state.kvoObservations = []
            return copy
        }
        for observation in observations {
            observation.invalidate()
        }
    }

    internal nonisolated func refreshCapabilitiesIfNeededOnSessionQueue(for device: AVCaptureDevice) {
        guard isSessionConfigured else { return }
        let updated = buildCapabilityProfile(for: device)
        let current = getCachedCapabilities()
        if updated != current {
            setCachedCapabilities(updated)
            cameraControlManager.updateApertureCapabilities(
                updated,
                on: session,
                currentAperture: device.lensAperture
            )
            Task { @MainActor [weak self] in
                self?.capabilities = updated
            }
        }
    }

    internal nonisolated func handleDeviceTelemetryMutation(_ device: AVCaptureDevice) {
        let now = ProcessInfo.processInfo.systemUptime
        guard let (hist, caps) = telemetryState.withLock({ state -> (HistogramStats, CameraCapabilityProfile)? in
            guard (now - state.lastTelemetryPublishTime) >= Self.telemetryPublishIntervalSeconds else {
                return nil
            }
            state.lastTelemetryPublishTime = now
            return (state.latestHistogram, state.protectedCapabilities)
        }) else {
            return
        }

        let snapshot = snapshotHardwareTelemetry(
            from: device,
            capabilities: caps,
            histogram: hist
        )

        let (manualLocked, baselineLuma) = telemetryState.withLock { state -> (Bool, Float?) in
            state.latestTelemetry = snapshot
            return (state.lockedIsManualExposure, state.lockedBaselineMeanLuma)
        }

        let ambientShifted = computeAmbientLightShift(
            manualLocked: manualLocked,
            baselineLuma: baselineLuma,
            currentLuma: hist.meanLuma,
            exposureOffset: snapshot.exposureTargetOffset
        )

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            if self.telemetry != snapshot {
                self.telemetry = snapshot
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

    internal nonisolated func snapshotHardwareTelemetry(
        from device: AVCaptureDevice,
        capabilities: CameraCapabilityProfile,
        histogram: HistogramStats? = nil
    ) -> CameraTelemetry {
        let (hist, mainRawZoom) = telemetryState.read { state in
            (histogram ?? state.latestHistogram, state.protectedMainCameraRawZoomFactor)
        }

        // P0-5 fix: guard `maxWhiteBalanceGain >= 1.0` before calling `temperatureAndTintValues(for:)`.
        let kelvinValue: Float
        let tintValue: Float
        let maxWBGain = device.maxWhiteBalanceGain
        if maxWBGain.isFinite && maxWBGain >= 1.0 {
            let safeGains = clampedWhiteBalanceGains(
                device.deviceWhiteBalanceGains,
                maxGain: maxWBGain
            )
            let tempTint = device.temperatureAndTintValues(for: safeGains)
            kelvinValue = tempTint.temperature
            tintValue = tempTint.tint
        } else {
            kelvinValue = 5500.0
            tintValue = 0.0
        }

        let rawZoom = Double(device.videoZoomFactor)
        let displayZoom = max(0.5, rawZoom / max(mainRawZoom, 1.0))
        let focalMM = max(10, Int((capabilities.baseEquivalentFocalLengthMM * displayZoom).rounded()))
        let durationSec = device.exposureDuration.seconds

        return CameraTelemetry(
            iso: device.iso,
            shutterSeconds: (durationSec.isFinite && durationSec > 0) ? durationSec : (1.0 / 60.0),
            aperture: device.lensAperture,
            evBias: device.exposureTargetBias,
            exposureTargetOffset: device.exposureTargetOffset,
            zoomFactor: displayZoom,
            equivalentFocalLengthMM: focalMM,
            kelvin: kelvinValue,
            tint: tintValue,
            focusLensPosition: device.lensPosition,
            highlightClipPct: hist.highlightClipPct,
            shadowClipPct: hist.shadowClipPct,
            meanLuma: hist.meanLuma
        )
    }

    internal nonisolated func currentTelemetrySnapshot() -> CameraTelemetry {
        telemetryState.read(\.latestTelemetry)
    }

    /// Detects ambient brightness shift > 2.5 EV while AI exposure override is locked (#43 silent recovery).
    internal nonisolated func computeAmbientLightShift(
        manualLocked: Bool,
        baselineLuma: Float?,
        currentLuma: Float,
        exposureOffset: Float
    ) -> Bool {
        guard manualLocked else { return false }
        if abs(exposureOffset) >= 2.5 {
            return true
        }
        if let base = baselineLuma, base > 0.02, currentLuma > 0.02 {
            let evShift = abs(log2(Double(currentLuma) / Double(base)))
            return evShift >= 2.5
        }
        return false
    }

}
