import Foundation

// MARK: - Agent Tools (Single Source of Truth — Exact 10 Tools)

public enum AgentToolName: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case observeScene = "observe_scene"
    case scanEnvironment = "scan_environment"
    case moveCamera = "move_camera"
    case configureCamera = "configure_camera"
    case controlStudioLight = "control_studio_light"
    case updateShootPlan = "update_shoot_plan"
    case speakAndDirect = "speak_and_direct"
    case captureShot = "capture_shot"
    case markShotVerdict = "mark_shot_verdict"
    case finishShoot = "finish_shoot"

    /// True when the tool always returns fresh camera pixels for a follow-up `user` multimodal observation.
    public var returnsVisualObservation: Bool {
        switch self {
        case .observeScene, .scanEnvironment, .moveCamera, .captureShot: return true
        case .configureCamera, .controlStudioLight, .updateShootPlan, .speakAndDirect, .markShotVerdict, .finishShoot: return false
        }
    }

    public var displayLabel: String {
        switch self {
        case .observeScene: return "看画面"
        case .scanEnvironment: return "观察环境"
        case .moveCamera: return "调整机位"
        case .configureCamera: return "调镜头"
        case .controlStudioLight: return "调补光"
        case .updateShootPlan: return "定计划"
        case .speakAndDirect: return "导戏"
        case .captureShot: return "拍摄"
        case .markShotVerdict: return "看片"
        case .finishShoot: return "收工"
        }
    }

    public init?(tolerant raw: String) {
        if let exact = AgentToolName(rawValue: raw) { self = exact; return }
        let token = agentNormalizedToken(raw)
        guard !token.isEmpty else { return nil }
        for candidate in Self.allCases where agentNormalizedToken(candidate.rawValue) == token {
            self = candidate
            return
        }
        return nil
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = AgentToolName(tolerant: raw) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown AgentToolName: \(raw)")
        }
        self = parsed
    }
}

// MARK: - Session Phase & Lightweight UI Snapshot

public enum AgentSessionPhase: Equatable, Hashable, Sendable {
    case idle
    case speaking
    case listening
    case thinking
    case movingCamera
    case scanning
    case waitingForUser
    case capturing
    case paused
    case finished
    case error(String)

    public var displayLabel: String {
        switch self {
        case .idle: return "待命"
        case .speaking: return "正在说"
        case .listening: return "在听你说"
        case .thinking: return "思考中"
        case .movingCamera: return "调整机位"
        case .scanning: return "观察环境"
        case .waitingForUser: return "等你准备"
        case .capturing: return "拍摄中"
        case .paused: return "已暂停"
        case .finished: return "收工"
        case .error(let msg):
            let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? "出错了" : "出错了：\(String(trimmed.prefix(20)))"
        }
    }

    public var isRunning: Bool {
        switch self {
        case .speaking, .listening, .thinking, .movingCamera, .scanning, .waitingForUser, .capturing: return true
        case .idle, .paused, .finished, .error: return false
        }
    }

    public var isError: Bool {
        if case .error = self { return true }
        return false
    }
}

public struct AgentSessionSnapshot: Equatable, Sendable {
    public var phase: AgentSessionPhase
    public var actuatorMode: ActuatorMode
    public var shootingRole: ShootingRole
    public var environmentPolicy: EnvironmentPolicy
    public var isRearCameraBlindMode: Bool
    public var studioLightMode: StudioLightMode
    public var studioLightWarmth: StudioLightWarmth
    public var studioLightIntensity: Double
    public var shootPlan: ShootPlan?
    public var latestSubtitle: String
    public var latestHeardText: String?
    public var activeCountdown: Int?
    public var humanMoveDirection: FramingDirection?
    public var humanMoveHint: String?
    public var capturedShots: [CapturedAgentShot]
    public var topShotIDs: [String]
    public var turnCount: Int
    public var lastToolSummary: String?
    public var wrapSummary: String?
    /// Short human-readable label of the active color look (e.g., "日系清透") for viewfinder HUD display.
    public var activeLookLabel: String?
    /// Transient non-blocking toast summarizing the latest autonomous camera or look adjustment.
    public var activeToolToast: String?

    public init(
        phase: AgentSessionPhase = .idle,
        actuatorMode: ActuatorMode = .defaultHandheld,
        shootingRole: ShootingRole? = nil,
        environmentPolicy: EnvironmentPolicy = .privateStudio,
        isRearCameraBlindMode: Bool = false,
        studioLightMode: StudioLightMode = .off,
        studioLightWarmth: StudioLightWarmth = .warm,
        studioLightIntensity: Double = 0.0,
        shootPlan: ShootPlan? = nil,
        latestSubtitle: String = "",
        latestHeardText: String? = nil,
        activeCountdown: Int? = nil,
        humanMoveDirection: FramingDirection? = nil,
        humanMoveHint: String? = nil,
        capturedShots: [CapturedAgentShot] = [],
        topShotIDs: [String] = [],
        turnCount: Int = 0,
        lastToolSummary: String? = nil,
        wrapSummary: String? = nil,
        activeLookLabel: String? = nil,
        activeToolToast: String? = nil
    ) {
        self.phase = phase
        self.actuatorMode = actuatorMode
        self.shootingRole = shootingRole ?? actuatorMode.defaultShootingRole
        self.environmentPolicy = environmentPolicy
        self.isRearCameraBlindMode = isRearCameraBlindMode
        self.studioLightMode = studioLightMode
        self.studioLightWarmth = studioLightWarmth
        self.studioLightIntensity = clampFinite(studioLightIntensity, to: 0.0...1.0, fallback: 0.0)
        self.shootPlan = shootPlan
        self.latestSubtitle = latestSubtitle
        self.latestHeardText = latestHeardText
        self.activeCountdown = activeCountdown
        self.humanMoveDirection = humanMoveDirection
        self.humanMoveHint = humanMoveHint
        self.capturedShots = capturedShots
        self.topShotIDs = topShotIDs
        self.turnCount = turnCount
        self.lastToolSummary = lastToolSummary
        self.wrapSummary = wrapSummary
        self.activeLookLabel = activeLookLabel
        self.activeToolToast = activeToolToast
    }

