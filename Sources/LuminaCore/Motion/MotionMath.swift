import Foundation

// MARK: - 3D Orientation Primitives

/// Pure-Swift 3×3 rotation matrix mirroring Apple's `CMRotationMatrix` (`m11...m33`).
/// Foundation-only and cross-platform between macOS and iOS.
public struct RotationMatrix3x3: Equatable, Hashable, Sendable {
    public let m11: Double
    public let m12: Double
    public let m13: Double
    public let m21: Double
    public let m22: Double
    public let m23: Double
    public let m31: Double
    public let m32: Double
    public let m33: Double

    public static let identity = RotationMatrix3x3(
        m11: 1, m12: 0, m13: 0,
        m21: 0, m22: 1, m23: 0,
        m31: 0, m32: 0, m33: 1
    )

    public init(
        m11: Double, m12: Double, m13: Double,
        m21: Double, m22: Double, m23: Double,
        m31: Double, m32: Double, m33: Double
    ) {
        self.m11 = m11; self.m12 = m12; self.m13 = m13
        self.m21 = m21; self.m22 = m22; self.m23 = m23
        self.m31 = m31; self.m32 = m32; self.m33 = m33
    }

    public var transposed: RotationMatrix3x3 {
        RotationMatrix3x3(
            m11: m11, m12: m21, m13: m31,
            m21: m12, m22: m22, m23: m32,
            m31: m13, m32: m23, m33: m33
        )
    }

    /// Right-handed rotation about the X axis by `degrees`.
    public static func rotationX(degrees: Double) -> RotationMatrix3x3 {
        let rad = degrees * Double.pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        return RotationMatrix3x3(
            m11: 1, m12: 0, m13: 0,
            m21: 0, m22: c, m23: -s,
            m31: 0, m32: s, m33: c
        )
    }

    /// Right-handed rotation about the Y axis by `degrees`.
    public static func rotationY(degrees: Double) -> RotationMatrix3x3 {
        let rad = degrees * Double.pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        return RotationMatrix3x3(
            m11: c, m12: 0, m13: s,
            m21: 0, m22: 1, m23: 0,
            m31: -s, m32: 0, m33: c
        )
    }

    /// Right-handed rotation about the Z axis by `degrees`.
    public static func rotationZ(degrees: Double) -> RotationMatrix3x3 {
        let rad = degrees * Double.pi / 180.0
        let c = cos(rad)
        let s = sin(rad)
        return RotationMatrix3x3(
            m11: c, m12: -s, m13: 0,
            m21: s, m22: c, m23: 0,
            m31: 0, m32: 0, m33: 1
        )
    }

    /// Standard 3×3 matrix product `lhs * rhs`.
    public static func * (lhs: RotationMatrix3x3, rhs: RotationMatrix3x3) -> RotationMatrix3x3 {
        RotationMatrix3x3(
            m11: lhs.m11 * rhs.m11 + lhs.m12 * rhs.m21 + lhs.m13 * rhs.m31,
            m12: lhs.m11 * rhs.m12 + lhs.m12 * rhs.m22 + lhs.m13 * rhs.m32,
            m13: lhs.m11 * rhs.m13 + lhs.m12 * rhs.m23 + lhs.m13 * rhs.m33,
            m21: lhs.m21 * rhs.m11 + lhs.m22 * rhs.m21 + lhs.m23 * rhs.m31,
            m22: lhs.m21 * rhs.m12 + lhs.m22 * rhs.m22 + lhs.m23 * rhs.m32,
            m23: lhs.m21 * rhs.m13 + lhs.m22 * rhs.m23 + lhs.m23 * rhs.m33,
            m31: lhs.m31 * rhs.m11 + lhs.m32 * rhs.m21 + lhs.m33 * rhs.m31,
            m32: lhs.m31 * rhs.m12 + lhs.m32 * rhs.m22 + lhs.m33 * rhs.m32,
            m33: lhs.m31 * rhs.m13 + lhs.m32 * rhs.m23 + lhs.m33 * rhs.m33
        )
    }
}

/// Device-frame gravity acceleration unit vector mirroring `CMAcceleration` (`x, y, z`).
public struct GravityVector3: Equatable, Hashable, Sendable {
    public let x: Double
    public let y: Double
    public let z: Double

    /// Upright portrait gravity pulling straight down toward the bottom of the iPhone (`-Y`).
    public static let uprightPortrait = GravityVector3(x: 0, y: -1, z: 0)

