import Foundation

// MARK: - Room Light Reconnaissance

public enum RoomLightQuality: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case excellent
    case usable
    case avoid

    public var displayLabel: String {
        switch self {
        case .excellent: return "光线很好"
        case .usable: return "还能用"
        case .avoid: return "避开"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = agentNormalizedToken((try? decoder.singleValueContainer().decode(String.self)) ?? "")
        switch raw {
        case "excellent", "great", "best", "good", "ideal", "perfect": self = .excellent
        case "avoid", "bad", "poor", "ugly", "harsh", "no": self = .avoid
        default: self = .usable
        }
    }
}

public struct RoomLightZone: Codable, Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var yawDegrees: Double
    public var label: String
    public var lightingNote: String
    public var quality: RoomLightQuality

    public init(
        id: String = "",
        yawDegrees: Double,
        label: String,
        lightingNote: String = "",
        quality: RoomLightQuality = .usable
    ) {
        let wrappedYaw = agentWrappedDegrees(yawDegrees)
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = trimmedID.isEmpty ? "zone_\(Int(wrappedYaw.rounded()))" : trimmedID
        self.yawDegrees = wrappedYaw
        self.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lightingNote = lightingNote.trimmingCharacters(in: .whitespacesAndNewlines)
        self.quality = quality
    }

    private enum CodingKeys: String, CodingKey { case id, yawDegrees, label, lightingNote, quality }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AgentAnyCodingKey.self)
        self.init(
            id: c.agentString(["id", "zoneID", "zone_id"]) ?? "",
            yawDegrees: c.agentDouble(["yawDegrees", "yaw_degrees", "yaw"]) ?? 0.0,
            label: c.agentString(["label", "name", "title"]) ?? "",
            lightingNote: c.agentString(["lightingNote", "lighting_note", "note"]) ?? "",
            quality: c.agentDecode(RoomLightQuality.self, ["quality", "rating"]) ?? .usable
        )
    }

    public func clamped() -> RoomLightZone {
        RoomLightZone(
            id: id,
            yawDegrees: yawDegrees,
            label: String(label.prefix(16)),
            lightingNote: String(lightingNote.prefix(40)),
            quality: quality
        )
    }
}

// MARK: - Shoot Plan

public enum PlannedShotStatus: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case pending
    case inProgress
    case retaking
    case passed
    case skipped

    public var symbol: String {
        switch self {
        case .pending: return "⏳"
        case .inProgress: return "📸"
        case .retaking: return "🔄"
        case .passed: return "✅"
        case .skipped: return "⏭"
        }
    }

    public var isOpen: Bool {
        self == .pending || self == .inProgress || self == .retaking
    }

    public init(from decoder: Decoder) throws {
        let raw = agentNormalizedToken((try? decoder.singleValueContainer().decode(String.self)) ?? "")
        switch raw {
        case "inprogress", "active", "current", "shooting", "running": self = .inProgress
        case "retaking", "retake", "rejected", "failed", "redo": self = .retaking
        case "passed", "pass", "done", "complete", "completed", "approved": self = .passed
        case "skipped", "skip", "cancelled", "canceled": self = .skipped
        default: self = .pending
        }
    }
}

public struct PlannedShot: Codable, Identifiable, Equatable, Hashable, Sendable {
    /// Hard infinite-retake ceiling per planned shot.
    public static let maxAttempts = 3

    public var id: String
    public var title: String
    /// Plain-Chinese pose, placement, or subject direction note (decodes `directionNote` and legacy `poseDirection`).
    public var directionNote: String
    public var targetFraming: GimbalFramingMode
    public var targetZoom: Double?
    public var status: PlannedShotStatus
    public var attempts: Int
    public var capturedShotIDs: [String]
    public var winningShotID: String?
    public var critique: String?

    public var hasReachedMaxAttempts: Bool { attempts >= Self.maxAttempts }

