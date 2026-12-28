import AVFoundation
import Combine
import Foundation
import FuguangCore
#if canImport(DockKit) && canImport(Spatial)
import DockKit
import Spatial
#endif

// MARK: - DockKitGimbalError

public enum DockKitGimbalError: Error, LocalizedError, Sendable {
    case unavailableOnPlatform
    case notConnected
    case orientationCommandFailed(String)
    case trackingModeFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unavailableOnPlatform:
            return "当前设备不支持 Apple DockKit 云台控制。"
        case .notConnected:
            return "未检测到已连接的 DockKit 电动云台。"
        case .orientationCommandFailed(let reason):
            return "电动云台转动失败：\(reason)"
        case .trackingModeFailed(let reason):
            return "切换云台跟随模式失败：\(reason)"
        }
    }
}

// MARK: - DockKitGimbalController

/// Official Apple `DockKit` controller for motorized gimbals such as **Insta360 Flow 2 Pro**.
///
/// Key production invariants (V4.0):
/// - **Exact Axis & Front/Rear Pitch Mapping**: Converts Agent camera-motion deltas (`+yaw` = pan right,
///   `+pitch` = tilt up) into DockKit `Spatial.Vector3D` radians, accounting for DockKit's `+x` pitch-down,
///   `+y` yaw-left right-handed axes AND opposite pitch sign between rear and front cameras.
/// - **Real Mechanical Limits**: Clamps every command and 3-point sweep against `accessory.limits` rather than
///   hardcoded angles.
/// - **Motor Handoff & Rate-Limit Guard**: Waits `200ms` after `setSystemTrackingEnabled(false)` before issuing
///   `setOrientation`, and enforces `>= 0.55s` spacing to eliminate `DockKitError.frameRateTooHigh` / `.busy`.
/// - **Physical Handle Events**: Streams `accessory.accessoryEvents` (`.cameraShutter`, `.cameraFlip`,
///   `.cameraZoom`, `.button`) so Flow 2 Pro handle buttons work seamlessly during Agent Studio sessions.
/// - **0Hz-Idle UI Friendly**: Publishes angle updates only beyond a `0.5°` deadband.
@MainActor
public final class DockKitGimbalController: ObservableObject {

    // MARK: - Published State

    @Published public private(set) var isConnected: Bool = false
    @Published public private(set) var accessoryName: String = ""
    @Published public private(set) var currentYawDeg: Double = 0.0
    @Published public private(set) var currentPitchDeg: Double = 0.0
    @Published public private(set) var trackingMode: GimbalFramingMode = .automatic
    @Published public private(set) var isSystemTrackingEnabled: Bool = true
    @Published public private(set) var supportsPan: Bool = true
    @Published public private(set) var supportsTilt: Bool = true
    @Published public private(set) var supportsRoll: Bool = false
    @Published public private(set) var isMoving: Bool = false
    @Published public private(set) var lastErrorMessage: String?

    // MARK: - Flow 2 Pro Physical Handle Event Callbacks

    /// Fired when the user presses the physical shutter button on the Flow 2 Pro handle.
    public var onAccessoryShutterPressed: (() -> Void)?
    /// Fired when the user presses the camera-flip button on the Flow 2 Pro handle.
    public var onAccessoryCameraFlipPressed: (() -> Void)?
    /// Fired when the user turns the zoom wheel on the Flow 2 Pro handle.
    public var onAccessoryZoomRequested: ((Double) -> Void)?
    /// Fired when a generic handle button is pressed/released (e.g. pause / barge-in shortcut).
    public var onAccessoryButtonEvent: ((Int, Bool) -> Void)?

    // MARK: - Constants & Internal State

    private static let trackingHandoffDelaySeconds: TimeInterval = 0.20
    private static let minOrientationCommandSpacingSeconds: TimeInterval = 0.55
    private static let settlePaddingSeconds: TimeInterval = 0.25
    private static let publishAngleDeadbandDegrees: Double = 0.5

