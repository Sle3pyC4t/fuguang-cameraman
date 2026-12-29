import Foundation

// MARK: - White Balance Types

/// Per-channel white-balance multiplier gains strictly bounded for AVFoundation safety.
/// AVFoundation throws an uncatchable Obj-C `NSInvalidArgumentException` if any channel
/// falls outside `1.0 ... device.maxWhiteBalanceGain`.
public struct RGBGains: Codable, Equatable, Hashable, Sendable {
    public let red: Float
    public let green: Float
    public let blue: Float

    public static let unity = RGBGains(red: 1.0, green: 1.0, blue: 1.0)

    public init(red: Float, green: Float, blue: Float) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    /// Clamps every channel strictly inside `1.0 ... max(1.0, maxGain)` and replaces non-finite values with `1.0`.
    public func clamped(maxGain: Float) -> RGBGains {
        let upper = maxGain.isFinite ? max(1.0, maxGain) : 4.0
        return RGBGains(
            red: clampFinite(red, to: 1.0...upper, fallback: 1.0),
            green: clampFinite(green, to: 1.0...upper, fallback: 1.0),
            blue: clampFinite(blue, to: 1.0...upper, fallback: 1.0)
        )
    }

    /// Normalizes positive finite gains so the minimum channel anchors at `1.0` (preserving chroma ratio),
    /// then strictly clamps every channel into `1.0 ... max(1.0, maxGain)`.
    public func normalizedAndClamped(maxGain: Float) -> RGBGains {
        let safeR = (red.isFinite && red > 0) ? red : 1.0
        let safeG = (green.isFinite && green > 0) ? green : 1.0
        let safeB = (blue.isFinite && blue > 0) ? blue : 1.0
        let minChannel = min(safeR, min(safeG, safeB))
        let scale: Float = minChannel > 0 ? (1.0 / minChannel) : 1.0
        return RGBGains(
            red: safeR * scale,
            green: safeG * scale,
            blue: safeB * scale
        ).clamped(maxGain: maxGain)
    }
}

/// Validated white balance target combining Kelvin/Tint values and safe clamped RGB gains.
public struct ResolvedWhiteBalance: Codable, Equatable, Hashable, Sendable {
    public let kelvin: Float
    public let tint: Float
    public let gains: RGBGains

    public init(kelvin: Float, tint: Float, gains: RGBGains) {
        self.kelvin = kelvin
        self.tint = tint
        self.gains = gains
    }
}

// MARK: - Aperture & Exposure Resolution Types

/// Determines whether a target aperture drives physical iris blades or routes to depth/mask virtual bokeh.
public enum ApertureRouting: Equatable, Hashable, Sendable {
    /// Physical variable aperture blades driven directly (e.g., iPhone 18 Pro main lens: f/1.48, 1.8, 2.8, 4.0).
    case physical(aperture: Float)
    /// Fixed-aperture lens (e.g., iPhone 16, or 18 Pro Ultra-Wide / Telephoto) routing shallow-DoF intent
    /// to depth/segmentation virtual bokeh while preserving physical aperture.
    case virtualBokeh(physicalAperture: Float, virtualAperture: Float, suggestedBlurRadius: Double)
    /// Fixed-aperture lens without extra virtual bokeh.
    case fixed(aperture: Float)

    public var physicalAperture: Float {
        switch self {
        case .physical(let aperture),
             .virtualBokeh(let aperture, _, _),
             .fixed(let aperture):
            return aperture
        }
    }

    public var virtualBlurRadius: Double {
        if case .virtualBokeh(_, _, let radius) = self {
            return radius
        }
        return 0.0
    }

    public var usesPhysicalVariableAperture: Bool {
        if case .physical = self { return true }
        return false
    }
}

/// Resolved exposure execution mode to be written atomically inside `AVCaptureDevice.lockForConfiguration()`.
public enum ResolvedExposureMode: Equatable, Hashable, Sendable {
    /// Keep `.continuousAutoExposure` active and apply clamped exposure target bias.
    case continuousAuto(evBias: Float)
    /// Lock custom exposure with clamped shutter duration, ISO, and optional physical aperture stop.
    /// `physicalAperture` is non-nil ONLY when the active lens supports physical variable aperture.
    case custom(shutterSeconds: Double, iso: Float, physicalAperture: Float?)
}

/// Fully validated, hardware-clamped hardware execution plan emitted by `ExposureSolver`.
public struct SolvedHardwarePlan: Equatable, Hashable, Sendable {
    public let mode: ExposurePriorityMode
    public let exposure: ResolvedExposureMode
    public let apertureRouting: ApertureRouting
    public let zoomFactor: Double?
    public let whiteBalance: ResolvedWhiteBalance?
    public let focusPoint: NormalizedPoint?
    public let focusLensPosition: Float?
    /// Residual exposure difference in EV between achieved and target exposure (`0.0` = exact match;
    /// positive = brighter than target due to hardware floor; negative = darker due to hardware ceiling).
    public let exposureDeltaEV: Double
    /// True if any requested parameter was clamped to respect physical hardware limits.
    public let wasClamped: Bool
    /// Human-readable trace notes describing snapping, safety clamping, or virtual-bokeh routing.
    public let notes: [String]

