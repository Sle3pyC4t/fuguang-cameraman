import Combine
import CoreGraphics
@preconcurrency import CoreHaptics
@preconcurrency import CoreMotion
import Foundation
import FuguangCore
import UIKit

// MARK: - Isolated 0Hz-Idle Auxiliary Observable Models (Zero 60Hz Viewfinder Churn)

/// Lightweight 0Hz-idle observable publishing discrete physical gravity orientation (`0°`, `+90°`, `-90°`)
/// derived directly from `CMDeviceMotion.gravity` via `FuguangCore.PhysicalOrientationDetector`.
///
/// 100% immune to iOS Portrait Orientation Lock and emits `objectWillChange` ONLY on real 90°
/// physical rotations after `0.25s` dwell — zero idle SwiftUI diffing!
@MainActor
public final class DeviceOrientationModel: ObservableObject {
    @Published public internal(set) var physicalOrientation: CameraInterfaceOrientation
    @Published public internal(set) var rotationAngleDegrees: Double

    public init(initialOrientation: CameraInterfaceOrientation = .portrait) {
        self.physicalOrientation = initialOrientation
        self.rotationAngleDegrees = initialOrientation.uiRotationDegrees
    }

    public func update(_ orientation: CameraInterfaceOrientation) {
        guard orientation != physicalOrientation else { return }
        physicalOrientation = orientation
        rotationAngleDegrees = orientation.uiRotationDegrees
    }
}

/// Minimal ~0Hz observable carrying ONLY the emerald shutter lock-in boolean (`isAligned`),
/// allowing the Shutter button halo to observe lock-in state without subscribing to 60Hz motion ticks.
@MainActor
public final class AlignmentBadgeModel: ObservableObject {
    @Published public internal(set) var isAligned: Bool = false

    public init() {}

    public func update(isAligned: Bool) {
        guard self.isAligned != isAligned else { return }
        self.isAligned = isAligned
    }
}

// MARK: - MotionAttitudeSnapshot

/// Snapshot of gimbal-lock-free camera orientation captured at the exact instant
/// a viewfinder frame is sent to DeepSeek AI Director.
public struct MotionAttitudeSnapshot: Equatable, Sendable {
    /// Camera tilt up/down in degrees (`0°` = horizontal level, `+` = tilted up, `-` = tilted down).
    public let pitchDegrees: Double
    /// Horizon roll in degrees (`0°` = upright level, `+` = clockwise, `-` = counter-clockwise).
    public let rollDegrees: Double
    /// Horizontal pan heading in degrees (`+` = panned right / CW from above, `-` = panned left / CCW).
    public let yawDegrees: Double
    /// True when the phone is upright enough for horizon level display.
    public let isUprightForHorizon: Bool
    /// True when horizontal heading projection is reliable (`horizMag > 0.25`).
    public let isHeadingReliable: Bool
    /// Monotonic system uptime timestamp when this attitude was sampled.
    public let timestamp: TimeInterval

    public init(
        pitchDegrees: Double,
        rollDegrees: Double,
        yawDegrees: Double,
        isUprightForHorizon: Bool = true,
        isHeadingReliable: Bool = true,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        self.pitchDegrees = pitchDegrees
        self.rollDegrees = rollDegrees
        self.yawDegrees = yawDegrees
        self.isUprightForHorizon = isUprightForHorizon
        self.isHeadingReliable = isHeadingReliable
        self.timestamp = timestamp
    }

    public init(
        orientation: PortraitCameraOrientation,
        timestamp: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) {
        self.pitchDegrees = orientation.pitchDegrees
        self.rollDegrees = orientation.rollDegrees
        self.yawDegrees = orientation.headingDegrees
        self.isUprightForHorizon = orientation.isUprightForHorizon
        self.isHeadingReliable = orientation.isHeadingReliable
        self.timestamp = timestamp
    }