    public init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }
}

/// Active UI interface orientation matching `UIInterfaceOrientation` for portrait & landscape camera support.
public enum CameraInterfaceOrientation: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    /// Dynamic Island at top, USB-C at bottom (`gravity ≈ (0, -1, 0)` when upright level).
    case portrait
    /// `UIInterfaceOrientation.landscapeLeft`: Dynamic Island on right, USB-C on left (`gravity ≈ (+1, 0, 0)` when level).
    case landscapeLeft
    /// `UIInterfaceOrientation.landscapeRight`: Dynamic Island on left, USB-C on right, Camera Control on top (`gravity ≈ (-1, 0, 0)` when level).
    case landscapeRight

    /// SwiftUI `.rotationEffect(.degrees(...))` angle to keep portrait-locked UI elements upright
    /// relative to gravity regardless of iOS Portrait Orientation Lock.
    public var uiRotationDegrees: Double {
        switch self {
        case .portrait: return 0.0
        case .landscapeRight: return 90.0
        case .landscapeLeft: return -90.0
        }
    }
}

/// Gimbal-lock-free rear-camera orientation in active screen shooting coordinates.
public struct PortraitCameraOrientation: Equatable, Hashable, Sendable {
    /// Rear camera pitch relative to horizon in degrees (`0°` = horizontal, `+` = tilt up, `-` = tilt down).
    public let pitchDegrees: Double
    /// Portrait horizon roll in degrees (`0°` = upright level, `+` = tilted CW, `-` = tilted CCW, clamped `-45...45`).
    public let rollDegrees: Double
    /// Horizontal pan heading in degrees (`+` = pan right / CW from above, `-` = pan left / CCW, wrapped `-180...180`).
    public let headingDegrees: Double
    /// True when the phone is held upright enough (`|gravity.z| < 0.85`) for a meaningful horizon level indicator.
    public let isUprightForHorizon: Bool
    /// True when the rear camera is not pointing nearly straight up/down (`horizMag > 0.25`) so horizontal heading is reliable.
    public let isHeadingReliable: Bool

    public init(
        pitchDegrees: Double,
        rollDegrees: Double,
        headingDegrees: Double,
        isUprightForHorizon: Bool = true,
        isHeadingReliable: Bool = true
    ) {
        self.pitchDegrees = pitchDegrees
        self.rollDegrees = rollDegrees
        self.headingDegrees = headingDegrees
        self.isUprightForHorizon = isUprightForHorizon
        self.isHeadingReliable = isHeadingReliable
    }
}

// MARK: - MotionMath (Gimbal-Lock-Free Portrait Camera Orientation)

/// Pure-Swift rigid-body orientation utilities eliminating Euler gimbal lock at upright portrait `pitch ≈ 90°`.
public enum MotionMath: Sendable {

    private static let radToDeg = 180.0 / Double.pi

