import AVFoundation
import CoreGraphics
import Foundation
import FuguangCore

/// Embodied iOS hardware bridge connecting `FuguangCore.FuguangAgentRuntime` to `CameraEngine`,
/// `DockKitGimbalController` (Insta360 Flow 2 Pro), `FuguangVoiceDirector`, `MotionGuidanceTracker`,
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
public final class FuguangAgentHardwareBridge: AgentHardwareBridge {

    // MARK: - Dependencies

    public let cameraEngine: CameraEngine
    public let dockKit: DockKitGimbalController
    public let voiceDirector: FuguangVoiceDirector
    public let motionTracker: MotionGuidanceTracker
    public let photoExporter: PhotoExportActor
    public let persistenceStore: FuguangPersistenceStore?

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

    /// Optional callback toggled `true` around physical shutter capture (+ 250ms tail) so
    /// `RealtimeAudioEngine` can gate uplink audio and prevent shutter clicks from triggering VAD.
    public var onCaptureShutterGateChanged: (@MainActor @Sendable (Bool) -> Void)?

    // MARK: - Private State

    internal var latestSnapshot: AgentSessionSnapshot = .idle()
    internal var interruptGeneration: UInt64 = 0
    internal var activeStudioLightMode: StudioLightMode = .off
    internal var activeStudioLightWarmth: StudioLightWarmth = .warm
    internal var activeStudioLightIntensity: Double = 0.0
    internal var isStudioActive: Bool = false
    /// True while V5.0 Qwen Realtime owns full-duplex `.voiceChat` audio (`RealtimeAudioEngine`)
    /// so `FuguangVoiceDirector` TTS never stomps on the live voice session.
    internal var isRealtimeAudioManagedExternally: Bool = false
    internal var cachedSessionShots: [String: CachedSessionShotEntry] = [:]
    internal var activeLookLabel: String?
    internal var activeToolToast: String?
    internal var activeToolToastTimestamp: TimeInterval = 0.0
    private static let toolToastTTLSeconds: TimeInterval = 2.6


    // MARK: - Init