    public init(
        mode: ExposurePriorityMode,
        exposure: ResolvedExposureMode,
        apertureRouting: ApertureRouting,
        zoomFactor: Double?,
        whiteBalance: ResolvedWhiteBalance?,
        focusPoint: NormalizedPoint?,
        focusLensPosition: Float?,
        exposureDeltaEV: Double,
        wasClamped: Bool,
        notes: [String]
    ) {
        self.mode = mode
        self.exposure = exposure
        self.apertureRouting = apertureRouting
        self.zoomFactor = zoomFactor
        self.whiteBalance = whiteBalance
        self.focusPoint = focusPoint
        self.focusLensPosition = focusLensPosition
        self.exposureDeltaEV = exposureDeltaEV
        self.wasClamped = wasClamped
        self.notes = notes
    }

    public var resolvedShutterSeconds: Double? {
        if case .custom(let shutter, _, _) = exposure { return shutter }
        return nil
    }

    public var resolvedISO: Float? {
        if case .custom(_, let iso, _) = exposure { return iso }
        return nil
    }

    public var resolvedPhysicalAperture: Float {
        apertureRouting.physicalAperture
    }

    public var resolvedEVBias: Float? {
        if case .continuousAuto(let bias) = exposure { return bias }
        return nil
    }

    public var virtualBlurRadius: Double {
        apertureRouting.virtualBlurRadius
    }

    public var usesPhysicalVariableAperture: Bool {
        apertureRouting.usesPhysicalVariableAperture
    }
}

// MARK: - ExposureSolver

/// Pure-Swift closed-loop exposure solver and hardware safety guardrail.
///
/// Converts high-level AI `HardwareControlCommand` recommendations into exact, hardware-clamped
/// physical settings using current sensor telemetry and active-lens capability bounds:
///
///     K_cur    = (t_cur * ISO_cur) / N_cur^2
///     K_target = K_cur * 2^(evBias - exposureTargetOffset)
///
/// Guarantees that no out-of-range ISO, shutter duration, aperture stop, zoom factor, or
/// unnormalized white-balance gain ever reaches `AVCaptureDevice`.
public enum ExposureSolver: Sendable {

    // MARK: - Public Constants

    public static let validKelvinRange: ClosedRange<Float> = 2000.0...10_000.0
    public static let validTintRange: ClosedRange<Float> = -150.0...150.0
    /// Upper f-number threshold below which shallow-DoF requests on fixed-aperture lenses activate virtual bokeh.
    public static let virtualBokehApertureThreshold: Float = 4.0

    // MARK: - Primary Entrypoint

