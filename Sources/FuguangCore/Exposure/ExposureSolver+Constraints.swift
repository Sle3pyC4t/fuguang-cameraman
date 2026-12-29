import Foundation

// MARK: - ExposureSolver Constraints, Mode Solvers & White-Balance Guardrails

extension ExposureSolver {

    // MARK: - Safe Shutter & Virtual Bokeh Math

    /// Computes the handheld safe slowest shutter speed (in seconds) for a given 35mm-equivalent focal length.
    /// - Without OIS: `min(1 / focalLengthMM, 1 / 30)`
    /// - With OIS: relaxes by 1 stop to `min(1 / (0.5 * focalLengthMM), 1 / 15)`
    /// Always clamped within `[capabilities.minShutterSeconds, capabilities.maxShutterSeconds]`.
    public static func handheldSafeShutterSeconds(
        equivalentFocalLengthMM: Double,
        hasOIS: Bool,
        capabilities: CameraCapabilityProfile
    ) -> Double {
        let safeFocal = max(equivalentFocalLengthMM.isFinite ? equivalentFocalLengthMM : 24.0, 10.0)
        let rawSafe: Double
        if hasOIS {
            rawSafe = min(1.0 / (0.5 * safeFocal), 1.0 / 15.0)
        } else {
            rawSafe = min(1.0 / safeFocal, 1.0 / 30.0)
        }
        return clampFinite(
            rawSafe,
            to: capabilities.minShutterSeconds...capabilities.maxShutterSeconds,
            fallback: capabilities.minShutterSeconds
        )
    }

    /// Maps a virtual shallow-DoF aperture target (e.g. `f/1.4`, `f/1.8`, `f/2.8`) into a monotonic
    /// depth/mask bokeh blur radius (in pixels at preview scale). Returns `0.0` at `>= f/4.0`.
    public static func virtualBokehBlurRadius(forVirtualAperture aperture: Float) -> Double {
        guard aperture.isFinite, aperture > 0, aperture < virtualBokehApertureThreshold else {
            return 0.0
        }
        let clampedF = max(Double(aperture), 0.95)
        let stopsWiderThanF4 = max(0.0, log2(Double(virtualBokehApertureThreshold) / clampedF))
        return min(20.0, stopsWiderThanF4 * 7.0)
    }

    // MARK: - White Balance Validation & Gain Clamping

    /// Clamps raw RGB gains strictly inside `1.0 ... maxGain` for safe AVFoundation application.
    public static func clampWhiteBalanceGains(_ gains: RGBGains, maxGain: Float) -> RGBGains {
        gains.clamped(maxGain: maxGain)
    }

    /// Validates Kelvin (`2000...10000`) and Tint (`-150...150`) and produces normalized, clamped `RGBGains`.
    public static func validateWhiteBalance(
        kelvin: Float,
        tint: Float,
        maxGain: Float = 4.0
    ) -> ResolvedWhiteBalance {
        let clampedK = clampFinite(kelvin, to: validKelvinRange, fallback: 5500.0)
        let clampedTint = clampFinite(tint, to: validTintRange, fallback: 0.0)
        let gains = approximateRGBGains(kelvin: clampedK, tint: clampedTint, maxGain: maxGain)
        return ResolvedWhiteBalance(kelvin: clampedK, tint: clampedTint, gains: gains)
    }