    public init(
        cameraEngine: CameraEngine,
        dockKit: DockKitGimbalController,
        voiceDirector: FuguangVoiceDirector,
        motionTracker: MotionGuidanceTracker,
        photoExporter: PhotoExportActor = .shared,
        persistenceStore: FuguangPersistenceStore? = nil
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

    /// Activates Studio thermal profile and ensures `MotionGuidanceTracker` is streaming.
    /// Pass `useRealtimeAudio: true` in V5.0 Qwen-Omni Realtime mode so `RealtimeAudioEngine` retains
    /// exclusive ownership of `AVAudioSession` instead of `FuguangVoiceDirector`.
    public func enterStudioSession(useRealtimeAudio: Bool = false) {
        isStudioActive = true
        isRealtimeAudioManagedExternally = useRealtimeAudio
        if cachedSessionShots.isEmpty {
            clearSessionShotCache()
        }
        voiceDirector.environmentPolicy = environmentPolicy
        if !useRealtimeAudio {
            voiceDirector.activateStudioAudioSession()
        }
        motionTracker.setAutoSteadyPaused(true)
        refreshThermalProfileForCurrentLens()
    }

    /// Tears down Studio audio, turns off physical studio fill lights, wipes temporary session cache,
    /// and restores 60fps Viewfinder cadence.
    public func exitStudioSession() async {
        isStudioActive = false
        interruptGeneration &+= 1
        if !isRealtimeAudioManagedExternally {
            voiceDirector.deactivateStudioAudioSession()
        }
        isRealtimeAudioManagedExternally = false
        _ = await cameraEngine.setRearTorchLevel(0.0)
        activeStudioLightMode = .off
        activeStudioLightIntensity = 0.0
        activeLookLabel = nil
        activeToolToast = nil
        activeToolToastTimestamp = 0.0
        clearSessionShotCache()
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
        syncStudioLightSnapshot()
        await cameraEngine.switchCamera(to: target)
        await waitForFreshCameraFrameAfterSwap()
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
            if !isRealtimeAudioManagedExternally {
                voiceDirector.speakWhileActing(announcement)
            }
            let cameraPos = cameraEngine.cameraPosition
            let frames = try await dockKit.sweepScan(cameraPosition: cameraPos) { [cameraEngine] in
                let encoded = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
                return encoded.jpegData
            }
            if !isRealtimeAudioManagedExternally {
                await voiceDirector.awaitOngoingSpeech()
            }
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

        if !isRealtimeAudioManagedExternally {
            _ = await voiceDirector.speak(speech)
        }
        guard generation == interruptGeneration, !Task.isCancelled else {
            let fallback = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
            return [AgentScanKeyframe(yawDegrees: 0.0, jpegData: fallback.jpegData, note: "扫视已打断")]
        }

        var keyframes: [AgentScanKeyframe] = []
        let startAttitude = motionTracker.currentAttitudeSnapshot()
        let startYaw = startAttitude?.yawDegrees ?? 0.0
        var lastCapturedYaw = startYaw

        do {
            let first = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
            keyframes.append(AgentScanKeyframe(yawDegrees: 0.0, jpegData: first.jpegData, note: "起始角度 0°"))
        } catch {
            FuguangLog.warning("Handheld scan initial keyframe capture failed", error: error, category: .camera)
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
                do {
                    let frame = try await cameraEngine.captureCurrentPreviewForAI(preset: .viewfinder)
                    keyframes.append(
                        AgentScanKeyframe(
                            yawDegrees: relativeYaw,
                            jpegData: frame.jpegData,
                            note: "手持扫视 \(Int(relativeYaw.rounded()))°"
                        )
                    )
                    lastCapturedYaw = currentAttitude.yawDegrees
                    FuguangHapticsEngine.shared.playFilmRollDetent()
                } catch {
                    FuguangLog.warning("Handheld scan intermediate keyframe capture failed", error: error, category: .camera)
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
            if !speech.isEmpty && !isRealtimeAudioManagedExternally {
                voiceDirector.speakWhileActing(speech)
            }
            let settled = try await dockKit.moveRelative(
                yawDeltaDeg: safeYaw,
                pitchDeltaDeg: safePitch,
                cameraPosition: cameraEngine.cameraPosition,
                durationSeconds: 0.7
            )
            if !isRealtimeAudioManagedExternally {
                await voiceDirector.awaitOngoingSpeech()
            }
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
                if !isRealtimeAudioManagedExternally {
                    _ = await voiceDirector.speak(speech)
                }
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

        if !isRealtimeAudioManagedExternally {
            _ = await voiceDirector.speak(spokenHint)
        }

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
                        FuguangHapticsEngine.shared.playHorizonZeroDetent()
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
        var toastParts: [String] = []
        var updatedLookLabel: String?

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
                toastParts.append(ratio.rawValue)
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
                let zText = abs(z - z.rounded()) < 0.05 ? "\(Int(z.rounded()))×" : String(format: "%.1f×", z)
                toastParts.append(z >= 1.8 ? "\(zText) 人像" : zText)
            }
            if let ev = plan.resolvedEVBias, abs(ev) > 0.01 {
                appliedNotes.append(String(format: "曝光 %+.1fEV", ev))
                toastParts.append(ev < 0 ? String(format: "柔压高光 %+.1fEV", ev) : String(format: "提亮 %+.1fEV", ev))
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
            if let lutResult = applyFilmLUT(idOrName: rawLUT) {
                appliedNotes.append("胶片：\(lutResult.note)")
                toastParts.append(lutResult.note)
                updatedLookLabel = lutResult.lookLabel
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

        if !toastParts.isEmpty && !isRealtimeAudioManagedExternally {
            let summary = toastParts.prefix(3).joined(separator: " · ")
            emitActionToast("✨ 已调好：\(summary)", lookLabel: updatedLookLabel)
        } else if let updatedLookLabel = updatedLookLabel {
            let cleanLook = updatedLookLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            activeLookLabel = cleanLook.isEmpty ? nil : cleanLook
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
            let wasOn = (activeStudioLightMode != .off)
            _ = await cameraEngine.setRearTorchLevel(0.0)
            activeStudioLightMode = .off
            activeStudioLightIntensity = 0.0
            syncStudioLightSnapshot()
            if wasOn && !isRealtimeAudioManagedExternally {
                emitActionToast("已关闭柔光补光")
            }
            return "已关闭手机补光灯。"

        case .screenRing:
            _ = await cameraEngine.setRearTorchLevel(0.0)
            let effective = max(clampedIntensity, 0.25)
            activeStudioLightMode = .screenRing
            activeStudioLightWarmth = warmth
            activeStudioLightIntensity = effective
            syncStudioLightSnapshot()
            if !isRealtimeAudioManagedExternally {
                let warmthLabel = warmth == .warm ? "柔和暖补光" : (warmth == .cool ? "清透冷补光" : "柔和自然光")
                emitActionToast("💡 已开启\(warmthLabel)")
            }
            return "已点亮屏幕柔光环（\(warmth.rawValue)，亮度 \(Int((effective * 100).rounded()))%）。"

        case .rearTorch:
            guard cameraEngine.cameraPosition == .back else {
                // Gracefully upgrade to front screen softbox ring when front camera is active!
                let effective = max(clampedIntensity, 0.45)
                activeStudioLightMode = .screenRing
                activeStudioLightWarmth = warmth
                activeStudioLightIntensity = effective
                syncStudioLightSnapshot()
                if !isRealtimeAudioManagedExternally {
                    let warmthLabel = warmth == .warm ? "柔和暖补光" : (warmth == .cool ? "清透冷补光" : "柔和自然光")
                    emitActionToast("💡 已开启\(warmthLabel)")
                }
                return "当前为前置镜头，已改为点亮屏幕柔光环补光（亮度 \(Int((effective * 100).rounded()))%）。"
            }
            let torchLevel = Float(0.15 + (0.40 * clampedIntensity))
            let ok = await cameraEngine.setRearTorchLevel(torchLevel)
            activeStudioLightMode = ok ? .rearTorch : .off
            activeStudioLightWarmth = warmth
            activeStudioLightIntensity = ok ? clampedIntensity : 0.0
            syncStudioLightSnapshot()
            if ok && !isRealtimeAudioManagedExternally {
                emitActionToast("💡 已开启后置柔光补光")
            }
            return ok
                ? "已开启后置柔光补光灯（亮度 \(Int((clampedIntensity * 100).rounded()))%）。"
                : "当前设备无法开启后置补光灯。"
        }
    }

    // MARK: - AgentHardwareBridge: Post-Shutter Comfort, Interrupt & Snapshot Forwarding

    public func playImmediatePostShutterComfort() async {
        guard !isRealtimeAudioManagedExternally else { return }
        voiceDirector.playShortComfortCue()
    }

    public func interruptSpeechAndWait() async {
        interruptGeneration &+= 1
        if !isRealtimeAudioManagedExternally {
            voiceDirector.interrupt()
        }
    }

    public func onSnapshotUpdated(_ snapshot: AgentSessionSnapshot) async {
        var enriched = snapshot
        // Always reflect actual hardware studio light truth (e.g. front-camera .rearTorch -> .screenRing fallback).
        enriched.studioLightMode = activeStudioLightMode
        enriched.studioLightWarmth = activeStudioLightWarmth
        enriched.studioLightIntensity = activeStudioLightIntensity
        if enriched.activeLookLabel == nil {
            enriched.activeLookLabel = activeLookLabel
        }
        if enriched.activeToolToast == nil,
           let toast = activeToolToast,
           (ProcessInfo.processInfo.systemUptime - activeToolToastTimestamp) < Self.toolToastTTLSeconds {
            enriched.activeToolToast = toast
        }
        latestSnapshot = enriched
        onSnapshot?(enriched)
    }

    internal func currentActuatorSnapshot() -> ActuatorMode {
        let fallbackYaw = motionTracker.currentAttitudeSnapshot()?.yawDegrees
            ?? motionTracker.orientationModel.rotationAngleDegrees
        return dockKit.currentActuatorMode(
            isStationaryProp: motionTracker.isStationaryPropped,
            fallbackOrientationDeg: fallbackYaw
        )
    }

    internal func resolvedShootingRole(actuator: ActuatorMode? = nil) -> ShootingRole {
        let current = actuator ?? currentActuatorSnapshot()
        if current.isGimbalConnected {
            return .soloGimbal
        }
        if let override = roleOverride {
            return override
        }
        // VETO-5 fix: front camera without gimbal is always solo propped/selfie, even if tapping Start shook the gyro!
        if cameraEngine.cameraPosition == .front {
            return .soloPropped
        }
        return current.defaultShootingRole
    }

    internal func syncStudioLightSnapshot() {
        emitTransientSnapshot { snapshot in
            snapshot.studioLightMode = activeStudioLightMode
            snapshot.studioLightWarmth = activeStudioLightWarmth
            snapshot.studioLightIntensity = activeStudioLightIntensity
        }
    }

    internal func emitTransientSnapshot(_ mutate: (inout AgentSessionSnapshot) -> Void) {
        var copy = latestSnapshot
        mutate(&copy)
        latestSnapshot = copy
        onSnapshot?(copy)
    }

    internal func trimmedOrDefault(_ raw: String?, default fallback: String) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? fallback : trimmed
    }

    internal static func framingDirection(yawDeltaDeg: Double, pitchDeltaDeg: Double) -> FramingDirection {
        if abs(yawDeltaDeg) >= abs(pitchDeltaDeg), abs(yawDeltaDeg) >= 4.0 {
            return yawDeltaDeg > 0 ? .right : .left
        }
        if abs(pitchDeltaDeg) >= 4.0 {
            return pitchDeltaDeg > 0 ? .tiltUp : .tiltDown
        }
        return .holdStill
    }

    internal static func defaultMoveCue(for direction: FramingDirection) -> String {
        switch direction {
        case .right: return "手机往右慢慢转一点，稳住。"
        case .left: return "手机往左慢慢转一点，稳住。"
        case .tiltUp: return "镜头稍微抬高一点，稳住。"
        case .tiltDown: return "镜头稍微压低一点，稳住。"
        default: return "保持现在这个角度别动。"
        }
    }
}
