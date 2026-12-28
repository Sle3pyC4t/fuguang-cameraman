import Foundation

// MARK: - GuidanceVisualStyle & GuidanceAlignmentState

/// Single, calm, non-colliding HUD visual mode rendered by the viewfinder overlay.
public enum GuidanceVisualStyle: String, Equatable, Hashable, Sendable {
    /// No active guidance on screen.
    case none
    /// Pan / tilt reticle (center ring + gliding dot + outside directional chevron).
    case reticle
    /// Roll-only horizontal balance bar (`levelLeft` / `levelRight`).
    case levelOnly
    /// Step-distance cue (`closer` / `back`).
    case distance
    /// Locked-in emerald sweet spot (`✓ 拍！`).
    case aligned
}

/// Atomic snapshot emitted by `GuidanceStateMachine` on every 60Hz tick so directional arrow,
/// label text, reticle dot, and visual style NEVER contradict one another.
public struct GuidanceAlignmentState: Equatable, Hashable, Sendable {
    public let hasActiveGuidance: Bool
    /// Normalized horizontal dot offset (`-1...1`; `+` = pan right).
    public let dotOffsetX: Double
    /// Normalized vertical dot offset (`-1...1`; `-` = tilt up, `+` = tilt down).
    public let dotOffsetY: Double
    /// Remaining roll correction in degrees (`0` when roll gating is inactive or aligned).
    public let rollErrorDegrees: Double
    public let liveDirection: MoveDirection
    public let liveAmount: MoveAmount
    public let liveShortLabel: String
    /// Alignment progress (`0...1`, `1.0` = locked in).
    public let alignmentProgress: Double
    public let isAligned: Bool
    public let visualStyle: GuidanceVisualStyle
    /// True ONLY on the transition tick when `isAligned` flips `false -> true` (trigger for double-detent haptic).
    public let justLockedIn: Bool
    /// True when active guidance has timed out (`>= 15.0s`) without achieving lock-in.
    public let shouldAutoDismiss: Bool
    /// One-shot trigger tick emitted when the user reaches the sweet spot under `requiresVisualVerification = true`
    /// and a fresh AI verification pass should inspect the new frame before snapping green `isAligned = true`.
    public let needsVisualVerification: Bool

    public static let idle = GuidanceAlignmentState(
        hasActiveGuidance: false,
        dotOffsetX: 0.0,
        dotOffsetY: 0.0,
        rollErrorDegrees: 0.0,
        liveDirection: .holdStill,
        liveAmount: .none,
        liveShortLabel: MoveDirection.holdStill.defaultShortLabel,
        alignmentProgress: 0.0,
        isAligned: false,
        visualStyle: .none,
        justLockedIn: false,
        shouldAutoDismiss: false,
        needsVisualVerification: false
    )

    public init(
        hasActiveGuidance: Bool,
        dotOffsetX: Double,
        dotOffsetY: Double,
        rollErrorDegrees: Double,
        liveDirection: MoveDirection,
        liveAmount: MoveAmount,
        liveShortLabel: String,
        alignmentProgress: Double,
        isAligned: Bool,
        visualStyle: GuidanceVisualStyle,
        justLockedIn: Bool,
        shouldAutoDismiss: Bool,
        needsVisualVerification: Bool = false
    ) {
        self.hasActiveGuidance = hasActiveGuidance
        self.dotOffsetX = dotOffsetX
        self.dotOffsetY = dotOffsetY
        self.rollErrorDegrees = rollErrorDegrees
        self.liveDirection = liveDirection
        self.liveAmount = liveAmount
        self.liveShortLabel = liveShortLabel
        self.alignmentProgress = alignmentProgress
        self.isAligned = isAligned
        self.visualStyle = visualStyle
        self.justLockedIn = justLockedIn
        self.shouldAutoDismiss = shouldAutoDismiss
        self.needsVisualVerification = needsVisualVerification
    }
}

// MARK: - Configuration, Direction Hysteresis & Visual Style Helpers

extension GuidanceStateMachine {

    public struct Configuration: Equatable, Hashable, Sendable {
        public var enterAlignedDegrees: Double
        public var holdAlignedDegrees: Double
        public var reticleSpanDegrees: Double
        public var lockInDwellSeconds: Double
        public var verificationDwellSeconds: Double
        public var rollExplicitThresholdDegrees: Double
        public var rollCurrentTriggerDegrees: Double
        public var enterRollAlignedDegrees: Double
        public var holdRollAlignedDegrees: Double
        public var minDirectionHoldSeconds: Double
        public var axisSwitchMarginDegrees: Double
        public var autoExpireSeconds: Double
        public var dotSmoothingAlpha: Double
        public var verificationTimeoutSeconds: Double
        public var verificationMaxDriftDegrees: Double
        public var sceneAbandonDegrees: Double
        public var alignedTTLSeconds: Double
        public var alignedExitGraceSeconds: Double

        public static let `default` = Configuration()

