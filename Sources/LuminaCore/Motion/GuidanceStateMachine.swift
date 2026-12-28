import Foundation

// MARK: - GuidanceStateMachine (Anti-Flicker Hysteresis & Human Sweet-Spot Lock-In)

/// Pure-Swift stateful 60Hz alignment state machine with generous human tolerance,
/// roll anti-hijack gating, 0.60s direction-hold hysteresis, +2.5° axis-switch margin,
/// instant emerald lock-in, and 15s auto-expire.
public struct GuidanceStateMachine: Sendable {

    internal enum GuidanceAxis: Equatable {
        case yaw
        case pitch
        case roll
    }

    internal struct ActiveTarget: Sendable {
        let guidance: SpatialGuidance
        let anchorPitchDegrees: Double
        let anchorYawDegrees: Double
        let targetPitchDegrees: Double
        let targetRollDegrees: Double
        let targetYawDegrees: Double
        let explicitRollRequested: Bool
        let isDistanceOnly: Bool
        let startedAt: Double
    }

    public let configuration: Configuration
    public private(set) var currentState: GuidanceAlignmentState = .idle

    internal var activeTarget: ActiveTarget?
    private var isAligned: Bool = false
    private var hasEverLockedIn: Bool = false
    private var alignedAt: Double?
    private var alignedDriftOutsideSince: Double?
    private var alignedCandidateSince: Double?
    private var rollGateActive: Bool = false
    private var requiresVisualVerification: Bool = false
    private var awaitingVisualVerification: Bool = false
    private var verificationStartedAt: Double?
    private var dotOffsetX: Double = 0.0
    private var dotOffsetY: Double = 0.0
    private var hasDotSample: Bool = false
    internal var liveDirection: MoveDirection = .holdStill
    internal var directionHeldSince: Double = -.greatestFiniteMagnitude

    public init(configuration: Configuration = .default) {
        self.configuration = configuration
    }

    public var hasActiveGuidance: Bool {
        activeTarget != nil
    }

    /// Resets the state machine cleanly to `.idle`.
    public mutating func clear() {
        activeTarget = nil
        isAligned = false
        hasEverLockedIn = false
        alignedAt = nil
        alignedDriftOutsideSince = nil
        alignedCandidateSince = nil
        rollGateActive = false
        requiresVisualVerification = false
        awaitingVisualVerification = false
        verificationStartedAt = nil
        dotOffsetX = 0.0
        dotOffsetY = 0.0
        hasDotSample = false
        liveDirection = .holdStill
        directionHeldSince = -.greatestFiniteMagnitude
        currentState = .idle
    }

    /// Ironclad anti-fake-green gate: returns `true` ONLY when DeepSeek inspected the latest frame
    /// and explicitly confirmed `subjectStatus == .clear`, ZERO visual defects, AND `guidance.isAligned == true`.
    public static func shouldAcceptVerificationPass(decision: DirectorDecision) -> Bool {
        guard decision.subjectStatus == .clear else { return false }
        let hasDefects = decision.defects.contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard !hasDefects else { return false }
        return decision.guidance?.isAligned == true
    }

    /// Cancels an in-flight Verify-on-Align wait without clearing the active target, allowing tracking to resume cleanly.
    public mutating func cancelVisualVerification() {
        awaitingVisualVerification = false
        alignedCandidateSince = nil
        verificationStartedAt = nil
    }