    /// Extracts gimbal-lock-free rear-camera orientation directly from a 3×3 rotation matrix and gravity vector
    /// for the active `interfaceOrientation` (`.portrait`, `.landscapeLeft`, or `.landscapeRight`).
    ///
    /// In CoreMotion (`xArbitraryZVertical`), the rear camera optical axis is `(0, 0, -1)` in device coordinates,
    /// while world gravity is `(0, 0, -1)` in world coordinates.
    /// - `headingDegrees` (+pan right) and `pitchDegrees` (+tilt up) are computed from the world rear-camera
    ///   forward vector and remain identical across portrait and landscape orientations with zero gimbal lock.
    /// - `rollDegrees` is computed relative to the active screen's `(screenRight, screenDown)` axes via
    ///   `atan2(dot(screenRight, gravity), dot(screenDown, gravity))`:
    ///   - `.portrait` (Dynamic Island top): `screenRight = +X`, `screenDown = -Y` -> `atan2(g.x, -g.y)`
    ///   - `.landscapeRight` (Dynamic Island left, USB-C right): `screenRight = -Y`, `screenDown = -X` -> `atan2(-g.y, -g.x)`
    ///   - `.landscapeLeft` (Dynamic Island right, USB-C left): `screenRight = +Y`, `screenDown = +X` -> `atan2(g.y, g.x)`
    public static func extractPortraitOrientation(
        rotationMatrix r: RotationMatrix3x3,
        gravity: GravityVector3,
        interfaceOrientation: CameraInterfaceOrientation = .portrait,
        isFrontCamera: Bool = false
    ) -> PortraitCameraOrientation {
        let gx = gravity.x.isFinite ? gravity.x : 0.0
        let gy = gravity.y.isFinite ? gravity.y : -1.0
        let gz = gravity.z.isFinite ? gravity.z : 0.0
        let gMag = sqrt(gx * gx + gy * gy + gz * gz)

        // Two candidate vectors: R^T * (0, 0, -1) and R * (0, 0, -1).
        let row3Neg = (x: -r.m31, y: -r.m32, z: -r.m33)
        let col3Neg = (x: -r.m13, y: -r.m23, z: -r.m33)

        let rearFwd: (x: Double, y: Double, z: Double)
        if gMag > 1e-4 {
            let ngx = gx / gMag
            let ngy = gy / gMag
            let ngz = gz / gMag
            let rowDotG = row3Neg.x * ngx + row3Neg.y * ngy + row3Neg.z * ngz
            let colDotG = col3Neg.x * ngx + col3Neg.y * ngy + col3Neg.z * ngz
            // Whichever candidate aligns closer with device-frame gravity is g_device; the other is rear-camera forward.
            if rowDotG >= colDotG {
                rearFwd = col3Neg
            } else {
                rearFwd = row3Neg
            }
        } else {
            rearFwd = col3Neg
        }

        let rearX = rearFwd.x.isFinite ? rearFwd.x : 0.0
        let rearY = rearFwd.y.isFinite ? rearFwd.y : 1.0
        let rearZ = rearFwd.z.isFinite ? rearFwd.z : 0.0

        // Front selfie camera looks along (0, 0, +1)_dev = -rearFwd, and mirrored preview flips yaw & roll signs.
        let horizMag = hypot(rearX, rearY)
        let effectiveZ = isFrontCamera ? -rearZ : rearZ
        let pitchDegrees = atan2(effectiveZ, max(horizMag, 1e-4)) * radToDeg
        let rearHeadingDegrees = wrapDegrees(atan2(rearX, rearY) * radToDeg)
        let headingDegrees = isFrontCamera ? wrapDegrees(-rearHeadingDegrees) : rearHeadingDegrees
        let isHeadingReliable = horizMag > 0.25

        let rawRoll: Double
        switch interfaceOrientation {
        case .portrait:
            // screenRight = +X, screenDown = -Y
            rawRoll = atan2(gx, -gy) * radToDeg
        case .landscapeRight:
            // Dynamic Island left (+Y), USB-C right (-Y), Camera Control top (+X), Volume bottom (-X)
            // screenRight = -Y, screenDown = -X
            rawRoll = atan2(-gy, -gx) * radToDeg
        case .landscapeLeft:
            // Dynamic Island right (+Y), USB-C left (-Y), Volume top (-X), Camera Control bottom (+X)
            // screenRight = +Y, screenDown = +X
            rawRoll = atan2(gy, gx) * radToDeg
        }
        // Keep physical Earth horizon roll sign for both rear and front cameras so
        // `.rotationEffect(.degrees(-horizonRollDegrees))` stays level with the real horizon.
        let rollDegrees = clampFinite(rawRoll, to: -45.0...45.0, fallback: 0.0)
        let isUprightForHorizon = abs(gz) < 0.85

        return PortraitCameraOrientation(
            pitchDegrees: pitchDegrees,
            rollDegrees: rollDegrees,
            headingDegrees: headingDegrees,
            isUprightForHorizon: isUprightForHorizon,
            isHeadingReliable: isHeadingReliable
        )
    }

    /// Orientation-aware convenience alias for `extractPortraitOrientation(rotationMatrix:gravity:interfaceOrientation:isFrontCamera:)`.
    public static func extractOrientation(
        rotationMatrix r: RotationMatrix3x3,
        gravity: GravityVector3,
        interfaceOrientation: CameraInterfaceOrientation = .portrait,
        isFrontCamera: Bool = false
    ) -> PortraitCameraOrientation {
        extractPortraitOrientation(
            rotationMatrix: r,
            gravity: gravity,
            interfaceOrientation: interfaceOrientation,
            isFrontCamera: isFrontCamera
        )
    }