    public var portraitOrientation: PortraitCameraOrientation {
        PortraitCameraOrientation(
            pitchDegrees: pitchDegrees,
            rollDegrees: rollDegrees,
            headingDegrees: yawDegrees,
            isUprightForHorizon: isUprightForHorizon,
            isHeadingReliable: isHeadingReliable
        )
    }
}

// MARK: - MotionGuidanceTracker (V2.3 Zero-Lag Adaptive Cadence + Gravity Rotation + Auto-Steady)

/// Real-time gimbal-lock-free motion, Portrait-Lock-immune gravity orientation, hands-free
/// steady-hold auto trigger, and CoreHaptics lock-in tracker.
///
/// V2.3 Zero-Lag Architecture:
/// - **Adaptive Cadence**: Runs `CMMotionManager` at **20Hz** when idle (`!hasActiveGuidance`) and
///   bumps seamlessly to **60Hz** ONLY while active AI guidance is guiding the user on screen.
/// - **Deadband & `!=`-Guarded Publishing**: Eliminates idle `objectWillChange` blasts (`0.2°` deadband
///   on `horizonRollDegrees`, stops publishing roll when phone is outside `±12°` and not guiding).
/// - **Isolated 0Hz Models**: Exposes `orientationModel: DeviceOrientationModel` (for UI rotation) and
///   `alignmentBadgeModel: AlignmentBadgeModel` (for Shutter halo) so root `ViewfinderScreen` NEVER
///   needs to observe `MotionGuidanceTracker` directly.
/// - **Portrait-Lock-Immune Gravity Rotation**: Uses `FuguangCore.PhysicalOrientationDetector` directly on
///   `CMDeviceMotion.gravity` and forwards transitions automatically to `CameraEngine.updatePhysicalOrientation(_:)`.
/// - **Hands-Free Auto-Steady Trigger**: Integrates `FuguangCore.SteadyHoldDetector` (`0.55s` steady upright
///   trigger, silent while swinging, re-arms on `recordShotCaptured()` or `>= 22°` scene turn).
@MainActor
public final class MotionGuidanceTracker: ObservableObject {

    // MARK: - Isolated 0Hz-Idle Auxiliary Models

    /// 0Hz-idle physical gravity orientation model (`0°` / `+90°` / `-90°`) for UI rotation animations.
    public let orientationModel: DeviceOrientationModel
    /// ~0Hz alignment lock-in badge model for the Shutter button halo.
    public let alignmentBadgeModel: AlignmentBadgeModel

    // MARK: - Published Guidance & Horizon HUD State (Observe ONLY in Dedicated Leaf Views!)

    /// True while `CMMotionManager` is actively streaming updates.
    @Published public internal(set) var isTrackingActive: Bool = false
    /// Atomic alignment state emitted by `GuidanceStateMachine` (arrow, label, dot, and style never diverge).
    @Published public internal(set) var alignmentState: GuidanceAlignmentState = .idle
    /// Single, calm HUD visual mode (`.none`, `.reticle`, `.levelOnly`, `.distance`, `.aligned`).
    @Published public internal(set) var activeVisualStyle: GuidanceVisualStyle = .none
    /// True when an active AI `SpatialGuidance` target is currently being tracked on screen.
    @Published public internal(set) var hasActiveGuidance: Bool = false
    /// True while user has reached the sweet spot and a Verify-on-Align AI frame check is in flight.
    @Published public internal(set) var isAwaitingVerification: Bool = false
    /// Short plain-Chinese reason explaining *why* AI is guiding (e.g., `"避开左侧窗框"`).
    @Published public internal(set) var liveReasonShort: String? = nil
    /// Recommended optical zoom factor when AI suggests `.zoomIn` / `.zoomOut` (e.g., `2.0`).
    @Published public internal(set) var recommendedZoomFactor: Double? = nil

    /// Normalized horizontal target reticle offset (`-1.0 ... +1.0`; `0.0` = centered in ring; `+` = pan right).
    @Published public internal(set) var dotOffsetX: Double = 0.0
    /// Normalized vertical target reticle offset (`-1.0 ... +1.0`; `0.0` = centered in ring; `-` = tilt up, `+` = down).
    @Published public internal(set) var dotOffsetY: Double = 0.0
    /// Remaining roll correction needed to match target horizon (degrees; `0` when roll gating is inactive).
    @Published public internal(set) var rollErrorDegrees: Double = 0.0

