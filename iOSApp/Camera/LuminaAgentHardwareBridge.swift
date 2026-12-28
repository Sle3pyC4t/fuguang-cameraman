import AVFoundation
import CoreGraphics
@preconcurrency import CoreImage
import Foundation
import LuminaCore
import Vision

/// Embodied iOS hardware bridge connecting `LuminaCore.LuminaAgentRuntime` to `CameraEngine`,
/// `DockKitGimbalController` (Insta360 Flow 2 Pro), `LuminaVoiceDirector`, `MotionGuidanceTracker`,
/// and `PhotoExportActor`.
///
/// Key production invariants (V4.0):
/// - **3-Role Physical Awareness**: Automatically distinguishes `.soloGimbal`, `.soloPropped` (gyro-quiet
///   stationary phone — NEVER commands moving/waving the phone!), and `.handheldPhotographer`.
/// - **Zero Dead Air**: Runs `whileActingSpeech` concurrently with gimbal/optical motion, fires shutter
///   `0ms` after countdown `"1"` (with Rear LED Torch visual pulses in Blind Rear 48MP mode, forced OFF
///   `150ms` before exposure), and speaks a crisp local comfort cue right after capture.
/// - **Anti-OOM & Thermal Guard**: Forces HEIF-only on `.candidMotion` / `.burstBest` 3-frame bursts, picks
///   the sharpest open-eye frame via on-device Vision + edge sharpness, releases unused frames immediately,
///   and throttles preview to `30fps` (or `15fps` in Blind Rear / `.serious` thermal state).
/// - **Strict Concurrency**: `@MainActor` isolation satisfies `AgentHardwareBridge: Sendable` with zero
///   `@unchecked Sendable` hacks; heavy image encoding and Vision sharpness scoring run in `Task.detached`.
@MainActor
public final class LuminaAgentHardwareBridge: AgentHardwareBridge {

    // MARK: - Dependencies

    public let cameraEngine: CameraEngine
    public let dockKit: DockKitGimbalController
    public let voiceDirector: LuminaVoiceDirector
    public let motionTracker: MotionGuidanceTracker
    public let photoExporter: PhotoExportActor
    public let persistenceStore: LuminaPersistenceStore?

    // MARK: - Studio Configuration & UI Callbacks

    /// Optional explicit role selected in the Studio idle screen (`拍我自己` / `帮别人拍`); when `nil`,
    /// inferred dynamically from `dockKit.isConnected` and `motionTracker.isStationaryPropped`.
    public var roleOverride: ShootingRole?

    /// Private-studio loudspeaker vs public-space quiet/earbuds directing policy.
    public var environmentPolicy: EnvironmentPolicy = .privateStudio {
        didSet {
            voiceDirector.environmentPolicy = environmentPolicy
        }
    }

    /// Invoked on `@MainActor` whenever the Agent session snapshot or transient countdown/arrow/light state updates.
    public var onSnapshot: (@MainActor @Sendable (AgentSessionSnapshot) -> Void)?

    /// Optional callback invoked after each captured shot is persisted to Photos.
    public var onPhotoPersisted: (@MainActor @Sendable (CapturedAgentShot) -> Void)?

    // MARK: - Private State

    private var latestSnapshot: AgentSessionSnapshot = .idle()
    private var interruptGeneration: UInt64 = 0
    private var activeStudioLightMode: StudioLightMode = .off
    private var activeStudioLightWarmth: StudioLightWarmth = .warm
    private var activeStudioLightIntensity: Double = 0.0
    private var isStudioActive: Bool = false

    private static let readinessKeywords: [String] = [
        "好了", "可以了", "可以", "开始", "搞定", "站好了", "关好了", "行了", "来吧", "拍吧", "ready", "ok"
    ]

    // MARK: - Init

    public init(
        cameraEngine: CameraEngine,
        dockKit: DockKitGimbalController,
        voiceDirector: LuminaVoiceDirector,
        motionTracker: MotionGuidanceTracker,
        photoExporter: PhotoExportActor = .shared,
        persistenceStore: LuminaPersistenceStore? = nil
    ) {
        self.cameraEngine = cameraEngine
        self.dockKit = dockKit
        self.voiceDirector = voiceDirector
        self.motionTracker = motionTracker
        self.photoExporter = photoExporter
        self.persistenceStore = persistenceStore
        self.voiceDirector.environmentPolicy = environmentPolicy
    }

    // MARK: - Studio Session Lifecycle Helpers (Called by AgentStudioViewModel / ViewfinderScreen)

    /// Activates Studio audio, 30/15fps thermal profile, and ensures `MotionGuidanceTracker` is streaming.
    public func enterStudioSession() {
        isStudioActive = true
        voiceDirector.environmentPolicy = environmentPolicy
        voiceDirector.activateStudioAudioSession()
        motionTracker.setAutoSteadyPaused(true)
        refreshThermalProfileForCurrentLens()
    }

    /// Tears down Studio audio, turns off physical studio fill lights, and restores 60fps Viewfinder cadence.
    public func exitStudioSession() async {
        isStudioActive = false
        interruptGeneration &+= 1
        voiceDirector.deactivateStudioAudioSession()
        _ = await cameraEngine.setRearTorchLevel(0.0)
        activeStudioLightMode = .off
        activeStudioLightIntensity = 0.0
        cameraEngine.setStudioPowerProfile(fps: 60)
        motionTracker.setAutoSteadyPaused(false)
    }

    /// Adjusts Metal preview FPS (`15fps` for Blind Rear 48MP solo mode or `.serious` thermal, `30fps` otherwise).
    public func refreshThermalProfileForCurrentLens() {
        guard isStudioActive else { return }
        let isRear = (cameraEngine.cameraPosition == .back)
        let role = resolvedShootingRole()
        let isBlindRear = isRear && (role == .soloGimbal || role == .soloPropped)
        cameraEngine.setStudioPowerProfile(fps: isBlindRear ? 15 : 30)
    }

