import Foundation
import FuguangCore

public enum MotionTestSuite {
    public static func runAll(_ runner: inout TestRunner) {
        runner.run("Core.MotionMath.testUprightPortraitPanPitchRollAndZeroGimbalLock") {
            let upright = RotationMatrix3x3.rotationX(degrees: 90.0)
            let uprightGravity = GravityVector3(x: -upright.m31, y: -upright.m32, z: -upright.m33)
            let o0 = MotionMath.extractPortraitOrientation(rotationMatrix: upright, gravity: uprightGravity)
            try assertEqual(o0.pitchDegrees, 0.0, accuracy: 1e-6)
            try assertEqual(o0.headingDegrees, 0.0, accuracy: 1e-6)
            try assertEqual(o0.rollDegrees, 0.0, accuracy: 1e-6)
            try assertTrue(o0.isUprightForHorizon)
            try assertTrue(o0.isHeadingReliable)

            let panRight = RotationMatrix3x3.rotationZ(degrees: -15.0) * upright
            let gRight = GravityVector3(x: -panRight.m31, y: -panRight.m32, z: -panRight.m33)
            let oRight = MotionMath.extractPortraitOrientation(rotationMatrix: panRight, gravity: gRight)
            try assertEqual(oRight.headingDegrees, 15.0, accuracy: 1e-6)
            try assertEqual(oRight.pitchDegrees, 0.0, accuracy: 1e-6)

            let oRightT = MotionMath.extractPortraitOrientation(rotationMatrix: panRight.transposed, gravity: gRight)
            try assertEqual(oRightT.headingDegrees, 15.0, accuracy: 1e-6)
            try assertEqual(oRightT.pitchDegrees, 0.0, accuracy: 1e-6)

            let panLeft = RotationMatrix3x3.rotationZ(degrees: 15.0) * upright
            let gLeft = GravityVector3(x: -panLeft.m31, y: -panLeft.m32, z: -panLeft.m33)
            let oLeft = MotionMath.extractPortraitOrientation(rotationMatrix: panLeft, gravity: gLeft)
            try assertEqual(oLeft.headingDegrees, -15.0, accuracy: 1e-6)

            let tiltUp = RotationMatrix3x3.rotationX(degrees: 102.0)
            let gUp = GravityVector3(x: -tiltUp.m31, y: -tiltUp.m32, z: -tiltUp.m33)
            let oUp = MotionMath.extractPortraitOrientation(rotationMatrix: tiltUp, gravity: gUp)
            try assertEqual(oUp.pitchDegrees, 12.0, accuracy: 1e-6)

            let tiltDown = RotationMatrix3x3.rotationX(degrees: 78.0)
            let gDown = GravityVector3(x: -tiltDown.m31, y: -tiltDown.m32, z: -tiltDown.m33)
            let oDown = MotionMath.extractPortraitOrientation(rotationMatrix: tiltDown, gravity: gDown)
            try assertEqual(oDown.pitchDegrees, -12.0, accuracy: 1e-6)

            let rollCW = upright * RotationMatrix3x3.rotationZ(degrees: -10.0)
            let gCW = GravityVector3(x: -rollCW.m31, y: -rollCW.m32, z: -rollCW.m33)
            let oCW = MotionMath.extractPortraitOrientation(rotationMatrix: rollCW, gravity: gCW)
            try assertEqual(oCW.rollDegrees, 10.0, accuracy: 1e-6)
            try assertEqual(oCW.headingDegrees, 0.0, accuracy: 0.1)

            let rollCCW = upright * RotationMatrix3x3.rotationZ(degrees: 10.0)
            let gCCW = GravityVector3(x: -rollCCW.m31, y: -rollCCW.m32, z: -rollCCW.m33)
            let oCCW = MotionMath.extractPortraitOrientation(rotationMatrix: rollCCW, gravity: gCCW)
            try assertEqual(oCCW.rollDegrees, -10.0, accuracy: 1e-6)

            let targetPan = 22.0
            for pitchOffset in [-0.5, 0.0, 0.5] {
                for rollJitter in [-1.0, 1.0] {
                    let m = RotationMatrix3x3.rotationZ(degrees: -targetPan)
                        * RotationMatrix3x3.rotationX(degrees: 90.0 + pitchOffset)
                        * RotationMatrix3x3.rotationZ(degrees: -rollJitter)
                    let g = GravityVector3(x: -m.m31, y: -m.m32, z: -m.m33)
                    let o = MotionMath.extractPortraitOrientation(rotationMatrix: m, gravity: g)
                    try assertEqual(o.headingDegrees, targetPan, accuracy: 0.1)
                    try assertEqual(o.pitchDegrees, pitchOffset, accuracy: 0.1)
                    try assertEqual(o.rollDegrees, rollJitter, accuracy: 0.1)
                }
            }

            let flat = MotionMath.extractPortraitOrientation(
                rotationMatrix: .identity,
                gravity: GravityVector3(x: 0, y: 0, z: -1)
            )
            try assertFalse(flat.isHeadingReliable)
            try assertFalse(flat.isUprightForHorizon)
            try assertEqual(MotionMath.shortestAngleDeltaDegrees(from: 170.0, to: -170.0), 20.0, accuracy: 1e-6)
            try assertEqual(MotionMath.shortestAngleDeltaDegrees(from: -170.0, to: 170.0), -20.0, accuracy: 1e-6)
        }

        runner.run("Core.GuidanceStateMachine.testHumanToleranceInstantLockInAndHoldBand") {
            var machine = GuidanceStateMachine()
            let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
            let guidance = SpatialGuidance(
                direction: .right,
                amount: .medium,
                pitchDeltaDegrees: 0,
                rollDeltaDegrees: 0,
                yawDeltaDegrees: 10.0,
                shortLabel: "往右移",
                isAligned: false
            )
            let s0 = machine.setTarget(guidance, anchor: anchor, now: 10.0)
            try assertTrue(s0.hasActiveGuidance)
            try assertFalse(s0.isAligned)
            try assertEqual(s0.liveDirection, .right)
            try assertEqual(s0.visualStyle, .reticle)

            let nearTarget = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 3.5, headingDegrees: 7.0)
            let s1 = machine.update(orientation: nearTarget, now: 10.20)
            try assertFalse(s1.isAligned)

            let s2 = machine.update(orientation: nearTarget, now: 10.33)
            try assertTrue(s2.isAligned)
            try assertTrue(s2.justLockedIn)
            try assertEqual(s2.liveDirection, .holdStill)
            try assertEqual(s2.liveShortLabel, "完美")
            try assertEqual(s2.visualStyle, .aligned)

            let slightDrift = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 2.0, headingDegrees: 4.8)
            let s3 = machine.update(orientation: slightDrift, now: 10.50)
            try assertTrue(s3.isAligned)
            try assertFalse(s3.justLockedIn)

