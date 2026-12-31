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

    /// Switches between rear multi-camera system and front-facing camera.
    public func toggleCameraPosition() {
        let target: AVCaptureDevice.Position = (cameraPosition == .back) ? .front : .back
        latestFrameStore.clear()
        cameraPosition = target
        isAEAFUserLocked = false
        previewRenderer.updateMirrored(target == .front)

        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedCameraPosition = target
            self.cachedAEAFUserLocked = false
            self.reconfigureDeviceOnSessionQueue(position: target)
        }
    }

    /// Switches camera to an explicit position (`.front` or `.back`) and awaits hardware
    /// reconfiguration on `sessionQueue`. No-op when already on `position`.
    public func switchCamera(to position: AVCaptureDevice.Position) async {
        guard position == .front || position == .back else { return }
        guard cameraPosition != position else { return }
        _ = await setRearTorchLevel(0.0)
        latestFrameStore.clear()
        cameraPosition = position
        isAEAFUserLocked = false
        previewRenderer.updateMirrored(position == .front)

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [weak self] in
                guard let self = self else {
                    continuation.resume()
                    return
                }
                self.cachedCameraPosition = position
                self.cachedAEAFUserLocked = false
                self.reconfigureDeviceOnSessionQueue(position: position)
                continuation.resume()
            }
        }
    }



    /// Sets the rear LED Torch to a safe low fill-light level (`0.0` = off, `0.05...0.75` = on).
    /// Automatically returns `false` when the front camera is active or torch hardware is unavailable.
    @discardableResult
    public func setRearTorchLevel(_ level: Float) async -> Bool {
        let clampedLevel = level.isFinite ? min(max(level, 0.0), 0.75) : 0.0
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            sessionQueue.async { [weak self] in
                guard let self = self,
                      let device = self.activeDevice,
                      self.cachedCameraPosition == .back,
                      device.hasTorch else {
                    continuation.resume(returning: false)
                    return
                }
                do {
                    try device.lockForConfiguration()
                    defer { device.unlockForConfiguration() }
                    if clampedLevel <= 0.01 {
                        if device.torchMode != .off {
                            device.torchMode = .off
                        }
                        continuation.resume(returning: true)
                    } else if device.isTorchAvailable {
                        let safeLevel = max(clampedLevel, 0.05)
                        try device.setTorchModeOn(level: safeLevel)
                        continuation.resume(returning: true)
                    } else {
                        continuation.resume(returning: false)
                    }
                } catch {
                    FuguangLog.warning("Rear torch configuration failed", error: error, category: .camera)
                    continuation.resume(returning: false)
                }
            }
        }
    }

    /// Emits a brief low-level rear LED Torch visual beacon pulse (used for Blind Rear 48MP countdowns)
    /// and guarantees the Torch is turned OFF afterwards.
    public func flashRearTorchPulse(durationMs: Int = 55, level: Float = 0.35) async {
        let turnedOn = await setRearTorchLevel(level)
        guard turnedOn else { return }
        let safeMs = UInt64(min(max(durationMs, 25), 250))
        try? await Task.sleep(nanoseconds: safeMs * 1_000_000)
        _ = await setRearTorchLevel(0.0)
    }


    // MARK: - Flash, Front Mirroring & Live Aspect Ratio Controls

    /// Updates whether saved front-camera photos match the mirrored viewfinder preview (#109 P0-2).
    public func setMirrorFrontCameraPhotos(_ enabled: Bool) {
        if mirrorFrontCameraPhotos != enabled {
            mirrorFrontCameraPhotos = enabled
        } else {
            syncMirrorFrontCameraPhotosToSessionQueue(enabled)
        }
    }

    internal func syncMirrorFrontCameraPhotosToSessionQueue(_ enabled: Bool) {
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedMirrorFrontPhotos = enabled
            guard self.isSessionConfigured,
                  let photoConnection = self.photoOutput.connection(with: .video),
                  photoConnection.isVideoMirroringSupported else { return }
            photoConnection.automaticallyAdjustsVideoMirroring = false
            photoConnection.isVideoMirrored = (self.cachedCameraPosition == .front && enabled)
        }
    }

    /// Sets photo capture flash mode (`auto`, `on`, or `off`) (#109 P0-3).
    public func setFlashMode(_ mode: CameraFlashMode) {
        flashMode = mode
        sessionQueue.async { [weak self] in
            self?.cachedFlashMode = mode
        }
    }

    /// Cycles photo capture flash mode: `.auto` -> `.on` -> `.off` -> `.auto` (#109 P0-3).
    public func cycleFlashMode() {
        switch flashMode {
        case .auto: setFlashMode(.on)
        case .on: setFlashMode(.off)
        case .off: setFlashMode(.auto)
        }
    }

    /// Sets live viewfinder and non-destructive export framing aspect ratio (`4:3`, `16:9`, `1:1`) (#109 P1-13).
    public func setCaptureAspectRatio(_ ratio: CaptureAspectRatio) {
        captureAspectRatio = ratio
        sessionQueue.async { [weak self] in
            self?.cachedCaptureAspectRatio = ratio
        }
    }

    /// Cycles live framing aspect ratio: `4:3` -> `16:9` -> `1:1` -> `4:3` (#109 P1-13).
    public func cycleCaptureAspectRatio() {
        switch captureAspectRatio {
        case .ratio4x3: setCaptureAspectRatio(.ratio16x9)
        case .ratio16x9: setCaptureAspectRatio(.ratio1x1)
        case .ratio1x1: setCaptureAspectRatio(.ratio4x3)
        }
    }


    // MARK: - Direct User Hardware Adjustments

    /// Sets zoom factor in user-facing display coordinates relative to 1.0x main lens
    /// (e.g., `0.5`, `1.0`, `2.0`, `4.0`, `8.0`).
    public func setDisplayZoomFactor(_ displayZoom: Double, animated: Bool = true) {
        guard displayZoom.isFinite, displayZoom > 0 else { return }
        if animated {
            FuguangHapticsEngine.shared.playZoomGearTick()
        }
        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.activeDevice else { return }
            self.applyDisplayZoomLocked(displayZoom, on: device, animated: animated)
        }
    }

    /// Smoothly pushes into a Director's Hidden Frame (`寻景魔镜`): ramps optical zoom at a cinematic
    /// `4.5` rate, optionally switches live capture aspect ratio, focuses/exposes at `portraitFocusPoint`,
    /// and plays tactile Leica focus-ring cadence ticks (`FuguangHapticsEngine.playZoomRampCadence`).
    public func applyHiddenFrame(
        zoomFactor: Double,
        aspectRatio: CaptureAspectRatio? = nil,
        portraitFocusPoint: NormalizedPoint
    ) {
        if let aspectRatio = aspectRatio {
            setCaptureAspectRatio(aspectRatio)
        }

        let clampedX = min(max(portraitFocusPoint.x, 0.0), 1.0)
        let clampedY = min(max(portraitFocusPoint.y, 0.0), 1.0)
        let focusCGPoint = CGPoint(x: clampedX, y: clampedY)
        isAEAFUserLocked = false

        FuguangHapticsEngine.shared.playZoomRampCadence(steps: 4)

        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.activeDevice else { return }
            self.cachedAEAFUserLocked = false

            let targetDisplayZoom = self.getCachedCapabilities().clampedZoomFactor(zoomFactor)
            let rawZoom = self.clampRawZoom(targetDisplayZoom * self.getMainCameraRawZoomFactor(), for: device)
            let devicePoint = self.convertViewPointToDevicePoint(focusCGPoint)

            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                if device.isRampingVideoZoom {
                    device.cancelVideoZoomRamp()
                }
                if abs(Double(device.videoZoomFactor) - Double(rawZoom)) > 0.05 {
                    device.ramp(toVideoZoomFactor: rawZoom, withRate: 4.5)
                } else {
                    device.videoZoomFactor = rawZoom
                }

                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    } else if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                }
                device.isSubjectAreaChangeMonitoringEnabled = true
            } catch {
                self.publishErrorOnMain("切换隐藏构图失败：\(error.localizedDescription)")
            }

            self.refreshCapabilitiesIfNeededOnSessionQueue(for: device)
            self.refreshEffectiveCaptureFormatOnSessionQueue()
        }
    }

    /// Applies an incremental pinch gesture scale delta smoothly to the active camera zoom.
    /// Coalesced into a single pending product slot so 60–120Hz pinch gestures never flood `sessionQueue` (#137).
    public func applyPinchZoomDelta(_ scaleDelta: CGFloat) {
        guard scaleDelta.isFinite, scaleDelta > 0 else { return }
        let delta = Double(scaleDelta)

        let shouldSchedule = coalescingState.withLock { state -> Bool in
            state.pendingPinchScaleProduct *= delta
            guard !state.isPinchZoomFlushScheduled else { return false }
            state.isPinchZoomFlushScheduled = true
            return true
        }

        guard shouldSchedule else { return }
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let combinedDelta = self.coalescingState.withLock { state -> Double in
                let value = state.pendingPinchScaleProduct
                state.pendingPinchScaleProduct = 1.0
                state.isPinchZoomFlushScheduled = false
                return value
            }

            guard combinedDelta.isFinite, combinedDelta > 0, abs(combinedDelta - 1.0) > 0.0005,
                  let device = self.activeDevice else {
                return
            }
            let mainRaw = max(self.getMainCameraRawZoomFactor(), 0.01)
            let currentDisplay = Double(device.videoZoomFactor) / mainRaw
            let nextDisplay = currentDisplay * combinedDelta
            self.applyDisplayZoomLocked(nextDisplay, on: device, animated: false)
        }
    }

    /// Adjusts continuous auto-exposure target bias (EV compensation).
    /// Coalesced into a single latest-value slot so 60–120Hz vertical EV drag never floods `sessionQueue` (#137).
    public func setExposureBias(_ bias: Float) {
        guard bias.isFinite else { return }

        let shouldSchedule = coalescingState.withLock { state -> Bool in
            state.pendingExposureBias = bias
            guard !state.isExposureBiasFlushScheduled else { return false }
            state.isExposureBiasFlushScheduled = true
            return true
        }

        guard shouldSchedule else { return }
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            let targetBias = self.coalescingState.withLock { state -> Float? in
                let value = state.pendingExposureBias
                state.pendingExposureBias = nil
                state.isExposureBiasFlushScheduled = false
                return value
            }

            guard let targetBias = targetBias, let device = self.activeDevice else { return }
            let clamped = min(max(targetBias, device.minExposureTargetBias), device.maxExposureTargetBias)
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }
                device.setExposureTargetBias(clamped, completionHandler: nil)
            } catch {
                FuguangLog.warning("Exposure bias lockForConfiguration failed", error: error, category: .camera)
                self.publishErrorOnMain("调节曝光补偿失败：\(error.localizedDescription)")
            }
        }
    }

    /// Drives iPhone 18 Pro physical variable aperture (or virtual bokeh fallback on fixed lenses)
    /// cleanly through `ExposureSolver` in `.aperturePriority` mode.
    public func setPhysicalAperture(_ stop: Float) {
        guard stop.isFinite, stop > 0 else { return }
        let command = HardwareControlCommand(
            mode: .aperturePriority,
            evBias: telemetry.evBias,
            targetAperture: stop
        )
        Task { [weak self] in
            _ = await self?.apply(hardwareCommand: command, allowZoomOverride: false)
        }
    }

    /// Tap-to-focus and tap-to-expose at a normalized `[0, 1]` point in upright image coordinates.
    /// Clears any prior long-press AE/AF lock and enables subject-area monitoring so AF smoothly returns
    /// to continuous auto-focus when the camera pans or the subject moves (#109 P0-1).
    public func focusAndExpose(at normalizedPoint: CGPoint) {
        let clampedX = min(max(Double(normalizedPoint.x), 0.0), 1.0)
        let clampedY = min(max(Double(normalizedPoint.y), 0.0), 1.0)
        let viewPoint = CGPoint(x: clampedX, y: clampedY)
        isAEAFUserLocked = false

        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.activeDevice else { return }
            self.cachedAEAFUserLocked = false
            let devicePoint = self.convertViewPointToDevicePoint(viewPoint)
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    } else if device.isFocusModeSupported(.continuousAutoFocus) {
                        device.focusMode = .continuousAutoFocus
                    }
                }
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    if device.isExposureModeSupported(.continuousAutoExposure) {
                        device.exposureMode = .continuousAutoExposure
                    }
                }
                device.isSubjectAreaChangeMonitoringEnabled = true
            } catch {
                self.publishErrorOnMain("对焦测光失败：\(error.localizedDescription)")
            }
        }
    }

    /// Long-press AE/AF lock in Metal preview view coordinates (converts through `.aspectFill` crop mapping) (#109 P0-1).
    public func lockAEAF(at viewPoint: CGPoint, in viewSize: CGSize) {
        let normalized = previewRenderer.viewPointToNormalizedImagePoint(viewPoint, in: viewSize)
        lockAEAF(atNormalizedPoint: normalized)
    }

    /// Long-press AE/AF lock at a normalized `[0, 1]` upright image coordinate (#109 P0-1).
    /// Focuses and meters once at the requested point and locks until the user taps elsewhere or calls `unlockAEAF()`.
    public func lockAEAF(atNormalizedPoint normalizedPoint: CGPoint) {
        let clampedX = min(max(Double(normalizedPoint.x), 0.0), 1.0)
        let clampedY = min(max(Double(normalizedPoint.y), 0.0), 1.0)
        let imagePoint = CGPoint(x: clampedX, y: clampedY)
        isAEAFUserLocked = true

        sessionQueue.async { [weak self] in
            guard let self = self, let device = self.activeDevice else { return }
            self.cachedAEAFUserLocked = true
            let devicePoint = self.convertViewPointToDevicePoint(imagePoint)
            do {
                try device.lockForConfiguration()
                defer { device.unlockForConfiguration() }

                device.isSubjectAreaChangeMonitoringEnabled = false

                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = devicePoint
                    if device.isFocusModeSupported(.autoFocus) {
                        device.focusMode = .autoFocus
                    } else if device.isFocusModeSupported(.locked) {
                        device.focusMode = .locked
                    }
                } else if device.isFocusModeSupported(.locked) {
                    device.focusMode = .locked
                }

                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = devicePoint
                    if device.isExposureModeSupported(.autoExpose) {
                        device.exposureMode = .autoExpose
                    } else if device.isExposureModeSupported(.locked) {
                        device.exposureMode = .locked
                    }
                } else if device.isExposureModeSupported(.locked) {
                    device.exposureMode = .locked
                }
            } catch {
                self.publishErrorOnMain("锁定对焦曝光失败：\(error.localizedDescription)")
            }
        }
    }

    /// Releases long-press AE/AF lock and smoothly restores centered continuous auto-focus & auto-exposure (#109 P0-1).
    public func unlockAEAF() {
        isAEAFUserLocked = false
        sessionQueue.async { [weak self] in
            guard let self = self else { return }
            self.cachedAEAFUserLocked = false
            self.resetFocusAndExposureToContinuousAutoOnSessionQueue(resetFocus: true, resetExposure: true)
        }
    }

    internal nonisolated func resetFocusAndExposureToContinuousAutoOnSessionQueue(
        resetFocus: Bool,
        resetExposure: Bool
    ) {
        guard let device = activeDevice else { return }
        do {
            try device.lockForConfiguration()
            defer { device.unlockForConfiguration() }

            let center = CGPoint(x: 0.5, y: 0.5)
            if resetFocus {
                if device.isFocusPointOfInterestSupported {
                    device.focusPointOfInterest = center
                }
                if device.isFocusModeSupported(.continuousAutoFocus) {
                    device.focusMode = .continuousAutoFocus
                }
            }
            if resetExposure {
                if device.isExposurePointOfInterestSupported {
                    device.exposurePointOfInterest = center
                }
                if device.isExposureModeSupported(.continuousAutoExposure) {
                    device.exposureMode = .continuousAutoExposure
                }
            }
            device.isSubjectAreaChangeMonitoringEnabled = false
        } catch {
            // Non-fatal; device retains existing AF/AE state.
        }
    }

}