    public static func idle(
        actuatorMode: ActuatorMode = .defaultHandheld,
        environmentPolicy: EnvironmentPolicy = .privateStudio
    ) -> AgentSessionSnapshot {
        AgentSessionSnapshot(phase: .idle, actuatorMode: actuatorMode, environmentPolicy: environmentPolicy)
    }

    public var isRunning: Bool { phase.isRunning }
    public var capturedCount: Int { capturedShots.count }
    public func shot(withID id: String) -> CapturedAgentShot? { capturedShots.first { $0.shotID == id } }
    public var passedShots: [CapturedAgentShot] { capturedShots.filter { $0.verdictPassed == true } }
    public var rejectedShots: [CapturedAgentShot] { capturedShots.filter { $0.verdictPassed == false } }

    /// Curated winners in `topShotIDs` order (deduplicated, unknown IDs skipped), falling back to `passedShots`.
    public var topShots: [CapturedAgentShot] {
        guard !topShotIDs.isEmpty else { return passedShots }
        var seen = Set<String>()
        return topShotIDs.compactMap { id in
            guard seen.insert(id).inserted else { return nil }
            return shot(withID: id)
        }
    }

    /// True only for handheld human-photographer moves (NEVER on gimbal or stationary propped phone!).
    public var shouldShowHumanMoveArrow: Bool {
        phase == .movingCamera
            && humanMoveDirection != nil
            && shootingRole == .handheldPhotographer
            && !actuatorMode.isGimbalConnected
    }
}

// MARK: - Hardware Bridge Results & Protocol

public struct AgentScanKeyframe: Equatable, Sendable {
    public var yawDegrees: Double
    public var jpegData: Data
    public var note: String

    public init(yawDegrees: Double, jpegData: Data, note: String = "") {
        self.yawDegrees = yawDegrees
        self.jpegData = jpegData
        self.note = note
    }
}

public struct AgentMoveResult: Equatable, Sendable {
    public var movedByGimbal: Bool
    public var actualYawDeg: Double
    public var actualPitchDeg: Double
    public var jpegData: Data
    public var note: String

    public init(movedByGimbal: Bool, actualYawDeg: Double, actualPitchDeg: Double, jpegData: Data, note: String = "") {
        self.movedByGimbal = movedByGimbal
        self.actualYawDeg = actualYawDeg
        self.actualPitchDeg = actualPitchDeg
        self.jpegData = jpegData
        self.note = note
    }
}

public struct AgentSpeakResult: Equatable, Sendable {
    public var heardReply: String?
    public var interrupted: Bool
    public var timedOut: Bool
    /// Populated when `waitForReady == true` (e.g. `"user_ready"`, `"scene_settled"`, `"timeout"`).
    public var triggerReason: String?
    /// Fresh upright frame captured at the end of a `waitForReady` wait, if any.
    public var latestFrameJPEG: Data?

    public init(
        heardReply: String? = nil,
        interrupted: Bool = false,
        timedOut: Bool = false,
        triggerReason: String? = nil,
        latestFrameJPEG: Data? = nil
    ) {
        let trimmed = heardReply?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.heardReply = (trimmed?.isEmpty == false) ? trimmed : nil
        self.interrupted = interrupted
        self.timedOut = timedOut
        let trimmedReason = triggerReason?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.triggerReason = (trimmedReason?.isEmpty == false) ? trimmedReason : nil
        self.latestFrameJPEG = latestFrameJPEG
    }
}

/// Embodied hardware surface driven by `FuguangAgentRuntime` across all 3 physical roles and both policies.
public protocol AgentHardwareBridge: Sendable {
    func currentShootingContext() async -> (actuator: ActuatorMode, role: ShootingRole, policy: EnvironmentPolicy, isRearCamera: Bool)
    func currentTelemetryAndCapabilities() async -> (CameraTelemetry, CameraCapabilityProfile)
    func observeScene(highRes: Bool) async throws -> (jpegData: Data, telemetry: CameraTelemetry, actuator: ActuatorMode)
    func scanEnvironment(whileActingSpeech: String?) async throws -> [AgentScanKeyframe]
    func moveCamera(yawDeltaDeg: Double, pitchDeltaDeg: Double, whileActingSpeech: String?) async throws -> AgentMoveResult
    func configureCamera(
        zoomFactor: Double?,
        evBias: Double?,
        wbKelvin: Double?,
        opticalIntent: OpticalIntent?,
        filmLUTID: String?,
        aspectRatio: String?,
        trackingEnabled: Bool?,
        framingMode: GimbalFramingMode?
    ) async throws -> String
    func controlStudioLight(mode: StudioLightMode, warmth: StudioLightWarmth, intensity: Double) async throws -> String
    func speakAndDirect(speech: String, expectReply: Bool, waitForReady: Bool, maxWaitSeconds: Double) async throws -> AgentSpeakResult
    func captureShot(
        planShotID: String?,
        preSpeech: String?,
        countdownFrom: Int,
        style: AgentCaptureStyle,
        saveRAW: Bool
    ) async throws -> AgentCaptureOutcome
    func playImmediatePostShutterComfort() async
    func interruptSpeechAndWait() async
    func onSnapshotUpdated(_ snapshot: AgentSessionSnapshot) async
}
