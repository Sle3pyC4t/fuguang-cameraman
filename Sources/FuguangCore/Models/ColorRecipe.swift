import Foundation

// MARK: - Internal Numeric & Resilient Decoding Helpers

internal func clampFinite(_ value: Double, to range: ClosedRange<Double>, fallback: Double) -> Double {
    guard value.isFinite else { return fallback }
    return min(max(value, range.lowerBound), range.upperBound)
}

internal func clampFinite(_ value: Float, to range: ClosedRange<Float>, fallback: Float) -> Float {
    guard value.isFinite else { return fallback }
    return min(max(value, range.lowerBound), range.upperBound)
}

internal extension KeyedDecodingContainer {
    func decodeLossyDouble(forKey key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) {
            return value.isFinite ? value : nil
        }
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return Double(value)
        }
        if let raw = try? decodeIfPresent(String.self, forKey: key),
           let parsed = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed.isFinite {
            return parsed
        }
        return nil
    }

    func decodeLossyFloat(forKey key: Key) -> Float? {
        guard let value = decodeLossyDouble(forKey: key) else { return nil }
        return Float(value)
    }

    func decodeLossyInt(forKey key: Key) -> Int? {
        if let value = try? decodeIfPresent(Int.self, forKey: key) {
            return value
        }
        if let value = try? decodeIfPresent(Double.self, forKey: key), value.isFinite {
            return Int(value.rounded())
        }
        if let raw = try? decodeIfPresent(String.self, forKey: key),
           let parsed = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)),
           parsed.isFinite {
            return Int(parsed.rounded())
        }
        return nil
    }
}

// MARK: - GlobalAdjustments

/// Global exposure, tone, white-balance, and color saturation adjustments.
public struct GlobalAdjustments: Codable, Equatable, Hashable, Sendable {
    /// Exposure shift in EV (`-3.0 ... +3.0`, neutral `0.0`).
    public var exposure: Double
    /// Contrast multiplier (`0.5 ... 1.75`, neutral `1.0`).
    public var contrast: Double
    /// Highlights recovery/boost (`-1.0 ... +1.0`, neutral `0.0`).
    public var highlights: Double
    /// Shadows lift/deepen (`-1.0 ... +1.0`, neutral `0.0`).
    public var shadows: Double
    /// Black point shift (`-0.5 ... +0.5`, neutral `0.0`).
    public var blacks: Double
    /// White point shift (`-0.5 ... +0.5`, neutral `0.0`).
    public var whites: Double
    /// Color temperature shift in Kelvin (`-3000 ... +3000`, neutral `0.0`).
    public var temperatureDelta: Double
    /// Green-magenta tint shift (`-100 ... +100`, neutral `0.0`).
    public var tintDelta: Double
    /// Vibrance boost (`-1.0 ... +1.0`, neutral `0.0`).
    public var vibrance: Double
    /// Saturation delta (`-1.0 ... +1.0`, where `0.0` is neutral and `-1.0` is monochrome).
    public var saturation: Double

    public static let identity = GlobalAdjustments()

    public init(
        exposure: Double = 0.0,
        contrast: Double = 1.0,
        highlights: Double = 0.0,
        shadows: Double = 0.0,
        blacks: Double = 0.0,
        whites: Double = 0.0,
        temperatureDelta: Double = 0.0,
        tintDelta: Double = 0.0,
        vibrance: Double = 0.0,
        saturation: Double = 0.0
    ) {
        self.exposure = exposure
        self.contrast = contrast
        self.highlights = highlights
        self.shadows = shadows
        self.blacks = blacks
        self.whites = whites
        self.temperatureDelta = temperatureDelta
        self.tintDelta = tintDelta
        self.vibrance = vibrance
        self.saturation = saturation
    }

