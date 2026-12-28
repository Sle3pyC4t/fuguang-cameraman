import Foundation

// MARK: - PhysicalOrientationDetector (Portrait-Lock-Immune Gravity Rotation)

/// Derives discrete physical `CameraInterfaceOrientation` directly from `GravityVector3` with
/// hysteresis and `0.25s` dwell debounce — 100% immune to iOS Portrait Orientation Lock.
public struct PhysicalOrientationDetector: Sendable {
    public struct Configuration: Equatable, Hashable, Sendable {
        public var dwellSeconds: Double
        public var flatZThreshold: Double
        public var landscapeXThreshold: Double
        public var landscapeMaxAbsY: Double
        public var portraitYThreshold: Double
        public var portraitMaxAbsX: Double

        public static let `default` = Configuration()

        public init(
            dwellSeconds: Double = 0.25,
            flatZThreshold: Double = 0.75,
            landscapeXThreshold: Double = 0.68,
            landscapeMaxAbsY: Double = 0.50,
            portraitYThreshold: Double = -0.65,
            portraitMaxAbsX: Double = 0.50
        ) {
            self.dwellSeconds = dwellSeconds
            self.flatZThreshold = flatZThreshold
            self.landscapeXThreshold = landscapeXThreshold
            self.landscapeMaxAbsY = landscapeMaxAbsY
            self.portraitYThreshold = portraitYThreshold
            self.portraitMaxAbsX = portraitMaxAbsX
        }
    }

    public let configuration: Configuration
    public private(set) var currentOrientation: CameraInterfaceOrientation

    private var pendingCandidate: CameraInterfaceOrientation?
    private var pendingSince: Double?

    public init(
        initialOrientation: CameraInterfaceOrientation = .portrait,
        configuration: Configuration = .default
    ) {
        self.currentOrientation = initialOrientation
        self.configuration = configuration
    }

    public mutating func reset(to orientation: CameraInterfaceOrientation = .portrait) {
        currentOrientation = orientation
        pendingCandidate = nil
        pendingSince = nil
    }

    /// Updates orientation from the latest gravity sample at monotonic timestamp `now` (seconds).
    /// Ignores flat orientations (`|g.z| > 0.75`) and requires `0.25s` continuous dwell before switching.
    @discardableResult
    public mutating func update(gravity: GravityVector3, now: Double) -> CameraInterfaceOrientation {
        guard gravity.x.isFinite, gravity.y.isFinite, gravity.z.isFinite, now.isFinite else {
            return currentOrientation
        }

        // Ignore flat table / overhead / downward orientations cleanly.
        if abs(gravity.z) > configuration.flatZThreshold {
            pendingCandidate = nil
            pendingSince = nil
            return currentOrientation
        }

        let candidate: CameraInterfaceOrientation?
        if gravity.x < -configuration.landscapeXThreshold && abs(gravity.y) < configuration.landscapeMaxAbsY {
            candidate = .landscapeRight
        } else if gravity.x > configuration.landscapeXThreshold && abs(gravity.y) < configuration.landscapeMaxAbsY {
            candidate = .landscapeLeft
        } else if gravity.y < configuration.portraitYThreshold && abs(gravity.x) < configuration.portraitMaxAbsX {
            candidate = .portrait
        } else {
            candidate = nil
        }

        guard let target = candidate, target != currentOrientation else {
            pendingCandidate = nil
            pendingSince = nil
            return currentOrientation
        }

        if pendingCandidate == target {
            if let since = pendingSince, (now - since) >= configuration.dwellSeconds {
                currentOrientation = target
                pendingCandidate = nil
                pendingSince = nil
            }
        } else {
            pendingCandidate = target
            pendingSince = now
        }

        return currentOrientation
    }
}

// MARK: - SteadyHoldDetector (Hands-Free Auto Guidance Trigger)

/// Detects when the user holds the iPhone steady and upright (`<= 5.0°/s` for `>= 0.55s`)
/// to automatically trigger hands-free AI framing guidance once per scene.
/// Never auto-retriggers in the same spot after triggering or dismissal until the user turns `>= 22°`
/// to a new scene, captures a photo (with a 1.2s post-shutter settle pause), or calls `reset()`.
public struct SteadyHoldDetector: Sendable {
    public struct Configuration: Equatable, Hashable, Sendable {
        public var movingResetDegreesPerSecond: Double
        public var steadyThresholdDegreesPerSecond: Double
        public var steadyHoldSeconds: Double
        public var sceneChangeDegrees: Double
        public var postShotSettleSeconds: Double

        public static let `default` = Configuration()