    /// Computes normalized, hardware-clamped white balance RGB gains for a target Kelvin/Tint pair.
    /// Higher Kelvin warms the image (higher red gain relative to blue); positive tint shifts toward magenta.
    public static func approximateRGBGains(
        kelvin: Float,
        tint: Float,
        maxGain: Float = 4.0
    ) -> RGBGains {
        let k = Double(clampFinite(kelvin, to: validKelvinRange, fallback: 5500.0))
        let t = Double(clampFinite(tint, to: validTintRange, fallback: 0.0))

        // Estimate Planckian locus illuminant RGB (Tanner Helland curve) at target temperature,
        // relative to 5500K neutral daylight, to derive positive WB correction multipliers.
        let illuminant = blackbodyRGB(kelvin: k)
        let neutral = blackbodyRGB(kelvin: 5500.0)

        // Setting camera WB to a higher Kelvin tells the pipeline the scene illuminant is bluer,
        // so WB compensation boosts red gain and lowers blue gain (warmer output).
        let warmRed = neutral.r / max(illuminant.r, 0.05)
        let warmGreen = neutral.g / max(illuminant.g, 0.05)
        let warmBlue = neutral.b / max(illuminant.b, 0.05)

        // Tint shift: +tint shifts toward magenta (reduces green relative to R/B); -tint shifts green
        let tintFactor = pow(2.0, -t / 300.0)
        let raw = RGBGains(
            red: Float(warmRed),
            green: Float(warmGreen * tintFactor),
            blue: Float(warmBlue)
        )
        return raw.normalizedAndClamped(maxGain: maxGain)
    }

    // MARK: - Mode Solvers

    internal static func solveAperturePriority(
        command: HardwareControlCommand,
        kTarget: Double,
        effectiveFocalLengthMM: Double,
        capabilities: CameraCapabilityProfile,
        resolvedZoom: Double?,
        resolvedWB: ResolvedWhiteBalance?,
        resolvedFocusPoint: NormalizedPoint?,
        resolvedFocusLensPosition: Float?,
        wasClamped initialClamped: Bool,
        notes initialNotes: [String]
    ) -> SolvedHardwarePlan {
        var wasClamped = initialClamped
        var notes = initialNotes

        let requestedAperture = command.targetAperture ?? capabilities.widestAperture
        let routing = resolveApertureRouting(
            requestedAperture: requestedAperture,
            capabilities: capabilities,
            allowPhysicalSelection: true,
            notes: &notes
        )
        let nPhysical = routing.physicalAperture
        let exposureProduct = kTarget * Double(nPhysical * nPhysical)
        let tSafe = handheldSafeShutterSeconds(
            equivalentFocalLengthMM: effectiveFocalLengthMM,
            hasOIS: capabilities.hasOpticalImageStabilization,
            capabilities: capabilities
        )

        // Prefer lowest-noise base ISO first; keep shutter no slower than tSafe before raising ISO.
        var iso = capabilities.minISO
        var shutter = exposureProduct / Double(iso)

        if shutter > tSafe {
            shutter = tSafe
            iso = Float(exposureProduct / shutter)
            if iso > capabilities.maxISO {
                iso = capabilities.maxISO
                wasClamped = true
                let lengthenedShutter = exposureProduct / Double(iso)
                if lengthenedShutter > capabilities.maxShutterSeconds {
                    shutter = capabilities.maxShutterSeconds
                    notes.append("Scene too dark: clamped ISO to \(iso) and shutter to \(shutter)s")
                } else {
                    shutter = lengthenedShutter
                    notes.append("ISO reached ceiling \(iso); extended shutter to \(String(format: "%.4f", shutter))s")
                }
            }
        } else if shutter < capabilities.minShutterSeconds {
            shutter = capabilities.minShutterSeconds
            wasClamped = true
            notes.append("Scene very bright: clamped shutter to min \(shutter)s at min ISO \(iso)")
        }

        // Final hard clamp guardrail
        let finalShutter = clampFinite(
            shutter,
            to: capabilities.minShutterSeconds...capabilities.maxShutterSeconds,
            fallback: tSafe
        )
        let finalISO = clampFinite(
            iso,
            to: capabilities.minISO...capabilities.maxISO,
            fallback: capabilities.minISO
        )
        if abs(finalShutter - shutter) > 1e-9 || abs(finalISO - iso) > 1e-4 {
            wasClamped = true
        }

        let kAchieved = linearExposureFactor(shutterSeconds: finalShutter, iso: finalISO, aperture: nPhysical)
        let deltaEV = log2(max(kAchieved, 1e-12) / max(kTarget, 1e-12))

        return SolvedHardwarePlan(
            mode: .aperturePriority,
            exposure: .custom(
                shutterSeconds: finalShutter,
                iso: finalISO,
                physicalAperture: routing.usesPhysicalVariableAperture ? nPhysical : nil
            ),
            apertureRouting: routing,
            zoomFactor: resolvedZoom,
            whiteBalance: resolvedWB,
            focusPoint: resolvedFocusPoint,
            focusLensPosition: resolvedFocusLensPosition,
            exposureDeltaEV: deltaEV,
            wasClamped: wasClamped,
            notes: notes
        )
    }

