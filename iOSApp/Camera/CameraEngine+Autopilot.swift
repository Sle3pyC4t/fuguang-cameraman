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

    // MARK: - Closed-Loop AI Autopilot Hardware Execution

    /// Solves `command` via `ExposureSolver` against live telemetry & capabilities and applies every
    /// hardware parameter atomically inside `device.lockForConfiguration()` on `sessionQueue`.
    ///
    /// - Parameter allowZoomOverride: When `false` (default in Consumer Autopilot mode), suppresses
    ///   unsolicited AI zoom jumps so framing never surprises the user; pass `true` when the user
    ///   explicitly gave a voice/text command.
    @discardableResult
    public func apply(
        hardwareCommand command: HardwareControlCommand,
        allowZoomOverride: Bool = false
    ) async -> SolvedHardwarePlan {
        let previousTelemetry = telemetry
        let effectiveCommand: HardwareControlCommand
        if allowZoomOverride {
            effectiveCommand = command
        } else {
            var stripped = command
            stripped.zoomFactor = nil
            effectiveCommand = stripped
        }

        let plan: SolvedHardwarePlan = await withCheckedContinuation { continuation in
            sessionQueue.async { [weak self] in
                guard let self = self else {
                    let fallback = ExposureSolver.solve(
                        command: effectiveCommand,
                        telemetry: .neutral,
                        capabilities: .iPhone16Main
                    )
                    continuation.resume(returning: fallback)
                    return
                }
                let result = self.solveAndApplyOnSessionQueue(command: effectiveCommand)
                continuation.resume(returning: result)
            }
        }

        lastSolvedPlan = plan
        activeExposureMode = plan.mode
        isHardwareLockedByAI = (plan.mode != .autoWithBias)
            || (plan.whiteBalance != nil)
            || (abs(plan.resolvedEVBias ?? 0.0) > 0.05)
            || (plan.focusLensPosition != nil)
            || (plan.virtualBlurRadius > 0.05)
        isAmbientLightChangedWarning = false

        let effectivePreviewBlur = (thermalDegradationLevel >= .moderate) ? 0.0 : plan.virtualBlurRadius
        virtualApertureBlurRadius = plan.virtualBlurRadius
        previewRenderer.updateVirtualApertureBlurRadius(effectivePreviewBlur)
        updateLiveMaskDemand()

        if plan.usesPhysicalVariableAperture {
            cameraControlManager.syncSelectedAperture(plan.resolvedPhysicalAperture)
            if abs(plan.resolvedPhysicalAperture - previousTelemetry.aperture) > 0.05 {
                FuguangHapticsEngine.shared.playApertureBladeClick()
            }
        }
        if let targetZoom = plan.zoomFactor,
           abs(targetZoom - previousTelemetry.zoomFactor) > 0.25 {
            FuguangHapticsEngine.shared.playZoomRampCadence(steps: 4)
        }

        // Pulse changed pro parameters in warm Leica amber for 1.2s on the Cinema Autopilot Dashboard!
        let adjustedFields = computeAdjustedTelemetryFields(plan: plan, previous: previousTelemetry)
        if !adjustedFields.isEmpty {
            pulseRecentlyAdjustedFields(adjustedFields)
        }

        return plan
    }

    /// Applies both the hardware control command and optional live preview recipe from a `DirectorDecision`.
    ///
    /// Smart Zoom Guard (V2.2 Final, #111 Gate 2 #2):
    /// - During initial framing (`isVerificationPass == false`), auto-zooms ONLY when `.zoomIn` resolves strictly
    ///   above `currentDisplayZoom + 0.15` or `.zoomOut` resolves strictly below `currentDisplayZoom - 0.15`,
    ///   snapping cleanly onto `capabilities.availableZoomFactors`.
    /// - During verification passes (`isVerificationPass == true`), suppresses unsolicited zoom jumps unless
    ///   `allowZoomOverride == true`.
    @discardableResult
    public func apply(
        directorDecision decision: DirectorDecision,
        allowZoomOverride: Bool = false,
        isVerificationPass: Bool = false
    ) async -> SolvedHardwarePlan {
        let sanitized = decision.clamped()
        let guidanceDir = sanitized.guidance?.direction
        let isSmartZoomCue = !isVerificationPass && (guidanceDir == .zoomIn || guidanceDir == .zoomOut)

        var hardware = sanitized.hardware
        if isSmartZoomCue && hardware.zoomFactor == nil,
           let recommendedZoom = sanitized.guidance?.recommendedZoomFactor {
            hardware.zoomFactor = recommendedZoom
        }

        var effectiveAllowZoom = allowZoomOverride
        if isSmartZoomCue, let requestedZoom = hardware.zoomFactor {
            let resolvedZoom: Double
            if !capabilities.availableZoomFactors.isEmpty {
                let nearestOptical = capabilities.availableZoomFactors.min {
                    abs($0 - requestedZoom) < abs($1 - requestedZoom)
                }
                resolvedZoom = nearestOptical ?? capabilities.clampedZoomFactor(requestedZoom)
            } else {
                resolvedZoom = capabilities.clampedZoomFactor(requestedZoom)
            }

            let currentDisplayZoom = telemetry.zoomFactor
            let directionMatchesDelta: Bool
            switch guidanceDir {
            case .zoomIn:
                directionMatchesDelta = resolvedZoom > currentDisplayZoom + 0.15
            case .zoomOut:
                directionMatchesDelta = resolvedZoom < currentDisplayZoom - 0.15
            default:
                directionMatchesDelta = false
            }

            if directionMatchesDelta {
                hardware.zoomFactor = resolvedZoom
                effectiveAllowZoom = true
            } else if !allowZoomOverride {
                hardware.zoomFactor = nil
            }
        } else if allowZoomOverride, let requestedZoom = hardware.zoomFactor {
            hardware.zoomFactor = capabilities.clampedZoomFactor(requestedZoom)
        }

        let plan = await apply(
            hardwareCommand: hardware,
            allowZoomOverride: effectiveAllowZoom
        )
        // V3.0 Respect-Manual-Film-Roll guard (#220): only apply legacy `livePreviewRecipe` when no
        // V3.0 `cinemaLook` is present AND the user is still on Neutral (`原图` / AI cinema look).
        if sanitized.cinemaLook == nil,
           (activePresetID == nil || activePresetID == UserPresetDTO.originalPresetID),
           let liveRecipe = sanitized.livePreviewRecipe {
            setLiveRecipe(liveRecipe, presetID: nil, intensity: 1.0)
        }
        return plan
    }

    /// Restores `.continuousAutoExposure`, `.continuousAutoWhiteBalance`, `.continuousAutoFocus`,
    /// `0.0 EV` bias, and clears virtual bokeh / AI override / AE-AF lock state.
    public func resetToAutomatic() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [weak self] in
                guard let self = self else {
                    continuation.resume()
                    return
                }
                self.cachedAEAFUserLocked = false
                if let device = self.activeDevice {
                    do {
                        try device.lockForConfiguration()
                        defer { device.unlockForConfiguration() }

                        let center = CGPoint(x: 0.5, y: 0.5)
                        if device.isExposurePointOfInterestSupported {
                            device.exposurePointOfInterest = center
                        }
                        if device.isExposureModeSupported(.continuousAutoExposure) {
                            device.exposureMode = .continuousAutoExposure
                        }
                        let zeroBias = min(max(0.0, device.minExposureTargetBias), device.maxExposureTargetBias)
                        device.setExposureTargetBias(zeroBias, completionHandler: nil)

                        if device.isWhiteBalanceModeSupported(.continuousAutoWhiteBalance) {
                            device.whiteBalanceMode = .continuousAutoWhiteBalance
                        }
                        if device.isFocusPointOfInterestSupported {
                            device.focusPointOfInterest = center
                        }
                        if device.isFocusModeSupported(.continuousAutoFocus) {
                            device.focusMode = .continuousAutoFocus
                        }
                        device.isSubjectAreaChangeMonitoringEnabled = false
                    } catch {
                        self.publishErrorOnMain("恢复自动测光失败：\(error.localizedDescription)")
                    }
                }

                self.cachedVirtualBlurRadius = 0.0
                self.telemetryState.withLock { state in
                    state.lockedBaselineMeanLuma = nil
                    state.lockedIsManualExposure = false
                }

                continuation.resume()
            }
        }

        activeExposureMode = .autoWithBias
        isAEAFUserLocked = false
        isHardwareLockedByAI = false
        lastSolvedPlan = nil
        virtualApertureBlurRadius = 0.0
        isAmbientLightChangedWarning = false
        previewRenderer.updateVirtualApertureBlurRadius(0.0)
        updateLiveMaskDemand()
    }


    // MARK: - Private Autopilot Dashboard Pulse & Silent Recovery

    internal func computeAdjustedTelemetryFields(
        plan: SolvedHardwarePlan,
        previous: CameraTelemetry
    ) -> Set<TelemetryHighlightField> {
        var fields = Set<TelemetryHighlightField>()
        if let z = plan.zoomFactor, abs(z - previous.zoomFactor) > 0.05 {
            fields.insert(.zoom)
        }
        if plan.usesPhysicalVariableAperture,
           abs(plan.resolvedPhysicalAperture - previous.aperture) > 0.05 {
            fields.insert(.aperture)
        }
        switch plan.exposure {
        case .continuousAuto(let evBias):
            if abs(evBias - previous.evBias) > 0.05 {
                fields.insert(.evBias)
            }
        case .custom(let shutter, let iso, _):
            if abs(shutter - previous.shutterSeconds) / max(previous.shutterSeconds, 1e-6) > 0.08 {
                fields.insert(.shutter)
            }
            if abs(iso - previous.iso) / max(previous.iso, 1.0) > 0.08 {
                fields.insert(.iso)
            }
        }
        if let wb = plan.whiteBalance, abs(wb.kelvin - previous.kelvin) > 120 {
            fields.insert(.kelvin)
        }
        return fields
    }

    internal func pulseRecentlyAdjustedFields(_ fields: Set<TelemetryHighlightField>) {
        highlightTaskState.withLock { $0?.cancel() }
        recentlyAIAdjustedFields = fields
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard !Task.isCancelled else { return }
            self?.recentlyAIAdjustedFields = []
        }
        highlightTaskState.withLock { $0 = task }
    }

    internal func triggerSilentAmbientRecoveryIfNeeded() {
        guard isSilentAutoRecoveryEnabled, isHardwareLockedByAI else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastSilentRecoveryTimestamp) >= 1.5 else { return }
        lastSilentRecoveryTimestamp = now
        Task { @MainActor [weak self] in
            await self?.resetToAutomatic()
        }
    }


    // MARK: - Atomic Hardware Application (`sessionQueue`)

    internal nonisolated func solveAndApplyOnSessionQueue(command: HardwareControlCommand) -> SolvedHardwarePlan {
        guard let device = activeDevice else {
            return ExposureSolver.solve(
                command: command,
                telemetry: currentTelemetrySnapshot(),
                capabilities: getCachedCapabilities()
            )
        }

        let currentCaps = buildCapabilityProfile(for: device)
        setCachedCapabilities(currentCaps)
        let currentTelemetry = snapshotHardwareTelemetry(from: device, capabilities: currentCaps)

        let plan = ExposureSolver.solve(
            command: command,
            telemetry: currentTelemetry,
            capabilities: currentCaps
        )

        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            // 1. Zoom factor (P0-2 fix: cancel active ramp + clamp against maxAvailableVideoZoomFactor;
            //    use smooth animated ramp on larger focal-length jumps such as AI Smart Zoom 1x -> 2x).
            if let targetDisplayZoom = plan.zoomFactor {
                let rawZoom = clampRawZoom(targetDisplayZoom * getMainCameraRawZoomFactor(), for: device)
                let zoomDelta = abs(Double(device.videoZoomFactor) - Double(rawZoom))
                if zoomDelta > 0.01 {
                    if device.isRampingVideoZoom {
                        device.cancelVideoZoomRamp()
                    }
                    if zoomDelta > 0.15 {
                        device.ramp(toVideoZoomFactor: rawZoom, withRate: 8.0)
                    } else {
                        device.videoZoomFactor = rawZoom
                    }
                }
            }

            // 2. Focus point or manual lens position (map upright AI focusPoint -> Portrait-locked sensor coords!).
            if let lensPosition = plan.focusLensPosition,
               device.isLockingFocusWithCustomLensPositionSupported {
                let clampedPos = min(max(lensPosition, 0.0), 1.0)
                device.setFocusModeLocked(lensPosition: clampedPos, completionHandler: nil)
            } else if let focusPoint = plan.focusPoint, device.isFocusPointOfInterestSupported {
                let portraitFocus = MotionMath.uprightNormalizedPointToPortrait(
                    focusPoint,
                    orientation: getPhysicalOrientation()
                )
                let devicePoint = convertViewPointToDevicePoint(portraitFocus.cgPoint)
                device.focusPointOfInterest = devicePoint
                if device.isFocusModeSupported(.autoFocus) {
                    device.focusMode = .autoFocus
                }
                if !cachedAEAFUserLocked {
                    device.isSubjectAreaChangeMonitoringEnabled = true
                }
            }

            // 3. Exposure mode (Auto + EV bias OR Custom Shutter + ISO + optional Physical Variable Aperture)
            switch plan.exposure {
            case .continuousAuto(let evBias):
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
                let clampedBias = min(max(evBias, device.minExposureTargetBias), device.maxExposureTargetBias)
                device.setExposureTargetBias(clampedBias, completionHandler: nil)

            case .custom(let shutterSeconds, let iso, let physicalAperture):
                let targetCMTime = CMTime(seconds: shutterSeconds, preferredTimescale: 1_000_000_000)
                let clampedTime = VariableApertureBridge.clampedDuration(targetCMTime, for: device.activeFormat)
                let clampedISO = VariableApertureBridge.clampedISO(iso, for: device.activeFormat)

                VariableApertureBridge.applyCustomExposure(
                    on: device,
                    lensAperture: physicalAperture,
                    duration: clampedTime,
                    iso: clampedISO,
                    completionHandler: nil
                )
            }

            // 4. White balance lock (P0-5 fix: check `isLockingWhiteBalanceWithCustomDeviceGainsSupported`
            //    and `maxWhiteBalanceGain >= 1.0` before computing/locking custom gains!)
            if let wb = plan.whiteBalance,
               device.isWhiteBalanceModeSupported(.locked),
               device.isLockingWhiteBalanceWithCustomDeviceGainsSupported,
               device.maxWhiteBalanceGain >= 1.0 {
                let tempTint = AVCaptureDevice.WhiteBalanceTemperatureAndTintValues(
                    temperature: wb.kelvin,
                    tint: wb.tint
                )
                let rawGains = device.deviceWhiteBalanceGains(for: tempTint)
                let safeGains = clampedWhiteBalanceGains(rawGains, maxGain: device.maxWhiteBalanceGain)
                device.setWhiteBalanceModeLocked(with: safeGains, completionHandler: nil)
            }
        } catch {
            publishErrorOnMain("写入相机硬件参数失败：\(error.localizedDescription)")
        }

        cachedVirtualBlurRadius = plan.virtualBlurRadius

        telemetryState.withLock { state in
            if case .custom = plan.exposure {
                state.lockedBaselineMeanLuma = state.latestHistogram.meanLuma > 0 ? state.latestHistogram.meanLuma : currentTelemetry.meanLuma
                state.lockedIsManualExposure = true
            } else {
                state.lockedBaselineMeanLuma = nil
                state.lockedIsManualExposure = false
            }
        }

        refreshCapabilitiesIfNeededOnSessionQueue(for: device)
        refreshEffectiveCaptureFormatOnSessionQueue()
        return plan
    }

    internal nonisolated func applyDisplayZoomLocked(
        _ displayZoom: Double,
        on device: AVCaptureDevice,
        animated: Bool
    ) {
        let rawZoom = clampRawZoom(displayZoom * getMainCameraRawZoomFactor(), for: device)
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }
            // P0-2 fix: always cancel any in-flight zoom ramp before ramping or assigning videoZoomFactor.
            if device.isRampingVideoZoom {
                device.cancelVideoZoomRamp()
            }
            if animated && abs(Double(device.videoZoomFactor) - Double(rawZoom)) > 0.15 {
                device.ramp(toVideoZoomFactor: rawZoom, withRate: 8.0)
            } else {
                device.videoZoomFactor = rawZoom
            }

            // P0-1 fix: zooming to a new focal length should restore continuous auto-focus unless user explicitly locked AE/AF.
            if !cachedAEAFUserLocked,
               device.focusMode != .continuousAutoFocus,
               device.isFocusModeSupported(.continuousAutoFocus) {
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5)
                }
                device.focusMode = .continuousAutoFocus
                device.isSubjectAreaChangeMonitoringEnabled = false
            }
        } catch {
            publishErrorOnMain("调节变焦失败：\(error.localizedDescription)")
        }
        refreshCapabilitiesIfNeededOnSessionQueue(for: device)
        refreshEffectiveCaptureFormatOnSessionQueue()
    }

    /// P0-2 fix: clamps raw zoom strictly inside `[minAvailableVideoZoomFactor, min(maxAvailableVideoZoomFactor, activeFormat.videoMaxZoomFactor)]`.
    internal nonisolated func clampRawZoom(_ rawZoom: Double, for device: AVCaptureDevice) -> CGFloat {
        let minZoom = Double(device.minAvailableVideoZoomFactor)
        let maxZoom = min(
            Double(device.maxAvailableVideoZoomFactor),
            Double(device.activeFormat.videoMaxZoomFactor),
            getMainCameraRawZoomFactor() * 16.0
        )
        let upper = max(minZoom, maxZoom)
        guard rawZoom.isFinite else { return CGFloat(minZoom) }
        return CGFloat(min(max(rawZoom, minZoom), upper))
    }

    internal nonisolated func clampedWhiteBalanceGains(
        _ gains: AVCaptureDevice.WhiteBalanceGains,
        maxGain: Float
    ) -> AVCaptureDevice.WhiteBalanceGains {
        let upper = maxGain.isFinite ? max(1.0, maxGain) : 4.0
        func clamp(_ value: Float) -> Float {
            guard value.isFinite else { return 1.0 }
            return min(max(value, 1.0), upper)
        }
        return AVCaptureDevice.WhiteBalanceGains(
            redGain: clamp(gains.redGain),
            greenGain: clamp(gains.greenGain),
            blueGain: clamp(gains.blueGain)
        )
    }

    /// Maps normalized Portrait (`90°`-locked) viewfinder image coordinates (top-left origin)
    /// directly into native landscape sensor coordinates for both rear & front cameras.
    internal nonisolated func convertViewPointToDevicePoint(_ viewPoint: CGPoint) -> CGPoint {
        let x = min(max(viewPoint.x, 0.0), 1.0)
        let y = min(max(viewPoint.y, 0.0), 1.0)
        // Undo horizontal preview mirroring on front camera before inverting permanent 90° Portrait rotation.
        let u = (cachedCameraPosition == .front) ? (1.0 - x) : x
        let v = y
        return CGPoint(x: v, y: 1.0 - u)
    }

}