    private enum CodingKeys: String, CodingKey {
        case exposure, contrast, highlights, shadows, blacks, whites
        case temperatureDelta, tintDelta, vibrance, saturation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.exposure = c.decodeLossyDouble(forKey: .exposure) ?? 0.0
        self.contrast = c.decodeLossyDouble(forKey: .contrast) ?? 1.0
        self.highlights = c.decodeLossyDouble(forKey: .highlights) ?? 0.0
        self.shadows = c.decodeLossyDouble(forKey: .shadows) ?? 0.0
        self.blacks = c.decodeLossyDouble(forKey: .blacks) ?? 0.0
        self.whites = c.decodeLossyDouble(forKey: .whites) ?? 0.0
        self.temperatureDelta = c.decodeLossyDouble(forKey: .temperatureDelta) ?? 0.0
        self.tintDelta = c.decodeLossyDouble(forKey: .tintDelta) ?? 0.0
        self.vibrance = c.decodeLossyDouble(forKey: .vibrance) ?? 0.0
        self.saturation = c.decodeLossyDouble(forKey: .saturation) ?? 0.0
    }

    public func clamped() -> GlobalAdjustments {
        GlobalAdjustments(
            exposure: clampFinite(exposure, to: -3.0...3.0, fallback: 0.0),
            contrast: clampFinite(contrast, to: 0.5...1.75, fallback: 1.0),
            highlights: clampFinite(highlights, to: -1.0...1.0, fallback: 0.0),
            shadows: clampFinite(shadows, to: -1.0...1.0, fallback: 0.0),
            blacks: clampFinite(blacks, to: -0.5...0.5, fallback: 0.0),
            whites: clampFinite(whites, to: -0.5...0.5, fallback: 0.0),
            temperatureDelta: clampFinite(temperatureDelta, to: -3000.0...3000.0, fallback: 0.0),
            tintDelta: clampFinite(tintDelta, to: -100.0...100.0, fallback: 0.0),
            vibrance: clampFinite(vibrance, to: -1.0...1.0, fallback: 0.0),
            saturation: clampFinite(saturation, to: -1.0...1.0, fallback: 0.0)
        )
    }

    /// Linearly blends between `.identity` (`strength = 0`) and `self` (`strength = 1`).
    public func interpolated(strength: Double) -> GlobalAdjustments {
        let t = clampFinite(strength, to: 0.0...1.0, fallback: 0.0)
        if t <= 0.0 { return .identity }
        if t >= 1.0 { return self }
        return GlobalAdjustments(
            exposure: exposure * t,
            contrast: 1.0 + (contrast - 1.0) * t,
            highlights: highlights * t,
            shadows: shadows * t,
            blacks: blacks * t,
            whites: whites * t,
            temperatureDelta: temperatureDelta * t,
            tintDelta: tintDelta * t,
            vibrance: vibrance * t,
            saturation: saturation * t
        )
    }
}

// MARK: - SplitToneAdjustments

/// Highlight and shadow split-toning parameters.
public struct SplitToneAdjustments: Codable, Equatable, Hashable, Sendable {
    /// Shadow tint hue in degrees (`0.0 ... 360.0`).
    public var shadowHue: Double
    /// Shadow tint saturation (`0.0 ... 1.0`, neutral `0.0`).
    public var shadowSaturation: Double
    /// Highlight tint hue in degrees (`0.0 ... 360.0`).
    public var highlightHue: Double
    /// Highlight tint saturation (`0.0 ... 1.0`, neutral `0.0`).
    public var highlightSaturation: Double
    /// Shadow/highlight split balance (`-1.0 ... +1.0`, neutral `0.0`).
    public var balance: Double

    public static let identity = SplitToneAdjustments()

    public init(
        shadowHue: Double = 0.0,
        shadowSaturation: Double = 0.0,
        highlightHue: Double = 0.0,
        highlightSaturation: Double = 0.0,
        balance: Double = 0.0
    ) {
        self.shadowHue = shadowHue
        self.shadowSaturation = shadowSaturation
        self.highlightHue = highlightHue
        self.highlightSaturation = highlightSaturation
        self.balance = balance
    }

    private enum CodingKeys: String, CodingKey {
        case shadowHue, shadowSaturation, highlightHue, highlightSaturation, balance
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.shadowHue = c.decodeLossyDouble(forKey: .shadowHue) ?? 0.0
        self.shadowSaturation = c.decodeLossyDouble(forKey: .shadowSaturation) ?? 0.0
        self.highlightHue = c.decodeLossyDouble(forKey: .highlightHue) ?? 0.0
        self.highlightSaturation = c.decodeLossyDouble(forKey: .highlightSaturation) ?? 0.0
        self.balance = c.decodeLossyDouble(forKey: .balance) ?? 0.0
    }

