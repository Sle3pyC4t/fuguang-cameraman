import Combine
import CoreGraphics
@preconcurrency import CoreHaptics
@preconcurrency import CoreMotion
import Foundation
import FuguangCore
import UIKit


extension MotionGuidanceTracker {

    // MARK: - Adaptive Cadence & Gravity Sensor Fusion

    internal func syncMotionUpdateInterval() {
        let desired = stateMachine.hasActiveGuidance
            ? Self.activeGuidanceUpdateInterval
            : Self.idleUpdateInterval
        motionManagerState.withLock { manager in
            if abs(manager.deviceMotionUpdateInterval - desired) > 1e-4 {
                manager.deviceMotionUpdateInterval = desired
            }
        }
    }

    internal nonisolated func updatePhysicalOrientationOnMotionQueue(
        gravity: GravityVector3,
        now: Double
    ) -> (CameraInterfaceOrientation, Bool) {
        orientationState.withLock { state in
            let detected = state.physicalOrientationDetector.update(gravity: gravity, now: now)
            state.protectedInterfaceOrientation = detected
            return (detected, state.protectedIsFrontCamera)
        }
    }

    internal nonisolated func currentSensorContextSnapshot() -> (CameraInterfaceOrientation, Bool) {
        orientationState.read { ($0.protectedInterfaceOrientation, $0.protectedIsFrontCamera) }
    }

    internal nonisolated static func extractOrientation(
        from motion: CMDeviceMotion,
        gravity: GravityVector3,
        interfaceOrientation: CameraInterfaceOrientation,
        isFrontCamera: Bool
    ) -> PortraitCameraOrientation {
        let rm = motion.attitude.rotationMatrix
        let matrix = RotationMatrix3x3(
            m11: rm.m11, m12: rm.m12, m13: rm.m13,
            m21: rm.m21, m22: rm.m22, m23: rm.m23,
            m31: rm.m31, m32: rm.m32, m33: rm.m33
        )
        return MotionMath.extractOrientation(
            rotationMatrix: matrix,
            gravity: gravity,
            interfaceOrientation: interfaceOrientation,
            isFrontCamera: isFrontCamera
        )
    }

    internal func applyPhysicalOrientationChangeOnMain(_ newOrientation: CameraInterfaceOrientation) {
        guard newOrientation != orientationModel.physicalOrientation else { return }
        orientationModel.update(newOrientation)
        attachedCameraEngine?.updatePhysicalOrientation(newOrientation)
        onPhysicalOrientationChanged?(newOrientation)

        // Snap horizon smoothing cleanly on 90° rotation, clear stale cross-orientation guidance,
        // and re-arm SteadyHoldDetector so holding steady 0.55s in the new portrait/landscape framing auto-analyzes.
        hasHorizonSample = false
        isInsideHorizonZeroBand = false
        steadyHoldDetector.reset()
        if stateMachine.hasActiveGuidance {
            clearGuidance()
        }
    }

    /// Preserves the last reliable heading whenever the phone points nearly straight up/down (`!isHeadingReliable`).
    internal func stabilizeHeading(_ raw: PortraitCameraOrientation) -> PortraitCameraOrientation {
        let heading: Double
        if raw.isHeadingReliable {
            lastReliableHeadingDegrees = raw.headingDegrees
            hasReliableHeading = true
            heading = raw.headingDegrees
        } else if hasReliableHeading {
            heading = lastReliableHeadingDegrees
        } else {
            heading = raw.headingDegrees
        }

        return PortraitCameraOrientation(
            pitchDegrees: raw.pitchDegrees,
            rollDegrees: raw.rollDegrees,
            headingDegrees: heading,
            isUprightForHorizon: raw.isUprightForHorizon,
            isHeadingReliable: raw.isHeadingReliable
        )
    }