    internal static func solveShutterPriority(
        command: HardwareControlCommand,
        telemetry: CameraTelemetry,
        kTarget: Double,
        capabilities: CameraCapabilityProfile,
        resolvedZoom: Double?,
        resolvedWB: ResolvedWhiteBalance?,
        resolvedFocusPoint: NormalizedPoint?,
        resolvedFocusLensPosition: Float?,
        allowFasterShutterToPreventOverexposure: Bool = false,
        wasClamped initialClamped: Bool,
        notes initialNotes: [String]
    ) -> SolvedHardwarePlan {
        var wasClamped = initialClamped
        var notes = initialNotes

        let rawShutter = command.targetShutterSeconds ?? telemetry.shutterSeconds
        var finalShutter = clampFinite(
            rawShutter,
            to: capabilities.minShutterSeconds...capabilities.maxShutterSeconds,
            fallback: clampFinite(telemetry.shutterSeconds, to: capabilities.minShutterSeconds...capabilities.maxShutterSeconds, fallback: 1.0 / 60.0)
        )
        if !rawShutter.isFinite || abs(finalShutter - rawShutter) > 1e-9 {
            wasClamped = true
            notes.append("Clamped target shutter \(rawShutter)s -> \(finalShutter)s")
        }

        let routing: ApertureRouting
        var chosenAperture: Float

        if capabilities.supportsVariableAperture {
            // Start from requested aperture (if any), else current aperture snapped to nearest stop.
            let initialAperture = command.targetAperture.flatMap { capabilities.nearestSupportedAperture(to: $0) }
                ?? capabilities.nearestSupportedAperture(to: telemetry.aperture)
                ?? capabilities.widestAperture
            chosenAperture = initialAperture

            let initialISO = Float((kTarget * Double(chosenAperture * chosenAperture)) / finalShutter)
            if initialISO < capabilities.minISO {
                if allowFasterShutterToPreventOverexposure {
                    // For `.freezeMotion` ceiling: prefer faster shutter (keeping wide aperture!) before stopping down.
                    let fasterShutter = (kTarget * Double(chosenAperture * chosenAperture)) / Double(capabilities.minISO)
                    if fasterShutter >= capabilities.minShutterSeconds {
                        finalShutter = fasterShutter
                        notes.append("Sped up shutter to \(String(format: "%.5f", finalShutter))s to keep freeze-motion crisp at minISO")
                    } else {
                        finalShutter = capabilities.minShutterSeconds
                    }
                } else {
                    // Slow shutter causes overexposure at minISO: automatically stop down physical aperture up to f/4.0!
                    let stopsAscending = capabilities.supportedApertureStops.sorted()
                    if let safeStop = stopsAscending.first(where: { stop in
                        let candidateISO = Float((kTarget * Double(stop * stop)) / finalShutter)
                        return candidateISO >= capabilities.minISO
                    }) {
                        chosenAperture = safeStop
                        notes.append("Auto-closed variable aperture to f/\(chosenAperture) to prevent slow-shutter overexposure")
                    } else {
                        chosenAperture = capabilities.narrowestAperture
                        notes.append("Closed variable aperture to narrowest stop f/\(chosenAperture) for slow shutter")
                    }
                }
            } else if initialISO > capabilities.maxISO {
                // Fast shutter causes underexposure at maxISO: automatically open physical aperture wider!
                let stopsDescending = capabilities.supportedApertureStops.sorted(by: >)
                if let safeStop = stopsDescending.first(where: { stop in
                    let candidateISO = Float((kTarget * Double(stop * stop)) / finalShutter)
                    return candidateISO <= capabilities.maxISO
                }) {
                    chosenAperture = safeStop
                    notes.append("Auto-opened variable aperture to f/\(chosenAperture) to keep ISO within ceiling")
                } else {
                    chosenAperture = capabilities.widestAperture
                    notes.append("Opened variable aperture to widest stop f/\(chosenAperture) for fast shutter")
                }
            }
            routing = .physical(aperture: chosenAperture)
        } else {
            routing = resolveApertureRouting(
                requestedAperture: command.targetAperture,
                capabilities: capabilities,
                allowPhysicalSelection: false,
                notes: &notes
            )
            chosenAperture = routing.physicalAperture

            if allowFasterShutterToPreventOverexposure {
                let candidateISO = Float((kTarget * Double(chosenAperture * chosenAperture)) / finalShutter)
                if candidateISO < capabilities.minISO {
                    let fasterShutter = (kTarget * Double(chosenAperture * chosenAperture)) / Double(capabilities.minISO)
                    finalShutter = clampFinite(
                        fasterShutter,
                        to: capabilities.minShutterSeconds...finalShutter,
                        fallback: capabilities.minShutterSeconds
                    )
                }
            }
        }

        let rawISO = Float((kTarget * Double(chosenAperture * chosenAperture)) / finalShutter)
        let finalISO = clampFinite(rawISO, to: capabilities.minISO...capabilities.maxISO, fallback: capabilities.minISO)
        if !rawISO.isFinite || abs(finalISO - rawISO) > 1e-3 {
            wasClamped = true
            notes.append("Clamped solved ISO \(rawISO) -> \(finalISO)")
        }

        let kAchieved = linearExposureFactor(shutterSeconds: finalShutter, iso: finalISO, aperture: chosenAperture)
        let deltaEV = log2(max(kAchieved, 1e-12) / max(kTarget, 1e-12))

        return SolvedHardwarePlan(
            mode: .shutterPriority,
            exposure: .custom(
                shutterSeconds: finalShutter,
                iso: finalISO,
                physicalAperture: routing.usesPhysicalVariableAperture ? chosenAperture : nil
            ),
            apertureRouting: routing,
            zoomFactor: resolvedZoom,
            whiteBalance: resolvedWB,
            focusPoint: resolvedFocusPoint,
            focusLensPosition: resolvedFocusLensPosition,
            exposureDeltaEV: deltaEV,
            wasClamped: wasClamped,
            notes: notes
        )
    }