    /// Safely handles explicit user-initiated camera flip (UI button or Flow 2 Pro handle flip button),
    /// resetting studio fill light, updating thermal profile, and resyncing DockKit tracking.
    public func flipCameraForUser() async {
        let target: AVCaptureDevice.Position = (cameraEngine.cameraPosition == .back) ? .front : .back
        activeStudioLightMode = .off
        activeStudioLightIntensity = 0.0
        await cameraEngine.switchCamera(to: target)
        motionTracker.isFrontCamera = (target == .front)
        refreshThermalProfileForCurrentLens()
        await dockKit.resyncSystemTrackingAfterCameraSwap()
    }

    // MARK: - AgentHardwareBridge: Context & Observation

    public func currentShootingContext() async -> (
        actuator: ActuatorMode,
        role: ShootingRole,
        policy: EnvironmentPolicy,
        isRearCamera: Bool
    ) {
        let actuator = currentActuatorSnapshot()
        let role = resolvedShootingRole(actuator: actuator)
        let isRear = (cameraEngine.cameraPosition == .back)
        return (actuator, role, environmentPolicy, isRear)
    }

    public func currentTelemetryAndCapabilities() async -> (CameraTelemetry, CameraCapabilityProfile) {
        (cameraEngine.telemetry, cameraEngine.capabilities)
    }

    public func observeScene(highRes: Bool) async throws -> (
        jpegData: Data,
        telemetry: CameraTelemetry,
        actuator: ActuatorMode
    ) {
        let preset: ImageEncodingPreset = highRes ? .darkroom : .viewfinder
        let encoded = try await cameraEngine.captureCurrentPreviewForAI(preset: preset)
        let actuator = currentActuatorSnapshot()
        return (encoded.jpegData, cameraEngine.telemetry, actuator)
    }

    // MARK: - AgentHardwareBridge: Reconnaissance Scan

    public func scanEnvironment(whileActingSpeech: String?) async throws -> [AgentScanKeyframe] {
        let actuator = currentActuatorSnapshot()
        let role = resolvedShootingRole(actuator: actuator)

        // Public spaces: strictly forbid 360° scanning strangers — return current frame cleanly.
        if environmentPolicy == .publicSpace {
            let current = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
            return [AgentScanKeyframe(yawDegrees: 0.0, jpegData: current.jpegData, note: "公共场合未大范围扫视，仅返回当前视角")]
        }

        // 1. Flow 2 Pro motorized 3-point safe scan (-55° / 0° / +55°) with concurrent announcement.
        if dockKit.isConnected {
            let announcement = trimmedOrDefault(whileActingSpeech, default: "别慌，我转下镜头看看哪边光线最好。")
            emitTransientSnapshot { snapshot in
                snapshot.phase = .scanning
                snapshot.latestSubtitle = announcement
            }
            voiceDirector.speakWhileActing(announcement)
            let cameraPos = cameraEngine.cameraPosition
            let frames = try await dockKit.sweepScan(cameraPosition: cameraPos) { [cameraEngine] in
                let encoded = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
                return encoded.jpegData
            }
            await voiceDirector.awaitOngoingSpeech()
            return frames
        }

        // 2. Stationary propped phone: NEVER ask user to pick up and wave a propped phone!
        if role == .soloPropped {
            let current = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
            return [AgentScanKeyframe(yawDegrees: 0.0, jpegData: current.jpegData, note: "固定自拍模式手机不可挥动，仅返回当前视角")]
        }

        // 3. Handheld human photographer: guided 3-frame slow pan (>= 28° steps, 8s cap).
        let speech = trimmedOrDefault(whileActingSpeech, default: "端稳手机从左往右慢扫半圈，让我看看这边的光线和背景。")
        let generation = interruptGeneration
        emitTransientSnapshot { snapshot in
            snapshot.phase = .scanning
            snapshot.latestSubtitle = speech
            snapshot.humanMoveDirection = .right
            snapshot.humanMoveHint = "从左往右慢扫半圈"
        }
        defer {
            emitTransientSnapshot { snapshot in
                snapshot.humanMoveDirection = nil
                snapshot.humanMoveHint = nil
            }
        }

        _ = await voiceDirector.speak(speech)
        guard generation == interruptGeneration, !Task.isCancelled else {
            let fallback = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
            return [AgentScanKeyframe(yawDegrees: 0.0, jpegData: fallback.jpegData, note: "扫视已打断")]
        }

        var keyframes: [AgentScanKeyframe] = []
        let startAttitude = motionTracker.currentAttitudeSnapshot()
        let startYaw = startAttitude?.yawDegrees ?? 0.0
        var lastCapturedYaw = startYaw

        if let first = try? await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder) {
            keyframes.append(AgentScanKeyframe(yawDegrees: 0.0, jpegData: first.jpegData, note: "起始角度 0°"))
        }