    internal func processOrientationSample(
        _ rawOrientation: PortraitCameraOrientation,
        physicalOrientation: CameraInterfaceOrientation,
        at now: TimeInterval
    ) {
        // 1. Propagate discrete 90° physical gravity orientation change (0Hz idle cost).
        if physicalOrientation != orientationModel.physicalOrientation {
            applyPhysicalOrientationChangeOnMain(physicalOrientation)
        }

        let orientation = stabilizeHeading(rawOrientation)
        latestOrientation = orientation

        // 2. Offline horizon level smoothing (EMA alpha = 0.25) with strict != & 0.2° deadband guards.
        let isFirstHorizonSample = !hasHorizonSample
        if isFirstHorizonSample {
            smoothedHorizonRoll = orientation.rollDegrees
            hasHorizonSample = true
            isInsideHorizonZeroBand = orientation.isUprightForHorizon && abs(smoothedHorizonRoll) <= 0.8
        } else {
            smoothedHorizonRoll = smoothedHorizonRoll * 0.75 + orientation.rollDegrees * 0.25
        }

        let absHorizon = abs(smoothedHorizonRoll)
        let nextInRange = orientation.isUprightForHorizon && absHorizon <= 12.0
        let nextHorizonLevel: Bool
        if isHorizonLevel {
            nextHorizonLevel = orientation.isUprightForHorizon && absHorizon <= 2.2
        } else {
            nextHorizonLevel = orientation.isUprightForHorizon && absHorizon <= 1.5
        }

        // V3.0 Mechanical horizon zero-crossing detent: clicks ONCE entering |roll| <= 0.8°,
        // re-arms only after tilting clearly past >= 2.2° (zero rattle!).
        // Sound & haptics toggles are independently respected inside FuguangHapticsEngine / FuguangSoundEngine.
        if !orientation.isUprightForHorizon {
            isInsideHorizonZeroBand = false
        } else if !isInsideHorizonZeroBand && absHorizon <= 0.8 {
            isInsideHorizonZeroBand = true
            FuguangHapticsEngine.shared.playHorizonZeroDetent()
        } else if isInsideHorizonZeroBand && absHorizon >= 2.2 {
            isInsideHorizonZeroBand = false
        }

        if isWithinHorizonIndicatorRange != nextInRange {
            isWithinHorizonIndicatorRange = nextInRange
        }
        if isHorizonLevel != nextHorizonLevel {
            isHorizonLevel = nextHorizonLevel
        }
        if (nextInRange || stateMachine.hasActiveGuidance)
            && abs(horizonRollDegrees - smoothedHorizonRoll) >= Self.horizonPublishDeadbandDegrees {
            horizonRollDegrees = smoothedHorizonRoll
        }

        // 3. Advance active alignment state machine (60Hz only when guiding).
        if stateMachine.hasActiveGuidance {
            let nextState = stateMachine.update(orientation: orientation, now: now)
            if nextState.shouldAutoDismiss {
                clearGuidance()
            } else {
                publishAlignmentState(nextState)
            }
        }

        // 4. One-shot zero-polling subject drift check (>= 35° scene change auto-clears locked subject/candidates).
        if let anchor = subjectDriftAnchor,
           angularDriftDegrees(from: anchor) >= subjectDriftThresholdDegrees {
            subjectDriftAnchor = nil
            onSubjectAnchorExceededDrift?()
        }

        // 5. Keep SteadyHoldDetector velocity & cooldown history continuous on every tick;
        //    only eligible to fire hands-free auto-trigger when idle (!busy && !hasActiveGuidance && !paused).
        let effectivelyBusy = isBusyAnalyzing || isAwaitingVerification || stateMachine.hasActiveGuidance
        let shouldAutoTrigger = steadyHoldDetector.update(
            orientation: orientation,
            now: now,
            isBusy: effectivelyBusy,
            isAutoEnabled: isAutoSteadyEnabled && !isAutoSteadyPaused
        )
        if shouldAutoTrigger {
            // Mark triggered synchronously before invoking callback so consecutive ticks never double-fire.
            steadyHoldDetector.markTriggered(at: orientation, now: now)
            onAutoSteadyTrigger?()
        }
    }