    /// Installs a new AI `SpatialGuidance` target anchored to `anchor` orientation and evaluates immediately.
    @discardableResult
    public mutating func setTarget(
        _ guidance: SpatialGuidance?,
        anchor: PortraitCameraOrientation,
        current: PortraitCameraOrientation? = nil,
        zoomFactor: Double = 1.0,
        now: Double,
        requiresVisualVerification: Bool = false
    ) -> GuidanceAlignmentState {
        guard let rawGuidance = guidance else {
            clear()
            return currentState
        }

        let sanitized = rawGuidance.clamped()
        let wasAligned = isAligned
        self.requiresVisualVerification = requiresVisualVerification
        self.awaitingVisualVerification = false
        self.verificationStartedAt = nil

        // AI already confirmed framing aligned (ONLY when `requiresVisualVerification == false` and `isAligned == true`).
        // NEVER set `isAligned = true` when `requiresVisualVerification == true`!
        if !requiresVisualVerification && sanitized.isAligned {
            activeTarget = ActiveTarget(
                guidance: sanitized,
                anchorPitchDegrees: anchor.pitchDegrees,
                anchorYawDegrees: anchor.headingDegrees,
                targetPitchDegrees: anchor.pitchDegrees,
                targetRollDegrees: 0.0,
                targetYawDegrees: anchor.headingDegrees,
                explicitRollRequested: false,
                isDistanceOnly: false,
                startedAt: now
            )
            isAligned = true
            hasEverLockedIn = true
            alignedAt = now
            alignedDriftOutsideSince = nil
            alignedCandidateSince = now
            rollGateActive = false
            dotOffsetX = 0.0
            dotOffsetY = 0.0
            hasDotSample = true
            liveDirection = .holdStill
            directionHeldSince = now

            currentState = GuidanceAlignmentState(
                hasActiveGuidance: true,
                dotOffsetX: 0.0,
                dotOffsetY: 0.0,
                rollErrorDegrees: 0.0,
                liveDirection: .holdStill,
                liveAmount: .none,
                liveShortLabel: sanitized.shortLabel,
                alignmentProgress: 1.0,
                isAligned: true,
                visualStyle: .aligned,
                justLockedIn: !wasAligned,
                shouldAutoDismiss: false,
                needsVisualVerification: false
            )
            return currentState
        }

        // Resolve angular deltas from explicit AI degrees, normalized point projection, or direction fallback.
        var yawDelta = sanitized.yawDeltaDegrees
        var pitchDelta = sanitized.pitchDeltaDegrees
        var rollDelta = sanitized.rollDeltaDegrees

        if abs(yawDelta) < 0.5 && abs(pitchDelta) < 0.5,
           let subject = sanitized.currentSubjectPoint,
           let target = sanitized.targetPoint {
            let safeZoom = max(zoomFactor.isFinite ? zoomFactor : 1.0, 0.5)
            let hFOV = 55.0 / safeZoom
            let vFOV = 70.0 / safeZoom
            yawDelta = clampFinite((subject.x - target.x) * hFOV, to: -30.0...30.0, fallback: 0.0)
            pitchDelta = clampFinite((target.y - subject.y) * vFOV, to: -30.0...30.0, fallback: 0.0)
        }

        let isDistanceOrZoom = sanitized.direction == .closer
            || sanitized.direction == .back
            || sanitized.direction == .zoomIn
            || sanitized.direction == .zoomOut

        let isDistanceOnly = isDistanceOrZoom
            && abs(yawDelta) < 1.0
            && abs(pitchDelta) < 1.0
            && abs(rollDelta) < 1.0

        if !isDistanceOnly && abs(yawDelta) < 0.5 && abs(pitchDelta) < 0.5 && abs(rollDelta) < 0.5 {
            let magnitude: Double
            switch sanitized.amount {
            case .none: magnitude = 0.0
            case .small: magnitude = 5.0
            case .medium: magnitude = 9.0
            case .large: magnitude = 14.0
            }
            switch sanitized.direction {
            case .left: yawDelta = -magnitude
            case .right: yawDelta = magnitude
            case .up, .tiltUp: pitchDelta = magnitude
            case .down, .tiltDown: pitchDelta = -magnitude
            case .levelLeft: rollDelta = -min(magnitude, 10.0)
            case .levelRight: rollDelta = min(magnitude, 10.0)
            case .closer, .back, .zoomIn, .zoomOut, .holdStill: break
            }
        }

        let explicitRoll = abs(rollDelta) >= configuration.rollExplicitThresholdDegrees
            || sanitized.direction == .levelLeft
            || sanitized.direction == .levelRight

        let targetRoll: Double = explicitRoll
            ? clampFinite(anchor.rollDegrees + rollDelta, to: -45.0...45.0, fallback: 0.0)
            : 0.0

        activeTarget = ActiveTarget(
            guidance: sanitized,
            anchorPitchDegrees: anchor.pitchDegrees,
            anchorYawDegrees: anchor.headingDegrees,
            targetPitchDegrees: clampFinite(anchor.pitchDegrees + pitchDelta, to: -85.0...85.0, fallback: 0.0),
            targetRollDegrees: targetRoll,
            targetYawDegrees: MotionMath.wrapDegrees(anchor.headingDegrees + yawDelta),
            explicitRollRequested: explicitRoll,
            isDistanceOnly: isDistanceOnly,
            startedAt: now
        )

        isAligned = false
        hasEverLockedIn = false
        alignedAt = nil
        alignedDriftOutsideSince = nil
        alignedCandidateSince = nil
        rollGateActive = explicitRoll
        hasDotSample = false
        dotOffsetX = 0.0
        dotOffsetY = 0.0
        liveDirection = sanitized.direction
        directionHeldSince = now

        return update(orientation: current ?? anchor, now: now)
    }