    /// Live movement direction updated atomically with `0.60s` anti-flicker hold hysteresis.
    @Published public internal(set) var liveDirection: MoveDirection = .holdStill
    /// Live movement magnitude updated dynamically.
    @Published public internal(set) var liveAmount: MoveAmount = .none
    /// Concise 2–4 Chinese char cue (`往左移`, `蹲低点`, `凑近点`, `拿正一点`, `完美`).
    @Published public internal(set) var liveShortLabel: String = MoveDirection.holdStill.defaultShortLabel
    /// Alignment progress (`0.0 ... 1.0`, `1.0` = dead center inside sweet spot).
    @Published public internal(set) var alignmentProgress: Double = 0.0
    /// True when user has entered and verified inside the target sweet spot (emerald lock-in state).
    @Published public internal(set) var isAligned: Bool = false

    /// Continuous offline horizon tilt in degrees (`-45...45`, `0°` = perfectly level; `0.2°` deadband).
    @Published public internal(set) var horizonRollDegrees: Double = 0.0
    /// True when offline horizon tilt is crisp-level (`<= 1.5°`, with hysteresis to `2.2°`).
    @Published public internal(set) var isHorizonLevel: Bool = false
    /// True when device is upright (not pointed straight down/up) and within `±12°` of level.
    @Published public internal(set) var isWithinHorizonIndicatorRange: Bool = false

    // MARK: - Non-Published Configuration Properties (Zero SwiftUI Diff Churn)

    /// Enables or mutes lock-in and mechanical detent haptic taps.
    public var hapticsEnabled: Bool = true {
        didSet {
            FuguangHapticsEngine.shared.isEnabled = hapticsEnabled
        }
    }

    /// Enables hands-free `SteadyHoldDetector` auto-trigger when holding phone steady upright for `0.55s`.
    public var isAutoSteadyEnabled: Bool = true {
        didSet {
            if !isAutoSteadyEnabled {
                steadyHoldDetector.reset()
            }
        }
    }

    /// Temporarily pauses hands-free `SteadyHoldDetector` (e.g., while subject disambiguation candidates
    /// or freehand lasso selection overlay is active) without altering user `isAutoSteadyEnabled` preference.
    public internal(set) var isAutoSteadyPaused: Bool = false

    /// Current discrete physical orientation (mirrors `orientationModel.physicalOrientation`).
    public var interfaceOrientation: CameraInterfaceOrientation {
        get { orientationModel.physicalOrientation }
        set {
            guard newValue != orientationModel.physicalOrientation else { return }
            orientationState.withLock { state in
                state.protectedInterfaceOrientation = newValue
                state.physicalOrientationDetector.reset(to: newValue)
            }
            applyPhysicalOrientationChangeOnMain(newValue)
        }
    }

    /// True when the front-facing selfie camera is active so pitch, yaw, and roll signs match the mirrored preview.
    public var isFrontCamera: Bool = false {
        didSet {
            guard isFrontCamera != oldValue else { return }
            orientationState.withLock { $0.protectedIsFrontCamera = isFrontCamera }
            hasHorizonSample = false
            hasReliableHeading = false
            steadyHoldDetector.reset()
            if stateMachine.hasActiveGuidance {
                clearGuidance()
            }
        }
    }

    // MARK: - Event Callbacks

    /// Invoked on `@MainActor` the instant the user settles inside the target sweet spot (`0.25s` dwell)
    /// when `requiresVisualVerification` is enabled, prompting the viewfinder to verify the new frame with AI.
    public var onReadyForVisualVerification: (() -> Void)?

    /// Invoked on `@MainActor` when `SteadyHoldDetector` confirms the user held the phone steady upright
    /// for `>= 0.55s` on a fresh scene (hands-free automatic AI guidance trigger).
    public var onAutoSteadyTrigger: (() -> Void)?

