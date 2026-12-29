import Foundation
import FuguangCore

public enum ExposureTestSuite {
    public static func runAll(_ runner: inout TestRunner) {
        runner.run("Core.ExposureSolver.testTargetLinearExposureFactorFormula") {
            let telemetry = CameraTelemetry(
                iso: 100,
                shutterSeconds: 1.0 / 120.0,
                aperture: 1.8,
                evBias: 0.0,
                exposureTargetOffset: 0.3
            )
            let n = Double(Float(1.8))
            let kCur = (1.0 / 120.0 * 100.0) / (n * n)
            try assertEqual(telemetry.linearExposureFactor, kCur, accuracy: 1e-9)

            let kTarget = ExposureSolver.targetLinearExposureFactor(telemetry: telemetry, evBias: -0.7)
            try assertEqual(kTarget, kCur * 0.5, accuracy: 1e-9)
        }

        runner.run("Core.ExposureSolver.testAutoWithBiasClampsBiasZoomFocusAndWhiteBalance") {
            let telemetry = CameraTelemetry(
                iso: 100,
                shutterSeconds: 1.0 / 250.0,
                aperture: 1.6,
                zoomFactor: 1.0,
                equivalentFocalLengthMM: 26
            )
            let command = HardwareControlCommand(
                mode: .autoWithBias,
                zoomFactor: 4.0,
                evBias: -12.0,
                whiteBalanceKelvin: 6200,
                whiteBalanceTint: 12,
                focusPoint: NormalizedPoint(x: 1.4, y: -0.2),
                focusLensPosition: 1.5
            )
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone16Main)
            try assertEqual(plan.mode, .autoWithBias)
            try assertEqual(plan.exposure, .continuousAuto(evBias: -8.0))
            try assertEqual(plan.zoomFactor, 2.0)
            try assertEqual(plan.focusPoint, NormalizedPoint(x: 1.0, y: 0.0))
            try assertEqual(plan.focusLensPosition, 1.0)
            try assertEqual(plan.whiteBalance?.kelvin, 6200)
            try assertEqual(plan.whiteBalance?.tint, 12)
            try assertTrue(plan.wasClamped)
            try assertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-9)
        }

        runner.run("Core.ExposureSolver.testAperturePrioritySnapsToPhone18ProPhysicalStops") {
            let telemetry = CameraTelemetry(
                iso: 100,
                shutterSeconds: 1.0 / 500.0,
                aperture: 1.48,
                exposureTargetOffset: 0.0,
                zoomFactor: 1.0,
                equivalentFocalLengthMM: 24
            )
            let command = HardwareControlCommand(
                mode: .aperturePriority,
                zoomFactor: 2.0,
                evBias: -0.7,
                targetAperture: 2.0
            )
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone18ProMain)
            try assertEqual(plan.mode, .aperturePriority)
            try assertEqual(plan.apertureRouting, .physical(aperture: 1.8))
            try assertTrue(plan.usesPhysicalVariableAperture)
            try assertEqual(plan.virtualBlurRadius, 0.0, accuracy: 1e-9)
            try assertEqual(plan.zoomFactor, 2.0)

            guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
                try fail("Expected custom exposure for aperturePriority")
            }
            try assertEqual(physicalAperture, 1.8)
            try assertEqual(iso, CameraCapabilityProfile.iPhone18ProMain.minISO, accuracy: 1e-3)
            try assertGreaterThanOrEqual(shutter, CameraCapabilityProfile.iPhone18ProMain.minShutterSeconds)
            try assertLessThanOrEqual(shutter, CameraCapabilityProfile.iPhone18ProMain.maxShutterSeconds)

            let expectedK = ExposureSolver.targetLinearExposureFactor(telemetry: telemetry, evBias: -0.7)
            let achievedK = ExposureSolver.linearExposureFactor(shutterSeconds: shutter, iso: iso, aperture: 1.8)
            try assertEqual(achievedK, expectedK, accuracy: 1e-7)
            try assertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-4)
        }

        runner.run("Core.ExposureSolver.testAperturePrioritySnapsAllBoundaryStopsOniPhone18Pro") {
            let profile = CameraCapabilityProfile.iPhone18ProMain
            try assertEqual(profile.nearestSupportedAperture(to: 1.2), 1.48)
            try assertEqual(profile.nearestSupportedAperture(to: 1.48), 1.48)
            try assertEqual(profile.nearestSupportedAperture(to: 1.75), 1.8)
            try assertEqual(profile.nearestSupportedAperture(to: 2.5), 2.8)
            try assertEqual(profile.nearestSupportedAperture(to: 3.5), 4.0)
            try assertEqual(profile.nearestSupportedAperture(to: 8.0), 4.0)
        }

        runner.run("Core.ExposureSolver.testAperturePriorityDimSceneEnforcesHandheldSafeShutterAndRaisesISO") {
            let telemetry = CameraTelemetry(
                iso: 800,
                shutterSeconds: 1.0 / 30.0,
                aperture: 1.48,
                exposureTargetOffset: 0.0,
                zoomFactor: 2.0,
                equivalentFocalLengthMM: 48
            )
            let command = HardwareControlCommand(mode: .aperturePriority, evBias: 0.0, targetAperture: 2.8)
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone18ProMain)

            let expectedSafeShutter = ExposureSolver.handheldSafeShutterSeconds(
                equivalentFocalLengthMM: 48,
                hasOIS: true,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(expectedSafeShutter, 1.0 / 24.0, accuracy: 1e-6)

            guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertEqual(physicalAperture, 2.8)
            try assertEqual(shutter, expectedSafeShutter, accuracy: 1e-6)
            try assertGreaterThan(iso, CameraCapabilityProfile.iPhone18ProMain.minISO)
            try assertLessThanOrEqual(iso, CameraCapabilityProfile.iPhone18ProMain.maxISO)
            try assertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-3)
        }

        runner.run("Core.ExposureSolver.testAperturePriorityOniPhone16RoutesShallowDoFToVirtualBokeh") {
            let telemetry = CameraTelemetry(
                iso: 100,
                shutterSeconds: 1.0 / 200.0,
                aperture: 1.6,
                exposureTargetOffset: 0.0,
                zoomFactor: 1.0,
                equivalentFocalLengthMM: 26
            )
            let command = HardwareControlCommand(mode: .aperturePriority, evBias: -0.5, targetAperture: 1.8)
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone16Main)

            try assertFalse(plan.usesPhysicalVariableAperture)
            try assertEqual(plan.resolvedPhysicalAperture, 1.6)
            try assertGreaterThan(plan.virtualBlurRadius, 0.0)

            guard case .virtualBokeh(let phys, let virt, let blur) = plan.apertureRouting else {
                try fail("Expected virtualBokeh routing on iPhone 16 fixed lens")
            }
            try assertEqual(phys, 1.6)
            try assertEqual(virt, 1.8)
            try assertGreaterThan(blur, 5.0)

            guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertNil(physicalAperture)

            let expectedK = ExposureSolver.targetLinearExposureFactor(telemetry: telemetry, evBias: -0.5)
            let achievedK = ExposureSolver.linearExposureFactor(shutterSeconds: shutter, iso: iso, aperture: 1.6)
            try assertEqual(achievedK, expectedK, accuracy: 1e-7)
            try assertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-4)
        }

        runner.run("Core.ExposureSolver.testAperturePriorityOniPhone18ProTelephotoAndUltraWideRoutesToVirtualBokeh") {
            let teleTelemetry = CameraTelemetry(
                iso: 200,
                shutterSeconds: 1.0 / 250.0,
                aperture: 2.8,
                zoomFactor: 4.0,
                equivalentFocalLengthMM: 100
            )
            let telePlan = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .aperturePriority, targetAperture: 1.4),
                telemetry: teleTelemetry,
                capabilities: .iPhone18ProTelephoto
            )
            try assertFalse(telePlan.usesPhysicalVariableAperture)
            try assertEqual(telePlan.resolvedPhysicalAperture, 2.8)
            try assertGreaterThan(telePlan.virtualBlurRadius, 0.0)
            guard case .custom(_, _, let physAp) = telePlan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertNil(physAp)

            let uwPlan = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .aperturePriority, targetAperture: 5.6),
                telemetry: CameraTelemetry(iso: 100, shutterSeconds: 1.0 / 120.0, aperture: 2.2, zoomFactor: 0.5, equivalentFocalLengthMM: 13),
                capabilities: .iPhone18ProUltraWide
            )
            try assertEqual(uwPlan.apertureRouting, .fixed(aperture: 2.2))
            try assertEqual(uwPlan.virtualBlurRadius, 0.0, accuracy: 1e-9)

            try assertGreaterThan(
                ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 1.4),
                ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 1.8)
            )
            try assertGreaterThan(
                ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 1.8),
                ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 2.8)
            )
            try assertEqual(ExposureSolver.virtualBokehBlurRadius(forVirtualAperture: 4.0), 0.0, accuracy: 1e-9)
        }

        runner.run("Core.ExposureSolver.testShutterPrioritySlowShutterClosesVariableApertureOniPhone18Pro") {
            let telemetry = CameraTelemetry(
                iso: 50,
                shutterSeconds: 1.0 / 400.0,
                aperture: 1.48,
                exposureTargetOffset: 0.0,
                zoomFactor: 1.0,
                equivalentFocalLengthMM: 24
            )
            let command = HardwareControlCommand(mode: .shutterPriority, evBias: 0.0, targetShutterSeconds: 1.0 / 30.0)
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone18ProMain)

            try assertEqual(plan.mode, .shutterPriority)
            try assertEqual(plan.apertureRouting, .physical(aperture: 4.0))
            guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertEqual(shutter, 1.0 / 30.0, accuracy: 1e-6)
            try assertEqual(physicalAperture, 4.0)
            try assertGreaterThanOrEqual(iso, CameraCapabilityProfile.iPhone18ProMain.minISO)
            try assertLessThanOrEqual(iso, CameraCapabilityProfile.iPhone18ProMain.maxISO)
            try assertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-3)
        }

        runner.run("Core.ExposureSolver.testShutterPriorityFastShutterOpensVariableApertureOniPhone18Pro") {
            let telemetry = CameraTelemetry(
                iso: 1600,
                shutterSeconds: 1.0 / 60.0,
                aperture: 4.0,
                exposureTargetOffset: 0.0
            )
            let command = HardwareControlCommand(mode: .shutterPriority, targetShutterSeconds: 1.0 / 1000.0)
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone18ProMain)

            guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertEqual(shutter, 1.0 / 1000.0, accuracy: 1e-7)
            let aperture = try assertNotNil(physicalAperture)
            try assertLessThan(aperture, 2.8)
            try assertLessThanOrEqual(iso, CameraCapabilityProfile.iPhone18ProMain.maxISO)
            try assertEqual(plan.exposureDeltaEV, 0.0, accuracy: 1e-3)
        }

        runner.run("Core.ExposureSolver.testShutterPriorityClampsISOAndShutterOnFixedApertureLens") {
            let telemetry = CameraTelemetry(iso: 34, shutterSeconds: 1.0 / 2000.0, aperture: 1.6)
            let command = HardwareControlCommand(mode: .shutterPriority, targetShutterSeconds: 1.0 / 15.0)
            let plan = ExposureSolver.solve(command: command, telemetry: telemetry, capabilities: .iPhone16Main)

            guard case .custom(let shutter, let iso, let physicalAperture) = plan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertNil(physicalAperture)
            try assertEqual(shutter, 1.0 / 15.0, accuracy: 1e-6)
            try assertEqual(iso, CameraCapabilityProfile.iPhone16Main.minISO, accuracy: 1e-3)
            try assertTrue(plan.wasClamped)
            try assertGreaterThan(plan.exposureDeltaEV, 5.0)
        }

        runner.run("Core.ExposureSolver.testManualModeAppliesExactSettingsAndClampsExtremeValues") {
            let telemetry = CameraTelemetry.neutral
            let validManual = HardwareControlCommand(
                mode: .manual,
                targetAperture: 1.48,
                targetShutterSeconds: 0.5,
                targetISO: 800,
                whiteBalanceKelvin: 4200,
                whiteBalanceTint: -8,
                focusLensPosition: 1.0
            )
            let validPlan = ExposureSolver.solve(command: validManual, telemetry: telemetry, capabilities: .iPhone18ProMain)
            try assertEqual(validPlan.mode, .manual)
            try assertEqual(validPlan.focusLensPosition, 1.0)
            try assertEqual(validPlan.whiteBalance?.kelvin, 4200)
            try assertEqual(validPlan.whiteBalance?.tint, -8)
            try assertFalse(validPlan.wasClamped)
            guard case .custom(let s1, let i1, let a1) = validPlan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertEqual(s1, 0.5, accuracy: 1e-6)
            try assertEqual(i1, 800, accuracy: 1e-3)
            try assertEqual(a1, 1.48)

            let dangerousManual = HardwareControlCommand(
                mode: .manual,
                zoomFactor: 99.0,
                targetAperture: 0.5,
                targetShutterSeconds: 120.0,
                targetISO: 500_000.0,
                whiteBalanceKelvin: 99_999.0,
                whiteBalanceTint: -500.0,
                focusLensPosition: -2.0
            )
            let clampedPlan = ExposureSolver.solve(command: dangerousManual, telemetry: telemetry, capabilities: .iPhone16Main)
            try assertTrue(clampedPlan.wasClamped)
            try assertEqual(clampedPlan.zoomFactor, CameraCapabilityProfile.iPhone16Main.maxZoomFactor)
            try assertEqual(clampedPlan.focusLensPosition, 0.0)
            try assertEqual(clampedPlan.whiteBalance?.kelvin, 10_000.0)
            try assertEqual(clampedPlan.whiteBalance?.tint, -150.0)
            guard case .custom(let s2, let i2, let a2) = clampedPlan.exposure else {
                try fail("Expected custom exposure")
            }
            try assertEqual(s2, CameraCapabilityProfile.iPhone16Main.maxShutterSeconds, accuracy: 1e-6)
            try assertEqual(i2, CameraCapabilityProfile.iPhone16Main.maxISO, accuracy: 1e-3)
            try assertNil(a2)
        }

        runner.run("Core.ExposureSolver.testWhiteBalanceValidationAndRGBGainClamping") {
            let clamped = ExposureSolver.clampWhiteBalanceGains(
                RGBGains(red: 0.2, green: -3.0, blue: 9.5),
                maxGain: 4.0
            )
            try assertEqual(clamped, RGBGains(red: 1.0, green: 1.0, blue: 4.0))

            let nanClamped = RGBGains(red: .nan, green: .infinity, blue: 0.5).normalizedAndClamped(maxGain: 4.0)
            try assertTrue((1.0...4.0).contains(nanClamped.red))
            try assertTrue((1.0...4.0).contains(nanClamped.green))
            try assertTrue((1.0...4.0).contains(nanClamped.blue))

            let warmWB = ExposureSolver.validateWhiteBalance(kelvin: 7500, tint: 10, maxGain: 4.0)
            let coolWB = ExposureSolver.validateWhiteBalance(kelvin: 3200, tint: -10, maxGain: 4.0)
            try assertGreaterThan(warmWB.gains.red / warmWB.gains.blue, coolWB.gains.red / coolWB.gains.blue)
            for wb in [warmWB, coolWB] {
                try assertTrue((1.0...4.0).contains(wb.gains.red))
                try assertTrue((1.0...4.0).contains(wb.gains.green))
                try assertTrue((1.0...4.0).contains(wb.gains.blue))
            }

            let extremeWB = ExposureSolver.validateWhiteBalance(kelvin: .nan, tint: .infinity, maxGain: 4.0)
            try assertEqual(extremeWB.kelvin, 5500.0)
            try assertEqual(extremeWB.tint, 0.0)
        }

        runner.run("Core.ExposureSolver.testDynamicCapabilityProbingDetectsVariableVsFixedAperture") {
            let probedVariable = CameraCapabilityProfile.fromDynamicProbe(
                deviceClass: "ProbedMain",
                availableZoomFactors: [0.5, 1.0, 2.0, 4.0, 8.0],
                minISO: 25,
                maxISO: 6400,
                minShutterSeconds: 1.0 / 80_000.0,
                maxShutterSeconds: 1.0,
                minLensAperture: 1.48,
                maxLensAperture: 4.0,
                currentLensAperture: 1.48,
                supportsCustomApertureExposure: true,
                supportsProRAW: true
            )
            try assertTrue(probedVariable.supportsVariableAperture)
            try assertEqual(probedVariable.supportedApertureStops, [1.48, 1.8, 2.8, 4.0])

            let probedFixed = CameraCapabilityProfile.fromDynamicProbe(
                deviceClass: "ProbedFixed",
                availableZoomFactors: [0.5, 1.0, 2.0],
                minISO: 34,
                maxISO: 3072,
                minShutterSeconds: 1.0 / 80_000.0,
                maxShutterSeconds: 1.0,
                minLensAperture: 1.6,
                maxLensAperture: 1.6,
                currentLensAperture: 1.6,
                supportsCustomApertureExposure: false,
                supportsProRAW: false
            )
            try assertFalse(probedFixed.supportsVariableAperture)
            try assertTrue(probedFixed.supportedApertureStops.isEmpty)
            try assertEqual(probedFixed.fixedAperture, 1.6)
        }

        runner.run("Core.Storage.testInMemorySecretStoreCRUD") {
            let store = InMemorySecretStore()
            try assertNil(try store.readDeepSeekAPIKey())
            try store.saveDeepSeekAPIKey("sk-test-12345")
            try assertEqual(try store.readDeepSeekAPIKey(), "sk-test-12345")
            try store.saveDeepSeekAPIKey("sk-test-updated")
            try assertEqual(try store.readDeepSeekAPIKey(), "sk-test-updated")
            try store.deleteDeepSeekAPIKey()
            try assertNil(try store.readDeepSeekAPIKey())
        }

        runner.run("Core.ExposureSolver.testOpticalIntentAllFourCasesOniPhone18ProVariableAperture") {
            let nightTelemetry = CameraTelemetry(
                iso: 200,
                shutterSeconds: 1.0 / 60.0,
                aperture: 1.48,
                zoomFactor: 1.0,
                equivalentFocalLengthMM: 24
            )
            let starburstPlan = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .starburst),
                telemetry: nightTelemetry,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(starburstPlan.mode, .aperturePriority)
            try assertEqual(starburstPlan.apertureRouting, .physical(aperture: 4.0))
            guard case .custom(_, _, let physAp) = starburstPlan.exposure else {
                try fail("Expected custom exposure for .starburst on variable aperture lens")
            }
            try assertEqual(physAp, 4.0)
            let starburstExpectedK = ExposureSolver.targetLinearExposureFactor(telemetry: nightTelemetry, evBias: -0.30)
            let starburstAchievedK = ExposureSolver.linearExposureFactor(
                shutterSeconds: starburstPlan.resolvedShutterSeconds ?? 0,
                iso: starburstPlan.resolvedISO ?? 0,
                aperture: 4.0
            )
            try assertEqual(starburstAchievedK, starburstExpectedK, accuracy: 1e-6)

            let indoorTelemetry = CameraTelemetry(iso: 400, shutterSeconds: 1.0 / 60.0, aperture: 1.48)
            try assertLessThan(ExposureSolver.estimatedSceneEV100(telemetry: indoorTelemetry), 11.0)
            let indoorSharp = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .edgeToEdgeSharp),
                telemetry: indoorTelemetry,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(indoorSharp.apertureRouting, .physical(aperture: 2.8))

            let sunnyTelemetry = CameraTelemetry(iso: 50, shutterSeconds: 1.0 / 2000.0, aperture: 1.48)
            try assertGreaterThanOrEqual(ExposureSolver.estimatedSceneEV100(telemetry: sunnyTelemetry), 11.0)
            let sunnySharp = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .edgeToEdgeSharp),
                telemetry: sunnyTelemetry,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(sunnySharp.apertureRouting, .physical(aperture: 4.0))

            let bokehPlan = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .bokeh),
                telemetry: indoorTelemetry,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(bokehPlan.apertureRouting, .physical(aperture: 1.48))
            try assertEqual(bokehPlan.virtualBlurRadius, 0.0, accuracy: 1e-9)

            let actionIndoor = CameraTelemetry(iso: 200, shutterSeconds: 1.0 / 120.0, aperture: 2.8)
            let freezeIndoor = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .freezeMotion),
                telemetry: actionIndoor,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(freezeIndoor.mode, .shutterPriority)
            try assertEqual(freezeIndoor.apertureRouting, .physical(aperture: 1.48))
            try assertLessThanOrEqual(freezeIndoor.resolvedShutterSeconds ?? 1.0, 1.0 / 500.0 + 1e-9)
            try assertEqual(freezeIndoor.exposureDeltaEV, 0.0, accuracy: 1e-3)

            let freezeSunny = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .freezeMotion),
                telemetry: sunnyTelemetry,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(freezeSunny.mode, .shutterPriority)
            try assertLessThan(freezeSunny.resolvedShutterSeconds ?? 1.0, 1.0 / 500.0)
            try assertEqual(freezeSunny.exposureDeltaEV, 0.0, accuracy: 1e-3)

            let explicitOverride = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .aperturePriority, targetAperture: 1.8, opticalIntent: .starburst),
                telemetry: nightTelemetry,
                capabilities: .iPhone18ProMain
            )
            try assertEqual(explicitOverride.apertureRouting, .physical(aperture: 1.8))
        }

        runner.run("Core.ExposureSolver.testOpticalIntentAllFourCasesOniPhone16FixedAperture") {
            let telemetry = CameraTelemetry(iso: 100, shutterSeconds: 1.0 / 250.0, aperture: 1.6, equivalentFocalLengthMM: 26)

            let starburst = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .starburst),
                telemetry: telemetry,
                capabilities: .iPhone16Main
            )
            try assertEqual(starburst.mode, .autoWithBias)
            try assertFalse(starburst.usesPhysicalVariableAperture)
            try assertLessThanOrEqual(starburst.resolvedEVBias ?? 0.0, -0.35)

            let bokeh = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .bokeh),
                telemetry: telemetry,
                capabilities: .iPhone16Main
            )
            try assertFalse(bokeh.usesPhysicalVariableAperture)
            try assertEqual(bokeh.resolvedPhysicalAperture, 1.6)
            try assertGreaterThan(bokeh.virtualBlurRadius, 0.0)

            let sharp = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .edgeToEdgeSharp),
                telemetry: telemetry,
                capabilities: .iPhone16Main
            )
            try assertEqual(sharp.apertureRouting, .fixed(aperture: 1.6))
            try assertEqual(sharp.virtualBlurRadius, 0.0, accuracy: 1e-9)

            let freeze = ExposureSolver.solve(
                command: HardwareControlCommand(mode: .autoWithBias, opticalIntent: .freezeMotion),
                telemetry: telemetry,
                capabilities: .iPhone16Main
            )
            try assertEqual(freeze.mode, .shutterPriority)
            guard case .custom(let shutter, let iso, let physAp) = freeze.exposure else {
                try fail("Expected custom exposure for .freezeMotion")
            }
            try assertNil(physAp)
            try assertLessThanOrEqual(shutter, 1.0 / 500.0 + 1e-9)
            try assertGreaterThanOrEqual(iso, CameraCapabilityProfile.iPhone16Main.minISO)
            try assertEqual(freeze.exposureDeltaEV, 0.0, accuracy: 1e-3)
        }
    }
}
