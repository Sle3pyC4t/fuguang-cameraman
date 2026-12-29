import Foundation

// MARK: - DockKitAxisLimits

/// Physical yaw/pitch mechanical limits (in radians) reported by an Apple DockKit accessory (e.g. Insta360 Flow 2 Pro).
public struct DockKitAxisLimits: Equatable, Hashable, Sendable {
    public var minYawRad: Double
    public var maxYawRad: Double
    public var minPitchRad: Double
    public var maxPitchRad: Double

    /// Safe mechanical defaults matching Insta360 Flow 2 Pro (360° pan, ±35° tilt).
    public static let flow2ProDefault = DockKitAxisLimits(
        minYawRad: -.pi,
        maxYawRad: .pi,
        minPitchRad: -35.0 * .pi / 180.0,
        maxPitchRad: 35.0 * .pi / 180.0
    )

    public init(
        minYawRad: Double,
        maxYawRad: Double,
        minPitchRad: Double,
        maxPitchRad: Double
    ) {
        let safeMinYaw = minYawRad.isFinite ? minYawRad : -.pi
        let safeMaxYaw = maxYawRad.isFinite ? maxYawRad : .pi
        let safeMinPitch = minPitchRad.isFinite ? minPitchRad : (-35.0 * .pi / 180.0)
        let safeMaxPitch = maxPitchRad.isFinite ? maxPitchRad : (35.0 * .pi / 180.0)

        self.minYawRad = min(safeMinYaw, safeMaxYaw)
        self.maxYawRad = max(safeMinYaw, safeMaxYaw)
        self.minPitchRad = min(safeMinPitch, safeMaxPitch)
        self.maxPitchRad = max(safeMinPitch, safeMaxPitch)
    }

    public init(
        minYawDeg: Double,
        maxYawDeg: Double,
        minPitchDeg: Double,
        maxPitchDeg: Double
    ) {
        let degToRad = Double.pi / 180.0
        self.init(
            minYawRad: minYawDeg * degToRad,
            maxYawRad: maxYawDeg * degToRad,
            minPitchRad: minPitchDeg * degToRad,
            maxPitchRad: maxPitchDeg * degToRad
        )
    }

    public var minYawDeg: Double { minYawRad * 180.0 / .pi }
    public var maxYawDeg: Double { maxYawRad * 180.0 / .pi }
    public var minPitchDeg: Double { minPitchRad * 180.0 / .pi }
    public var maxPitchDeg: Double { maxPitchRad * 180.0 / .pi }
}

// MARK: - DockKitVectorRadians

/// Relative DockKit `Spatial.Vector3D` angular displacement (`x = pitchRad`, `y = yawRad`, `z = rollRad`)
/// paired with the clamped Agent-convention deltas (`+yaw` = camera RIGHT, `+pitch` = camera UP).
public struct DockKitVectorRadians: Equatable, Hashable, Sendable {
    public var pitchRad: Double
    public var yawRad: Double
    public var rollRad: Double
    public var clampedYawDeg: Double
    public var clampedPitchDeg: Double

    public init(
        pitchRad: Double,
        yawRad: Double,
        rollRad: Double = 0.0,
        clampedYawDeg: Double,
        clampedPitchDeg: Double
    ) {
        self.pitchRad = pitchRad
        self.yawRad = yawRad
        self.rollRad = rollRad
        self.clampedYawDeg = clampedYawDeg
        self.clampedPitchDeg = clampedPitchDeg
    }
}

// MARK: - DockKitAxisMapper

/// Pure cross-platform DockKit coordinate-sign and mechanical-limit mapper shared between
/// `DockKitGimbalController` and deterministic unit tests.
public enum DockKitAxisMapper: Sendable {
    private static let degToRad = Double.pi / 180.0
    private static let radToDeg = 180.0 / Double.pi