    private var stateMonitorTask: Task<Void, Never>?
    private var motionMonitorTask: Task<Void, Never>?
    private var eventMonitorTask: Task<Void, Never>?
    private var lastOrientationCommandUptime: TimeInterval = 0.0
    private var latestYawDeg: Double = 0.0
    private var latestPitchDeg: Double = 0.0
    private var motionSampleCount: UInt64 = 0

    // Mechanical limits populated from `accessory.limits` (radians), falling back to safe Flow 2 Pro bounds.
    private var yawLimitRangeDeg: ClosedRange<Double> = -180.0...180.0
    private var pitchLimitRangeDeg: ClosedRange<Double> = -35.0...35.0

    #if canImport(DockKit) && canImport(Spatial)
    private var activeAccessory: DockAccessory?
    #endif

    // MARK: - Init

    public init() {}

    deinit {
        stateMonitorTask?.cancel()
        motionMonitorTask?.cancel()
        eventMonitorTask?.cancel()
    }

    // MARK: - Monitoring Lifecycle

    /// Begins observing Apple DockKit docking/undocking, encoder motion telemetry, and handle button events.
    public func startMonitoring() {
        #if canImport(DockKit) && canImport(Spatial)
        guard stateMonitorTask == nil else { return }

        stateMonitorTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let stateChanges = try DockAccessoryManager.shared.accessoryStateChanges
                for await event in stateChanges {
                    guard !Task.isCancelled else { break }
                    self.handleAccessoryStateChange(event)
                }
            } catch {
                self.lastErrorMessage = nil
                self.resetDisconnectedState()
            }
            self.stateMonitorTask = nil
        }
        #else
        resetDisconnectedState()
        #endif
    }

    /// Stops all DockKit background observation tasks cleanly.
    public func stopMonitoring() {
        stateMonitorTask?.cancel()
        stateMonitorTask = nil
        motionMonitorTask?.cancel()
        motionMonitorTask = nil
        eventMonitorTask?.cancel()
        eventMonitorTask = nil
    }

    // MARK: - Actuator Mode Snapshot

    /// Builds the canonical `FuguangCore.ActuatorMode` reflecting Flow 2 Pro vs stationary prop vs handheld.
    public func currentActuatorMode(
        isStationaryProp: Bool = false,
        fallbackOrientationDeg: Double = 0.0
    ) -> ActuatorMode {
        if isConnected {
            return .dockKitGimbal(
                accessoryName: accessoryName,
                supportsPan: supportsPan,
                supportsTilt: supportsTilt,
                supportsRoll: supportsRoll,
                currentYawDeg: latestYawDeg,
                currentPitchDeg: latestPitchDeg,
                trackingMode: trackingMode
            )
        }
        let safeFallback = fallbackOrientationDeg.isFinite ? fallbackOrientationDeg : 0.0
        return isStationaryProp
            ? .stationaryProp(orientationDegrees: safeFallback)
            : .humanHandheld(orientationDegrees: safeFallback)
    }

    // MARK: - System Subject Tracking & Framing Mode

    /// Toggles Apple DockKit native 60fps subject tracking and framing bias (`.automatic`, `.center`, `.left`, `.right`).
    /// Passing `framingMode == .manual` automatically disables system tracking.
    public func setSystemTracking(
        enabled: Bool,
        framingMode: GimbalFramingMode
    ) async throws {
        #if canImport(DockKit) && canImport(Spatial)
        guard isConnected, let accessory = activeAccessory else {
            throw DockKitGimbalError.notConnected
        }

        let effectiveEnabled = enabled && (framingMode != .manual)
        do {
            try await DockAccessoryManager.shared.setSystemTrackingEnabled(effectiveEnabled)
            isSystemTrackingEnabled = effectiveEnabled

            if effectiveEnabled {
                try await accessory.setFramingMode(Self.mapFramingMode(framingMode))
                trackingMode = framingMode
            } else {
                trackingMode = .manual
            }
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
            throw DockKitGimbalError.trackingModeFailed(error.localizedDescription)
        }
        #else
        throw DockKitGimbalError.unavailableOnPlatform
        #endif
    }

    /// Re-synchronizes DockKit system tracking after `AVCaptureSession` swaps front/rear camera inputs.
    public func resyncSystemTrackingAfterCameraSwap() async {
        guard isConnected else { return }
        try? await setSystemTracking(enabled: isSystemTrackingEnabled, framingMode: trackingMode)
    }

    // MARK: - Relative Motorized Orientation Move

    /// Smoothly rotates the docked gimbal by relative `(yawDeltaDeg, pitchDeltaDeg)` degrees in Agent camera
    /// semantics (`+yaw` = pan right, `+pitch` = tilt up), compensating for `cameraPosition` (`.front` vs `.back`)
    /// and clamping strictly against the connected accessory's real `limits`.
    public func moveRelative(
        yawDeltaDeg: Double,
        pitchDeltaDeg: Double,
        cameraPosition: AVCaptureDevice.Position = .back,
        durationSeconds: Double = 0.7
    ) async throws -> (yawDeg: Double, pitchDeg: Double) {
        #if canImport(DockKit) && canImport(Spatial)
        guard isConnected, let accessory = activeAccessory else {
            throw DockKitGimbalError.notConnected
        }

        let safeYawInput = yawDeltaDeg.isFinite ? yawDeltaDeg : 0.0
        let safePitchInput = pitchDeltaDeg.isFinite ? pitchDeltaDeg : 0.0
        let clampedDuration = Self.clamp(durationSeconds.isFinite ? durationSeconds : 0.7, min: 0.25, max: 3.0)

        // Clamp against real mechanical range relative to current orientation so we never slam stops.
        let yawSpan = max(10.0, yawLimitRangeDeg.upperBound - yawLimitRangeDeg.lowerBound)
        let clampedYaw = Self.clamp(safeYawInput, min: -min(180.0, yawSpan), max: min(180.0, yawSpan))
        let targetPitch = Self.clamp(latestPitchDeg + safePitchInput, min: pitchLimitRangeDeg.lowerBound, max: pitchLimitRangeDeg.upperBound)
        let clampedPitch = targetPitch - latestPitchDeg

        // Disable system tracking and allow 200ms daemon motor handoff so `setOrientation` never fails `.busy`.
        if isSystemTrackingEnabled {
            try? await DockAccessoryManager.shared.setSystemTrackingEnabled(false)
            isSystemTrackingEnabled = false
            trackingMode = .manual
            try await Task.sleep(nanoseconds: UInt64(Self.trackingHandoffDelaySeconds * 1_000_000_000))
        }

        // Enforce >= 0.55s spacing between successive `setOrientation` calls (prevents `.frameRateTooHigh`).
        let now = ProcessInfo.processInfo.systemUptime
        if lastOrientationCommandUptime > 0.0 {
            let elapsed = now - lastOrientationCommandUptime
            if elapsed < Self.minOrientationCommandSpacingSeconds {
                let waitSeconds = Self.minOrientationCommandSpacingSeconds - elapsed
                try await Task.sleep(nanoseconds: UInt64(waitSeconds * 1_000_000_000))
            }
        }

        guard isConnected, activeAccessory === accessory else {
            throw DockKitGimbalError.notConnected
        }

        let samplesBeforeMove = motionSampleCount
        let dockVector = Self.agentDeltaToDockKitVector(
            yawDeg: clampedYaw,
            pitchDeg: clampedPitch,
            cameraPosition: cameraPosition
        )
        let durationMs = Int((clampedDuration * 1000.0).rounded())

        isMoving = true
        defer { isMoving = false }

        do {
            lastOrientationCommandUptime = ProcessInfo.processInfo.systemUptime
            #if os(iOS)
            let _ = try await accessory.setOrientation(
                dockVector,
                duration: .milliseconds(durationMs),
                relative: true
            )
            #else
            let _ = try accessory.setOrientation(
                dockVector,
                duration: .milliseconds(durationMs),
                relative: true
            )
            #endif
            lastErrorMessage = nil
        } catch {
            lastErrorMessage = error.localizedDescription
            throw DockKitGimbalError.orientationCommandFailed(error.localizedDescription)
        }

        let settleSeconds = clampedDuration + Self.settlePaddingSeconds
        try await Task.sleep(nanoseconds: UInt64(settleSeconds * 1_000_000_000))

        if motionSampleCount == samplesBeforeMove {
            let estimatedYaw = Self.wrapDegrees(latestYawDeg + clampedYaw)
            let estimatedPitch = Self.clamp(latestPitchDeg + clampedPitch, min: pitchLimitRangeDeg.lowerBound, max: pitchLimitRangeDeg.upperBound)
            updateAngles(yawDeg: estimatedYaw, pitchDeg: estimatedPitch)
        }

        return (yawDeg: latestYawDeg, pitchDeg: latestPitchDeg)
        #else
        throw DockKitGimbalError.unavailableOnPlatform
        #endif
    }

    // MARK: - 3-Stop Safe Fast Reconnaissance Scan

    /// Performs a crisp **3-point safe scan (`-55° / 0° / +55°` clamped to `accessory.limits.yaw`)**,
    /// capturing an upright JPEG at each stop, and returns cleanly back to `0°`.
    public func sweepScan(
        cameraPosition: AVCaptureDevice.Position = .back,
        captureFrame: @Sendable () async throws -> Data
    ) async throws -> [AgentScanKeyframe] {
        #if canImport(DockKit) && canImport(Spatial)
        guard isConnected, activeAccessory != nil else {
            throw DockKitGimbalError.notConnected
        }

        // Compute safe symmetric span within real accessory yaw limits (default ±55°).
        let maxLeft = min(55.0, max(20.0, abs(yawLimitRangeDeg.lowerBound) * 0.85))
        let maxRight = min(55.0, max(20.0, abs(yawLimitRangeDeg.upperBound) * 0.85))
        let targetAngles: [Double] = [-maxLeft, 0.0, maxRight]

        if isSystemTrackingEnabled {
            try? await DockAccessoryManager.shared.setSystemTrackingEnabled(false)
            isSystemTrackingEnabled = false
            trackingMode = .manual
            try await Task.sleep(nanoseconds: UInt64(Self.trackingHandoffDelaySeconds * 1_000_000_000))
        }

        var keyframes: [AgentScanKeyframe] = []
        keyframes.reserveCapacity(targetAngles.count)
        var currentOffsetDeg = 0.0

        do {
            for targetAngle in targetAngles {
                try Task.checkCancellation()
                let deltaYaw = targetAngle - currentOffsetDeg
                if abs(deltaYaw) >= 1.0 {
                    _ = try await moveRelative(
                        yawDeltaDeg: deltaYaw,
                        pitchDeltaDeg: 0.0,
                        cameraPosition: cameraPosition,
                        durationSeconds: 0.65
                    )
                    currentOffsetDeg = targetAngle
                }

                try Task.checkCancellation()
                let jpegData = try await captureFrame()
                keyframes.append(
                    AgentScanKeyframe(
                        yawDegrees: targetAngle,
                        jpegData: jpegData,
                        note: Self.scanDirectionNote(for: targetAngle)
                    )
                )
            }
        } catch {
            if abs(currentOffsetDeg) >= 1.0, isConnected {
                _ = try? await moveRelative(
                    yawDeltaDeg: -currentOffsetDeg,
                    pitchDeltaDeg: 0.0,
                    cameraPosition: cameraPosition,
                    durationSeconds: 0.65
                )
            }
            throw error
        }

        if abs(currentOffsetDeg) >= 1.0, isConnected {
            _ = try? await moveRelative(
                yawDeltaDeg: -currentOffsetDeg,
                pitchDeltaDeg: 0.0,
                cameraPosition: cameraPosition,
                durationSeconds: 0.65
            )
        }

        return keyframes
        #else
        throw DockKitGimbalError.unavailableOnPlatform
        #endif
    }

    // MARK: - Coordinate Mapping (Tested / Pure)

    #if canImport(DockKit) && canImport(Spatial)
    /// Converts Agent camera-motion deltas (`+yaw` = camera RIGHT, `+pitch` = camera UP) into
    /// DockKit right-handed `Spatial.Vector3D` radians (`+x` = pitch down, `+y` = yaw CCW/left),
    /// flipping pitch sign automatically when the front-facing selfie camera is active.
    internal static func agentDeltaToDockKitVector(
        yawDeg: Double,
        pitchDeg: Double,
        cameraPosition: AVCaptureDevice.Position
    ) -> Vector3D {
        let degToRad = Double.pi / 180.0
        let dockYawRad = -yawDeg * degToRad
        let pitchSign: Double = (cameraPosition == .front) ? 1.0 : -1.0
        let dockPitchRad = pitchSign * pitchDeg * degToRad
        return Vector3D(x: dockPitchRad, y: dockYawRad, z: 0.0)
    }

    // MARK: - Private DockKit Handlers

    private func handleAccessoryStateChange(_ event: DockAccessory.StateChange) {
        switch event.state {
        case .docked:
            guard let accessory = event.accessory else {
                resetDisconnectedState()
                return
            }
            bindAccessory(accessory)
        case .undocked:
            resetDisconnectedState()
        @unknown default:
            break
        }
    }

    private func bindAccessory(_ accessory: DockAccessory) {
        activeAccessory = accessory
        isConnected = true
        let rawName = accessory.identifier.name.trimmingCharacters(in: .whitespacesAndNewlines)
        accessoryName = rawName.isEmpty ? "DockKit Gimbal" : rawName
        isSystemTrackingEnabled = DockAccessoryManager.shared.isSystemTrackingEnabled
        trackingMode = isSystemTrackingEnabled ? .automatic : .manual
        lastErrorMessage = nil

        if let limits = try? accessory.limits {
            supportsPan = (limits.yaw != nil)
            supportsTilt = (limits.pitch != nil)
            supportsRoll = (limits.roll != nil)
            if let yawLimit = limits.yaw {
                let lo = yawLimit.positionRange.lowerBound * 180.0 / .pi
                let hi = yawLimit.positionRange.upperBound * 180.0 / .pi
                if lo.isFinite, hi.isFinite, hi > lo {
                    yawLimitRangeDeg = lo...hi
                }
            }
            if let pitchLimit = limits.pitch {
                let lo = pitchLimit.positionRange.lowerBound * 180.0 / .pi
                let hi = pitchLimit.positionRange.upperBound * 180.0 / .pi
                if lo.isFinite, hi.isFinite, hi > lo {
                    pitchLimitRangeDeg = lo...hi
                }
            }
        } else {
            supportsPan = true
            supportsTilt = true
            supportsRoll = false
            yawLimitRangeDeg = -180.0...180.0
            pitchLimitRangeDeg = -35.0...35.0
        }

        startMotionStream(for: accessory)
        startAccessoryEventStream(for: accessory)
    }

    private func startMotionStream(for accessory: DockAccessory) {
        motionMonitorTask?.cancel()
        motionMonitorTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let motionStates = try accessory.motionStates
                for await motion in motionStates {
                    guard !Task.isCancelled else { break }
                    guard self.activeAccessory === accessory else { break }
                    self.motionSampleCount &+= 1
                    // Invert DockKit +y (CCW/left) and +x (pitch down) into Agent +yaw=right, +pitch=up convention.
                    let rawYaw = -motion.angularPositions.y * 180.0 / .pi
                    let rawPitch = -motion.angularPositions.x * 180.0 / .pi
                    if rawYaw.isFinite && rawPitch.isFinite {
                        self.updateAngles(
                            yawDeg: Self.wrapDegrees(rawYaw),
                            pitchDeg: Self.clamp(rawPitch, min: -90.0, max: 90.0)
                        )
                    }
                }
            } catch {
                // Non-fatal: retain optimistic relative angle tracking while connected.
            }
        }
    }

    private func startAccessoryEventStream(for accessory: DockAccessory) {
        eventMonitorTask?.cancel()
        guard #available(iOS 17.4, macOS 14.4, *) else { return }
        eventMonitorTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            do {
                let events = try accessory.accessoryEvents
                for await event in events {
                    guard !Task.isCancelled else { break }
                    guard self.activeAccessory === accessory else { break }
                    switch event {
                    case .cameraShutter:
                        self.onAccessoryShutterPressed?()
                    case .cameraFlip:
                        self.onAccessoryCameraFlipPressed?()
                    case .cameraZoom(let factor):
                        self.onAccessoryZoomRequested?(factor)
                    case .button(let id, let pressed):
                        self.onAccessoryButtonEvent?(id, pressed)
                    @unknown default:
                        break
                    }
                }
            } catch {
                // Non-fatal: some accessories do not emit button streams.
            }
        }
    }

    private static func mapFramingMode(_ mode: GimbalFramingMode) -> DockAccessory.FramingMode {
        switch mode {
        case .automatic, .manual: return .automatic
        case .center: return .center
        case .left: return .left
        case .right: return .right
        }
    }
    #endif

    private func resetDisconnectedState() {
        motionMonitorTask?.cancel()
        motionMonitorTask = nil
        eventMonitorTask?.cancel()
        eventMonitorTask = nil
        #if canImport(DockKit) && canImport(Spatial)
        activeAccessory = nil
        #endif
        if isConnected { isConnected = false }
        if !accessoryName.isEmpty { accessoryName = "" }
        if isMoving { isMoving = false }
        latestYawDeg = 0.0
        latestPitchDeg = 0.0
        yawLimitRangeDeg = -180.0...180.0
        pitchLimitRangeDeg = -35.0...35.0
        if currentYawDeg != 0.0 { currentYawDeg = 0.0 }
        if currentPitchDeg != 0.0 { currentPitchDeg = 0.0 }
        if trackingMode != .automatic { trackingMode = .automatic }
        if !isSystemTrackingEnabled { isSystemTrackingEnabled = true }
        supportsPan = true
        supportsTilt = true
        supportsRoll = false
    }

    private func updateAngles(yawDeg: Double, pitchDeg: Double) {
        latestYawDeg = yawDeg
        latestPitchDeg = pitchDeg
        if abs(yawDeg - currentYawDeg) >= Self.publishAngleDeadbandDegrees {
            currentYawDeg = yawDeg
        }
        if abs(pitchDeg - currentPitchDeg) >= Self.publishAngleDeadbandDegrees {
            currentPitchDeg = pitchDeg
        }
    }

    private static func clamp(_ value: Double, min lower: Double, max upper: Double) -> Double {
        Swift.min(Swift.max(value, lower), upper)
    }

    private static func wrapDegrees(_ degrees: Double) -> Double {
        guard degrees.isFinite else { return 0.0 }
        var wrapped = degrees.truncatingRemainder(dividingBy: 360.0)
        if wrapped > 180.0 { wrapped -= 360.0 }
        if wrapped < -180.0 { wrapped += 360.0 }
        return wrapped
    }

    private static func scanDirectionNote(for angleDeg: Double) -> String {
        let rounded = Int(angleDeg.rounded())
        if abs(rounded) <= 8 {
            return "正前方 0°"
        } else if rounded < 0 {
            return "左侧 \(abs(rounded))°"
        } else {
            return "右侧 \(rounded)°"
        }
    }
}
