import Foundation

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
