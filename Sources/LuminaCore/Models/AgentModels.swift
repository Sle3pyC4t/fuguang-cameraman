import Foundation

// MARK: - V4.0 Embodied Autonomous Photography Agent Models & Hardware Bridge Protocol
//
// Pure Foundation, 100% cross-platform (.macOS(.v14) / .iOS(.v18)), Sendable, zero UIKit/DockKit leakage.
// Resilient Codable decoders accept camelCase & snake_case keys, lossy numbers, and enum aliases.

// MARK: - Internal Flexible Decoding Helpers

internal struct AgentAnyCodingKey: CodingKey, Hashable {
    var stringValue: String
    var intValue: Int?

    init(_ string: String) { self.stringValue = string; self.intValue = nil }
    init?(stringValue: String) { self.stringValue = stringValue; self.intValue = nil }
    init?(intValue: Int) { self.stringValue = String(intValue); self.intValue = intValue }
}

internal extension KeyedDecodingContainer where Key == AgentAnyCodingKey {
    func agentDecode<T: Decodable>(_ type: T.Type, _ keys: [String]) -> T? {
        for name in keys {
            let key = AgentAnyCodingKey(name)
            if contains(key), let value = try? decodeIfPresent(T.self, forKey: key) { return value }
        }
        return nil
    }

    func agentString(_ keys: [String]) -> String? {
        for name in keys {
            let key = AgentAnyCodingKey(name)
            guard contains(key) else { continue }
            if let value = try? decodeIfPresent(String.self, forKey: key) {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if let value = try? decodeIfPresent(Double.self, forKey: key), value.isFinite {
                return String(value)
            }
        }
        return nil
    }

    func agentDouble(_ keys: [String]) -> Double? {
        for name in keys {
            let key = AgentAnyCodingKey(name)
            if contains(key), let value = decodeLossyDouble(forKey: key) { return value }
        }
        return nil
    }

    func agentInt(_ keys: [String]) -> Int? {
        for name in keys {
            let key = AgentAnyCodingKey(name)
            if contains(key), let value = decodeLossyInt(forKey: key) { return value }
        }
        return nil
    }

    func agentBool(_ keys: [String]) -> Bool? {
        for name in keys {
            let key = AgentAnyCodingKey(name)
            guard contains(key) else { continue }
            if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value }
            if let value = try? decodeIfPresent(Int.self, forKey: key) { return value != 0 }
            if let raw = try? decodeIfPresent(String.self, forKey: key) {
                switch raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
                case "true", "yes", "1", "on": return true
                case "false", "no", "0", "off": return false
                default: continue
                }
            }
        }
        return nil
    }

    func agentStringArray(_ keys: [String]) -> [String]? {
        for name in keys {
            let key = AgentAnyCodingKey(name)
            guard contains(key) else { continue }
            if let values = try? decodeIfPresent([String].self, forKey: key) {
                return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            }
            if let single = try? decodeIfPresent(String.self, forKey: key) {
                let trimmed = single.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? [] : [trimmed]
            }
        }
        return nil
    }
}