    /// Optional callback fired whenever physical gravity orientation switches cleanly (`.portrait` / `.landscapeRight` / `.landscapeLeft`).
    public var onPhysicalOrientationChanged: ((CameraInterfaceOrientation) -> Void)?

    /// Optional one-shot callback fired on `@MainActor` when camera orientation drifts `>= subjectDriftThresholdDegrees`
    /// (default `35°`) away from a registered `setSubjectDriftAnchor(_:thresholdDegrees:)`, enabling zero-polling
    /// auto-clear of locked subjects or disambiguation candidates on scene change.
    public var onSubjectAnchorExceededDrift: (() -> Void)?

    // MARK: - Private Motion, State Machines & Haptics

    internal static let idleUpdateInterval: TimeInterval = 1.0 / 20.0
    internal static let activeGuidanceUpdateInterval: TimeInterval = 1.0 / 60.0
    internal static let horizonPublishDeadbandDegrees: Double = 0.20
    internal static let reticlePublishDeadband: Double = 0.008
    internal static let hapticCooldownSeconds: TimeInterval = 0.9

    internal struct OrientationSensorState {
        var physicalOrientationDetector = PhysicalOrientationDetector()
        var protectedInterfaceOrientation: CameraInterfaceOrientation = .portrait
        var protectedIsFrontCamera: Bool = false
        var recentGyroSamples: [(timestamp: TimeInterval, omega: Double)] = []
        var cachedStationaryPropped: Bool = false
    }