    public func clamped() -> SplitToneAdjustments {
        SplitToneAdjustments(
            shadowHue: clampFinite(shadowHue, to: 0.0...360.0, fallback: 0.0),
            shadowSaturation: clampFinite(shadowSaturation, to: 0.0...1.0, fallback: 0.0),
            highlightHue: clampFinite(highlightHue, to: 0.0...360.0, fallback: 0.0),
            highlightSaturation: clampFinite(highlightSaturation, to: 0.0...1.0, fallback: 0.0),
            balance: clampFinite(balance, to: -1.0...1.0, fallback: 0.0)
        )
    }

    /// Scales split-tone saturations and balance linearly while preserving target hues to prevent hue drift.
    public func interpolated(strength: Double) -> SplitToneAdjustments {
        let t = clampFinite(strength, to: 0.0...1.0, fallback: 0.0)
        if t <= 0.0 { return .identity }
        if t >= 1.0 { return self }
        return SplitToneAdjustments(
            shadowHue: shadowHue,
            shadowSaturation: shadowSaturation * t,
            highlightHue: highlightHue,
            highlightSaturation: highlightSaturation * t,
            balance: balance * t
        )
    }
}

// MARK: - ColorRecipe

/// Complete parametric, non-destructive color grading and framing specification (Protocol B).
/// Shared identically between 60fps viewfinder preview and full-resolution ProRAW/HEIF export.
public struct ColorRecipe: Codable, Equatable, Hashable, Sendable {
    public var styleName: String
    public var explanation: String
    public var global: GlobalAdjustments
    public var splitTone: SplitToneAdjustments
    public var film: FilmAdjustments
    public var local: LocalAdjustments
    public var geometry: GeometryAdjustments

    /// Neutral passthrough recipe that leaves pixels untouched.
    public static let identity = ColorRecipe()

    public init(
        styleName: String = "Original",
        explanation: String = "",
        global: GlobalAdjustments = .identity,
        splitTone: SplitToneAdjustments = .identity,
        film: FilmAdjustments = .identity,
        local: LocalAdjustments = .identity,
        geometry: GeometryAdjustments = .identity
    ) {
        self.styleName = styleName
        self.explanation = explanation
        self.global = global
        self.splitTone = splitTone
        self.film = film
        self.local = local
        self.geometry = geometry
    }

    private enum CodingKeys: String, CodingKey {
        case styleName, explanation, global, splitTone, film, local, geometry
    }