            let movedAway = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 1.0)
            _ = machine.update(orientation: movedAway, now: 10.60)
            let s4 = machine.update(orientation: movedAway, now: 11.85)
            try assertFalse(s4.isAligned)
            try assertTrue(s4.shouldAutoDismiss)
            try assertFalse(machine.hasActiveGuidance)

            let sBack = machine.update(orientation: nearTarget, now: 12.50)
            try assertFalse(sBack.isAligned)
            try assertFalse(sBack.justLockedIn)
        }

        runner.run("Core.GuidanceStateMachine.testDirectionHoldHysteresisAndAxisMargin") {
            var machine = GuidanceStateMachine()
            let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
            let guidance = SpatialGuidance(
                direction: .right,
                amount: .medium,
                pitchDeltaDegrees: 0,
                rollDeltaDegrees: 0,
                yawDeltaDegrees: 10.0,
                shortLabel: "往右移",
                isAligned: false
            )
            _ = machine.setTarget(guidance, anchor: anchor, now: 0.0)

            let jitter = PortraitCameraOrientation(pitchDegrees: -12.0, rollDegrees: 3.5, headingDegrees: 2.0)
            let sJitter = machine.update(orientation: jitter, now: 0.20)
            try assertEqual(sJitter.liveDirection, .right)
            try assertEqual(sJitter.liveShortLabel, "往右移")

            let closeAxis = PortraitCameraOrientation(pitchDegrees: -9.5, rollDegrees: 3.0, headingDegrees: 2.0)
            let sClose = machine.update(orientation: closeAxis, now: 0.65)
            try assertEqual(sClose.liveDirection, .right)

            let dominantPitch = PortraitCameraOrientation(pitchDegrees: -11.0, rollDegrees: 3.0, headingDegrees: 2.0)
            let sSwitch = machine.update(orientation: dominantPitch, now: 0.70)
            try assertEqual(sSwitch.liveDirection, .tiltUp)
            try assertEqual(sSwitch.liveShortLabel, "抬高镜头")
            try assertEqual(sSwitch.visualStyle, .reticle)
        }

        runner.run("Core.GuidanceStateMachine.testExplicitRollLevelOnlyAndAutoExpire") {
            var machine = GuidanceStateMachine()
            let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: -8.0, headingDegrees: 0)
            let rollGuidance = SpatialGuidance(
                direction: .levelRight,
                amount: .medium,
                pitchDeltaDegrees: 0,
                rollDeltaDegrees: 8.0,
                yawDeltaDegrees: 0,
                shortLabel: "拿正一点",
                isAligned: false
            )
            let s0 = machine.setTarget(rollGuidance, anchor: anchor, now: 100.0)
            try assertEqual(s0.liveDirection, .levelRight)
            try assertEqual(s0.visualStyle, .levelOnly)
            try assertFalse(s0.shouldAutoDismiss)

            let sBefore = machine.update(orientation: anchor, now: 114.9)
            try assertFalse(sBefore.shouldAutoDismiss)

            let sExpire = machine.update(orientation: anchor, now: 115.0)
            try assertTrue(sExpire.shouldAutoDismiss)
            try assertEqual(sExpire.visualStyle, .none)

            let distGuidance = SpatialGuidance(direction: .closer, amount: .small, shortLabel: "凑近点", isAligned: false)
            let d0 = machine.setTarget(distGuidance, anchor: anchor, now: 200.0)
            try assertEqual(d0.visualStyle, .distance)
            try assertEqual(d0.liveDirection, .closer)
            let dExpire = machine.update(orientation: anchor, now: 215.1)
            try assertTrue(dExpire.shouldAutoDismiss)
        }

        runner.run("Core.GuidanceStateMachine.testVerifyOnAlignAndZoomStyles") {
            var machine = GuidanceStateMachine()
            let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)

            let zoomIn = SpatialGuidance(direction: .zoomIn, amount: .medium, shortLabel: "切2倍更干净", isAligned: false, recommendedZoomFactor: 2.0)
            let z0 = machine.setTarget(zoomIn, anchor: anchor, now: 0.0)
            try assertEqual(z0.visualStyle, .distance)
            try assertEqual(z0.liveDirection, .zoomIn)
            try assertFalse(z0.needsVisualVerification)

            let zoomOut = SpatialGuidance(direction: .zoomOut, amount: .medium, shortLabel: "换广角", isAligned: false, recommendedZoomFactor: 0.5)
            let z1 = machine.setTarget(zoomOut, anchor: anchor, now: 1.0)
            try assertEqual(z1.visualStyle, .distance)
            try assertEqual(z1.liveDirection, .zoomOut)

            let panRight = SpatialGuidance(
                direction: .right,
                amount: .medium,
                pitchDeltaDegrees: 0,
                rollDeltaDegrees: 0,
                yawDeltaDegrees: 14.0,
                shortLabel: "往右移",
                isAligned: false
            )
            let s0 = machine.setTarget(panRight, anchor: anchor, now: 10.0, requiresVisualVerification: true)
            try assertFalse(s0.isAligned)
            try assertFalse(s0.needsVisualVerification)

            let alignedOrientation = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 13.0)
            let sEnter = machine.update(orientation: alignedOrientation, now: 10.20)
            try assertFalse(sEnter.isAligned)
            try assertFalse(sEnter.needsVisualVerification)

            let sSettling = machine.update(orientation: alignedOrientation, now: 10.33)
            try assertFalse(sSettling.needsVisualVerification)
            try assertFalse(sSettling.isAligned)

            let sTrigger = machine.update(orientation: alignedOrientation, now: 10.46)
            try assertTrue(sTrigger.needsVisualVerification)
            try assertFalse(sTrigger.isAligned)
            try assertFalse(sTrigger.justLockedIn)

            let sWaiting = machine.update(orientation: alignedOrientation, now: 11.0)
            try assertFalse(sWaiting.needsVisualVerification)
            try assertFalse(sWaiting.isAligned)
            try assertFalse(sWaiting.shouldAutoDismiss)

            let sConfirmed = machine.confirmVisualVerificationAligned(shortLabel: "完美")
            try assertTrue(sConfirmed.isAligned)
            try assertTrue(sConfirmed.justLockedIn)
            try assertFalse(sConfirmed.needsVisualVerification)
            try assertEqual(sConfirmed.visualStyle, .aligned)
            try assertEqual(sConfirmed.liveDirection, .holdStill)
            try assertEqual(sConfirmed.liveShortLabel, "完美")

            let sSteady = machine.update(orientation: alignedOrientation, now: 11.1)
            try assertTrue(sSteady.isAligned)
            try assertFalse(sSteady.justLockedIn)
            try assertFalse(sSteady.needsVisualVerification)

            // Post-confirm: drifting outside 6° for >= 1.2s exits cleanly & NEVER locally re-locks from gyro!
            let driftedOut = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 5.0)
            _ = machine.update(orientation: driftedOut, now: 11.5)
            let sExited = machine.update(orientation: driftedOut, now: 12.75)
            try assertFalse(sExited.isAligned)
            try assertTrue(sExited.shouldAutoDismiss)
            try assertFalse(machine.hasActiveGuidance)

            let sReturnLater = machine.update(orientation: alignedOrientation, now: 15.0)
            try assertFalse(sReturnLater.isAligned)
            try assertFalse(sReturnLater.justLockedIn)

            // Aligned 10s TTL auto-clears cleanly
            _ = machine.setTarget(.aligned, anchor: anchor, now: 50.0, requiresVisualVerification: false)
            try assertTrue(machine.currentState.isAligned)
            let sStillValid = machine.update(orientation: anchor, now: 59.5)
            try assertTrue(sStillValid.isAligned)
            let sTTLExpired = machine.update(orientation: anchor, now: 60.05)
            try assertFalse(sTTLExpired.isAligned)
            try assertTrue(sTTLExpired.shouldAutoDismiss)
            try assertFalse(machine.hasActiveGuidance)

            // Scene abandonment (>= 22° turn) auto-clears immediately
            _ = machine.setTarget(.aligned, anchor: anchor, now: 70.0, requiresVisualVerification: false)
            let turnedAway = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 25.0)
            let sAbandonAligned = machine.update(orientation: turnedAway, now: 70.2)
            try assertTrue(sAbandonAligned.shouldAutoDismiss)
            try assertFalse(machine.hasActiveGuidance)

            _ = machine.setTarget(panRight, anchor: anchor, now: 80.0, requiresVisualVerification: true)
            let turnedOpposite = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: -25.0)
            let sAbandonActive = machine.update(orientation: turnedOpposite, now: 80.2)
            try assertTrue(sAbandonActive.shouldAutoDismiss)
            try assertFalse(machine.hasActiveGuidance)
        }

        runner.run("Core.MotionMath.testFrontCameraOrientationAndVerificationAbortGuards") {
            let upright = RotationMatrix3x3.rotationX(degrees: 90.0)

            let tiltBack = RotationMatrix3x3.rotationX(degrees: 102.0)
            let gTiltBack = GravityVector3(x: -tiltBack.m31, y: -tiltBack.m32, z: -tiltBack.m33)
            let rearBack = MotionMath.extractOrientation(rotationMatrix: tiltBack, gravity: gTiltBack, isFrontCamera: false)
            let frontBack = MotionMath.extractOrientation(rotationMatrix: tiltBack, gravity: gTiltBack, isFrontCamera: true)
            try assertEqual(rearBack.pitchDegrees, 12.0, accuracy: 1e-6)
            try assertEqual(frontBack.pitchDegrees, -12.0, accuracy: 1e-6)

            let frontPanRight = RotationMatrix3x3.rotationZ(degrees: 15.0) * upright
            let gPanRight = GravityVector3(x: -frontPanRight.m31, y: -frontPanRight.m32, z: -frontPanRight.m33)
            let oFrontRight = MotionMath.extractOrientation(rotationMatrix: frontPanRight, gravity: gPanRight, isFrontCamera: true)
            try assertEqual(oFrontRight.headingDegrees, 15.0, accuracy: 1e-6)

            // Front selfie keeps physical Earth horizon roll sign (+10° CW)
            let rollCW = upright * RotationMatrix3x3.rotationZ(degrees: -10.0)
            let gRollCW = GravityVector3(x: -rollCW.m31, y: -rollCW.m32, z: -rollCW.m33)
            let oFrontRoll = MotionMath.extractOrientation(rotationMatrix: rollCW, gravity: gRollCW, isFrontCamera: true)
            try assertEqual(oFrontRoll.rollDegrees, 10.0, accuracy: 1e-6)

            var machine = GuidanceStateMachine()
            let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
            let panRight = SpatialGuidance(direction: .right, amount: .medium, yawDeltaDegrees: 14.0, shortLabel: "往右移", isAligned: false)
            _ = machine.setTarget(panRight, anchor: anchor, now: 0.0, requiresVisualVerification: true)
            let atTarget = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 13.5)
            _ = machine.update(orientation: atTarget, now: 0.1)
            let trig = machine.update(orientation: atTarget, now: 0.36)
            try assertTrue(trig.needsVisualVerification)
            try assertFalse(trig.isAligned)

            machine.cancelVisualVerification()
            try assertTrue(machine.hasActiveGuidance)
            let resumed = machine.update(orientation: anchor, now: 0.45)
            try assertTrue(resumed.hasActiveGuidance)
            try assertFalse(resumed.isAligned)
            try assertFalse(resumed.shouldAutoDismiss)

            _ = machine.update(orientation: atTarget, now: 1.0)
            let trig2 = machine.update(orientation: atTarget, now: 1.26)
            try assertTrue(trig2.needsVisualVerification)
            let abortDrift = machine.update(orientation: anchor, now: 1.35)
            try assertTrue(abortDrift.shouldAutoDismiss)
            try assertFalse(abortDrift.isAligned)
            try assertFalse(machine.hasActiveGuidance)

            _ = machine.setTarget(panRight, anchor: anchor, now: 5.0, requiresVisualVerification: true)
            _ = machine.update(orientation: atTarget, now: 5.1)
            _ = machine.update(orientation: atTarget, now: 5.36)
            let loweredPhone = PortraitCameraOrientation(pitchDegrees: -70, rollDegrees: 0, headingDegrees: 13.5, isUprightForHorizon: false)
            let abortLowered = machine.update(orientation: loweredPhone, now: 5.45)
            try assertTrue(abortLowered.shouldAutoDismiss)
            try assertFalse(abortLowered.isAligned)
            try assertFalse(machine.hasActiveGuidance)

            _ = machine.setTarget(panRight, anchor: anchor, now: 10.0, requiresVisualVerification: true)
            _ = machine.update(orientation: atTarget, now: 10.1)
            _ = machine.update(orientation: atTarget, now: 10.36)
            let stillWaiting = machine.update(orientation: atTarget, now: 15.5)
            try assertFalse(stillWaiting.shouldAutoDismiss)
            try assertFalse(stillWaiting.isAligned)
            let abortTimeout = machine.update(orientation: atTarget, now: 15.90)
            try assertTrue(abortTimeout.shouldAutoDismiss)
            try assertFalse(abortTimeout.isAligned)
            try assertFalse(machine.hasActiveGuidance)
        }

        runner.run("Core.PhysicalOrientationDetector.testHysteresisDwellAndRotationDegrees") {
            try assertEqual(CameraInterfaceOrientation.portrait.uiRotationDegrees, 0.0)
            try assertEqual(CameraInterfaceOrientation.landscapeRight.uiRotationDegrees, 90.0)
            try assertEqual(CameraInterfaceOrientation.landscapeLeft.uiRotationDegrees, -90.0)

            var detector = PhysicalOrientationDetector()
            try assertEqual(detector.currentOrientation, .portrait)

            let gLR = GravityVector3(x: -0.95, y: 0.10, z: 0.0)
            try assertEqual(detector.update(gravity: gLR, now: 1.00), .portrait)
            try assertEqual(detector.update(gravity: gLR, now: 1.20), .portrait)
            try assertEqual(detector.update(gravity: gLR, now: 1.26), .landscapeRight)

            let gFlat = GravityVector3(x: 0.0, y: -0.52, z: -0.85)
            try assertEqual(detector.update(gravity: gFlat, now: 2.00), .landscapeRight)
            try assertEqual(detector.update(gravity: gFlat, now: 3.00), .landscapeRight)

            let gDiag = GravityVector3(x: 0.60, y: -0.60, z: 0.0)
            try assertEqual(detector.update(gravity: gDiag, now: 4.00), .landscapeRight)
            try assertEqual(detector.update(gravity: gDiag, now: 4.50), .landscapeRight)

            let gLL = GravityVector3(x: 0.95, y: 0.05, z: 0.0)
            try assertEqual(detector.update(gravity: gLL, now: 5.00), .landscapeRight)
            try assertEqual(detector.update(gravity: gLL, now: 5.26), .landscapeLeft)

            let gPort = GravityVector3(x: 0.05, y: -0.95, z: 0.0)
            try assertEqual(detector.update(gravity: gPort, now: 6.00), .landscapeLeft)
            try assertEqual(detector.update(gravity: gPort, now: 6.26), .portrait)
        }

        runner.run("Core.SteadyHoldDetector.testMotionCooldownSceneChangeAndPostShot") {
            var detector = SteadyHoldDetector()
            let o0 = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)

            try assertFalse(detector.update(orientation: o0, now: 0.0, isBusy: false, isAutoEnabled: true))
            let oMoving = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 5.0)
            try assertFalse(detector.update(orientation: oMoving, now: 0.2, isBusy: false, isAutoEnabled: true))

            try assertFalse(detector.update(orientation: oMoving, now: 0.4, isBusy: false, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oMoving, now: 0.85, isBusy: false, isAutoEnabled: true))
            try assertTrue(detector.update(orientation: oMoving, now: 0.96, isBusy: false, isAutoEnabled: true))
            detector.markTriggered(at: oMoving, now: 0.96)

            // Stationary spot NEVER auto-spams at 6s or 60s
            try assertFalse(detector.update(orientation: oMoving, now: 1.6, isBusy: false, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oMoving, now: 7.5, isBusy: false, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oMoving, now: 65.0, isBusy: false, isAutoEnabled: true))

            detector.markDismissed(at: oMoving, now: 66.0)
            try assertFalse(detector.update(orientation: oMoving, now: 73.0, isBusy: false, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oMoving, now: 130.0, isBusy: false, isAutoEnabled: true))

            let oNewScene = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 30.0)
            try assertFalse(detector.update(orientation: oNewScene, now: 130.2, isBusy: false, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oNewScene, now: 130.3, isBusy: false, isAutoEnabled: true))
            try assertTrue(detector.update(orientation: oNewScene, now: 130.86, isBusy: false, isAutoEnabled: true))
            detector.markTriggered(at: oNewScene, now: 130.86)

            // markShotCaptured enforces 1.2s post-shutter settle pause, then arms after 0.55s steady hold
            detector.markShotCaptured(now: 131.0)
            try assertFalse(detector.update(orientation: oNewScene, now: 131.6, isBusy: false, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oNewScene, now: 132.25, isBusy: false, isAutoEnabled: true))
            try assertTrue(detector.update(orientation: oNewScene, now: 132.81, isBusy: false, isAutoEnabled: true))

            try assertFalse(detector.update(orientation: oNewScene, now: 134.0, isBusy: true, isAutoEnabled: true))
            try assertFalse(detector.update(orientation: oNewScene, now: 134.8, isBusy: false, isAutoEnabled: false))
            let oDown = PortraitCameraOrientation(pitchDegrees: -75, rollDegrees: 0, headingDegrees: 30, isUprightForHorizon: false)
            try assertFalse(detector.update(orientation: oDown, now: 135.6, isBusy: false, isAutoEnabled: true))
        }

        runner.run("Core.GuidanceStateMachine.testAntiFakeGreenInvariantExhaustive") {
            let cleanAligned = DirectorDecision(
                compositionScore: 92,
                guidance: .aligned,
                defects: [],
                reasonShort: "干净了，正好拍"
            )
            try assertTrue(GuidanceStateMachine.shouldAcceptVerificationPass(decision: cleanAligned))

            let flawedClaimed = DirectorDecision(
                compositionScore: 90,
                guidance: .aligned,
                defects: ["左侧有窗框遮挡"],
                reasonShort: "避开窗框"
            )
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: flawedClaimed))

            let noGuidance = DirectorDecision(compositionScore: 95, guidance: nil, defects: [])
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: noGuidance))

            let unaligned = DirectorDecision(
                compositionScore: 80,
                guidance: SpatialGuidance(direction: .left, amount: .small, shortLabel: "往左移", isAligned: false),
                defects: []
            )
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: unaligned))

            let ambiguousAligned = DirectorDecision(
                compositionScore: 95,
                guidance: .aligned,
                defects: [],
                subjectStatus: .ambiguous
            )
            try assertFalse(GuidanceStateMachine.shouldAcceptVerificationPass(decision: ambiguousAligned))

            var machine = GuidanceStateMachine()
            let anchor = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
            let unalignedHoldStill = SpatialGuidance(direction: .holdStill, amount: .none, shortLabel: "稳住", isAligned: false)
            let holdState = machine.setTarget(unalignedHoldStill, anchor: anchor, now: 0.0, requiresVisualVerification: true)
            try assertFalse(holdState.isAligned)

            let targetCue = SpatialGuidance(direction: .left, amount: .medium, yawDeltaDegrees: -12.0, shortLabel: "往左移", isAligned: false)
            let atTarget = PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: -12.0)

            let initState = machine.setTarget(targetCue, anchor: anchor, now: 0.0, requiresVisualVerification: true)
            try assertFalse(initState.isAligned)
            for step in 1...100 {
                let st = machine.update(orientation: atTarget, now: Double(step) * 0.1)
                try assertFalse(st.isAligned, "GuidanceStateMachine MUST NEVER set isAligned=true locally when requiresVisualVerification=true")
            }
        }

        runner.run("Core.MotionMath.testLandscapeAndPortraitInterfaceOrientationRollAndHeading") {
            let upright = RotationMatrix3x3.rotationX(degrees: 90.0)

            func sample(
                _ orientation: CameraInterfaceOrientation,
                baseZDeg: Double,
                tiltCWDeg: Double,
                panRightDeg: Double = 0.0
            ) -> PortraitCameraOrientation {
                let m = RotationMatrix3x3.rotationZ(degrees: -panRightDeg)
                    * upright
                    * RotationMatrix3x3.rotationZ(degrees: baseZDeg - tiltCWDeg)
                let g = GravityVector3(x: -m.m31, y: -m.m32, z: -m.m33)
                return MotionMath.extractOrientation(
                    rotationMatrix: m,
                    gravity: g,
                    interfaceOrientation: orientation
                )
            }

            try assertEqual(sample(.portrait, baseZDeg: 0, tiltCWDeg: 0).rollDegrees, 0.0, accuracy: 1e-6)
            try assertEqual(sample(.portrait, baseZDeg: 0, tiltCWDeg: 10).rollDegrees, 10.0, accuracy: 1e-6)
            try assertEqual(sample(.portrait, baseZDeg: 0, tiltCWDeg: -10).rollDegrees, -10.0, accuracy: 1e-6)

            let lrLevel = sample(.landscapeRight, baseZDeg: 90, tiltCWDeg: 0, panRightDeg: 15)
            try assertEqual(lrLevel.rollDegrees, 0.0, accuracy: 1e-6)
            try assertEqual(lrLevel.headingDegrees, 15.0, accuracy: 1e-6)
            try assertEqual(lrLevel.pitchDegrees, 0.0, accuracy: 1e-6)
            try assertTrue(lrLevel.isUprightForHorizon)
            try assertEqual(sample(.landscapeRight, baseZDeg: 90, tiltCWDeg: 10, panRightDeg: 15).rollDegrees, 10.0, accuracy: 1e-6)
            try assertEqual(sample(.landscapeRight, baseZDeg: 90, tiltCWDeg: -10, panRightDeg: 15).rollDegrees, -10.0, accuracy: 1e-6)

            let llLevel = sample(.landscapeLeft, baseZDeg: -90, tiltCWDeg: 0, panRightDeg: -20)
            try assertEqual(llLevel.rollDegrees, 0.0, accuracy: 1e-6)
            try assertEqual(llLevel.headingDegrees, -20.0, accuracy: 1e-6)
            try assertEqual(llLevel.pitchDegrees, 0.0, accuracy: 1e-6)
            try assertTrue(llLevel.isUprightForHorizon)
            try assertEqual(sample(.landscapeLeft, baseZDeg: -90, tiltCWDeg: 10, panRightDeg: -20).rollDegrees, 10.0, accuracy: 1e-6)
            try assertEqual(sample(.landscapeLeft, baseZDeg: -90, tiltCWDeg: -10, panRightDeg: -20).rollDegrees, -10.0, accuracy: 1e-6)
        }

        runner.run("Core.MotionMath.testPortraitToUprightNormalizedCoordinateMappingAllOrientations") {
            let pTL = NormalizedPoint(x: 0.0, y: 0.0)
            let pTR = NormalizedPoint(x: 1.0, y: 0.0)
            let pBR = NormalizedPoint(x: 1.0, y: 1.0)
            let pBL = NormalizedPoint(x: 0.0, y: 1.0)

            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pTL, orientation: .portrait), pTL)
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pTR, orientation: .portrait), pTR)

            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pTL, orientation: .landscapeRight), NormalizedPoint(x: 0.0, y: 1.0))
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pTR, orientation: .landscapeRight), NormalizedPoint(x: 0.0, y: 0.0))
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pBR, orientation: .landscapeRight), NormalizedPoint(x: 1.0, y: 0.0))
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pBL, orientation: .landscapeRight), NormalizedPoint(x: 1.0, y: 1.0))

            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pTL, orientation: .landscapeLeft), NormalizedPoint(x: 1.0, y: 0.0))
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pTR, orientation: .landscapeLeft), NormalizedPoint(x: 1.0, y: 1.0))
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pBR, orientation: .landscapeLeft), NormalizedPoint(x: 0.0, y: 1.0))
            try assertEqual(MotionMath.portraitNormalizedPointToUpright(pBL, orientation: .landscapeLeft), NormalizedPoint(x: 0.0, y: 0.0))

            let samplePoint = NormalizedPoint(x: 0.23, y: 0.71)
            let sampleRect = NormalizedRect(x: 0.15, y: 0.25, w: 0.35, h: 0.45)

            for orientation in CameraInterfaceOrientation.allCases {
                let upPt = MotionMath.portraitNormalizedPointToUpright(samplePoint, orientation: orientation)
                let rtPt = MotionMath.uprightNormalizedPointToPortrait(upPt, orientation: orientation)
                try assertEqual(rtPt.x, samplePoint.x, accuracy: 1e-9)
                try assertEqual(rtPt.y, samplePoint.y, accuracy: 1e-9)

                let upRect = MotionMath.portraitNormalizedRectToUpright(sampleRect, orientation: orientation)
                let rtRect = MotionMath.uprightNormalizedRectToPortrait(upRect, orientation: orientation)
                try assertEqual(rtRect.x, sampleRect.x, accuracy: 1e-9)
                try assertEqual(rtRect.y, sampleRect.y, accuracy: 1e-9)
                try assertEqual(rtRect.w, sampleRect.w, accuracy: 1e-9)
                try assertEqual(rtRect.h, sampleRect.h, accuracy: 1e-9)
            }

            let rightStrip = NormalizedRect(x: 0.85, y: 0.0, w: 0.15, h: 1.0)
            let upRightStrip = MotionMath.portraitNormalizedRectToUpright(rightStrip, orientation: .landscapeRight)
            try assertEqual(upRightStrip.x, 0.0, accuracy: 1e-9)
            try assertEqual(upRightStrip.y, 0.0, accuracy: 1e-9)
            try assertEqual(upRightStrip.w, 1.0, accuracy: 1e-9)
            try assertEqual(upRightStrip.h, 0.15, accuracy: 1e-9)
        }
    }
}