    internal static func solveManual(
        command: HardwareControlCommand,
        telemetry: CameraTelemetry,
        kTarget: Double,
        capabilities: CameraCapabilityProfile,
        resolvedZoom: Double?,
        resolvedWB: ResolvedWhiteBalance?,
        resolvedFocusPoint: NormalizedPoint?,
        resolvedFocusLensPosition: Float?,
        wasClamped initialClamped: Bool,
        notes initialNotes: [String]
    ) -> SolvedHardwarePlan {
        var wasClamped = initialClamped
        var notes = initialNotes

        let requestedAperture = command.targetAperture ?? telemetry.aperture
        let routing = resolveApertureRouting(
            requestedAperture: requestedAperture,
            capabilities: capabilities,
            allowPhysicalSelection: true,
            notes: &notes
        )
        let nPhysical = routing.physicalAperture

        let rawShutter = command.targetShutterSeconds ?? telemetry.shutterSeconds
        let finalShutter = clampFinite(
            rawShutter,
            to: capabilities.minShutterSeconds...capabilities.maxShutterSeconds,
            fallback: clampFinite(telemetry.shutterSeconds, to: capabilities.minShutterSeconds...capabilities.maxShutterSeconds, fallback: 1.0 / 60.0)
        )
        if !rawShutter.isFinite || abs(finalShutter - rawShutter) > 1e-9 {
            wasClamped = true
            notes.append("Clamped manual shutter \(rawShutter)s -> \(finalShutter)s")
        }

        let rawISO = command.targetISO ?? telemetry.iso
        let finalISO = clampFinite(
            rawISO,
            to: capabilities.minISO...capabilities.maxISO,
            fallback: clampFinite(telemetry.iso, to: capabilities.minISO...capabilities.maxISO, fallback: capabilities.minISO)
        )
        if !rawISO.isFinite || abs(finalISO - rawISO) > 1e-3 {
            wasClamped = true
            notes.append("Clamped manual ISO \(rawISO) -> \(finalISO)")
        }

        let kAchieved = linearExposureFactor(shutterSeconds: finalShutter, iso: finalISO, aperture: nPhysical)
        let deltaEV = log2(max(kAchieved, 1e-12) / max(kTarget, 1e-12))

        return SolvedHardwarePlan(
            mode: .manual,
            exposure: .custom(
                shutterSeconds: finalShutter,
                iso: finalISO,
                physicalAperture: routing.usesPhysicalVariableAperture ? nPhysical : nil
            ),
            apertureRouting: routing,
            zoomFactor: resolvedZoom,
            whiteBalance: resolvedWB,
            focusPoint: resolvedFocusPoint,
            focusLensPosition: resolvedFocusLensPosition,
            exposureDeltaEV: deltaEV,
            wasClamped: wasClamped,
            notes: notes
        )
    }

