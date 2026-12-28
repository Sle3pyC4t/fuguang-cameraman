import Foundation

// MARK: - SpatialGuidance (V2 Visual Alignment Protocol)

/// Discrete spatial camera movement instruction for idiot-proof visual arrow guidance.
public enum MoveDirection: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case left
    case right
    case up
    case down
    case closer
    case back
    case zoomIn
    case zoomOut
    case tiltUp
    case tiltDown
    case levelLeft
    case levelRight
    case holdStill

    /// Concise everyday plain-Chinese label (2–6 chars, zero photography jargon).
    public var defaultShortLabel: String {
        switch self {
        case .left: return "往左移"
        case .right: return "往右移"
        case .up: return "举高点"
        case .down: return "蹲低点"
        case .closer: return "凑近点"
        case .back: return "退后点"
        case .zoomIn: return "切2倍更干净"
        case .zoomOut: return "换广角"
        case .tiltUp: return "抬高镜头"
        case .tiltDown: return "压低镜头"
        case .levelLeft, .levelRight: return "拿正一点"
        case .holdStill: return "完美"
        }
    }

    /// Formats a context-accurate plain-Chinese cue incorporating actual recommended zoom factor
    /// (e.g. `.zoomIn` + `4.0` -> `"切4倍更干净"`, `.zoomOut` + `0.5` -> `"切0.5倍广角"`, `.zoomOut` + `1.0` -> `"切1倍"`).
    public func formattedShortLabel(recommendedZoomFactor: Double?) -> String {
        guard let zoom = recommendedZoomFactor, zoom.isFinite, zoom > 0 else {
            return defaultShortLabel
        }
        let roundedInt = zoom.rounded()
        let zoomText = abs(zoom - roundedInt) < 0.05
            ? "\(Int(roundedInt))"
            : String(format: "%.1f", zoom)

        switch self {
        case .zoomIn:
            return "切\(zoomText)倍更干净"
        case .zoomOut:
            return zoom < 1.0 ? "切\(zoomText)倍广角" : "切\(zoomText)倍"
        default:
            return defaultShortLabel
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let raw = try? container.decode(String.self) else {
            self = .holdStill
            return
        }
        if let exact = MoveDirection(rawValue: raw) {
            self = exact
            return
        }
        let normalized = raw
            .lowercased()
            .replacingOccurrences(of: "_", with: "")
            .replacingOccurrences(of: "-", with: "")
            .replacingOccurrences(of: " ", with: "")
        switch normalized {
        case "left", "moveleft", "panleft":
            self = .left
        case "right", "moveright", "panright":
            self = .right
        case "up", "moveup", "higher":
            self = .up
        case "down", "movedown", "lower":
            self = .down
        case "closer", "forward", "stepin":
            self = .closer
        case "back", "backward", "stepback", "away":
            self = .back
        case "zoomin", "zoom", "2x", "telephoto", "tighter":
            self = .zoomIn
        case "zoomout", "wide", "ultrawide", "0.5x", "wider":
            self = .zoomOut
        case "tiltup", "pitchup", "lookup":
            self = .tiltUp
        case "tiltdown", "pitchdown", "lookdown":
            self = .tiltDown
        case "levelleft", "rollleft", "tiltleft", "rotateleft":
            self = .levelLeft
        case "levelright", "rollright", "tiltright", "rotateright":
            self = .levelRight
        case "holdstill", "hold", "still", "aligned", "perfect", "none", "ok":
            self = .holdStill
        default:
            self = .holdStill
        }
    }
}

/// Qualitative movement magnitude paired with `MoveDirection`.
public enum MoveAmount: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case none
    case small
    case medium
    case large

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let raw = try? container.decode(String.self) else {
            self = .none
            return
        }
        if let exact = MoveAmount(rawValue: raw) {
            self = exact
            return
        }
        switch raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "none", "zero", "aligned":
            self = .none
        case "small", "slight", "tiny", "little", "subtle":
            self = .small
        case "medium", "moderate", "mid", "normal":
            self = .medium
        case "large", "big", "far", "major":
            self = .large
        default:
            self = .none
        }
    }
}

/// Structured spatial guidance driving 60fps local motion reticle alignment and concise directional arrows.
public struct SpatialGuidance: Codable, Equatable, Hashable, Sendable {
    public var direction: MoveDirection
    public var amount: MoveAmount
    /// Current subject center in normalized `[0, 1]` top-left frame coordinates.
    public var currentSubjectPoint: NormalizedPoint?
    /// Ideal target point in normalized `[0, 1]` top-left frame coordinates.
    public var targetPoint: NormalizedPoint?
    /// Required pitch adjustment in degrees (`-30...30`, `+` tilt up, `-` tilt down).
    public var pitchDeltaDegrees: Double
    /// Required roll adjustment in degrees (`-30...30`, `+` CW, `-` CCW).
    public var rollDeltaDegrees: Double
    /// Required yaw adjustment in degrees (`-30...30`, `+` pan right, `-` pan left).
    public var yawDeltaDegrees: Double
    /// Concise plain-Chinese instruction (2–5 chars), falling back to `direction.defaultShortLabel`.
    public var shortLabel: String
    /// True when framing is already aligned and ready to shoot.
    public var isAligned: Bool
    /// Optional optical zoom factor recommended when `direction` is `.zoomIn` or `.zoomOut` (e.g. `2.0`, `0.5`).
    public var recommendedZoomFactor: Double?