        public init(
            enterAlignedDegrees: Double = 3.8,
            holdAlignedDegrees: Double = 6.0,
            reticleSpanDegrees: Double = 16.0,
            lockInDwellSeconds: Double = 0.12,
            verificationDwellSeconds: Double = 0.25,
            rollExplicitThresholdDegrees: Double = 3.0,
            rollCurrentTriggerDegrees: Double = 5.0,
            enterRollAlignedDegrees: Double = 4.0,
            holdRollAlignedDegrees: Double = 5.5,
            minDirectionHoldSeconds: Double = 0.60,
            axisSwitchMarginDegrees: Double = 2.5,
            autoExpireSeconds: Double = 15.0,
            dotSmoothingAlpha: Double = 0.30,
            verificationTimeoutSeconds: Double = 5.5,
            verificationMaxDriftDegrees: Double = 12.0,
            sceneAbandonDegrees: Double = 22.0,
            alignedTTLSeconds: Double = 10.0,
            alignedExitGraceSeconds: Double = 1.2
        ) {
            self.enterAlignedDegrees = enterAlignedDegrees
            self.holdAlignedDegrees = holdAlignedDegrees
            self.reticleSpanDegrees = reticleSpanDegrees
            self.lockInDwellSeconds = lockInDwellSeconds
            self.verificationDwellSeconds = verificationDwellSeconds
            self.rollExplicitThresholdDegrees = rollExplicitThresholdDegrees
            self.rollCurrentTriggerDegrees = rollCurrentTriggerDegrees
            self.enterRollAlignedDegrees = enterRollAlignedDegrees
            self.holdRollAlignedDegrees = holdRollAlignedDegrees
            self.minDirectionHoldSeconds = minDirectionHoldSeconds
            self.axisSwitchMarginDegrees = axisSwitchMarginDegrees
            self.autoExpireSeconds = autoExpireSeconds
            self.dotSmoothingAlpha = dotSmoothingAlpha
            self.verificationTimeoutSeconds = verificationTimeoutSeconds
            self.verificationMaxDriftDegrees = verificationMaxDriftDegrees
            self.sceneAbandonDegrees = sceneAbandonDegrees
            self.alignedTTLSeconds = alignedTTLSeconds
            self.alignedExitGraceSeconds = alignedExitGraceSeconds
        }
    }

    internal func resolveDirection(
        errYaw: Double,
        errPitch: Double,
        rawErrRoll: Double,
        rollGateActive: Bool,
        target: ActiveTarget,
        now: Double
    ) -> MoveDirection {
        let absYaw = abs(errYaw)
        let absPitch = abs(errPitch)
        let absRoll = (rollGateActive && abs(rawErrRoll) > configuration.enterRollAlignedDegrees) ? abs(rawErrRoll) : 0.0

        let currentAxis = Self.axis(for: liveDirection)
        let elapsed = now - directionHeldSince

        // Rule 1: Keep any active non-aligned direction for at least `minDirectionHoldSeconds` (0.60s).
        if currentAxis != nil, elapsed < configuration.minDirectionHoldSeconds {
            return liveDirection
        }

        // Determine dominant competing axis.
        let bestAxis: GuidanceAxis
        let bestMag: Double
        if absRoll > max(absYaw, absPitch) {
            bestAxis = .roll
            bestMag = absRoll
        } else if absYaw >= absPitch {
            bestAxis = .yaw
            bestMag = absYaw
        } else {
            bestAxis = .pitch
            bestMag = absPitch
        }

        // Rule 2: Require competing axis to beat current axis by `+axisSwitchMarginDegrees` (+2.5°)
        // unless the current axis is already comfortably aligned while the competing axis is not.
        let chosenAxis: GuidanceAxis
        if let activeAxis = currentAxis, bestAxis != activeAxis {
            let currentMag: Double
            let currentThreshold: Double
            switch activeAxis {
            case .yaw:
                currentMag = absYaw
                currentThreshold = configuration.enterAlignedDegrees
            case .pitch:
                currentMag = absPitch
                currentThreshold = configuration.enterAlignedDegrees
            case .roll:
                currentMag = absRoll
                currentThreshold = configuration.enterRollAlignedDegrees
            }

            let competingThreshold = (bestAxis == .roll)
                ? configuration.enterRollAlignedDegrees
                : configuration.enterAlignedDegrees

            let beatByMargin = bestMag >= currentMag + configuration.axisSwitchMarginDegrees
            let currentDoneCompetingNot = (currentMag <= currentThreshold) && (bestMag > competingThreshold)
            chosenAxis = (beatByMargin || currentDoneCompetingNot) ? bestAxis : activeAxis
        } else {
            chosenAxis = bestAxis
        }

        // Map chosen axis to concrete MoveDirection (preserving sign deadzone when staying on same axis).
        switch chosenAxis {
        case .roll:
            if currentAxis == .roll && abs(rawErrRoll) < 1.5 {
                return liveDirection
            }
            return rawErrRoll >= 0 ? .levelRight : .levelLeft

        case .yaw:
            if currentAxis == .yaw && absYaw < 1.5 {
                return liveDirection
            }
            return errYaw >= 0 ? .right : .left

        case .pitch:
            if currentAxis == .pitch && absPitch < 1.5 {
                return liveDirection
            }
            if errPitch >= 0 {
                return (target.guidance.direction == .up) ? .up : .tiltUp
            } else {
                return (target.guidance.direction == .down) ? .down : .tiltDown
            }
        }
    }

    internal static func axis(for direction: MoveDirection) -> GuidanceAxis? {
        switch direction {
        case .left, .right:
            return .yaw
        case .up, .down, .tiltUp, .tiltDown:
            return .pitch
        case .levelLeft, .levelRight:
            return .roll
        case .closer, .back, .zoomIn, .zoomOut, .holdStill:
            return nil
        }
    }

    public static func visualStyle(for direction: MoveDirection, isAligned: Bool) -> GuidanceVisualStyle {
        if isAligned || direction == .holdStill {
            return .aligned
        }
        switch direction {
        case .levelLeft, .levelRight:
            return .levelOnly
        case .closer, .back, .zoomIn, .zoomOut:
            return .distance
        case .left, .right, .up, .down, .tiltUp, .tiltDown:
            return .reticle
        case .holdStill:
            return .aligned
        }
    }
}
