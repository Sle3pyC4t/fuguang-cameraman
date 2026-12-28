import CoreGraphics
import Foundation

// MARK: - Normalized Geometry Primitives

/// Normalized 2D point used for focus/exposure points (`0...1`) and crop center offsets (`-0.5...0.5`).
public struct NormalizedPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public static let zero = NormalizedPoint(x: 0.0, y: 0.0)
    public static let center = NormalizedPoint(x: 0.5, y: 0.5)

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    private enum CodingKeys: String, CodingKey {
        case x, y
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.x = c.decodeLossyDouble(forKey: .x) ?? 0.0
        self.y = c.decodeLossyDouble(forKey: .y) ?? 0.0
    }

    public var cgPoint: CGPoint {
        CGPoint(x: x, y: y)
    }

    public func clamped(to range: ClosedRange<Double> = 0.0...1.0) -> NormalizedPoint {
        let fallback = (range.lowerBound + range.upperBound) * 0.5
        return NormalizedPoint(
            x: clampFinite(x, to: range, fallback: fallback),
            y: clampFinite(y, to: range, fallback: fallback)
        )
    }
}

/// Normalized rectangle in `[0, 1]` top-left coordinate space (`x`, `y`, `w`, `h`).
public struct NormalizedRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }

    private enum CodingKeys: String, CodingKey {
        case x, y, w, h
        case width, height
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.x = c.decodeLossyDouble(forKey: .x) ?? 0.0
        self.y = c.decodeLossyDouble(forKey: .y) ?? 0.0
        self.w = c.decodeLossyDouble(forKey: .w) ?? c.decodeLossyDouble(forKey: .width) ?? 0.0
        self.h = c.decodeLossyDouble(forKey: .h) ?? c.decodeLossyDouble(forKey: .height) ?? 0.0
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(x, forKey: .x)
        try c.encode(y, forKey: .y)
        try c.encode(w, forKey: .w)
        try c.encode(h, forKey: .h)
    }

    public var width: Double { w }
    public var height: Double { h }
    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + w }
    public var maxY: Double { y + h }
    public var midX: Double { x + w * 0.5 }
    public var midY: Double { y + h * 0.5 }
    public var center: NormalizedPoint { NormalizedPoint(x: midX, y: midY) }

    public var cgRect: CGRect {
        CGRect(x: x, y: y, width: w, height: h)
    }

    /// Clamps origin and dimensions cleanly inside `[0, 1] x [0, 1]`.
    public func clamped() -> NormalizedRect {
        let clampedX = clampFinite(x, to: 0.0...1.0, fallback: 0.0)
        let clampedY = clampFinite(y, to: 0.0...1.0, fallback: 0.0)
        let clampedW = clampFinite(w, to: 0.0...(1.0 - clampedX), fallback: 0.0)
        let clampedH = clampFinite(h, to: 0.0...(1.0 - clampedY), fallback: 0.0)
        return NormalizedRect(x: clampedX, y: clampedY, w: clampedW, h: clampedH)
    }
}

/// Composition guide box in normalized viewfinder coordinates (`0...1`).
public typealias GuideBox = NormalizedRect

// MARK: - V2.4 Subject Alignment & Disambiguation Models

/// Indicates whether the camera scene has a single clear subject or multiple competing candidates.
public enum SubjectIntentStatus: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case clear
    case ambiguous

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let raw = try? container.decode(String.self) else {
            self = .clear
            return
        }
        if let exact = SubjectIntentStatus(rawValue: raw) {
            self = exact
            return
        }
        switch raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
        case "ambiguous", "unclear", "multiple", "choose", "cluttered", "unknown":
            self = .ambiguous
        default:
            self = .clear
        }
    }
}

/// A visible candidate subject proposed by AI when a cluttered scene has multiple competing focal points.
public struct SubjectCandidate: Codable, Equatable, Hashable, Identifiable, Sendable {
    public var id: String
    /// Short plain-Chinese object name (2–6 chars, e.g. `"蓝色天桥"`, `"红色巴士"`).
    public var name: String
    /// Bounding box in upright physical-orientation `[0..1]` top-left normalized coordinates.
    public var box: NormalizedRect
    /// Short plain-Chinese shooting idea (`<= 12` chars, e.g. `"切2倍更有港味"`).
    public var hint: String