    /// Wraps any angle in degrees into the canonical `[-180, 180]` range.
    public static func wrapDegrees(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0.0 }
        var wrapped = degrees.truncatingRemainder(dividingBy: 360.0)
        if wrapped > 180.0 { wrapped -= 360.0 }
        if wrapped < -180.0 { wrapped += 360.0 }
        return wrapped
    }

    /// Returns the shortest signed angular delta (`to - from`) wrapped cleanly into `[-180, 180]`.
    public static func shortestAngleDeltaDegrees(from current: Double, to target: Double) -> Double {
        wrapDegrees(target - current)
    }

    // MARK: - Portrait Buffer <-> Upright Physical Orientation Coordinate Mapping (Top-Left Origin [0..1])

    /// Maps a top-left normalized point `[0..1]` in the portrait-locked camera buffer to the
    /// upright physical-orientation image produced by `GradingEngine.orientPortraitFrameForAI`.
    /// - `.portrait`: `(x, y)`
    /// - `.landscapeRight` (90° CCW; portrait right `x=1` -> upright top `y'=0`, portrait top `y=0` -> upright left `x'=0`): `(y, 1 - x)`
    /// - `.landscapeLeft` (90° CW; portrait left `x=0` -> upright top `y'=0`, portrait top `y=0` -> upright right `x'=1`): `(1 - y, x)`
    public static func portraitNormalizedPointToUpright(
        _ point: NormalizedPoint,
        orientation: CameraInterfaceOrientation
    ) -> NormalizedPoint {
        let p = point.clamped(to: 0.0...1.0)
        switch orientation {
        case .portrait:
            return p
        case .landscapeRight:
            return NormalizedPoint(x: p.y, y: 1.0 - p.x).clamped(to: 0.0...1.0)
        case .landscapeLeft:
            return NormalizedPoint(x: 1.0 - p.y, y: p.x).clamped(to: 0.0...1.0)
        }
    }

    /// Exact inverse of `portraitNormalizedPointToUpright(_:orientation:)`:
    /// maps an upright physical-orientation top-left normalized point `[0..1]` back into
    /// portrait-locked viewfinder coordinates.
    public static func uprightNormalizedPointToPortrait(
        _ point: NormalizedPoint,
        orientation: CameraInterfaceOrientation
    ) -> NormalizedPoint {
        let p = point.clamped(to: 0.0...1.0)
        switch orientation {
        case .portrait:
            return p
        case .landscapeRight:
            return NormalizedPoint(x: 1.0 - p.y, y: p.x).clamped(to: 0.0...1.0)
        case .landscapeLeft:
            return NormalizedPoint(x: p.y, y: 1.0 - p.x).clamped(to: 0.0...1.0)
        }
    }

    /// Maps a top-left normalized rectangle `[0..1]` from portrait-locked camera coordinates into
    /// upright physical-orientation image coordinates (exact corner transform).
    public static func portraitNormalizedRectToUpright(
        _ rect: NormalizedRect,
        orientation: CameraInterfaceOrientation
    ) -> NormalizedRect {
        let r = rect.clamped()
        let p1 = portraitNormalizedPointToUpright(NormalizedPoint(x: r.minX, y: r.minY), orientation: orientation)
        let p2 = portraitNormalizedPointToUpright(NormalizedPoint(x: r.maxX, y: r.maxY), orientation: orientation)
        let minX = min(p1.x, p2.x)
        let maxX = max(p1.x, p2.x)
        let minY = min(p1.y, p2.y)
        let maxY = max(p1.y, p2.y)
        return NormalizedRect(x: minX, y: minY, w: maxX - minX, h: maxY - minY).clamped()
    }

    /// Exact inverse of `portraitNormalizedRectToUpright(_:orientation:)`:
    /// maps an upright physical-orientation top-left normalized rectangle `[0..1]` back into
    /// portrait-locked viewfinder coordinates.
    public static func uprightNormalizedRectToPortrait(
        _ rect: NormalizedRect,
        orientation: CameraInterfaceOrientation
    ) -> NormalizedRect {
        let r = rect.clamped()
        let p1 = uprightNormalizedPointToPortrait(NormalizedPoint(x: r.minX, y: r.minY), orientation: orientation)
        let p2 = uprightNormalizedPointToPortrait(NormalizedPoint(x: r.maxX, y: r.maxY), orientation: orientation)
        let minX = min(p1.x, p2.x)
        let maxX = max(p1.x, p2.x)
        let minY = min(p1.y, p2.y)
        let maxY = max(p1.y, p2.y)
        return NormalizedRect(x: minX, y: minY, w: maxX - minX, h: maxY - minY).clamped()
    }
}