    /// Confirms visual verification passed and snaps the active target into
    /// emerald lock-in (`isAligned = true`, `justLockedIn = true`, `visualStyle = .aligned`).
    /// Starts the `alignedTTLSeconds` (10s) freshness clock; exiting the aligned hold band clears cleanly
    /// rather than ever re-locking from gyro alone.
    @discardableResult
    public mutating func confirmVisualVerificationAligned(
        shortLabel: String = "完美",
        now: Double? = nil
    ) -> GuidanceAlignmentState {
        guard activeTarget != nil else {
            currentState = .idle
            return currentState
        }
        let trimmed = shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = trimmed.isEmpty ? MoveDirection.holdStill.defaultShortLabel : trimmed
        let wasAligned = isAligned

        requiresVisualVerification = false
        awaitingVisualVerification = false
        verificationStartedAt = nil
        isAligned = true
        hasEverLockedIn = true
        alignedAt = now
        alignedDriftOutsideSince = nil
        dotOffsetX = 0.0
        dotOffsetY = 0.0
        liveDirection = .holdStill

        currentState = GuidanceAlignmentState(
            hasActiveGuidance: true,
            dotOffsetX: 0.0,
            dotOffsetY: 0.0,
            rollErrorDegrees: 0.0,
            liveDirection: .holdStill,
            liveAmount: .none,
            liveShortLabel: label,
            alignmentProgress: 1.0,
            isAligned: true,
            visualStyle: .aligned,
            justLockedIn: !wasAligned,
            shouldAutoDismiss: false,
            needsVisualVerification: false
        )
        return currentState
    }

    private mutating func abortAndDismiss() -> GuidanceAlignmentState {
        clear()
        let dismissed = GuidanceAlignmentState(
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
            shouldAutoDismiss: true,
            needsVisualVerification: false
        )
        currentState = dismissed
        return dismissed
    }