    /// Tolerant JSON initializer that cleanly fills missing or null nested keys with `.identity` defaults.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let decodedName = (try? c.decodeIfPresent(String.self, forKey: .styleName))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.styleName = (decodedName?.isEmpty == false) ? decodedName! : "Original"
        self.explanation = (try? c.decodeIfPresent(String.self, forKey: .explanation)) ?? ""
        self.global = (try? c.decodeIfPresent(GlobalAdjustments.self, forKey: .global)) ?? .identity
        self.splitTone = (try? c.decodeIfPresent(SplitToneAdjustments.self, forKey: .splitTone)) ?? .identity
        self.film = (try? c.decodeIfPresent(FilmAdjustments.self, forKey: .film)) ?? .identity
        self.local = (try? c.decodeIfPresent(LocalAdjustments.self, forKey: .local)) ?? .identity
        self.geometry = (try? c.decodeIfPresent(GeometryAdjustments.self, forKey: .geometry)) ?? .identity
    }

    /// Returns a sanitized copy with every numeric parameter clamped into safe photographic bounds.
    public func clamped() -> ColorRecipe {
        ColorRecipe(
            styleName: styleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Original" : styleName,
            explanation: explanation,
            global: global.clamped(),
            splitTone: splitTone.clamped(),
            film: film.clamped(),
            local: local.clamped(),
            geometry: geometry.clamped()
        )
    }

    /// True when all grading and geometry parameters match `.identity` (ignoring metadata strings).
    public var isIdentity: Bool {
        global == .identity
            && splitTone == .identity
            && film.isIdentity
            && local == .identity
            && geometry == .identity
    }

    /// Blends this recipe smoothly against `.identity` using `strength` clamped to `0.0 ... 1.0`.
    /// - `0.0` returns `.identity`.
    /// - `1.0` returns `self`.
    /// - Intermediate values linearly blend `global`, `splitTone`, `film`, and `local`, preserving `geometry`.
    public func interpolated(strength: Double) -> ColorRecipe {
        let t = clampFinite(strength, to: 0.0...1.0, fallback: 0.0)
        if t <= 0.0 {
            return .identity
        }
        if t >= 1.0 {
            return self
        }
        return ColorRecipe(
            styleName: styleName,
            explanation: explanation,
            global: global.interpolated(strength: t),
            splitTone: splitTone.interpolated(strength: t),
            film: film.interpolated(strength: t),
            local: local.interpolated(strength: t),
            geometry: geometry
        )
    }

    /// Returns a copy with `geometry` reset to `.identity` so non-native aspect-ratio presets
    /// never distort or crop a live portrait viewfinder preview.
    public func ignoringGeometry() -> ColorRecipe {
        ColorRecipe(
            styleName: styleName,
            explanation: explanation,
            global: global,
            splitTone: splitTone,
            film: film,
            local: local,
            geometry: .identity
        )
    }

    /// Smoothly interpolates between `self` (`t = 0`) and `other` (`t = 1`) for silky 0.45s live GPU morphs.
    ///
    /// 3D LUT transitions never snap abruptly:
    /// - Same `lutID`: linearly ramps `lutIntensity`.
    /// - Neutral (`nil`/`""`) <-> LUT: retains the active `lutID` and ramps `lutIntensity` continuously across the full `0...1` curve.
    /// - Different non-empty LUTs (`A -> B`): fades `A` to `0` at `t = 0.5`, then develops `B` from `0 -> B.lutIntensity` over `0.5...1.0`.
    public func interpolated(to other: ColorRecipe, t rawT: Double) -> ColorRecipe {
        let t = clampFinite(rawT, to: 0.0...1.0, fallback: 0.0)
        if t <= 0.0 { return self }
        if t >= 1.0 { return other }

        func lerp(_ a: Double, _ b: Double) -> Double {
            a + (b - a) * t
        }

        func lerpHue(from a: Double, satA: Double, to b: Double, satB: Double) -> Double {
            if satA <= 1e-4 { return b }
            if satB <= 1e-4 { return a }
            var delta = (b - a).truncatingRemainder(dividingBy: 360.0)
            if delta > 180.0 { delta -= 360.0 }
            if delta < -180.0 { delta += 360.0 }
            var result = (a + delta * t).truncatingRemainder(dividingBy: 360.0)
            if result < 0.0 { result += 360.0 }
            return result
        }

        let blendedGlobal = GlobalAdjustments(
            exposure: lerp(global.exposure, other.global.exposure),
            contrast: lerp(global.contrast, other.global.contrast),
            highlights: lerp(global.highlights, other.global.highlights),
            shadows: lerp(global.shadows, other.global.shadows),
            blacks: lerp(global.blacks, other.global.blacks),
            whites: lerp(global.whites, other.global.whites),
            temperatureDelta: lerp(global.temperatureDelta, other.global.temperatureDelta),
            tintDelta: lerp(global.tintDelta, other.global.tintDelta),
            vibrance: lerp(global.vibrance, other.global.vibrance),
            saturation: lerp(global.saturation, other.global.saturation)
        )

        let blendedSplitTone = SplitToneAdjustments(
            shadowHue: lerpHue(
                from: splitTone.shadowHue,
                satA: splitTone.shadowSaturation,
                to: other.splitTone.shadowHue,
                satB: other.splitTone.shadowSaturation
            ),
            shadowSaturation: lerp(splitTone.shadowSaturation, other.splitTone.shadowSaturation),
            highlightHue: lerpHue(
                from: splitTone.highlightHue,
                satA: splitTone.highlightSaturation,
                to: other.splitTone.highlightHue,
                satB: other.splitTone.highlightSaturation
            ),
            highlightSaturation: lerp(splitTone.highlightSaturation, other.splitTone.highlightSaturation),
            balance: lerp(splitTone.balance, other.splitTone.balance)
        )

        // Smooth 3D LUT transition without abrupt snapping
        let rawLhsID = film.lutID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let lhsID = (rawLhsID?.isEmpty == false) ? rawLhsID : nil
        let rawRhsID = other.film.lutID?.trimmingCharacters(in: .whitespacesAndNewlines)
        let rhsID = (rawRhsID?.isEmpty == false) ? rawRhsID : nil

        let lhsInt = lhsID == nil ? 0.0 : clampFinite(film.lutIntensity, to: 0.0...1.0, fallback: 1.0)
        let rhsInt = rhsID == nil ? 0.0 : clampFinite(other.film.lutIntensity, to: 0.0...1.0, fallback: 1.0)

        let resolvedLUTID: String?
        let resolvedLUTIntensity: Double
        if lhsID == rhsID {
            resolvedLUTID = lhsID
            resolvedLUTIntensity = lhsID == nil ? 1.0 : lerp(lhsInt, rhsInt)
        } else if lhsID == nil, let targetID = rhsID {
            // Neutral -> LUT: full continuous optical develop over 0...1
            resolvedLUTID = targetID
            resolvedLUTIntensity = rhsInt * t
        } else if let startID = lhsID, rhsID == nil {
            // LUT -> Neutral: full continuous fade over 0...1
            resolvedLUTID = startID
            resolvedLUTIntensity = lhsInt * (1.0 - t)
        } else {
            // Distinct LUT A -> LUT B: fade A through 0 at t = 0.5, then develop B
            if t < 0.5 {
                resolvedLUTID = lhsID
                resolvedLUTIntensity = lhsInt * (1.0 - 2.0 * t)
            } else {
                resolvedLUTID = rhsID
                resolvedLUTIntensity = rhsInt * (2.0 * t - 1.0)
            }
        }

        let blendedFilm = FilmAdjustments(
            grainAmount: lerp(film.grainAmount, other.film.grainAmount),
            grainSize: lerp(film.grainSize, other.film.grainSize),
            halationAmount: lerp(film.halationAmount, other.film.halationAmount),
            vignetteIntensity: lerp(film.vignetteIntensity, other.film.vignetteIntensity),
            lutID: resolvedLUTID,
            lutIntensity: clampFinite(resolvedLUTIntensity, to: 0.0...1.0, fallback: 0.0)
        )

        let blendedLocal = LocalAdjustments(
            subjectExposure: lerp(local.subjectExposure, other.local.subjectExposure),
            subjectWarmth: lerp(local.subjectWarmth, other.local.subjectWarmth),
            backgroundExposure: lerp(local.backgroundExposure, other.local.backgroundExposure),
            backgroundBlurRadius: lerp(local.backgroundBlurRadius, other.local.backgroundBlurRadius),
            skyExposure: lerp(local.skyExposure, other.local.skyExposure),
            skySaturation: lerp(local.skySaturation, other.local.skySaturation)
        )

        let blendedGeometry = GeometryAdjustments(
            straightenDegrees: lerp(geometry.straightenDegrees, other.geometry.straightenDegrees),
            aspectRatio: t < 0.5 ? geometry.aspectRatio : other.geometry.aspectRatio,
            cropCenterOffset: NormalizedPoint(
                x: lerp(geometry.cropCenterOffset.x, other.geometry.cropCenterOffset.x),
                y: lerp(geometry.cropCenterOffset.y, other.geometry.cropCenterOffset.y)
            ),
            cropScale: lerp(geometry.cropScale, other.geometry.cropScale)
        )

        return ColorRecipe(
            styleName: t < 0.5 ? styleName : other.styleName,
            explanation: t < 0.5 ? explanation : other.explanation,
            global: blendedGlobal,
            splitTone: blendedSplitTone,
            film: blendedFilm,
            local: blendedLocal,
            geometry: blendedGeometry
        )
    }
}