    public init(
        id: String = "",
        title: String,
        directionNote: String = "",
        targetFraming: GimbalFramingMode = .automatic,
        targetZoom: Double? = nil,
        status: PlannedShotStatus = .pending,
        attempts: Int = 0,
        capturedShotIDs: [String] = [],
        winningShotID: String? = nil,
        critique: String? = nil
    ) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let slug = trimmedTitle.replacingOccurrences(of: " ", with: "_")
        self.id = trimmedID.isEmpty ? (slug.isEmpty ? "shot_\(UUID().uuidString.prefix(8))" : "shot_\(slug)") : trimmedID
        self.title = trimmedTitle
        self.directionNote = directionNote.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetFraming = targetFraming
        self.targetZoom = targetZoom.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
        self.status = status
        self.attempts = max(0, max(attempts, capturedShotIDs.count))
        self.capturedShotIDs = capturedShotIDs
        let trimmedWinner = winningShotID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.winningShotID = (trimmedWinner?.isEmpty == false) ? trimmedWinner : nil
        let trimmedCritique = critique?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.critique = (trimmedCritique?.isEmpty == false) ? trimmedCritique : nil
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, directionNote, targetFraming, targetZoom
        case status, attempts, capturedShotIDs, winningShotID, critique
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AgentAnyCodingKey.self)
        self.init(
            id: c.agentString(["id", "shotID", "shot_id", "planShotID", "plan_shot_id"]) ?? "",
            title: c.agentString(["title", "name"]) ?? "",
            directionNote: c.agentString(["directionNote", "direction_note", "poseDirection", "pose_direction", "pose", "direction"]) ?? "",
            targetFraming: c.agentDecode(GimbalFramingMode.self, ["targetFraming", "target_framing", "framing"]) ?? .automatic,
            targetZoom: c.agentDouble(["targetZoom", "target_zoom", "zoom"]),
            status: c.agentDecode(PlannedShotStatus.self, ["status", "state"]) ?? .pending,
            attempts: c.agentInt(["attempts", "attempt_count"]) ?? 0,
            capturedShotIDs: c.agentStringArray(["capturedShotIDs", "captured_shot_ids"]) ?? [],
            winningShotID: c.agentString(["winningShotID", "winning_shot_id"]),
            critique: c.agentString(["critique", "verdictReason", "verdict_reason"])
        )
    }

    public func clamped() -> PlannedShot {
        PlannedShot(
            id: id,
            title: String(title.prefix(16)),
            directionNote: String(directionNote.prefix(60)),
            targetFraming: targetFraming,
            targetZoom: targetZoom.map { clampFinite($0, to: 0.5...15.0, fallback: 1.0) },
            status: status,
            attempts: min(max(attempts, 0), 99),
            capturedShotIDs: capturedShotIDs,
            winningShotID: winningShotID,
            critique: critique.map { String($0.prefix(60)) }
        )
    }
}

public struct ShootPlan: Codable, Equatable, Hashable, Sendable {
    public static let maxShots = 8
    public static let maxRoomZones = 12

    public var missionGoal: String
    public var targetStyle: String
    public var roomNotes: String
    public var roomZones: [RoomLightZone]
    public var shots: [PlannedShot]

    public init(
        missionGoal: String,
        targetStyle: String = "",
        roomNotes: String = "",
        roomZones: [RoomLightZone] = [],
        shots: [PlannedShot] = []
    ) {
        self.missionGoal = missionGoal.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetStyle = targetStyle.trimmingCharacters(in: .whitespacesAndNewlines)
        self.roomNotes = roomNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        self.roomZones = roomZones
        self.shots = Self.deduplicatedIDs(shots)
    }