    internal func publishAlignmentState(_ state: GuidanceAlignmentState) {
        if alignmentState != state {
            alignmentState = state
        }
        if activeVisualStyle != state.visualStyle {
            activeVisualStyle = state.visualStyle
        }
        if hasActiveGuidance != state.hasActiveGuidance {
            hasActiveGuidance = state.hasActiveGuidance
        }
        if abs(dotOffsetX - state.dotOffsetX) >= Self.reticlePublishDeadband
            || (state.dotOffsetX == 0.0 && dotOffsetX != 0.0) {
            dotOffsetX = state.dotOffsetX
        }
        if abs(dotOffsetY - state.dotOffsetY) >= Self.reticlePublishDeadband
            || (state.dotOffsetY == 0.0 && dotOffsetY != 0.0) {
            dotOffsetY = state.dotOffsetY
        }
        if abs(rollErrorDegrees - state.rollErrorDegrees) >= Self.horizonPublishDeadbandDegrees
            || (state.rollErrorDegrees == 0.0 && rollErrorDegrees != 0.0) {
            rollErrorDegrees = state.rollErrorDegrees
        }
        if liveDirection != state.liveDirection {
            liveDirection = state.liveDirection
        }
        if liveAmount != state.liveAmount {
            liveAmount = state.liveAmount
        }
        if liveShortLabel != state.liveShortLabel {
            liveShortLabel = state.liveShortLabel
        }
        if abs(alignmentProgress - state.alignmentProgress) >= Self.reticlePublishDeadband
            || (state.alignmentProgress == 1.0 && alignmentProgress != 1.0)
            || (state.alignmentProgress == 0.0 && alignmentProgress != 0.0) {
            alignmentProgress = state.alignmentProgress
        }
        if isAligned != state.isAligned {
            isAligned = state.isAligned
        }
        alignmentBadgeModel.update(isAligned: state.isAligned)

        if state.needsVisualVerification {
            if !isAwaitingVerification {
                isAwaitingVerification = true
            }
            triggerVerificationReadyTick()
            onReadyForVisualVerification?()
        } else if state.justLockedIn {
            if isAwaitingVerification {
                isAwaitingVerification = false
            }
            triggerLockInHaptic()
        } else if !state.hasActiveGuidance {
            if isAwaitingVerification {
                isAwaitingVerification = false
            }
        }
    }

    // MARK: - CoreHaptics Feedback (Single Light Verification Tick vs Double-Detent Lock-In)

    internal func prepareHapticEngine() {
        guard CHHapticEngine.capabilitiesForHardware().supportsHaptics else { return }
        do {
            let engine = try CHHapticEngine()
            engine.isAutoShutdownEnabled = true
            engine.resetHandler = { [weak self] in
                Task { @MainActor [weak self] in
                    self?.restartHapticEngineIfNeeded()
                }
            }
            engine.stoppedHandler = { _ in }
            hapticEngineState.withLock { $0 = engine }
        } catch {
            hapticEngineState.withLock { $0 = nil }
        }
    }

    internal func restartHapticEngineIfNeeded() {
        guard let engine = hapticEngineState.read({ $0 }) else { return }
        try? engine.start()
    }

    /// Subtle single light tap when the user settles into the target sweet spot and AI verification begins.
    internal func triggerVerificationReadyTick() {
        guard hapticsEnabled else { return }

        if let engine = hapticEngineState.read({ $0 }), CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            do {
                try engine.start()
                let lightTap = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.42),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.65)
                    ],
                    relativeTime: 0.0
                )
                let pattern = try CHHapticPattern(events: [lightTap], parameters: [])
                let player = try engine.makePlayer(with: pattern)
                try player.start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                // Fall back to UIImpactFeedbackGenerator below.
            }
        }

        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.prepare()
        generator.impactOccurred(intensity: 0.6)
    }

    /// Celebratory crisp double-detent haptic + subtle optical lock click ONLY when AI explicitly confirms the shot is clean!
    internal func triggerLockInHaptic() {
        FuguangSoundEngine.shared.playOpticalLockConfirm()
        guard hapticsEnabled else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard (now - lastLockHapticTimestamp) >= Self.hapticCooldownSeconds else { return }
        lastLockHapticTimestamp = now

        if let engine = hapticEngineState.read({ $0 }), CHHapticEngine.capabilitiesForHardware().supportsHaptics {
            do {
                try engine.start()
                let tap1 = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.65),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.85)
                    ],
                    relativeTime: 0.0
                )
                let tap2 = CHHapticEvent(
                    eventType: .hapticTransient,
                    parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: 0.90),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: 0.95)
                    ],
                    relativeTime: 0.065
                )
                let pattern = try CHHapticPattern(events: [tap1, tap2], parameters: [])
                let player = try engine.makePlayer(with: pattern)
                try player.start(atTime: CHHapticTimeImmediate)
                return
            } catch {
                // Fall back to UINotificationFeedbackGenerator below.
            }
        }

        let generator = UINotificationFeedbackGenerator()
        generator.prepare()
        generator.notificationOccurred(.success)
    }
}