    /// Advances the alignment state machine by one 60Hz orientation sample.
    @discardableResult
    public mutating func update(
        orientation: PortraitCameraOrientation,
        now: Double
    ) -> GuidanceAlignmentState {
        guard let target = activeTarget else {
            currentState = .idle
            return currentState
        }

        // Compute angular distances from both target and anchor up front for abandonment & verification guards.
        let errYaw = MotionMath.shortestAngleDeltaDegrees(
            from: orientation.headingDegrees,
            to: target.targetYawDegrees
        )
        let errPitch = target.targetPitchDegrees - orientation.pitchDegrees
        let radialDegrees = hypot(errYaw, errPitch)

        let anchorDYaw = MotionMath.shortestAngleDeltaDegrees(
            from: target.anchorYawDegrees,
            to: orientation.headingDegrees
        )
        let anchorDPitch = orientation.pitchDegrees - target.anchorPitchDegrees
        let radialFromAnchor = hypot(anchorDYaw, anchorDPitch)

        // While a Verify-on-Align AI inspection is in flight:
        // enforce hard 5.5s wall-clock abort, lowered-phone abort, and >12° sweet-spot drift abort.
        if awaitingVisualVerification {
            let timedOut: Bool = {
                guard let started = verificationStartedAt else { return false }
                return (now - started) >= configuration.verificationTimeoutSeconds
            }()

            if timedOut || !orientation.isUprightForHorizon || radialDegrees > configuration.verificationMaxDriftDegrees {
                return abortAndDismiss()
            }

            currentState = GuidanceAlignmentState(
                hasActiveGuidance: true,
                dotOffsetX: 0.0,
                dotOffsetY: 0.0,
                rollErrorDegrees: 0.0,
                liveDirection: liveDirection,
                liveAmount: .none,
                liveShortLabel: currentState.liveShortLabel,
                alignmentProgress: 1.0,
                isAligned: false,
                visualStyle: Self.visualStyle(for: liveDirection, isAligned: false),
                justLockedIn: false,
                shouldAutoDismiss: false,
                needsVisualVerification: false
            )
            return currentState
        }

        // 0. Scene Abandonment Auto-Clear (>= 22° away from scene) so SteadyHoldDetector unlocks immediately!
        if isAligned {
            if radialDegrees >= configuration.sceneAbandonDegrees || !orientation.isUprightForHorizon {
                return abortAndDismiss()
            }
        } else if target.isDistanceOnly {
            if radialFromAnchor >= configuration.sceneAbandonDegrees {
                return abortAndDismiss()
            }
        } else if radialDegrees >= configuration.sceneAbandonDegrees && radialFromAnchor >= configuration.sceneAbandonDegrees {
            return abortAndDismiss()
        }

        // 1. Auto-expire after `autoExpireSeconds` (15s) if lock-in has never been achieved.
        if !hasEverLockedIn && (now - target.startedAt) >= configuration.autoExpireSeconds {
            return abortAndDismiss()
        }

        // 2. Pure distance / zoom instructions (`closer`, `back`, `zoomIn`, `zoomOut`) cannot be measured by gyro alone.
        if target.isDistanceOnly {
            let dir = target.guidance.direction
            let label = target.guidance.shortLabel.isEmpty ? dir.defaultShortLabel : target.guidance.shortLabel
            currentState = GuidanceAlignmentState(
                hasActiveGuidance: true,
                dotOffsetX: 0.0,
                dotOffsetY: 0.0,
                rollErrorDegrees: 0.0,
                liveDirection: dir,
                liveAmount: target.guidance.amount,
                liveShortLabel: label,
                alignmentProgress: 0.35,
                isAligned: false,
                visualStyle: .distance,
                justLockedIn: false,
                shouldAutoDismiss: false,
                needsVisualVerification: false
            )
            return currentState
        }

        // 3. Roll gating: only activate roll checks if AI requested roll (>=3°) OR current roll exceeds 5°.
        let rawErrRoll = target.targetRollDegrees - orientation.rollDegrees
        if target.explicitRollRequested {
            rollGateActive = true
        } else if abs(orientation.rollDegrees) > configuration.rollCurrentTriggerDegrees {
            rollGateActive = true
        } else if rollGateActive && abs(rawErrRoll) <= configuration.enterRollAlignedDegrees {
            rollGateActive = false
        }

        let rollOKForEnter = !rollGateActive || abs(rawErrRoll) <= configuration.enterRollAlignedDegrees
        let rollOKForHold = !rollGateActive || abs(rawErrRoll) <= configuration.holdRollAlignedDegrees
        let effectiveErrRoll = rollGateActive ? rawErrRoll : 0.0

        // 4. Reticle dot coordinates & alignment progress.
        let span = max(configuration.reticleSpanDegrees, 1.0)
        let rawX = clampFinite(errYaw / span, to: -1.0...1.0, fallback: 0.0)
        // SwiftUI Y increases downward, so tilting up (+errPitch) places target dot above center (-Y).
        let rawY = clampFinite(-errPitch / span, to: -1.0...1.0, fallback: 0.0)

        let nextX: Double
        let nextY: Double
        if !hasDotSample {
            nextX = rawX
            nextY = rawY
            hasDotSample = true
        } else {
            let alpha = clampFinite(configuration.dotSmoothingAlpha, to: 0.05...1.0, fallback: 0.30)
            nextX = dotOffsetX * (1.0 - alpha) + rawX * alpha
            nextY = dotOffsetY * (1.0 - alpha) + rawY * alpha
        }

        let panTiltNorm = min(1.0, radialDegrees / span)
        let rollNorm = rollGateActive ? min(1.0, abs(rawErrRoll) / 12.0) : 0.0
        let progress = clampFinite(1.0 - max(panTiltNorm, rollNorm * 0.7), to: 0.0...1.0, fallback: 0.0)

        // 5. Sweet-spot lock-in, aligned TTL (10s), and clean aligned exit (NEVER locally re-locks from gyro!).
        let requiredDwell = requiresVisualVerification
            ? max(configuration.lockInDwellSeconds, configuration.verificationDwellSeconds)
            : configuration.lockInDwellSeconds

        if isAligned {
            if alignedAt == nil {
                alignedAt = now
            }
            if let lockedTimestamp = alignedAt, (now - lockedTimestamp) >= configuration.alignedTTLSeconds {
                return abortAndDismiss()
            }

            if radialDegrees <= configuration.holdAlignedDegrees && rollOKForHold {
                alignedDriftOutsideSince = nil
                dotOffsetX = 0.0
                dotOffsetY = 0.0
                liveDirection = .holdStill
                currentState = GuidanceAlignmentState(
                    hasActiveGuidance: true,
                    dotOffsetX: 0.0,
                    dotOffsetY: 0.0,
                    rollErrorDegrees: 0.0,
                    liveDirection: .holdStill,
                    liveAmount: .none,
                    liveShortLabel: currentState.liveShortLabel.isEmpty ? MoveDirection.holdStill.defaultShortLabel : currentState.liveShortLabel,
                    alignmentProgress: 1.0,
                    isAligned: true,
                    visualStyle: .aligned,
                    justLockedIn: false,
                    shouldAutoDismiss: false,
                    needsVisualVerification: false
                )
                return currentState
            } else {
                // Drifted outside hold band (`> 6.0°`): give a short 1.2s bump grace, then exit cleanly
                // so a fresh AI visual check is ALWAYS required before another green `拍！` can appear!
                if let driftSince = alignedDriftOutsideSince {
                    if (now - driftSince) >= configuration.alignedExitGraceSeconds {
                        return abortAndDismiss()
                    }
                } else {
                    alignedDriftOutsideSince = now
                }
                currentState = GuidanceAlignmentState(
                    hasActiveGuidance: true,
                    dotOffsetX: 0.0,
                    dotOffsetY: 0.0,
                    rollErrorDegrees: 0.0,
                    liveDirection: .holdStill,
                    liveAmount: .none,
                    liveShortLabel: currentState.liveShortLabel.isEmpty ? MoveDirection.holdStill.defaultShortLabel : currentState.liveShortLabel,
                    alignmentProgress: 1.0,
                    isAligned: true,
                    visualStyle: .aligned,
                    justLockedIn: false,
                    shouldAutoDismiss: false,
                    needsVisualVerification: false
                )
                return currentState
            }
        } else {
            if radialDegrees <= configuration.enterAlignedDegrees && rollOKForEnter {
                if let since = alignedCandidateSince {
                    if (now - since) >= requiredDwell {
                        if requiresVisualVerification {
                            awaitingVisualVerification = true
                            verificationStartedAt = now
                            dotOffsetX = 0.0
                            dotOffsetY = 0.0
                            currentState = GuidanceAlignmentState(
                                hasActiveGuidance: true,
                                dotOffsetX: 0.0,
                                dotOffsetY: 0.0,
                                rollErrorDegrees: 0.0,
                                liveDirection: liveDirection,
                                liveAmount: .none,
                                liveShortLabel: currentState.liveShortLabel,
                                alignmentProgress: 1.0,
                                isAligned: false,
                                visualStyle: Self.visualStyle(for: liveDirection, isAligned: false),
                                justLockedIn: false,
                                shouldAutoDismiss: false,
                                needsVisualVerification: true
                            )
                            return currentState
                        }
                        isAligned = true
                        hasEverLockedIn = true
                        alignedAt = now
                        alignedDriftOutsideSince = nil
                        dotOffsetX = 0.0
                        dotOffsetY = 0.0
                        liveDirection = .holdStill
                        directionHeldSince = now
                        currentState = GuidanceAlignmentState(
                            hasActiveGuidance: true,
                            dotOffsetX: 0.0,
                            dotOffsetY: 0.0,
                            rollErrorDegrees: 0.0,
                            liveDirection: .holdStill,
                            liveAmount: .none,
                            liveShortLabel: MoveDirection.holdStill.defaultShortLabel,
                            alignmentProgress: 1.0,
                            isAligned: true,
                            visualStyle: .aligned,
                            justLockedIn: true,
                            shouldAutoDismiss: false,
                            needsVisualVerification: false
                        )
                        return currentState
                    }
                } else {
                    alignedCandidateSince = now
                }
            } else {
                alignedCandidateSince = nil
            }
        }

        dotOffsetX = nextX
        dotOffsetY = nextY

        // 6. Resolve calm live direction with 0.60s minimum hold & +2.5° axis-switch hysteresis.
        let resolvedDir = resolveDirection(
            errYaw: errYaw,
            errPitch: errPitch,
            rawErrRoll: rawErrRoll,
            rollGateActive: rollGateActive,
            target: target,
            now: now
        )
        if resolvedDir != liveDirection {
            liveDirection = resolvedDir
            directionHeldSince = now
        }

        let maxErrorDegrees = max(radialDegrees, rollGateActive ? abs(rawErrRoll) : 0.0)
        let resolvedAmount: MoveAmount
        if maxErrorDegrees < 5.5 {
            resolvedAmount = .small
        } else if maxErrorDegrees < 11.0 {
            resolvedAmount = .medium
        } else {
            resolvedAmount = .large
        }

        let resolvedLabel: String
        if resolvedDir == target.guidance.direction && !target.guidance.shortLabel.isEmpty {
            resolvedLabel = target.guidance.shortLabel
        } else {
            resolvedLabel = resolvedDir.defaultShortLabel
        }

        let style = Self.visualStyle(for: resolvedDir, isAligned: false)

        currentState = GuidanceAlignmentState(
            hasActiveGuidance: true,
            dotOffsetX: dotOffsetX,
            dotOffsetY: dotOffsetY,
            rollErrorDegrees: effectiveErrRoll,
            liveDirection: resolvedDir,
            liveAmount: resolvedAmount,
            liveShortLabel: resolvedLabel,
            alignmentProgress: progress,
            isAligned: false,
            visualStyle: style,
            justLockedIn: false,
            shouldAutoDismiss: false
        )
        return currentState
    }
}