    private enum CodingKeys: String, CodingKey { case missionGoal, targetStyle, roomNotes, roomZones, shots }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AgentAnyCodingKey.self)
        self.init(
            missionGoal: c.agentString(["missionGoal", "mission_goal", "goal"]) ?? "",
            targetStyle: c.agentString(["targetStyle", "target_style", "style"]) ?? "",
            roomNotes: c.agentString(["roomNotes", "room_notes", "notes"]) ?? "",
            roomZones: c.agentDecode([RoomLightZone].self, ["roomZones", "room_zones", "zones"]) ?? [],
            shots: c.agentDecode([PlannedShot].self, ["shots", "plannedShots", "planned_shots"]) ?? []
        )
    }

    public var countedShots: [PlannedShot] { shots.filter { $0.status != .skipped } }
    public var passedCount: Int { shots.filter { $0.status == .passed }.count }
    public var totalCount: Int { countedShots.count }
    public var isComplete: Bool { totalCount > 0 && passedCount == totalCount }

    public var activeShot: PlannedShot? {
        shots.first { $0.status == .inProgress || $0.status == .retaking }
            ?? shots.first { $0.status == .pending }
    }

    public var progressText: String {
        guard totalCount > 0 else { return "待命" }
        if let active = activeShot, let idx = countedShots.firstIndex(where: { $0.id == active.id }) {
            return "\(idx + 1)/\(totalCount) \(active.title.isEmpty ? "第\(idx + 1)张" : active.title)"
        }
        return isComplete ? "\(passedCount)/\(totalCount) 全部通过" : "\(passedCount)/\(totalCount)"
    }

    public func shot(withID id: String) -> PlannedShot? { shots.first { $0.id == id } }

    public func updatingShot(id: String, _ transform: (inout PlannedShot) -> Void) -> ShootPlan {
        var copy = self
        if let index = copy.shots.firstIndex(where: { $0.id == id }) { transform(&copy.shots[index]) }
        return copy
    }

    public func recordingCapture(shotID: String, planShotID: String?) -> ShootPlan {
        guard let targetID = resolvePlanShotID(planShotID) else { return self }
        return updatingShot(id: targetID) { shot in
            if !shot.capturedShotIDs.contains(shotID) {
                shot.capturedShotIDs.append(shotID)
                shot.attempts += 1
            }
            if shot.status == .pending { shot.status = .inProgress }
        }
    }

    public func applyingVerdict(planShotID: String?, shotID: String, passed: Bool, critique: String?) -> ShootPlan {
        guard let targetID = resolvePlanShotID(planShotID) else { return self }
        let trimmed = critique?.trimmingCharacters(in: .whitespacesAndNewlines)
        return updatingShot(id: targetID) { shot in
            if !shot.capturedShotIDs.contains(shotID) {
                shot.capturedShotIDs.append(shotID)
                shot.attempts += 1
            }
            if passed {
                shot.status = .passed
                shot.winningShotID = shotID
            } else {
                shot.status = .retaking
            }
            if let trimmed, !trimmed.isEmpty { shot.critique = trimmed }
        }
    }

    public func mergedPreservingProgress(from previous: ShootPlan?) -> ShootPlan {
        guard let previous else { return self }
        var copy = self
        copy.shots = shots.map { newShot in
            guard let old = previous.shot(withID: newShot.id) else { return newShot }
            var merged = newShot
            if merged.status == .pending { merged.status = old.status }
            if merged.capturedShotIDs.isEmpty { merged.capturedShotIDs = old.capturedShotIDs }
            merged.attempts = max(merged.attempts, old.attempts)
            if merged.winningShotID == nil { merged.winningShotID = old.winningShotID }
            if merged.critique == nil { merged.critique = old.critique }
            return merged
        }
        if copy.roomZones.isEmpty { copy.roomZones = previous.roomZones }
        if copy.roomNotes.isEmpty { copy.roomNotes = previous.roomNotes }
        if copy.missionGoal.isEmpty { copy.missionGoal = previous.missionGoal }
        if copy.targetStyle.isEmpty { copy.targetStyle = previous.targetStyle }
        return copy
    }

    public func clamped() -> ShootPlan {
        ShootPlan(
            missionGoal: String(missionGoal.prefix(60)),
            targetStyle: String(targetStyle.prefix(40)),
            roomNotes: String(roomNotes.prefix(120)),
            roomZones: Array(roomZones.prefix(Self.maxRoomZones)).map { $0.clamped() },
            shots: Array(shots.prefix(Self.maxShots)).map { $0.clamped() }
        )
    }

    private func resolvePlanShotID(_ planShotID: String?) -> String? {
        if let planShotID, shot(withID: planShotID) != nil { return planShotID }
        return activeShot?.id
    }

    private static func deduplicatedIDs(_ shots: [PlannedShot]) -> [PlannedShot] {
        var seen = Set<String>()
        return shots.enumerated().map { index, shot in
            var copy = shot
            if seen.contains(copy.id) {
                var bump = index + 1
                while seen.contains("\(copy.id)_\(bump)") { bump += 1 }
                copy.id = "\(copy.id)_\(bump)"
            }
            seen.insert(copy.id)
            return copy
        }
    }
}