    // MARK: - Private & Internal Helpers

    internal static func resolveApertureRouting(
        requestedAperture: Float?,
        capabilities: CameraCapabilityProfile,
        allowPhysicalSelection: Bool,
        notes: inout [String]
    ) -> ApertureRouting {
        guard let target = requestedAperture, target.isFinite, target > 0 else {
            return .fixed(aperture: capabilities.fixedAperture)
        }

        if allowPhysicalSelection && capabilities.supportsVariableAperture,
           let snapped = capabilities.nearestSupportedAperture(to: target) {
            if abs(snapped - target) > 0.02 {
                notes.append("Snapped requested aperture f/\(target) -> physical stop f/\(snapped)")
            }
            return .physical(aperture: snapped)
        }

        // Fixed-aperture lens (e.g., iPhone 16, or 18 Pro UW/Telephoto):
        // Route shallow-DoF requests (< f/4.0) to depth/mask virtual bokeh while keeping physical aperture fixed.
        let clampedVirtual = clampFinite(target, to: 0.95...16.0, fallback: capabilities.fixedAperture)
        let blurRadius = virtualBokehBlurRadius(forVirtualAperture: clampedVirtual)
        if blurRadius > 0.0 {
            notes.append(
                "Fixed-aperture lens (f/\(capabilities.fixedAperture)): routed f/\(clampedVirtual) to virtual bokeh (radius \(String(format: "%.1f", blurRadius))px)"
            )
            return .virtualBokeh(
                physicalAperture: capabilities.fixedAperture,
                virtualAperture: clampedVirtual,
                suggestedBlurRadius: blurRadius
            )
        }
        return .fixed(aperture: capabilities.fixedAperture)
    }

    /// Tanner Helland Planckian blackbody RGB approximation normalized to `(0...1]`.
    private static func blackbodyRGB(kelvin: Double) -> (r: Double, g: Double, b: Double) {
        let temp = clampFinite(kelvin, to: 1000.0...40_000.0, fallback: 5500.0) / 100.0
        let r: Double
        let g: Double
        let b: Double

        if temp <= 66.0 {
            r = 255.0
            g = 99.4708025861 * log(max(temp, 1.0)) - 161.1195681661
            if temp <= 19.0 {
                b = 0.0
            } else {
                b = 138.5177312231 * log(temp - 10.0) - 305.0447927307
            }
        } else {
            r = 329.698727446 * pow(temp - 60.0, -0.1332047592)
            g = 288.1221695283 * pow(temp - 60.0, -0.0755148492)
            b = 255.0
        }

        return (
            r: clampFinite(r / 255.0, to: 0.05...1.0, fallback: 1.0),
            g: clampFinite(g / 255.0, to: 0.05...1.0, fallback: 1.0),
            b: clampFinite(b / 255.0, to: 0.05...1.0, fallback: 1.0)
        )
    }
}