        public init(
            movingResetDegreesPerSecond: Double = 6.0,
            steadyThresholdDegreesPerSecond: Double = 5.0,
            steadyHoldSeconds: Double = 0.55,
            sceneChangeDegrees: Double = 22.0,
            postShotSettleSeconds: Double = 1.2
        ) {
            self.movingResetDegreesPerSecond = movingResetDegreesPerSecond
            self.steadyThresholdDegreesPerSecond = steadyThresholdDegreesPerSecond
            self.steadyHoldSeconds = steadyHoldSeconds
            self.sceneChangeDegrees = sceneChangeDegrees
            self.postShotSettleSeconds = postShotSettleSeconds
        }
    }

    public let configuration: Configuration

    private var previousOrientation: PortraitCameraOrientation?
    private var previousTimestamp: Double?
    private var steadySince: Double?
    private var lastAnchorOrientation: PortraitCameraOrientation?
    private var postShotBlockedUntil: Double?

    public init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    /// Evaluates the latest motion sample and returns `true` when hands-free auto guidance should trigger.
    public mutating func update(
        orientation: PortraitCameraOrientation,
        now: Double,
        isBusy: Bool,
        isAutoEnabled: Bool
    ) -> Bool {
        guard now.isFinite else { return false }

        let angularSpeed: Double
        if let prev = previousOrientation, let prevT = previousTimestamp {
            let dt = now - prevT
            if dt > 1e-4 {
                let dYaw = abs(MotionMath.shortestAngleDeltaDegrees(from: prev.headingDegrees, to: orientation.headingDegrees))
                let dPitch = abs(orientation.pitchDegrees - prev.pitchDegrees)
                let dRoll = abs(orientation.rollDegrees - prev.rollDegrees)
                angularSpeed = max(hypot(dYaw, dPitch), dRoll) / dt
            } else {
                angularSpeed = 0.0
            }
        } else {
            angularSpeed = 0.0
        }

        previousOrientation = orientation
        previousTimestamp = now

        guard isAutoEnabled else {
            steadySince = nil
            return false
        }

        // Reset steady dwell whenever phone is moving (> 6°/s), lowered/flat (!isUprightForHorizon),
        // or still inside the short post-shutter settle window (1.2s).
        if !orientation.isUprightForHorizon || angularSpeed > configuration.movingResetDegreesPerSecond {
            steadySince = nil
            return false
        }

        if let blockedUntil = postShotBlockedUntil, now < blockedUntil {
            steadySince = nil
            return false
        }

        if angularSpeed <= configuration.steadyThresholdDegreesPerSecond, steadySince == nil {
            steadySince = now
        }

        guard !isBusy, let since = steadySince, (now - since) >= configuration.steadyHoldSeconds else {
            return false
        }

        // 1. Cold start or post-shot (no locked spot) -> fire immediately once!
        guard let anchor = lastAnchorOrientation else {
            return true
        }

        // 2. New scene: ONLY re-trigger after turning >= 22° away from the locked spot.
        // Never auto-spam the same stationary spot!
        let sceneDYaw = abs(MotionMath.shortestAngleDeltaDegrees(from: anchor.headingDegrees, to: orientation.headingDegrees))
        let sceneDPitch = abs(orientation.pitchDegrees - anchor.pitchDegrees)
        return hypot(sceneDYaw, sceneDPitch) >= configuration.sceneChangeDegrees
    }

    /// Locks the current spot once an AI analysis triggers so it will not auto-spam the same scene.
    public mutating func markTriggered(at orientation: PortraitCameraOrientation, now: Double) {
        lastAnchorOrientation = orientation
        steadySince = nil
        postShotBlockedUntil = nil
    }

    /// Clears the scene lock right after a photo is captured with a 1.2s settle pause before re-arming.
    public mutating func markShotCaptured(now: Double) {
        lastAnchorOrientation = nil
        postShotBlockedUntil = now + configuration.postShotSettleSeconds
        steadySince = nil
        previousTimestamp = now
    }

    /// Locks the dismissed spot (`✕` / exit) so stationary framing never re-triggers until turning >= 22° or shooting.
    public mutating func markDismissed(at orientation: PortraitCameraOrientation, now: Double) {
        lastAnchorOrientation = orientation
        steadySince = nil
        postShotBlockedUntil = nil
    }

    /// Resets all velocity, dwell, and scene history cleanly.
    public mutating func reset() {
        previousOrientation = nil
        previousTimestamp = nil
        steadySince = nil
        lastAnchorOrientation = nil
        postShotBlockedUntil = nil
    }
}