        let startedAt = ProcessInfo.processInfo.systemUptime
        while keyframes.count < 3 {
            try? await Task.sleep(nanoseconds: 120_000_000)
            if generation != interruptGeneration || Task.isCancelled { break }
            if (ProcessInfo.processInfo.systemUptime - startedAt) >= 8.0 { break }

            guard let currentAttitude = motionTracker.currentAttitudeSnapshot() else { continue }
            let deltaFromLast = abs(MotionMath.shortestAngleDeltaDegrees(from: lastCapturedYaw, to: currentAttitude.yawDegrees))
            if deltaFromLast >= 28.0 {
                let relativeYaw = MotionMath.shortestAngleDeltaDegrees(from: startYaw, to: currentAttitude.yawDegrees)
                if let frame = try? await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder) {
                    keyframes.append(
                        AgentScanKeyframe(
                            yawDegrees: relativeYaw,
                            jpegData: frame.jpegData,
                            note: "手持扫视 \(Int(relativeYaw.rounded()))°"
                        )
                    )
                    lastCapturedYaw = currentAttitude.yawDegrees
                    LuminaHapticsEngine.shared.playFilmRollDetent()
                }
            }
        }

        if keyframes.isEmpty {
            let fallback = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
            keyframes.append(AgentScanKeyframe(yawDegrees: 0.0, jpegData: fallback.jpegData, note: "当前画面"))
        }
        return keyframes
    }

    // MARK: - AgentHardwareBridge: Camera Positioning

    public func moveCamera(
        yawDeltaDeg: Double,
        pitchDeltaDeg: Double,
        whileActingSpeech: String?
    ) async throws -> AgentMoveResult {
        let safeYaw = yawDeltaDeg.isFinite ? yawDeltaDeg : 0.0
        let safePitch = pitchDeltaDeg.isFinite ? pitchDeltaDeg : 0.0
        let actuator = currentActuatorSnapshot()
        let role = resolvedShootingRole(actuator: actuator)

        // 1. Flow 2 Pro motorized move with concurrent announcement.
        if dockKit.isConnected {
            let speech = whileActingSpeech?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            emitTransientSnapshot { snapshot in
                snapshot.phase = .movingCamera
                if !speech.isEmpty { snapshot.latestSubtitle = speech }
            }
            if !speech.isEmpty {
                voiceDirector.speakWhileActing(speech)
            }
            let settled = try await dockKit.moveRelative(
                yawDeltaDeg: safeYaw,
                pitchDeltaDeg: safePitch,
                cameraPosition: cameraEngine.cameraPosition,
                durationSeconds: 0.7
            )
            await voiceDirector.awaitOngoingSpeech()
            let frame = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
            return AgentMoveResult(
                movedByGimbal: true,
                actualYawDeg: settled.yawDeg,
                actualPitchDeg: settled.pitchDeg,
                jpegData: frame.jpegData,
                note: "电动云台已调至 yaw \(Int(settled.yawDeg.rounded()))° / pitch \(Int(settled.pitchDeg.rounded()))°"
            )
        }

        // 2. Stationary propped phone: NEVER ask user to move propped phone or display handheld arrows!
        if role == .soloPropped {
            if let speech = whileActingSpeech?.trimmingCharacters(in: .whitespacesAndNewlines), !speech.isEmpty {
                emitTransientSnapshot { snapshot in snapshot.latestSubtitle = speech }
                _ = await voiceDirector.speak(speech)
            }
            let frame = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
            return AgentMoveResult(
                movedByGimbal: false,
                actualYawDeg: 0.0,
                actualPitchDeg: 0.0,
                jpegData: frame.jpegData,
                note: "固定自拍模式不可移动手机；已返回当前画面，请改为引导人移动站位或调节焦段。"
            )
        }

        // 3. Handheld human photographer: on-screen arrow + voice cue + gyro settle detection.
        let direction = Self.framingDirection(yawDeltaDeg: safeYaw, pitchDeltaDeg: safePitch)
        let spokenHint = trimmedOrDefault(whileActingSpeech, default: Self.defaultMoveCue(for: direction))
        let startAttitude = motionTracker.currentAttitudeSnapshot()
        let generation = interruptGeneration

        emitTransientSnapshot { snapshot in
            snapshot.phase = .movingCamera
            snapshot.latestSubtitle = spokenHint
            snapshot.humanMoveDirection = (direction == .holdStill) ? nil : direction
            snapshot.humanMoveHint = spokenHint
        }
        defer {
            emitTransientSnapshot { snapshot in
                snapshot.humanMoveDirection = nil
                snapshot.humanMoveHint = nil
            }
        }

        _ = await voiceDirector.speak(spokenHint)

        var reachedTarget = false
        if generation == interruptGeneration, !Task.isCancelled, direction != .holdStill, let start = startAttitude {
            let startedAt = ProcessInfo.processInfo.systemUptime
            var previous = start
            var steadyTicks = 0

            while (ProcessInfo.processInfo.systemUptime - startedAt) < 6.5 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if generation != interruptGeneration || Task.isCancelled { break }
                guard let current = motionTracker.currentAttitudeSnapshot() else { continue }

                let movedYaw = MotionMath.shortestAngleDeltaDegrees(from: start.yawDegrees, to: current.yawDegrees)
                let movedPitch = current.pitchDegrees - start.pitchDegrees
                let yawErr = abs(safeYaw - movedYaw)
                let pitchErr = abs(safePitch - movedPitch)
                let step = max(
                    abs(MotionMath.shortestAngleDeltaDegrees(from: previous.yawDegrees, to: current.yawDegrees)),
                    abs(current.pitchDegrees - previous.pitchDegrees)
                )
                previous = current

                let yawDone = abs(safeYaw) < 4.0 || yawErr <= max(6.0, abs(safeYaw) * 0.30)
                let pitchDone = abs(safePitch) < 4.0 || pitchErr <= max(5.0, abs(safePitch) * 0.30)
                let movedNoticeably = max(abs(movedYaw), abs(movedPitch)) >= 8.0

                if step < 1.8 && ((yawDone && pitchDone) || movedNoticeably) {
                    steadyTicks += 1
                    let requiredTicks = (yawDone && pitchDone) ? 4 : 6
                    if steadyTicks >= requiredTicks {
                        reachedTarget = true
                        LuminaHapticsEngine.shared.playHorizonZeroDetent()
                        break
                    }
                } else {
                    steadyTicks = 0
                }
            }
        }

        let endAttitude = motionTracker.currentAttitudeSnapshot()
        let actualYaw: Double
        let actualPitch: Double
        if let start = startAttitude, let end = endAttitude {
            actualYaw = MotionMath.shortestAngleDeltaDegrees(from: start.yawDegrees, to: end.yawDegrees)
            actualPitch = end.pitchDegrees - start.pitchDegrees
        } else {
            actualYaw = 0.0
            actualPitch = 0.0
        }

        let frame = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
        let note = reachedTarget
            ? "手持机位已稳住（Δyaw \(Int(actualYaw.rounded()))° / Δpitch \(Int(actualPitch.rounded()))°）"
            : "已采集最新手持视角（Δyaw \(Int(actualYaw.rounded()))° / Δpitch \(Int(actualPitch.rounded()))°）"
        return AgentMoveResult(
            movedByGimbal: false,
            actualYawDeg: actualYaw,
            actualPitchDeg: actualPitch,
            jpegData: frame.jpegData,
            note: note
        )
    }

    // MARK: - AgentHardwareBridge: Combined Camera Optics & Tracking

    public func configureCamera(
        zoomFactor: Double?,
        evBias: Double?,
        wbKelvin: Double?,
        opticalIntent: OpticalIntent?,
        filmLUTID: String?,
        aspectRatio: String?,
        trackingEnabled: Bool?,
        framingMode: GimbalFramingMode?
    ) async throws -> String {
        var appliedNotes: [String] = []

        // 1. Live aspect ratio (`4:3`, `16:9`, `1:1`).
        if let rawAspect = aspectRatio?.trimmingCharacters(in: .whitespacesAndNewlines), !rawAspect.isEmpty {
            let parsedRatio: CaptureAspectRatio?
            switch rawAspect {
            case "16:9", "9:16": parsedRatio = .ratio16x9
            case "1:1": parsedRatio = .ratio1x1
            case "4:3", "3:4": parsedRatio = .ratio4x3
            default: parsedRatio = nil
            }
            if let ratio = parsedRatio {
                cameraEngine.setCaptureAspectRatio(ratio)
                appliedNotes.append("画幅 \(ratio.rawValue)")
            }
        }

        // 2. Optical zoom / EV / WB / aperture intent (never silently flips front <-> rear!).
        if zoomFactor != nil || evBias != nil || wbKelvin != nil || opticalIntent != nil {
            let clampedZoom = zoomFactor.map { cameraEngine.capabilities.clampedZoomFactor($0) }
            let clampedEV = evBias.map { Float(min(max($0.isFinite ? $0 : 0.0, -3.0), 3.0)) }
            let clampedWB = wbKelvin.map { Float(min(max($0.isFinite ? $0 : 5500.0, 2500.0), 9000.0)) }

            let command = HardwareControlCommand(
                mode: .autoWithBias,
                zoomFactor: clampedZoom,
                evBias: clampedEV,
                whiteBalanceKelvin: clampedWB,
                opticalIntent: opticalIntent
            )
            let plan = await cameraEngine.apply(
                hardwareCommand: command,
                allowZoomOverride: clampedZoom != nil
            )
            if let z = plan.zoomFactor {
                appliedNotes.append(String(format: "变焦 %.1fx", z))
            }
            if let ev = plan.resolvedEVBias, abs(ev) > 0.01 {
                appliedNotes.append(String(format: "曝光 %+.1fEV", ev))
            }
            if let wb = plan.whiteBalance {
                appliedNotes.append("色温 \(Int(wb.kelvin.rounded()))K")
            }
            if let intent = opticalIntent {
                appliedNotes.append("光圈风格 \(intent.rawValue)")
            }
        }

        // 3. 3D Film LUT with smooth 0.45s optical develop morph (accepts "" / "none" / "original" as reset).
        if let rawLUT = filmLUTID?.trimmingCharacters(in: .whitespacesAndNewlines) {
            if let lutNote = applyFilmLUT(idOrName: rawLUT) {
                appliedNotes.append(lutNote)
            }
        }

        // 4. DockKit native 60fps subject tracking & framing mode.
        if trackingEnabled != nil || framingMode != nil {
            if dockKit.isConnected {
                let targetMode = framingMode ?? dockKit.trackingMode
                let targetEnabled = trackingEnabled ?? (targetMode != .manual)
                try await dockKit.setSystemTracking(enabled: targetEnabled, framingMode: targetMode)
                let label = (targetEnabled && targetMode != .manual)
                    ? "云台跟随 \(targetMode.displayLabel)"
                    : "云台手动模式"
                appliedNotes.append(label)
            } else {
                appliedNotes.append("未连云台（跳过机械跟随）")
            }
        }

        return appliedNotes.isEmpty ? "镜头参数保持不变。" : "已应用：\(appliedNotes.joined(separator: "，"))。"
    }

    // MARK: - AgentHardwareBridge: Physical Studio Fill Light

    public func controlStudioLight(
        mode: StudioLightMode,
        warmth: StudioLightWarmth,
        intensity: Double
    ) async throws -> String {
        let clampedIntensity = intensity.isFinite ? min(max(intensity, 0.0), 1.0) : 0.0

        switch mode {
        case .off:
            _ = await cameraEngine.setRearTorchLevel(0.0)
            activeStudioLightMode = .off
            activeStudioLightIntensity = 0.0
            syncStudioLightSnapshot()
            return "已关闭手机补光灯。"

        case .screenRing:
            _ = await cameraEngine.setRearTorchLevel(0.0)
            let effective = max(clampedIntensity, 0.25)
            activeStudioLightMode = .screenRing
            activeStudioLightWarmth = warmth
            activeStudioLightIntensity = effective
            syncStudioLightSnapshot()
            return "已点亮屏幕柔光环（\(warmth.rawValue)，亮度 \(Int((effective * 100).rounded()))%）。"

        case .rearTorch:
            guard cameraEngine.cameraPosition == .back else {
                // Gracefully upgrade to front screen softbox ring when front camera is active!
                let effective = max(clampedIntensity, 0.45)
                activeStudioLightMode = .screenRing
                activeStudioLightWarmth = warmth
                activeStudioLightIntensity = effective
                syncStudioLightSnapshot()
                return "当前为前置镜头，已改为点亮屏幕柔光环补光（亮度 \(Int((effective * 100).rounded()))%）。"
            }
            let torchLevel = Float(0.15 + (0.40 * clampedIntensity))
            let ok = await cameraEngine.setRearTorchLevel(torchLevel)
            activeStudioLightMode = ok ? .rearTorch : .off
            activeStudioLightWarmth = warmth
            activeStudioLightIntensity = ok ? clampedIntensity : 0.0
            syncStudioLightSnapshot()
            return ok
                ? "已开启后置柔光补光灯（亮度 \(Int((clampedIntensity * 100).rounded()))%）。"
                : "当前设备无法开启后置补光灯。"
        }
    }

    // MARK: - AgentHardwareBridge: Speak, Listen & Dual-Trigger Wait

    public func speakAndDirect(
        speech: String,
        expectReply: Bool,
        waitForReady: Bool,
        maxWaitSeconds: Double
    ) async throws -> AgentSpeakResult {
        let generation = interruptGeneration
        let trimmed = speech.trimmingCharacters(in: .whitespacesAndNewlines)

        if !trimmed.isEmpty {
            emitTransientSnapshot { snapshot in
                snapshot.phase = .speaking
                snapshot.latestSubtitle = trimmed
            }
            let finished = await voiceDirector.speak(trimmed)
            guard finished, generation == interruptGeneration, !Task.isCancelled else {
                return AgentSpeakResult(heardReply: nil, interrupted: true, timedOut: false)
            }
        }

        // Dual-trigger wait: parallel verbal readiness ("好了/可以了/开始") + scene-change-and-settle (1.2s), capped at 10s.
        if waitForReady {
            return await runDualTriggerWaitForReady(
                maxWaitSeconds: min(max(maxWaitSeconds.isFinite ? maxWaitSeconds : 8.0, 2.0), 10.0),
                generation: generation
            )
        }

        if expectReply {
            emitTransientSnapshot { snapshot in
                snapshot.phase = .listening
            }
            let listenSeconds = min(max(maxWaitSeconds.isFinite && maxWaitSeconds > 0 ? maxWaitSeconds : 12.0, 3.0), 25.0)
            let reply = await voiceDirector.listenForReply(
                maxSeconds: listenSeconds,
                silenceEndpointSeconds: 1.4,
                playChime: true
            )
            return AgentSpeakResult(
                heardReply: reply.text,
                interrupted: reply.interrupted || generation != interruptGeneration,
                timedOut: reply.timedOut
            )
        }

        return AgentSpeakResult(heardReply: nil, interrupted: false, timedOut: false)
    }

    // MARK: - AgentHardwareBridge: Atomic Capture + Candid Anti-OOM Burst

    public func captureShot(
        planShotID: String?,
        preSpeech: String?,
        countdownFrom: Int,
        style: AgentCaptureStyle,
        saveRAW: Bool
    ) async throws -> AgentCaptureOutcome {
        let generation = interruptGeneration
        let isBlindRear = (cameraEngine.cameraPosition == .back) && (resolvedShootingRole() != .handheldPhotographer)

        emitTransientSnapshot { snapshot in
            snapshot.phase = .capturing
            if let line = preSpeech?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty {
                snapshot.latestSubtitle = line
            }
        }
        defer {
            emitTransientSnapshot { snapshot in
                snapshot.activeCountdown = nil
            }
        }

        // 1. Optional pre-capture cue spoken right before the countdown.
        if let line = preSpeech?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty {
            let spoke = await voiceDirector.speak(line)
            if !spoke || generation != interruptGeneration || Task.isCancelled {
                throw CancellationError()
            }
        }

        // 2. Atomic rhythmic countdown (0ms handoff straight into physical shutter after "1"!).
        let clampedCountdown = min(max(countdownFrom, 0), 5)
        let savedTorchLevel: Float = (activeStudioLightMode == .rearTorch)
            ? Float(0.15 + (0.40 * activeStudioLightIntensity))
            : 0.0
        let shouldPulseRearBeacon = isBlindRear && (activeStudioLightMode != .rearTorch)
        var activePulseTask: Task<Void, Never>?

        if clampedCountdown > 0 {
            for tick in stride(from: clampedCountdown, through: 1, by: -1) {
                guard generation == interruptGeneration, !Task.isCancelled else {
                    activePulseTask?.cancel()
                    throw CancellationError()
                }
                emitTransientSnapshot { snapshot in
                    snapshot.phase = .capturing
                    snapshot.activeCountdown = tick
                }

                // In Blind Rear 48MP mode (when continuous rear fill light isn't active), pulse the rear LED Torch visually.
                if shouldPulseRearBeacon {
                    activePulseTask?.cancel()
                    let pulseCount = (tick == 1) ? 2 : 1
                    activePulseTask = Task { @MainActor [weak self] in
                        guard let self = self else { return }
                        for i in 0..<pulseCount {
                            if Task.isCancelled { break }
                            await self.cameraEngine.flashRearTorchPulse(durationMs: 50, level: 0.35)
                            if i + 1 < pulseCount && !Task.isCancelled {
                                try? await Task.sleep(nanoseconds: 70_000_000)
                            }
                        }
                    }
                }

                let spoke = await voiceDirector.speak("\(tick)")
                guard spoke, generation == interruptGeneration, !Task.isCancelled else {
                    activePulseTask?.cancel()
                    throw CancellationError()
                }

                if tick > 1 {
                    try? await Task.sleep(nanoseconds: 180_000_000)
                }
            }

            // Guarantee any in-flight Torch pulse finishes and Torch stays OFF 150ms before exposure (zero color cast!).
            if shouldPulseRearBeacon {
                activePulseTask?.cancel()
                await activePulseTask?.value
                activePulseTask = nil
                _ = await cameraEngine.setRearTorchLevel(0.0)
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            emitTransientSnapshot { snapshot in
                snapshot.activeCountdown = nil
            }
        }

        // 3. Fire physical shutter immediately (HEIF-only for multi-frame bursts to prevent 3x75MB ProRAW OOM!).
        let previousFormat = cameraEngine.captureFormat
        let desiredFormat: CapturePhotoFormat
        if style.isMultiFrameBurst {
            desiredFormat = .heif
        } else if saveRAW {
            desiredFormat = cameraEngine.capabilities.supportsProRAW ? .proRAW : .raw
        } else {
            desiredFormat = .heif
        }

        if desiredFormat != previousFormat {
            cameraEngine.setCaptureFormat(desiredFormat)
        }
        defer {
            if desiredFormat != previousFormat {
                cameraEngine.setCaptureFormat(previousFormat)
            }
            if savedTorchLevel > 0.01 {
                Task { @MainActor [weak self] in
                    _ = await self?.cameraEngine.setRearTorchLevel(savedTorchLevel)
                }
            }
        }

        let winningPhoto: CapturedPhoto
        if style.isMultiFrameBurst {
            let burstFrames = try await cameraEngine.captureBurst(count: 3, intervalSeconds: 0.16)
            if let best = await Self.selectBestCandidFrame(from: burstFrames) {
                winningPhoto = best
            } else {
                cameraEngine.clearBurstBuffer()
                throw CameraEngineError.previewFrameUnavailable
            }
            // Immediately drop all other burst frames from memory.
            cameraEngine.clearBurstBuffer()
        } else {
            winningPhoto = try await cameraEngine.capturePhoto()
        }

        // 4. Persist winner to Photos library (non-fatal if unauthorized so Agent can still inspect).
        let exportResult = try? await photoExporter.saveCapturedPhoto(winningPhoto)

        // 5. Render ONE upright graded 1024px CGImage off MainActor, then derive both:
        //    - 1024px inspectionJPEG (transient, sent once to DeepSeek)
        //    - <=240px lightweight thumbnailData (~10 KB, safe for @Published AgentSessionSnapshot)
        let (inspectionJPEG, thumbnailData) = try await encodeInspectionAndThumbnail(for: winningPhoto)

        // Immediately release heavy 48MP RAW/HEIF bytes from CameraEngine after PhotoKit persistence.
        cameraEngine.releaseRawDataForLastCapturedPhoto()

        let shot = CapturedAgentShot(
            shotID: winningPhoto.id.uuidString,
            planShotID: planShotID,
            phAssetLocalID: exportResult?.phAssetLocalID,
            capturedAt: winningPhoto.capturedAt,
            recipe: winningPhoto.appliedRecipe,
            verdictPassed: nil,
            verdictReason: nil,
            thumbnailData: thumbnailData
        )
        onPhotoPersisted?(shot)

        return AgentCaptureOutcome(shot: shot, inspectionJPEG: inspectionJPEG)
    }

    // MARK: - AgentHardwareBridge: Post-Shutter Comfort, Interrupt & Snapshot Forwarding

    public func playImmediatePostShutterComfort() async {
        voiceDirector.playShortComfortCue()
    }

    public func interruptSpeechAndWait() async {
        interruptGeneration &+= 1
        voiceDirector.interrupt()
    }

    public func onSnapshotUpdated(_ snapshot: AgentSessionSnapshot) async {
        var enriched = snapshot
        // Always reflect actual hardware studio light truth (e.g. front-camera .rearTorch -> .screenRing fallback).
        enriched.studioLightMode = activeStudioLightMode
        enriched.studioLightWarmth = activeStudioLightWarmth
        enriched.studioLightIntensity = activeStudioLightIntensity
        latestSnapshot = enriched
        onSnapshot?(enriched)
    }

    // MARK: - Private Dual-Trigger Wait For Ready

    private func runDualTriggerWaitForReady(
        maxWaitSeconds: Double,
        generation: UInt64
    ) async -> AgentSpeakResult {
        emitTransientSnapshot { snapshot in
            snapshot.phase = .waitingForUser
        }

        let baselineLuma = Double(cameraEngine.telemetry.meanLuma)
        let baselineAttitude = motionTracker.currentAttitudeSnapshot()
        let startedAt = ProcessInfo.processInfo.systemUptime

        // Acoustic guard before opening low-power verbal readiness mic.
        try? await Task.sleep(nanoseconds: 350_000_000)
        guard generation == interruptGeneration, !Task.isCancelled else {
            return AgentSpeakResult(interrupted: true, triggerReason: "interrupted")
        }

        let recognizer = voiceDirector.speechRecognizer
        recognizer.isStudioAudioSessionManaged = voiceDirector.isStudioSessionActive
        var micActive = false
        if (try? await recognizer.startListening()) != nil {
            micActive = recognizer.isListening
        }
        defer {
            if micActive && recognizer.isListening {
                recognizer.cancelListening()
            }
            voiceDirector.restoreSpeakerRouteAfterListening()
        }

        var lastSpeech = ""
        var lastSpeechChangeAt = startedAt
        var sceneChanged = false
        var lastSceneChangeAt = startedAt
        var lastLuma = baselineLuma
        var lastAttitude = baselineAttitude

        var triggerReason = "timeout"
        var heardReply: String?
        var wasInterrupted = false

        while true {
            try? await Task.sleep(nanoseconds: 200_000_000)
            let now = ProcessInfo.processInfo.systemUptime

            if generation != interruptGeneration || Task.isCancelled {
                wasInterrupted = true
                triggerReason = "interrupted"
                break
            }

            // A. Verbal readiness check ("好了/可以了/开始" or settled user sentence) with tail-echo filtering.
            if micActive {
                let currentText = voiceDirector.sanitizeHeardTranscript(recognizer.transcript) ?? ""
                if !currentText.isEmpty {
                    if currentText != lastSpeech {
                        lastSpeech = currentText
                        lastSpeechChangeAt = now
                    }
                    let lower = currentText.lowercased()
                    if Self.readinessKeywords.contains(where: { lower.contains($0) }) {
                        heardReply = currentText
                        triggerReason = "user_verbal_ready"
                        break
                    }
                    if (now - lastSpeechChangeAt) >= 1.1 {
                        heardReply = currentText
                        triggerReason = "user_verbal_ready"
                        break
                    }
                }
            }

            // B. Scene brightness / motion change followed by >= 1.2s continuous settle.
            let curLuma = Double(cameraEngine.telemetry.meanLuma)
            let curAttitude = motionTracker.currentAttitudeSnapshot()
            let lumaDeltaFromBase = abs(curLuma - baselineLuma)
            let lumaStep = abs(curLuma - lastLuma)

            var attitudeDeltaFromBase = 0.0
            var attitudeStep = 0.0
            if let base = baselineAttitude, let cur = curAttitude {
                attitudeDeltaFromBase = max(
                    abs(MotionMath.shortestAngleDeltaDegrees(from: base.yawDegrees, to: cur.yawDegrees)),
                    abs(cur.pitchDegrees - base.pitchDegrees)
                )
            }
            if let prev = lastAttitude, let cur = curAttitude {
                attitudeStep = max(
                    abs(MotionMath.shortestAngleDeltaDegrees(from: prev.yawDegrees, to: cur.yawDegrees)),
                    abs(cur.pitchDegrees - prev.pitchDegrees)
                )
            }

            if lumaDeltaFromBase >= 0.09 || attitudeDeltaFromBase >= 12.0 {
                sceneChanged = true
            }
            if lumaStep >= 0.03 || attitudeStep >= 2.5 {
                lastSceneChangeAt = now
            }
            lastLuma = curLuma
            lastAttitude = curAttitude

            if sceneChanged && (now - lastSceneChangeAt) >= 1.2 {
                triggerReason = "scene_changed_and_settled"
                break
            }

            if (now - startedAt) >= maxWaitSeconds {
                triggerReason = "timeout"
                break
            }
        }

        if micActive && recognizer.isListening {
            recognizer.cancelListening()
            micActive = false
        }

        let freshFrame = try? await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
        return AgentSpeakResult(
            heardReply: heardReply,
            interrupted: wasInterrupted,
            timedOut: (triggerReason == "timeout"),
            triggerReason: triggerReason,
            latestFrameJPEG: freshFrame?.jpegData
        )
    }

    // MARK: - Private Encoding, Candid Frame Selection & Helpers

    private func encodeInspectionAndThumbnail(for photo: CapturedPhoto) async throws -> (Data, Data?) {
        // Render upright graded 1024px CGImage on PhotoExportActor (safe for 48MP ProRAW).
        let gradedCG: CGImage?
        if !photo.imageData.isEmpty {
            gradedCG = try? await photoExporter.renderPreviewCGImage(
                imageData: photo.imageData,
                isRAW: photo.isRAW,
                recipe: photo.appliedRecipe,
                masks: photo.semanticMasks,
                depthData: photo.depthDataImage,
                virtualApertureBlurRadius: photo.virtualApertureBlurRadius,
                maxDisplayDimension: 1024.0
            )
        } else {
            gradedCG = photo.previewCGImage
        }

        let fallbackCG = photo.previewCGImage
        let fallbackData = photo.imageData
        let targetCG = gradedCG ?? fallbackCG

        return try await Task.detached(priority: .userInitiated) {
            try autoreleasepool {
                let inspection: EncodedImageResult
                let thumbnail: Data?

                if let cgImage = targetCG {
                    inspection = try ImageEncoder.encode(cgImage: cgImage, preset: .darkroom)
                    thumbnail = (try? ImageEncoder.encode(cgImage: cgImage, maxEdge: 240, jpegQuality: 0.65))?.jpegData
                } else if !fallbackData.isEmpty {
                    inspection = try ImageEncoder.encode(imageData: fallbackData, preset: .darkroom)
                    thumbnail = (try? ImageEncoder.encode(imageData: fallbackData, maxEdge: 240, jpegQuality: 0.65))?.jpegData
                } else {
                    throw CameraEngineError.previewFrameUnavailable
                }

                return (inspection.jpegData, thumbnail)
            }
        }.value
    }

    /// Selects the sharpest, best open-eye candid frame from a rapid 3-frame HEIF burst entirely off `@MainActor`.
    private nonisolated static func selectBestCandidFrame(from frames: [CapturedPhoto]) async -> CapturedPhoto? {
        guard let first = frames.first else { return nil }
        guard frames.count > 1 else { return first }
        let scoredPairs: [(index: Int, cgImage: CGImage?, byteCount: Int)] = frames.enumerated().map {
            ($0.offset, $0.element.previewCGImage, $0.element.imageData.count)
        }

        let bestIndex: Int = await Task.detached(priority: .userInitiated) {
            var winningIdx = 0
            var winningScore = -Double.infinity

            for item in scoredPairs {
                let score = autoreleasepool { () -> Double in
                    guard let cgImage = item.cgImage else {
                        return Double(item.byteCount) * 1e-6
                    }
                    let sharpness = estimateSharpnessScore(cgImage: cgImage)
                    let eyeScore = estimateFaceEyeOpennessBonus(cgImage: cgImage)
                    return sharpness + eyeScore
                }
                if score > winningScore {
                    winningScore = score
                    winningIdx = item.index
                }
            }
            return winningIdx
        }.value

        return frames[bestIndex]
    }

    /// Lightweight on-device Vision face-landmark eye aspect ratio bonus so blinked candid frames lose automatically.
    private nonisolated static func estimateFaceEyeOpennessBonus(cgImage: CGImage) -> Double {
        let request = VNDetectFaceLandmarksRequest()
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        guard (try? handler.perform([request])) != nil,
              let face = request.results?.first,
              let landmarks = face.landmarks else {
            return 0.0
        }

        func eyeAspectRatio(_ region: VNFaceLandmarkRegion2D?) -> Double? {
            guard let pts = region?.normalizedPoints, pts.count >= 4 else { return nil }
            var minX = Double.greatestFiniteMagnitude
            var maxX = -Double.greatestFiniteMagnitude
            var minY = Double.greatestFiniteMagnitude
            var maxY = -Double.greatestFiniteMagnitude
            for p in pts {
                minX = min(minX, Double(p.x))
                maxX = max(maxX, Double(p.x))
                minY = min(minY, Double(p.y))
                maxY = max(maxY, Double(p.y))
            }
            let width = max(maxX - minX, 1e-4)
            return (maxY - minY) / width
        }

        let ratios = [eyeAspectRatio(landmarks.leftEye), eyeAspectRatio(landmarks.rightEye)].compactMap { $0 }
        guard !ratios.isEmpty else { return 0.0 }
        let avgEAR = ratios.reduce(0.0, +) / Double(ratios.count)
        // Strongly reward open eyes (typical EAR ~0.24–0.38) over closed/blinking eyes (<0.16).
        return avgEAR * 120.0
    }

    /// Fast downsampled luminance gradient-energy sharpness metric (zero GPU allocation, <2ms on 96px thumbnail).
    private nonisolated static func estimateSharpnessScore(cgImage: CGImage) -> Double {
        let size = 96
        var pixels = [UInt8](repeating: 0, count: size * size)
        guard let ctx = CGContext(
            data: &pixels,
            width: size,
            height: size,
            bitsPerComponent: 8,
            bytesPerRow: size,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return 0.0
        }
        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: size, height: size))

        var energy = 0.0
        for y in 1..<(size - 1) {
            let row = y * size
            for x in 1..<(size - 1) {
                let c = Int(pixels[row + x])
                let gx = Int(pixels[row + x + 1]) - Int(pixels[row + x - 1])
                let gy = Int(pixels[row + size + x]) - Int(pixels[row - size + x])
                let lap = (Int(pixels[row + x + 1]) + Int(pixels[row + x - 1])
                    + Int(pixels[row + size + x]) + Int(pixels[row - size + x]) - (4 * c))
                energy += Double(gx * gx + gy * gy + lap * lap)
            }
        }
        return energy / Double((size - 2) * (size - 2) * 1000)
    }

    private func applyFilmLUT(idOrName raw: String) -> String? {
        let lower = raw.lowercased()
        if lower.isEmpty || lower == "none" || lower == "original" || lower == "identity" || raw == "原图" {
            cameraEngine.animateLivePreviewRecipe(
                to: .identity,
                presetID: UserPresetDTO.originalPresetID,
                intensity: 1.0,
                duration: 0.45
            )
            return "胶片：原图"
        }

        let catalog = (persistenceStore?.presets ?? []) + UserPresetDTO.builtInPresets
        if let matchedPreset = catalog.first(where: { preset in
            preset.recipe.film.lutID?.lowercased() == lower
                || preset.filmDNA?.lutID.lowercased() == lower
                || preset.name.lowercased() == lower
        }) {
            if let dna = matchedPreset.filmDNA {
                _ = FilmLUTEngine.compileAndRegisterFilmDNA(dna)
            }
            cameraEngine.animateLivePreviewRecipe(
                to: matchedPreset.recipe,
                presetID: matchedPreset.id,
                intensity: 1.0,
                duration: 0.45
            )
            return "胶片：\(matchedPreset.name)"
        }

        if FilmLUTEngine.isLUTRegistered(id: raw) {
            let recipe = ColorRecipe(
                styleName: raw,
                film: FilmAdjustments(
                    grainAmount: 0.08,
                    grainSize: 1.0,
                    halationAmount: 0.0,
                    vignetteIntensity: 0.06,
                    lutID: raw,
                    lutIntensity: 0.92
                )
            )
            cameraEngine.animateLivePreviewRecipe(
                to: recipe,
                presetID: nil,
                intensity: 1.0,
                duration: 0.45
            )
            return "胶片 LUT：\(raw)"
        }
        return nil
    }

    private func currentActuatorSnapshot() -> ActuatorMode {
        let fallbackYaw = motionTracker.currentAttitudeSnapshot()?.yawDegrees
            ?? motionTracker.orientationModel.rotationAngleDegrees
        return dockKit.currentActuatorMode(
            isStationaryProp: motionTracker.isStationaryPropped,
            fallbackOrientationDeg: fallbackYaw
        )
    }

    private func resolvedShootingRole(actuator: ActuatorMode? = nil) -> ShootingRole {
        let current = actuator ?? currentActuatorSnapshot()
        if current.isGimbalConnected {
            return .soloGimbal
        }
        if let override = roleOverride {
            return override
        }
        return current.defaultShootingRole
    }

    private func syncStudioLightSnapshot() {
        emitTransientSnapshot { snapshot in
            snapshot.studioLightMode = activeStudioLightMode
            snapshot.studioLightWarmth = activeStudioLightWarmth
            snapshot.studioLightIntensity = activeStudioLightIntensity
        }
    }

    private func emitTransientSnapshot(_ mutate: (inout AgentSessionSnapshot) -> Void) {
        var copy = latestSnapshot
        mutate(&copy)
        latestSnapshot = copy
        onSnapshot?(copy)
    }

    private func trimmedOrDefault(_ raw: String?, default fallback: String) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func framingDirection(yawDeltaDeg: Double, pitchDeltaDeg: Double) -> FramingDirection {
        if abs(yawDeltaDeg) >= abs(pitchDeltaDeg), abs(yawDeltaDeg) >= 4.0 {
            return yawDeltaDeg > 0 ? .right : .left
        }
        if abs(pitchDeltaDeg) >= 4.0 {
            return pitchDeltaDeg > 0 ? .tiltUp : .tiltDown
        }
        return .holdStill
    }

    private static func defaultMoveCue(for direction: FramingDirection) -> String {
        switch direction {
        case .right: return "手机往右慢慢转一点，稳住。"
        case .left: return "手机往左慢慢转一点，稳住。"
        case .tiltUp: return "镜头稍微抬高一点，稳住。"
        case .tiltDown: return "镜头稍微压低一点，稳住。"
        default: return "保持现在这个角度别动。"
        }
    }
}