    /// Solves a `HardwareControlCommand` against current `CameraTelemetry` and `CameraCapabilityProfile`.
    public static func solve(
        command: HardwareControlCommand,
        telemetry: CameraTelemetry,
        capabilities: CameraCapabilityProfile
    ) -> SolvedHardwarePlan {
        var notes: [String] = []
        var wasClamped = false

        // 1. Zoom resolution & clamping
        let resolvedZoom: Double?
        if let requestedZoom = command.zoomFactor {
            if requestedZoom.isFinite && requestedZoom > 0 {
                let clamped = capabilities.clampedZoomFactor(requestedZoom)
                if abs(clamped - requestedZoom) > 1e-4 {
                    wasClamped = true
                    notes.append("Clamped zoom \(requestedZoom)x -> \(clamped)x")
                }
                resolvedZoom = clamped
            } else {
                wasClamped = true
                resolvedZoom = 1.0
                notes.append("Replaced non-finite zoom with 1.0x")
            }
        } else {
            resolvedZoom = nil
        }

        // Effective 35mm equivalent focal length for handheld shake limit
        let effectiveFocalLengthMM: Double
        if let zoom = resolvedZoom, abs(zoom - telemetry.zoomFactor) > 1e-3 {
            effectiveFocalLengthMM = max(10.0, capabilities.baseEquivalentFocalLengthMM * zoom)
        } else {
            effectiveFocalLengthMM = Double(max(10, telemetry.equivalentFocalLengthMM))
        }

        // 2. White balance validation & gain clamping
        let resolvedWB: ResolvedWhiteBalance?
        if command.whiteBalanceKelvin != nil || command.whiteBalanceTint != nil {
            let rawKelvin = command.whiteBalanceKelvin ?? telemetry.kelvin
            let rawTint = command.whiteBalanceTint ?? telemetry.tint
            let validated = validateWhiteBalance(
                kelvin: rawKelvin,
                tint: rawTint,
                maxGain: capabilities.maxWhiteBalanceGain
            )
            if !rawKelvin.isFinite || abs(validated.kelvin - rawKelvin) > 1e-2 {
                wasClamped = true
                notes.append("Clamped WB Kelvin \(rawKelvin)K -> \(validated.kelvin)K")
            }
            if !rawTint.isFinite || abs(validated.tint - rawTint) > 1e-2 {
                wasClamped = true
                notes.append("Clamped WB Tint \(rawTint) -> \(validated.tint)")
            }
            resolvedWB = validated
        } else {
            resolvedWB = nil
        }

        // 3. Focus point & manual lens position clamping
        let resolvedFocusPoint: NormalizedPoint? = command.focusPoint.map { pt in
            let clamped = pt.clamped(to: 0.0...1.0)
            if clamped != pt {
                wasClamped = true
                notes.append("Clamped focus point to [0, 1]")
            }
            return clamped
        }

        let resolvedFocusLensPosition: Float? = command.focusLensPosition.map { pos in
            let clamped = clampFinite(pos, to: 0.0...1.0, fallback: telemetry.focusLensPosition)
            if !pos.isFinite || abs(clamped - pos) > 1e-5 {
                wasClamped = true
                notes.append("Clamped focusLensPosition to [0, 1]")
            }
            return clamped
        }

        // 4. OpticalIntent resolution (explicit targetAperture / targetShutterSeconds still win!)
        var effectiveCommand = command
        var effectiveMode = command.mode
        var rawBias = command.evBias ?? 0.0
        var isFreezeMotionCeiling = false

        if let intent = command.opticalIntent {
            switch intent {
            case .starburst:
                if capabilities.supportsVariableAperture {
                    if effectiveCommand.targetAperture == nil {
                        effectiveCommand.targetAperture = capabilities.narrowestAperture
                        notes.append("OpticalIntent(.starburst): closed physical aperture to f/\(capabilities.narrowestAperture)")
                    }
                    // Gentle highlight protection for crisp point-light rays
                    if rawBias > -0.30 {
                        rawBias = -0.30
                        notes.append("OpticalIntent(.starburst): applied -0.30EV highlight protection")
                    }
                    if effectiveMode == .autoWithBias {
                        effectiveMode = .aperturePriority
                    }
                } else {
                    // Fixed-aperture device: gentle highlight-protecting EV bias <= -0.35
                    if rawBias > -0.35 {
                        rawBias = -0.35
                        notes.append("OpticalIntent(.starburst): fixed-aperture lens biased to -0.35EV")
                    }
                }

            case .edgeToEdgeSharp:
                if capabilities.supportsVariableAperture {
                    if effectiveCommand.targetAperture == nil {
                        let sceneEV100 = estimatedSceneEV100(telemetry: telemetry)
                        let preferredStop: Float = sceneEV100 >= 11.0 ? 4.0 : 2.8
                        let snapped = capabilities.nearestSupportedAperture(to: preferredStop) ?? capabilities.narrowestAperture
                        effectiveCommand.targetAperture = snapped
                        notes.append("OpticalIntent(.edgeToEdgeSharp): EV100 \(String(format: "%.1f", sceneEV100)) -> f/\(snapped)")
                    }
                    if effectiveMode == .autoWithBias {
                        effectiveMode = .aperturePriority
                    }
                }

            case .bokeh:
                if capabilities.supportsVariableAperture {
                    if effectiveCommand.targetAperture == nil {
                        effectiveCommand.targetAperture = capabilities.widestAperture
                        notes.append("OpticalIntent(.bokeh): opened physical aperture to f/\(capabilities.widestAperture)")
                    }
                    if effectiveMode == .autoWithBias {
                        effectiveMode = .aperturePriority
                    }
                } else {
                    // Fixed-aperture device: route to virtual depth bokeh (`virtualBlurRadius > 0`)
                    if effectiveCommand.targetAperture == nil {
                        effectiveCommand.targetAperture = 1.4
                        notes.append("OpticalIntent(.bokeh): routed fixed-aperture lens to f/1.4 virtual bokeh")
                    }
                }

            case .freezeMotion:
                if effectiveMode != .manual {
                    let freezeCeiling = 1.0 / 500.0
                    let requestedShutter = effectiveCommand.targetShutterSeconds ?? freezeCeiling
                    effectiveCommand.targetShutterSeconds = min(requestedShutter, freezeCeiling)
                    if effectiveCommand.targetAperture == nil && capabilities.supportsVariableAperture {
                        effectiveCommand.targetAperture = capabilities.widestAperture
                    }
                    effectiveMode = .shutterPriority
                    isFreezeMotionCeiling = true
                    notes.append("OpticalIntent(.freezeMotion): enforced <= 1/500s shutter ceiling")
                }
            }
        }

        // 5. Target linear exposure factor K_target = K_cur * 2^(evBias - exposureTargetOffset)
        let clampedBias = clampFinite(
            rawBias,
            to: capabilities.minExposureTargetBias...capabilities.maxExposureTargetBias,
            fallback: 0.0
        )
        if command.evBias != nil && (!rawBias.isFinite || abs(clampedBias - rawBias) > 1e-4) {
            wasClamped = true
            notes.append("Clamped EV bias \(rawBias) -> \(clampedBias)")
        }

        let kTarget = targetLinearExposureFactor(
            telemetry: telemetry,
            evBias: clampedBias
        )

        // 6. Mode-specific closed-loop exposure & aperture solving
        switch effectiveMode {
        case .autoWithBias:
            let routing = resolveApertureRouting(
                requestedAperture: effectiveCommand.targetAperture,
                capabilities: capabilities,
                allowPhysicalSelection: false,
                notes: &notes
            )
            return SolvedHardwarePlan(
                mode: .autoWithBias,
                exposure: .continuousAuto(evBias: clampedBias),
                apertureRouting: routing,
                zoomFactor: resolvedZoom,
                whiteBalance: resolvedWB,
                focusPoint: resolvedFocusPoint,
                focusLensPosition: resolvedFocusLensPosition,
                exposureDeltaEV: 0.0,
                wasClamped: wasClamped,
                notes: notes
            )

        case .aperturePriority:
            return solveAperturePriority(
                command: effectiveCommand,
                kTarget: kTarget,
                effectiveFocalLengthMM: effectiveFocalLengthMM,
                capabilities: capabilities,
                resolvedZoom: resolvedZoom,
                resolvedWB: resolvedWB,
                resolvedFocusPoint: resolvedFocusPoint,
                resolvedFocusLensPosition: resolvedFocusLensPosition,
                wasClamped: wasClamped,
                notes: notes
            )

        case .shutterPriority:
            return solveShutterPriority(
                command: effectiveCommand,
                telemetry: telemetry,
                kTarget: kTarget,
                capabilities: capabilities,
                resolvedZoom: resolvedZoom,
                resolvedWB: resolvedWB,
                resolvedFocusPoint: resolvedFocusPoint,
                resolvedFocusLensPosition: resolvedFocusLensPosition,
                allowFasterShutterToPreventOverexposure: isFreezeMotionCeiling,
                wasClamped: wasClamped,
                notes: notes
            )

        case .manual:
            return solveManual(
                command: effectiveCommand,
                telemetry: telemetry,
                kTarget: kTarget,
                capabilities: capabilities,
                resolvedZoom: resolvedZoom,
                resolvedWB: resolvedWB,
                resolvedFocusPoint: resolvedFocusPoint,
                resolvedFocusLensPosition: resolvedFocusLensPosition,
                wasClamped: wasClamped,
                notes: notes
            )
        }
    }