// MARK: - Captured Shots (Memory-Safe: Lightweight Thumbnail Only)

/// Lightweight shot metadata safe to keep in `@Published AgentSessionSnapshot` (NO 1024px inspection JPEG!).
public struct CapturedAgentShot: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { shotID }
    public var shotID: String
    public var planShotID: String?
    public var phAssetLocalID: String?
    public var capturedAt: Date
    public var recipe: ColorRecipe
    public var verdictPassed: Bool?
    public var verdictReason: String?
    /// Lightweight gallery thumbnail (`<= 240px`, `~10 KB`).
    public var thumbnailData: Data?
    /// Optional lightweight ungraded original JPEG data for hold-to-compare before/after in Summary.
    public var originalUnfilteredData: Data?
    /// Vision Critic 0–100 aesthetic/technical score (`nil` when unrated).
    public var criticScore: Int?
    /// Concise Vision Critic issue tags (empty when spotless or unrated).
    public var criticIssues: [String]

    public init(
        shotID: String = UUID().uuidString,
        planShotID: String? = nil,
        phAssetLocalID: String? = nil,
        capturedAt: Date = Date(),
        recipe: ColorRecipe = .identity,
        verdictPassed: Bool? = nil,
        verdictReason: String? = nil,
        thumbnailData: Data? = nil,
        originalUnfilteredData: Data? = nil,
        criticScore: Int? = nil,
        criticIssues: [String] = []
    ) {
        let trimmedID = shotID.trimmingCharacters(in: .whitespacesAndNewlines)
        self.shotID = trimmedID.isEmpty ? UUID().uuidString : trimmedID
        self.planShotID = planShotID
        self.phAssetLocalID = phAssetLocalID
        self.capturedAt = capturedAt
        self.recipe = recipe
        self.verdictPassed = verdictPassed
        self.verdictReason = verdictReason
        self.thumbnailData = thumbnailData
        self.originalUnfilteredData = originalUnfilteredData
        self.criticScore = criticScore.map { min(max($0, 0), 100) }
        self.criticIssues = criticIssues
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    public var hasVerdict: Bool { verdictPassed != nil }

    public func withVerdict(passed: Bool, reason: String?) -> CapturedAgentShot {
        var copy = self
        copy.verdictPassed = passed
        let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.verdictReason = (trimmed?.isEmpty == false) ? trimmed : nil
        return copy
    }

    public func withCriticEvaluation(
        passed: Bool,
        reason: String?,
        score: Int?,
        issues: [String]
    ) -> CapturedAgentShot {
        var copy = withVerdict(passed: passed, reason: reason)
        copy.criticScore = score.map { min(max($0, 0), 100) }
        copy.criticIssues = issues
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return copy
    }
}

/// One-shot return value of `AgentHardwareBridge.captureShot`: pairs lightweight `CapturedAgentShot` with
/// the transient `1024px` `inspectionJPEG` consumed once by `FuguangAgentRuntime` and never stored in UI snapshots.
public struct AgentCaptureOutcome: Equatable, Sendable {
    public var shot: CapturedAgentShot
    public var inspectionJPEG: Data

    public init(shot: CapturedAgentShot, inspectionJPEG: Data) {
        self.shot = shot
        self.inspectionJPEG = inspectionJPEG
    }
}