internal func agentNormalizedToken(_ raw: String) -> String {
    raw.lowercased()
        .replacingOccurrences(of: "_", with: "")
        .replacingOccurrences(of: "-", with: "")
        .replacingOccurrences(of: " ", with: "")
        .replacingOccurrences(of: "·", with: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
}

internal func agentWrappedDegrees(_ degrees: Double) -> Double {
    guard degrees.isFinite else { return 0.0 }
    var wrapped = degrees.truncatingRemainder(dividingBy: 360.0)
    if wrapped > 180.0 { wrapped -= 360.0 }
    if wrapped < -180.0 { wrapped += 360.0 }
    return wrapped
}

// MARK: - Framing & Physical Topology

/// Directional cue for handheld human-photographer moves (same camera-movement semantics as `MoveDirection`).
public typealias FramingDirection = MoveDirection

/// Apple DockKit system-tracking framing preference (maps 1:1 to `DockAccessory.FramingMode`).
public enum GimbalFramingMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case automatic
    case center
    case left
    case right
    case manual

    public var displayLabel: String {
        switch self {
        case .automatic: return "自动跟随"
        case .center: return "人在中间"
        case .left: return "人在左侧"
        case .right: return "人在右侧"
        case .manual: return "手动"
        }
    }

    public init?(tolerant raw: String) {
        if let exact = GimbalFramingMode(rawValue: raw) { self = exact; return }
        switch agentNormalizedToken(raw) {
        case "automatic", "auto", "default", "system", "track", "tracking", "follow": self = .automatic
        case "center", "centre", "middle", "centered", "framingcenter": self = .center
        case "left", "leftthird", "framingleft", "subjectleft": self = .left
        case "right", "rightthird", "framingright", "subjectright": self = .right
        case "manual", "off", "none", "fixed", "locked": self = .manual
        default: return nil
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = (try? decoder.singleValueContainer().decode(String.self)) ?? ""
        self = GimbalFramingMode(tolerant: raw) ?? .automatic
    }
}

/// 3-role physical shooting topology so the Agent never issues physically impossible instructions.
public enum ShootingRole: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    /// Flow 2 Pro (Apple DockKit) docked — motors pan/tilt & track; user poses.
    case soloGimbal
    /// No gimbal + stationary phone propped on table/cup/tripod — NEVER ask user to move/wave phone!
    case soloPropped
    /// No gimbal + handheld (40cm) — user holds phone shooting friend/pet/food; separate hand vs subject cues.
    case handheldPhotographer

    public var displayLabel: String {
        switch self {
        case .soloGimbal: return "云台自拍"
        case .soloPropped: return "固定自拍"
        case .handheldPhotographer: return "手持拍"
        }
    }

    public var promptDescription: String {
        switch self {
        case .soloGimbal:
            return "形态：云台自拍（soloGimbal）。Flow 2 Pro 电动云台已连接，move_camera 直接控制云台，移动前必须通过 while_acting_speech 预告。"
        case .soloPropped:
            return "形态：固定自拍（soloPropped）。手机靠在水杯/支架上静止，严禁让用户拿手机扫房间或挪手机！只指挥人调整站位/姿势，或用焦段微调取景。"
        case .handheldPhotographer:
            return "形态：手持帮拍（handheldPhotographer）。用户手持手机拍他人/宠物/静物，口令清晰区分「持机人挪手」与「被拍对象动作」，美食/静物 1–2 张速拍出片。"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = agentNormalizedToken((try? decoder.singleValueContainer().decode(String.self)) ?? "")
        switch raw {
        case "sologimbal", "gimbal", "dockkit": self = .soloGimbal
        case "solopropped", "propped", "stationary", "tripod", "solo": self = .soloPropped
        default: self = .handheldPhotographer
        }
    }
}

/// Public vs private acoustic & environmental directing policy.
public enum EnvironmentPolicy: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    /// Home / private studio: loud speaker, bold lighting/curtain commands, optional scan.
    case privateStudio
    /// Café / restaurant / outdoors: muted/earbuds/text only, FORBID commanding lights/curtains or scanning strangers!
    case publicSpace

    public var displayLabel: String {
        switch self {
        case .privateStudio: return "私密外放"
        case .publicSpace: return "公共静音"
        }
    }

    public var promptDescription: String {
        switch self {
        case .privateStudio:
            return "环境：私密空间（privateStudio）。可大音量外放，可果断指挥关顶灯、拉窗帘或寻找更佳窗光。"
        case .publicSpace:
            return "环境：公共场合（publicSpace）。严禁命令关灯、拉窗帘或 360° 扫射陌生人！静音/耳机低打扰，只靠站位、微调姿势与焦段出片。"
        }
    }

    public init(from decoder: Decoder) throws {
        let raw = agentNormalizedToken((try? decoder.singleValueContainer().decode(String.self)) ?? "")
        switch raw {
        case "publicspace", "public", "quiet", "muted", "cafe", "outdoor", "outdoors":
            self = .publicSpace
        default:
            self = .privateStudio
        }
    }
}

/// Physical actuator currently holding/moving the iPhone.
public enum ActuatorMode: Codable, Equatable, Hashable, Sendable {
    case dockKitGimbal(
        accessoryName: String,
        supportsPan: Bool,
        supportsTilt: Bool,
        supportsRoll: Bool,
        currentYawDeg: Double,
        currentPitchDeg: Double,
        trackingMode: GimbalFramingMode
    )
    /// Stationary phone propped on a table, cup, or static tripod (gyro quiet).
    case stationaryProp(orientationDegrees: Double)
    /// Handheld phone operated by a human photographer.
    case humanHandheld(orientationDegrees: Double)

    public static let defaultHandheld = ActuatorMode.humanHandheld(orientationDegrees: 0.0)

    public var isGimbalConnected: Bool {
        if case .dockKitGimbal = self { return true }
        return false
    }

    public var isStationaryProp: Bool {
        if case .stationaryProp = self { return true }
        return false
    }