    /// Maps Agent relative camera-motion deltas (`+yaw` = pan RIGHT, `+pitch` = tilt UP) into Apple DockKit
    /// right-handed radians (`+x` = pitch DOWN, `+y` = yaw CCW/LEFT), automatically inverting pitch sign when
    /// the front selfie camera faces the subject and clamping strictly inside `limits`.
    public static func agentDeltaToDockKitRadians(
        yawDeltaDeg: Double,
        pitchDeltaDeg: Double,
        isFrontCamera: Bool,
        currentYawRad: Double = 0.0,
        currentPitchRad: Double = 0.0,
        limits: DockKitAxisLimits? = nil
    ) -> DockKitVectorRadians {
        let activeLimits = limits ?? .flow2ProDefault
        let safeYawDelta = yawDeltaDeg.isFinite ? yawDeltaDeg : 0.0
        let safePitchDelta = pitchDeltaDeg.isFinite ? pitchDeltaDeg : 0.0
        let safeCurYawDeg = currentYawRad.isFinite ? currentYawRad * radToDeg : 0.0
        let safeCurPitchDeg = currentPitchRad.isFinite ? currentPitchRad * radToDeg : 0.0

        let yawSpan = max(0.0, activeLimits.maxYawDeg - activeLimits.minYawDeg)
        let clampedYawDeg: Double
        if yawSpan >= 359.0 {
            // Continuous 360° gimbal (e.g. Flow 2 Pro): clamp single move to ±180°.
            clampedYawDeg = clampFinite(safeYawDelta, to: -180.0...180.0, fallback: 0.0)
        } else {
            let clampedCurrentYaw = clampFinite(
                safeCurYawDeg,
                to: activeLimits.minYawDeg...activeLimits.maxYawDeg,
                fallback: 0.0
            )
            let targetYaw = clampFinite(
                clampedCurrentYaw + safeYawDelta,
                to: activeLimits.minYawDeg...activeLimits.maxYawDeg,
                fallback: clampedCurrentYaw
            )
            clampedYawDeg = targetYaw - clampedCurrentYaw
        }

        let clampedCurrentPitch = clampFinite(
            safeCurPitchDeg,
            to: activeLimits.minPitchDeg...activeLimits.maxPitchDeg,
            fallback: 0.0
        )
        let targetPitch = clampFinite(
            clampedCurrentPitch + safePitchDelta,
            to: activeLimits.minPitchDeg...activeLimits.maxPitchDeg,
            fallback: clampedCurrentPitch
        )
        let clampedPitchDeg = targetPitch - clampedCurrentPitch

        let dockYawRad = -clampedYawDeg * degToRad
        let pitchSign: Double = isFrontCamera ? 1.0 : -1.0
        let dockPitchRad = pitchSign * clampedPitchDeg * degToRad

        return DockKitVectorRadians(
            pitchRad: dockPitchRad,
            yawRad: dockYawRad,
            rollRad: 0.0,
            clampedYawDeg: clampedYawDeg,
            clampedPitchDeg: clampedPitchDeg
        )
    }

    /// Computes a crisp 3-stop reconnaissance sweep (`[left, center, right]`, nominally `[-55°, 0°, +55°]`
    /// around `currentYawDeg`), safely bounded inside `limits`.
    public static func safeSweepTargetYawDegrees(
        currentYawDeg: Double = 0.0,
        limits: DockKitAxisLimits? = nil
    ) -> [Double] {
        let activeLimits = limits ?? .flow2ProDefault
        let safeCurrent = currentYawDeg.isFinite ? currentYawDeg : 0.0
        let yawSpan = max(0.0, activeLimits.maxYawDeg - activeLimits.minYawDeg)

        if yawSpan >= 359.0 {
            return [safeCurrent - 55.0, safeCurrent, safeCurrent + 55.0]
        }

        let center = clampFinite(
            safeCurrent,
            to: activeLimits.minYawDeg...activeLimits.maxYawDeg,
            fallback: 0.0
        )
        let leftClearance = max(0.0, center - activeLimits.minYawDeg)
        let rightClearance = max(0.0, activeLimits.maxYawDeg - center)
        let leftStep = min(55.0, leftClearance * 0.85)
        let rightStep = min(55.0, rightClearance * 0.85)

        return [center - leftStep, center, center + rightStep]
    }

    /// Plain-Chinese directional label for a sweep keyframe angle (`0°` = front, `-` = left, `+` = right).
    public static func scanDirectionNote(for angleDeg: Double) -> String {
        let rounded = Int((angleDeg.isFinite ? angleDeg : 0.0).rounded())
        if abs(rounded) <= 8 {
            return "正前方 0°"
        } else if rounded < 0 {
            return "左侧 \(abs(rounded))°"
        } else {
            return "右侧 \(rounded)°"
        }
    }
}