    /// Canonical aligned guidance state (`holdStill` / `none` / `"完美"` / `isAligned: true`).
    public static let aligned = SpatialGuidance(
        direction: .holdStill,
        amount: .none,
        currentSubjectPoint: nil,
        targetPoint: nil,
        pitchDeltaDegrees: 0.0,
        rollDeltaDegrees: 0.0,
        yawDeltaDegrees: 0.0,
        shortLabel: MoveDirection.holdStill.defaultShortLabel,
        isAligned: true,
        recommendedZoomFactor: nil
    )

    public init(
        direction: MoveDirection = .holdStill,
        amount: MoveAmount = .none,
        currentSubjectPoint: NormalizedPoint? = nil,
        targetPoint: NormalizedPoint? = nil,
        pitchDeltaDegrees: Double = 0.0,
        rollDeltaDegrees: Double = 0.0,
        yawDeltaDegrees: Double = 0.0,
        shortLabel: String = "",
        isAligned: Bool = false,
        recommendedZoomFactor: Double? = nil
    ) {
        self.direction = direction
        self.amount = amount
        self.currentSubjectPoint = currentSubjectPoint
        self.targetPoint = targetPoint
        self.pitchDeltaDegrees = pitchDeltaDegrees
        self.rollDeltaDegrees = rollDeltaDegrees
        self.yawDeltaDegrees = yawDeltaDegrees
        let trimmed = shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        self.shortLabel = trimmed.isEmpty ? direction.defaultShortLabel : trimmed
        self.isAligned = isAligned
        self.recommendedZoomFactor = recommendedZoomFactor
    }

    private enum CodingKeys: String, CodingKey {
        case direction
        case amount
        case currentSubjectPoint
        case targetPoint
        case pitchDeltaDegrees
        case rollDeltaDegrees
        case yawDeltaDegrees
        case shortLabel
        case isAligned
        case recommendedZoomFactor
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedDirection = (try? c.decodeIfPresent(MoveDirection.self, forKey: .direction)) ?? .holdStill
        let defaultAmount: MoveAmount = (decodedDirection == .holdStill) ? .none : .small
        let decodedAmount = (try? c.decodeIfPresent(MoveAmount.self, forKey: .amount)) ?? defaultAmount
        let decodedSubject = try? c.decodeIfPresent(NormalizedPoint.self, forKey: .currentSubjectPoint)
        let decodedTarget = try? c.decodeIfPresent(NormalizedPoint.self, forKey: .targetPoint)
        let pitch = c.decodeLossyDouble(forKey: .pitchDeltaDegrees) ?? 0.0
        let roll = c.decodeLossyDouble(forKey: .rollDeltaDegrees) ?? 0.0
        let yaw = c.decodeLossyDouble(forKey: .yawDeltaDegrees) ?? 0.0
        let rawLabel = (try? c.decodeIfPresent(String.self, forKey: .shortLabel))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let decodedAligned = (try? c.decodeIfPresent(Bool.self, forKey: .isAligned)) ?? (decodedDirection == .holdStill && decodedAmount == .none)
        let decodedZoom = c.decodeLossyDouble(forKey: .recommendedZoomFactor)

        self.direction = decodedDirection
        self.amount = decodedAmount
        self.currentSubjectPoint = decodedSubject
        self.targetPoint = decodedTarget
        self.pitchDeltaDegrees = pitch
        self.rollDeltaDegrees = roll
        self.yawDeltaDegrees = yaw
        self.shortLabel = rawLabel.isEmpty ? decodedDirection.defaultShortLabel : rawLabel
        self.isAligned = decodedAligned
        self.recommendedZoomFactor = decodedZoom.flatMap { ($0.isFinite && $0 > 0) ? $0 : nil }
    }

    /// Clamps angular deltas to `-30...30°`, points to `[0, 1]`, zoom to `0.5...10.0`, and guarantees a non-empty plain-Chinese label.
    public func clamped() -> SpatialGuidance {
        let trimmed = shortLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedZoom = recommendedZoomFactor.flatMap { value -> Double? in
            guard value.isFinite, value > 0 else { return nil }
            return clampFinite(value, to: 0.5...10.0, fallback: 1.0)
        }
        return SpatialGuidance(
            direction: direction,
            amount: amount,
            currentSubjectPoint: currentSubjectPoint?.clamped(to: 0.0...1.0),
            targetPoint: targetPoint?.clamped(to: 0.0...1.0),
            pitchDeltaDegrees: clampFinite(pitchDeltaDegrees, to: -30.0...30.0, fallback: 0.0),
            rollDeltaDegrees: clampFinite(rollDeltaDegrees, to: -30.0...30.0, fallback: 0.0),
            yawDeltaDegrees: clampFinite(yawDeltaDegrees, to: -30.0...30.0, fallback: 0.0),
            shortLabel: trimmed.isEmpty ? direction.defaultShortLabel : trimmed,
            isAligned: isAligned,
            recommendedZoomFactor: clampedZoom
        )
    }
}