    internal let motionManagerState = LockedState(CMMotionManager())
    internal let motionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "com.fuguang.cameraman.motion.queue"
        queue.qualityOfService = .userInteractive
        queue.maxConcurrentOperationCount = 1
        return queue
    }()

    internal var stateMachine: GuidanceStateMachine
    internal var steadyHoldDetector: SteadyHoldDetector
    internal var isBusyAnalyzing: Bool = false
    internal var subjectDriftAnchor: MotionAttitudeSnapshot?
    internal var subjectDriftThresholdDegrees: Double = 35.0
    internal weak var attachedCameraEngine: CameraEngine?

    internal let orientationState = LockedState(OrientationSensorState())

    internal var latestOrientation: PortraitCameraOrientation?
    internal var lastReliableHeadingDegrees: Double = 0.0
    internal var hasReliableHeading: Bool = false
    internal var smoothedHorizonRoll: Double = 0.0
    internal var hasHorizonSample: Bool = false
    internal var isInsideHorizonZeroBand: Bool = false

    internal var lastLockHapticTimestamp: TimeInterval = 0
    internal let hapticEngineState = LockedState<CHHapticEngine?>(nil)

    // MARK: - Initialization & Lifecycle

    public init(
        hapticsEnabled: Bool = true,
        configuration: GuidanceStateMachine.Configuration = .default,
        steadyConfiguration: SteadyHoldDetector.Configuration = .default,
        orientationModel: DeviceOrientationModel? = nil,
        alignmentBadgeModel: AlignmentBadgeModel? = nil
    ) {
        self.hapticsEnabled = hapticsEnabled
        FuguangHapticsEngine.shared.isEnabled = hapticsEnabled
        self.stateMachine = GuidanceStateMachine(configuration: configuration)
        self.steadyHoldDetector = SteadyHoldDetector(configuration: steadyConfiguration)
        self.orientationModel = orientationModel ?? DeviceOrientationModel()
        self.alignmentBadgeModel = alignmentBadgeModel ?? AlignmentBadgeModel()
        prepareHapticEngine()
    }

    deinit {
        motionManagerState.withLock { $0.stopDeviceMotionUpdates() }
        hapticEngineState.withLock { $0?.stop(completionHandler: nil) }
    }

    /// Binds `CameraEngine` weakly so discrete gravity orientation changes forward automatically
    /// to `CameraEngine.updatePhysicalOrientation(_:)` without root SwiftUI plumbing.
    public func attach(cameraEngine: CameraEngine) {
        attachedCameraEngine = cameraEngine
        cameraEngine.updatePhysicalOrientation(orientationModel.physicalOrientation)
    }

    /// Starts adaptive-cadence `CMMotionManager` sensor fusion (20Hz idle, 60Hz while guiding; zero privacy prompts).
    public func start() {
        let motionManager = motionManagerState.read { $0 }
        guard motionManager.isDeviceMotionAvailable else { return }
        if motionManager.isDeviceMotionActive {
            syncMotionUpdateInterval()
            if !isTrackingActive {
                isTrackingActive = true
            }
            return
        }

        syncMotionUpdateInterval()
        motionManager.startDeviceMotionUpdates(
            using: .xArbitraryZVertical,
            to: motionQueue
        ) { [weak self] motion, _ in
            guard let self = self, let motion = motion else { return }
            let timestamp = ProcessInfo.processInfo.systemUptime
            let g = motion.gravity
            let gravity = GravityVector3(x: g.x, y: g.y, z: g.z)
            let rate = motion.rotationRate
            let omega = (rate.x * rate.x + rate.y * rate.y + rate.z * rate.z).squareRoot()
            self.recordGyroSampleOnMotionQueue(omega: omega, now: timestamp)
            let (detectedOrientation, frontCamera) = self.updatePhysicalOrientationOnMotionQueue(
                gravity: gravity,
                now: timestamp
            )
            let rawOrientation = Self.extractOrientation(
                from: motion,
                gravity: gravity,
                interfaceOrientation: detectedOrientation,
                isFrontCamera: frontCamera
            )
            Task { @MainActor [weak self] in
                self?.processOrientationSample(
                    rawOrientation,
                    physicalOrientation: detectedOrientation,
                    at: timestamp
                )
            }
        }
        if !isTrackingActive {
            isTrackingActive = true
        }
        restartHapticEngineIfNeeded()
    }

    /// Pauses `CMMotionManager` updates (e.g., when app backgrounds or Darkroom full-screen cover opens).
    public func stop() {
        motionManagerState.withLock { manager in
            if manager.isDeviceMotionActive {
                manager.stopDeviceMotionUpdates()
            }
        }
        if isTrackingActive {
            isTrackingActive = false
        }
        steadyHoldDetector.reset()
        hapticEngineState.withLock { $0?.stop(completionHandler: nil) }
    }

    // MARK: - Steady-Hold Auto-Trigger Coordination

    /// Temporarily pauses or resumes hands-free `SteadyHoldDetector` (e.g., while subject candidate
    /// pills or freehand lasso selection is visible so auto-steady never interrupts the user).
    public func setAutoSteadyPaused(_ paused: Bool) {
        isAutoSteadyPaused = paused
    }

    /// Registers an optional attitude anchor for a user-locked subject or active disambiguation chooser.
    /// When angular drift reaches `thresholdDegrees` (default `35°`), `onSubjectAnchorExceededDrift`
    /// fires ONCE on `@MainActor` (zero timers, zero 60Hz SwiftUI diffing). Pass `nil` to clear.
    public func setSubjectDriftAnchor(
        _ anchor: MotionAttitudeSnapshot?,
        thresholdDegrees: Double = 35.0
    ) {
        subjectDriftAnchor = anchor
        subjectDriftThresholdDegrees = thresholdDegrees.isFinite ? max(5.0, thresholdDegrees) : 35.0
    }

    /// Informs `SteadyHoldDetector` whether an AI Director request is currently in flight.
    public func notifyBusyAnalyzing(_ busy: Bool) {
        let wasBusy = isBusyAnalyzing
        isBusyAnalyzing = busy
        let now = ProcessInfo.processInfo.systemUptime
        if busy && !wasBusy, let current = latestOrientation {
            steadyHoldDetector.markTriggered(at: current, now: now)
        }
    }

    /// Resets scene lock immediately after shutter capture so holding steady `0.55s` triggers fresh AI analysis.
    public func recordShotCaptured() {
        let now = ProcessInfo.processInfo.systemUptime
        steadyHoldDetector.markShotCaptured(now: now)
    }

    /// Clears active guidance due to user `✕` dismissal and applies scene cooldown so the app never nags immediately.
    public func dismissGuidanceByUser() {
        if let current = latestOrientation {
            steadyHoldDetector.markDismissed(at: current, now: ProcessInfo.processInfo.systemUptime)
        }
        clearGuidance()
    }

    // MARK: - Anchor & Guidance Target API

    /// Captures the current gimbal-lock-free orientation right when a frame is sent to AI Director.
    public func snapshotAnchorAttitude() -> MotionAttitudeSnapshot? {
        if let latest = latestOrientation {
            return MotionAttitudeSnapshot(
                orientation: latest,
                timestamp: ProcessInfo.processInfo.systemUptime
            )
        }
        if let motion = motionManagerState.read({ $0.deviceMotion }) {
            let (activeInterface, frontCamera) = currentSensorContextSnapshot()
            let g = motion.gravity
            let gravity = GravityVector3(x: g.x, y: g.y, z: g.z)
            let stabilized = stabilizeHeading(
                Self.extractOrientation(
                    from: motion,
                    gravity: gravity,
                    interfaceOrientation: activeInterface,
                    isFrontCamera: frontCamera
                )
            )
            latestOrientation = stabilized
            return MotionAttitudeSnapshot(
                orientation: stabilized,
                timestamp: ProcessInfo.processInfo.systemUptime
            )
        }
        return nil
    }

    /// Returns the latest gimbal-lock-free camera attitude snapshot (convenience alias for `snapshotAnchorAttitude()`
    /// used for scene-change subject drift checks).
    public func currentAttitudeSnapshot() -> MotionAttitudeSnapshot? {
        snapshotAnchorAttitude()
    }

    /// Rolling 1.5s gyro RMS angular speed (`rad/s`) used by V4.0 Agent Studio to distinguish
    /// a stationary propped phone (`< 0.002 rad/s`) from a handheld phone (`>= 0.008 rad/s`).
    public var recentGyroRMS: Double {
        orientationState.read { state in
            guard !state.recentGyroSamples.isEmpty else { return 0.0 }
            let sumSq = state.recentGyroSamples.reduce(0.0) { $0 + ($1.omega * $1.omega) }
            return (sumSq / Double(state.recentGyroSamples.count)).squareRoot()
        }
    }

    /// True when the phone has been physically stationary (`< 0.002 rad/s` RMS) over the recent
    /// `1.5s` window (e.g. propped against a cup/tripod); clears to `false` once handheld tremor
    /// exceeds `>= 0.008 rad/s`.
    public var isStationaryPropped: Bool {
        orientationState.read(\.cachedStationaryPropped)
    }

    internal nonisolated func recordGyroSampleOnMotionQueue(omega: Double, now: TimeInterval) {
        guard omega.isFinite else { return }
        orientationState.withLock { state in
            state.recentGyroSamples.append((timestamp: now, omega: omega))
            let cutoff = now - 1.5
            while let first = state.recentGyroSamples.first, first.timestamp < cutoff {
                state.recentGyroSamples.removeFirst()
            }
            if let oldest = state.recentGyroSamples.first, (now - oldest.timestamp) >= 0.8, !state.recentGyroSamples.isEmpty {
                let sumSq = state.recentGyroSamples.reduce(0.0) { $0 + ($1.omega * $1.omega) }
                let rms = (sumSq / Double(state.recentGyroSamples.count)).squareRoot()
                if state.cachedStationaryPropped {
                    if rms >= 0.008 {
                        state.cachedStationaryPropped = false
                    }
                } else if rms < 0.002 {
                    state.cachedStationaryPropped = true
                }
            }
        }
    }

    /// Computes the maximum angular drift in degrees (`max(|Δyaw|, |Δpitch|, |Δroll|)`) between
    /// `anchor` (captured when a frame was dispatched to AI) and the latest live sensor orientation,
    /// allowing the viewfinder to discard stale responses when the phone moved `>28°` over LTE.
    public func angularDriftDegrees(from anchor: MotionAttitudeSnapshot) -> Double {
        guard let current = latestOrientation else { return 0.0 }
        let dYaw = abs(MotionMath.shortestAngleDeltaDegrees(from: anchor.yawDegrees, to: current.headingDegrees))
        let dPitch = abs(current.pitchDegrees - anchor.pitchDegrees)
        let dRoll = abs(current.rollDegrees - anchor.rollDegrees)
        return max(dYaw, max(dPitch, dRoll))
    }

    /// Installs a new AI `SpatialGuidance` target relative to the frame capture `anchor` attitude
    /// and begins driving calm, anti-flicker alignment cues (bumping motion cadence to 60Hz).
    public func applyGuidance(
        _ guidance: SpatialGuidance?,
        anchor: MotionAttitudeSnapshot?,
        zoomFactor: Double = 1.0,
        reasonShort: String? = nil,
        requiresVisualVerification: Bool = true
    ) {
        guard let guidance = guidance else {
            clearGuidance()
            return
        }

        let trimmedReason = reasonShort?.trimmingCharacters(in: .whitespacesAndNewlines)
        let nextReason = (trimmedReason?.isEmpty == false) ? trimmedReason : nil
        if liveReasonShort != nextReason {
            liveReasonShort = nextReason
        }
        if recommendedZoomFactor != guidance.recommendedZoomFactor {
            recommendedZoomFactor = guidance.recommendedZoomFactor
        }
        if isAwaitingVerification {
            isAwaitingVerification = false
        }

        let now = ProcessInfo.processInfo.systemUptime
        let anchorOrientation = anchor?.portraitOrientation
            ?? latestOrientation
            ?? PortraitCameraOrientation(pitchDegrees: 0, rollDegrees: 0, headingDegrees: 0)
        let currentOrientation = latestOrientation ?? anchorOrientation

        steadyHoldDetector.markTriggered(at: currentOrientation, now: now)

        let nextState = stateMachine.setTarget(
            guidance,
            anchor: anchorOrientation,
            current: currentOrientation,
            zoomFactor: zoomFactor,
            now: now,
            requiresVisualVerification: requiresVisualVerification
        )
        syncMotionUpdateInterval()
        publishAlignmentState(nextState)
    }

    /// Confirms AI visual verification explicitly passed (`GuidanceStateMachine.shouldAcceptVerificationPass`):
    /// clears verification wait, snaps to emerald lock-in (`isAligned = true`), and fires double-detent haptic.
    public func confirmVerificationAligned(
        reasonShort: String? = nil,
        shortLabel: String = "完美"
    ) {
        if isAwaitingVerification {
            isAwaitingVerification = false
        }
        if let reason = reasonShort?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            if liveReasonShort != reason {
                liveReasonShort = reason
            }
        }
        if recommendedZoomFactor != nil {
            recommendedZoomFactor = nil
        }

        let nextState = stateMachine.confirmVisualVerificationAligned(
            shortLabel: shortLabel,
            now: ProcessInfo.processInfo.systemUptime
        )
        publishAlignmentState(nextState)
    }

    /// Clears pending visual verification state cleanly without forging green alignment.
    public func clearVerificationPending() {
        if isAwaitingVerification {
            isAwaitingVerification = false
        }
        stateMachine.cancelVisualVerification()
    }

    /// Clears active spatial guidance cleanly and drops `CMMotionManager` back down to 20Hz idle cadence.
    public func clearGuidance() {
        if isAwaitingVerification {
            isAwaitingVerification = false
        }
        if liveReasonShort != nil {
            liveReasonShort = nil
        }
        if recommendedZoomFactor != nil {
            recommendedZoomFactor = nil
        }
        stateMachine.clear()
        syncMotionUpdateInterval()
        publishAlignmentState(.idle)
    }

}