    public var defaultShootingRole: ShootingRole {
        switch self {
        case .dockKitGimbal: return .soloGimbal
        case .stationaryProp: return .soloPropped
        case .humanHandheld: return .handheldPhotographer
        }
    }

    /// Strips common vendor prefix (`"Insta360 Flow 2 Pro"` -> `"Flow 2 Pro"`).
    public var shortAccessoryName: String? {
        guard case .dockKitGimbal(let name, _, _, _, _, _, _) = self else { return nil }
        var trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["Insta360 ", "insta360 ", "INSTA360 "] where trimmed.hasPrefix(prefix) {
            trimmed = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed.isEmpty ? "电动云台" : trimmed
    }

    /// Plain-Chinese friendly badge (`"Flow 2 Pro"` / `"固定自拍"` / `"手持拍"`).
    public var displayBadge: String {
        switch self {
        case .dockKitGimbal: return shortAccessoryName ?? "电动云台"
        case .stationaryProp: return "固定自拍"
        case .humanHandheld: return "手持拍"
        }
    }

    public var promptDescription: String {
        switch self {
        case .dockKitGimbal(let name, let pan, let tilt, let roll, let yaw, let pitch, let tracking):
            let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let axes = [pan ? "水平" : nil, tilt ? "俯仰" : nil, roll ? "横滚" : nil].compactMap { $0 }.joined(separator: "/")
            return "硬件：已连接「\(label.isEmpty ? "电动云台" : label)」（支持\(axes.isEmpty ? "转动" : axes)），当前 yaw \(String(format: "%.1f", agentWrappedDegrees(yaw)))° / pitch \(String(format: "%.1f", pitch.isFinite ? pitch : 0.0))°，跟踪 \(tracking.rawValue)。"
        case .stationaryProp(let orientation):
            return "硬件：无云台，手机固定摆放（朝向约 \(String(format: "%.0f", agentWrappedDegrees(orientation)))°），不可动手机，请引导人移动或调焦。"
        case .humanHandheld(let orientation):
            return "硬件：无云台，用户手持拍摄（朝向约 \(String(format: "%.0f", agentWrappedDegrees(orientation)))°），move_camera 会配合屏幕箭头指引用户挪手。"
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type, accessoryName, supportsPan, supportsTilt, supportsRoll
        case currentYawDeg, currentPitchDeg, trackingMode, orientationDegrees
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AgentAnyCodingKey.self)
        let rawType = agentNormalizedToken(c.agentString(["type", "mode", "kind"]) ?? "")
        let accessoryName = c.agentString(["accessoryName", "accessory_name", "name"])
        let orientation = c.agentDouble(["orientationDegrees", "orientation_degrees", "orientation"]) ?? 0.0

        switch rawType {
        case "dockkitgimbal", "dockkit", "gimbal", "dock", "docked", "motorized":
            self = .dockKitGimbal(
                accessoryName: accessoryName ?? "",
                supportsPan: c.agentBool(["supportsPan", "supports_pan"]) ?? true,
                supportsTilt: c.agentBool(["supportsTilt", "supports_tilt"]) ?? true,
                supportsRoll: c.agentBool(["supportsRoll", "supports_roll"]) ?? false,
                currentYawDeg: c.agentDouble(["currentYawDeg", "current_yaw_deg", "yaw"]) ?? 0.0,
                currentPitchDeg: c.agentDouble(["currentPitchDeg", "current_pitch_deg", "pitch"]) ?? 0.0,
                trackingMode: c.agentDecode(GimbalFramingMode.self, ["trackingMode", "tracking_mode"]) ?? .automatic
            )
        case "stationaryprop", "stationary", "propped", "tripod":
            self = .stationaryProp(orientationDegrees: orientation)
        case "humanhandheld", "handheld", "humanstand", "human", "hand":
            self = .humanHandheld(orientationDegrees: orientation)
        default:
            if let accessoryName {
                self = .dockKitGimbal(
                    accessoryName: accessoryName,
                    supportsPan: c.agentBool(["supportsPan", "supports_pan"]) ?? true,
                    supportsTilt: c.agentBool(["supportsTilt", "supports_tilt"]) ?? true,
                    supportsRoll: c.agentBool(["supportsRoll", "supports_roll"]) ?? false,
                    currentYawDeg: c.agentDouble(["currentYawDeg", "current_yaw_deg", "yaw"]) ?? 0.0,
                    currentPitchDeg: c.agentDouble(["currentPitchDeg", "current_pitch_deg", "pitch"]) ?? 0.0,
                    trackingMode: c.agentDecode(GimbalFramingMode.self, ["trackingMode", "tracking_mode"]) ?? .automatic
                )
            } else {
                self = .humanHandheld(orientationDegrees: orientation)
            }
        }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .dockKitGimbal(let name, let pan, let tilt, let roll, let yaw, let pitch, let tracking):
            try c.encode("dockKitGimbal", forKey: .type)
            try c.encode(name, forKey: .accessoryName)
            try c.encode(pan, forKey: .supportsPan)
            try c.encode(tilt, forKey: .supportsTilt)
            try c.encode(roll, forKey: .supportsRoll)
            try c.encode(yaw.isFinite ? yaw : 0.0, forKey: .currentYawDeg)
            try c.encode(pitch.isFinite ? pitch : 0.0, forKey: .currentPitchDeg)
            try c.encode(tracking, forKey: .trackingMode)
        case .stationaryProp(let orientation):
            try c.encode("stationaryProp", forKey: .type)
            try c.encode(orientation.isFinite ? orientation : 0.0, forKey: .orientationDegrees)
        case .humanHandheld(let orientation):
            try c.encode("humanHandheld", forKey: .type)
            try c.encode(orientation.isFinite ? orientation : 0.0, forKey: .orientationDegrees)
        }
    }
}