    // MARK: - Exact Exposure Math Primitives

    /// Computes linear sensor exposure factor `K = (t * ISO) / N^2`.
    public static func linearExposureFactor(shutterSeconds: Double, iso: Float, aperture: Float) -> Double {
        let safeT = max(shutterSeconds.isFinite ? shutterSeconds : 1.0 / 120.0, 1e-9)
        let safeISO = max(Double(iso.isFinite ? iso : 100.0), 1.0)
        let safeN = max(Double(aperture.isFinite ? aperture : 1.8), 0.5)
        return (safeT * safeISO) / (safeN * safeN)
    }

    /// Computes `K_target = K_cur * 2^(evBias - exposureTargetOffset)`.
    public static func targetLinearExposureFactor(telemetry: CameraTelemetry, evBias: Float) -> Double {
        let kCur = telemetry.linearExposureFactor
        let safeBias = evBias.isFinite ? Double(evBias) : 0.0
        let safeOffset = telemetry.exposureTargetOffset.isFinite ? Double(telemetry.exposureTargetOffset) : 0.0
        return kCur * pow(2.0, safeBias - safeOffset)
    }

    /// Estimates ambient scene brightness in standard EV100 (`log2(N^2 / t) - log2(ISO / 100)`).
    public static func estimatedSceneEV100(telemetry: CameraTelemetry) -> Double {
        let safeT = max(telemetry.shutterSeconds.isFinite ? telemetry.shutterSeconds : (1.0 / 120.0), 1e-6)
        let safeISO = max(Double(telemetry.iso.isFinite ? telemetry.iso : 100.0), 1.0)
        let safeN = max(Double(telemetry.aperture.isFinite ? telemetry.aperture : 1.8), 0.5)
        return log2((safeN * safeN) / safeT) - log2(safeISO / 100.0)
    }
}