    public init(
        id: String = "",
        name: String,
        box: NormalizedRect,
        hint: String = ""
    ) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        self.id = trimmedID.isEmpty ? Self.deterministicID(name: trimmedName, box: box) : trimmedID
        self.name = trimmedName
        self.box = box
        self.hint = hint.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, box, hint
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = (try? c.decodeIfPresent(String.self, forKey: .name))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let decodedBox = (try? c.decodeIfPresent(NormalizedRect.self, forKey: .box)) ?? NormalizedRect(x: 0.25, y: 0.25, w: 0.5, h: 0.5)
        let rawID = (try? c.decodeIfPresent(String.self, forKey: .id))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawHint = (try? c.decodeIfPresent(String.self, forKey: .hint))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        self.id = rawID.isEmpty ? Self.deterministicID(name: rawName, box: decodedBox) : rawID
        self.name = rawName
        self.box = decodedBox
        self.hint = rawHint
    }

    public func clamped() -> SubjectCandidate {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedBox = box.clamped()
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedHint = hint.trimmingCharacters(in: .whitespacesAndNewlines)
        return SubjectCandidate(
            id: trimmedID.isEmpty ? Self.deterministicID(name: trimmedName, box: clampedBox) : trimmedID,
            name: trimmedName,
            box: clampedBox,
            hint: trimmedHint
        )
    }

    private static func deterministicID(name: String, box: NormalizedRect) -> String {
        let slug = name.replacingOccurrences(of: " ", with: "_")
        let cx = Int((clampFinite(box.midX, to: 0.0...1.0, fallback: 0.5) * 100.0).rounded())
        let cy = Int((clampFinite(box.midY, to: 0.0...1.0, fallback: 0.5) * 100.0).rounded())
        if !slug.isEmpty {
            return "cand_\(slug)_\(cx)_\(cy)"
        }
        return "cand_\(cx)_\(cy)"
    }
}

/// How the user explicitly selected their intended shooting subject on the viewfinder.
public enum UserSubjectSelectionMode: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case candidateTap
    case screenTap
    case freehandLasso

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let raw = try? container.decode(String.self) else {
            self = .screenTap
            return
        }
        if let exact = UserSubjectSelectionMode(rawValue: raw) {
            self = exact
            return
        }
        switch raw.lowercased().replacingOccurrences(of: "_", with: "").replacingOccurrences(of: "-", with: "") {
        case "candidatetap", "candidate", "chip":
            self = .candidateTap
        case "freehandlasso", "lasso", "circle", "draw":
            self = .freehandLasso
        default:
            self = .screenTap
        }
    }
}

/// Explicit user-selected subject target in UPRIGHT physical-orientation `[0..1]` top-left normalized coordinates.
public struct UserSubjectSelection: Codable, Equatable, Hashable, Sendable {
    public var name: String?
    /// Bounding box in UPRIGHT physical-orientation `[0..1]` top-left coordinates.
    public var normalizedBox: NormalizedRect
    /// Focus / center point in UPRIGHT physical-orientation `[0..1]` top-left coordinates.
    public var normalizedPoint: NormalizedPoint
    public var mode: UserSubjectSelectionMode

    public init(
        name: String? = nil,
        normalizedBox: NormalizedRect,
        normalizedPoint: NormalizedPoint? = nil,
        mode: UserSubjectSelectionMode
    ) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.name = (trimmed?.isEmpty == false) ? trimmed : nil
        self.normalizedBox = normalizedBox
        self.normalizedPoint = normalizedPoint ?? normalizedBox.center
        self.mode = mode
    }

    private enum CodingKeys: String, CodingKey {
        case name, normalizedBox, normalizedPoint, mode
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let rawName = (try? c.decodeIfPresent(String.self, forKey: .name))?.trimmingCharacters(in: .whitespacesAndNewlines)
        let box = (try? c.decodeIfPresent(NormalizedRect.self, forKey: .normalizedBox)) ?? NormalizedRect(x: 0.35, y: 0.35, w: 0.3, h: 0.3)
        let point = (try? c.decodeIfPresent(NormalizedPoint.self, forKey: .normalizedPoint)) ?? box.center
        let mode = (try? c.decodeIfPresent(UserSubjectSelectionMode.self, forKey: .mode)) ?? .screenTap

        self.name = (rawName?.isEmpty == false) ? rawName : nil
        self.normalizedBox = box
        self.normalizedPoint = point
        self.mode = mode
    }

    public func clamped() -> UserSubjectSelection {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        let clampedBox = normalizedBox.clamped()
        let clampedPoint = normalizedPoint.clamped(to: 0.0...1.0)
        return UserSubjectSelection(
            name: (trimmed?.isEmpty == false) ? trimmed : nil,
            normalizedBox: clampedBox,
            normalizedPoint: clampedPoint,
            mode: mode
        )
    }
}