// MARK: - Capture Style & Studio Light Controls

/// Shutter execution style for atomic `capture_shot`.
public enum AgentCaptureStyle: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case stillCountdown
    case candidMotion
    case burstBest

    public var displayLabel: String {
        switch self {
        case .stillCountdown: return "定格倒计时"
        case .candidMotion: return "微动态抓拍"
        case .burstBest: return "连拍选优"
        }
    }

    /// True when capture runs a rapid HEIF-only multi-frame burst and picks the sharpest open-eye frame.
    public var isMultiFrameBurst: Bool {
        self == .candidMotion || self == .burstBest
    }

    public init(from decoder: Decoder) throws {
        let raw = agentNormalizedToken((try? decoder.singleValueContainer().decode(String.self)) ?? "")
        switch raw {
        case "candidmotion", "candid", "motion", "live": self = .candidMotion
        case "burstbest", "burst", "multi": self = .burstBest
        default: self = .stillCountdown
        }
    }
}

/// Phone physical fill-light mode driven by `control_studio_light`.
public enum StudioLightMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case off
    case screenRing
    case rearTorch

    public init(from decoder: Decoder) throws {
        let raw = agentNormalizedToken((try? decoder.singleValueContainer().decode(String.self)) ?? "")
        switch raw {
        case "screenring", "screen", "ring", "softbox", "front": self = .screenRing
        case "reartorch", "torch", "flash", "led", "rear": self = .rearTorch
        default: self = .off
        }
    }
}

/// Color warmth for screen softbox fill light.
public enum StudioLightWarmth: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case warm
    case neutral
    case cool

    public init(from decoder: Decoder) throws {
        let raw = agentNormalizedToken((try? decoder.singleValueContainer().decode(String.self)) ?? "")
        switch raw {
        case "warm", "amber", "golden", "sunset": self = .warm
        case "cool", "blue", "daylight", "cold": self = .cool
        default: self = .neutral
        }
    }
}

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

    public init(
        shotID: String = UUID().uuidString,
        planShotID: String? = nil,
        phAssetLocalID: String? = nil,
        capturedAt: Date = Date(),
        recipe: ColorRecipe = .identity,
        verdictPassed: Bool? = nil,
        verdictReason: String? = nil,
        thumbnailData: Data? = nil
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
    }

    public var hasVerdict: Bool { verdictPassed != nil }

    public func withVerdict(passed: Bool, reason: String?) -> CapturedAgentShot {
        var copy = self
        copy.verdictPassed = passed
        let trimmed = reason?.trimmingCharacters(in: .whitespacesAndNewlines)
        copy.verdictReason = (trimmed?.isEmpty == false) ? trimmed : nil
        return copy
    }
}

/// One-shot return value of `AgentHardwareBridge.captureShot`: pairs lightweight `CapturedAgentShot` with
/// the transient `1024px` `inspectionJPEG` consumed once by `LuminaAgentRuntime` and never stored in UI snapshots.
public struct AgentCaptureOutcome: Equatable, Sendable {
    public var shot: CapturedAgentShot
    public var inspectionJPEG: Data

    public init(shot: CapturedAgentShot, inspectionJPEG: Data) {
        self.shot = shot
        self.inspectionJPEG = inspectionJPEG
    }
}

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
        wrapSummary: String? = nil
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

/// Embodied hardware surface driven by `LuminaAgentRuntime` across all 3 physical roles and both policies.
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
