import Foundation

// MARK: - AspectRatioPreset

/// Supported crop aspect ratio presets for non-destructive framing.
public enum AspectRatioPreset: String, Codable, CaseIterable, Equatable, Hashable, Sendable {
    case original = "original"
    case ratio4x3 = "4:3"
    case ratio3x2 = "3:2"
    case ratio16x9 = "16:9"
    case ratio1x1 = "1:1"
    case ratio9x16 = "9:16"
    case ratio3x4 = "3:4"
    case ratio4x5 = "4:5"
    case ratio239x100 = "2.39:1"

    /// Width-to-height ratio, or `nil` when preserving the original image aspect ratio.
    public var numericRatio: Double? {
        switch self {
        case .original: return nil
        case .ratio4x3: return 4.0 / 3.0
        case .ratio3x2: return 3.0 / 2.0
        case .ratio16x9: return 16.0 / 9.0
        case .ratio1x1: return 1.0
        case .ratio9x16: return 9.0 / 16.0
        case .ratio3x4: return 3.0 / 4.0
        case .ratio4x5: return 4.0 / 5.0
        case .ratio239x100: return 2.39
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let raw = try? container.decode(String.self) else {
            self = .original
            return
        }
        let normalized = raw
            .lowercased()
            .replacingOccurrences(of: " ", with: "")
            .replacingOccurrences(of: "×", with: ":")
            .replacingOccurrences(of: "x", with: ":")
        if let exact = AspectRatioPreset(rawValue: normalized) {
            self = exact
            return
        }
        switch normalized {
        case "square": self = .ratio1x1
        case "cinema", "cinemascope", "anamorphic", "2.35:1", "2.4:1", "2.40:1": self = .ratio239x100
        case "free", "none", "auto", "native", "default", "": self = .original
        default: self = .original
        }
    }
}

// MARK: - FilmAdjustments

/// Analog film grain, halation bloom, optical vignette, and 3D Color LUT emulation parameters.
public struct FilmAdjustments: Codable, Equatable, Hashable, Sendable {
    /// Film grain intensity (`0.0 ... 1.0`, neutral `0.0`).
    public var grainAmount: Double
    /// Film grain particle scale (`0.5 ... 3.0`, neutral `1.0`).
    public var grainSize: Double
    /// Warm highlight halation bloom amount (`0.0 ... 1.0`, neutral `0.0`).
    public var halationAmount: Double
    /// Optical corner darkening intensity (`0.0 ... 1.0`, neutral `0.0`).
    public var vignetteIntensity: Double
    /// Optional 3D film color LUT identifier (e.g. `"fuji_classic_chrome"`, `"kodak_portra_400"`, `"ricoh_positive"`, `"cinestill_800t"`, `"leica_monochrom"`).
    public var lutID: String?
    /// Blend intensity for the active 3D LUT (`0.0 ... 1.0`, default `1.0`).
    public var lutIntensity: Double

    public static let identity = FilmAdjustments()

    public init(
        grainAmount: Double = 0.0,
        grainSize: Double = 1.0,
        halationAmount: Double = 0.0,
        vignetteIntensity: Double = 0.0,
        lutID: String? = nil,
        lutIntensity: Double = 1.0
    ) {
        self.grainAmount = grainAmount
        self.grainSize = grainSize
        self.halationAmount = halationAmount
        self.vignetteIntensity = vignetteIntensity
        let trimmed = lutID?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lutID = (trimmed?.isEmpty == false) ? trimmed : nil
        self.lutIntensity = lutIntensity
    }

    private enum CodingKeys: String, CodingKey {
        case grainAmount, grainSize, halationAmount, vignetteIntensity, lutID, lutIntensity
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.grainAmount = c.decodeLossyDouble(forKey: .grainAmount) ?? 0.0
        self.grainSize = c.decodeLossyDouble(forKey: .grainSize) ?? 1.0
        self.halationAmount = c.decodeLossyDouble(forKey: .halationAmount) ?? 0.0
        self.vignetteIntensity = c.decodeLossyDouble(forKey: .vignetteIntensity) ?? 0.0
        let rawLutID = (try? c.decodeIfPresent(String.self, forKey: .lutID))?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.lutID = (rawLutID?.isEmpty == false) ? rawLutID : nil
        self.lutIntensity = c.decodeLossyDouble(forKey: .lutIntensity) ?? 1.0
    }

    /// True when no grain, halation, vignette, or active 3D LUT modifies the image.
    public var isIdentity: Bool {
        grainAmount == 0.0
            && grainSize == 1.0
            && halationAmount == 0.0
            && vignetteIntensity == 0.0
            && (lutID == nil || lutIntensity == 0.0)
    }

    public func clamped() -> FilmAdjustments {
        let trimmed = lutID?.trimmingCharacters(in: .whitespacesAndNewlines)
        return FilmAdjustments(
            grainAmount: clampFinite(grainAmount, to: 0.0...1.0, fallback: 0.0),
            grainSize: clampFinite(grainSize, to: 0.5...3.0, fallback: 1.0),
            halationAmount: clampFinite(halationAmount, to: 0.0...1.0, fallback: 0.0),
            vignetteIntensity: clampFinite(vignetteIntensity, to: 0.0...1.0, fallback: 0.0),
            lutID: (trimmed?.isEmpty == false) ? trimmed : nil,
            lutIntensity: clampFinite(lutIntensity, to: 0.0...1.0, fallback: 1.0)
        )
    }

    /// Linearly blends film grain, halation, vignette, and 3D LUT intensity from `.identity` (`0`) to `self` (`1`).
    /// Keeps `lutID` intact for `strength > 0` and clears `lutID = nil` when `strength <= 0`.
    public func interpolated(strength: Double) -> FilmAdjustments {
        let t = clampFinite(strength, to: 0.0...1.0, fallback: 0.0)
        if t <= 0.0 { return .identity }
        if t >= 1.0 { return self }
        let scaledLUTIntensity = (lutID == nil)
            ? 1.0
            : clampFinite(lutIntensity, to: 0.0...1.0, fallback: 1.0) * t
        return FilmAdjustments(
            grainAmount: grainAmount * t,
            grainSize: 1.0 + (grainSize - 1.0) * t,
            halationAmount: halationAmount * t,
            vignetteIntensity: vignetteIntensity * t,
            lutID: lutID,
            lutIntensity: scaledLUTIntensity
        )
    }
}

// MARK: - LocalAdjustments

/// Mask-driven semantic local lighting and virtual bokeh adjustments.
public struct LocalAdjustments: Codable, Equatable, Hashable, Sendable {
    /// Subject/foreground exposure offset in EV (`-2.0 ... +2.0`, neutral `0.0`).
    public var subjectExposure: Double
    /// Subject/skin warmth shift in Kelvin (`-1500 ... +1500`, neutral `0.0`).
    public var subjectWarmth: Double
    /// Background exposure offset in EV (`-2.5 ... +2.0`, neutral `0.0`).
    public var backgroundExposure: Double
    /// Virtual bokeh / depth-masked background blur radius in pixels (`0.0 ... 30.0`, neutral `0.0`).
    public var backgroundBlurRadius: Double
    /// Sky region exposure offset in EV (`-2.5 ... +2.0`, neutral `0.0`).
    public var skyExposure: Double
    /// Sky region saturation delta (`-1.0 ... +1.0`, neutral `0.0`).
    public var skySaturation: Double

    public static let identity = LocalAdjustments()

    public init(
        subjectExposure: Double = 0.0,
        subjectWarmth: Double = 0.0,
        backgroundExposure: Double = 0.0,
        backgroundBlurRadius: Double = 0.0,
        skyExposure: Double = 0.0,
        skySaturation: Double = 0.0
    ) {
        self.subjectExposure = subjectExposure
        self.subjectWarmth = subjectWarmth
        self.backgroundExposure = backgroundExposure
        self.backgroundBlurRadius = backgroundBlurRadius
        self.skyExposure = skyExposure
        self.skySaturation = skySaturation
    }

    private enum CodingKeys: String, CodingKey {
        case subjectExposure, subjectWarmth, backgroundExposure
        case backgroundBlurRadius, skyExposure, skySaturation
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.subjectExposure = c.decodeLossyDouble(forKey: .subjectExposure) ?? 0.0
        self.subjectWarmth = c.decodeLossyDouble(forKey: .subjectWarmth) ?? 0.0
        self.backgroundExposure = c.decodeLossyDouble(forKey: .backgroundExposure) ?? 0.0
        self.backgroundBlurRadius = c.decodeLossyDouble(forKey: .backgroundBlurRadius) ?? 0.0
        self.skyExposure = c.decodeLossyDouble(forKey: .skyExposure) ?? 0.0
        self.skySaturation = c.decodeLossyDouble(forKey: .skySaturation) ?? 0.0
    }

    public func clamped() -> LocalAdjustments {
        LocalAdjustments(
            subjectExposure: clampFinite(subjectExposure, to: -2.0...2.0, fallback: 0.0),
            subjectWarmth: clampFinite(subjectWarmth, to: -1500.0...1500.0, fallback: 0.0),
            backgroundExposure: clampFinite(backgroundExposure, to: -2.5...2.0, fallback: 0.0),
            backgroundBlurRadius: clampFinite(backgroundBlurRadius, to: 0.0...30.0, fallback: 0.0),
            skyExposure: clampFinite(skyExposure, to: -2.5...2.0, fallback: 0.0),
            skySaturation: clampFinite(skySaturation, to: -1.0...1.0, fallback: 0.0)
        )
    }

    /// Linearly scales all local adjustments from `.identity` (`0`) to `self` (`1`).
    public func interpolated(strength: Double) -> LocalAdjustments {
        let t = clampFinite(strength, to: 0.0...1.0, fallback: 0.0)
        if t <= 0.0 { return .identity }
        if t >= 1.0 { return self }
        return LocalAdjustments(
            subjectExposure: subjectExposure * t,
            subjectWarmth: subjectWarmth * t,
            backgroundExposure: backgroundExposure * t,
            backgroundBlurRadius: backgroundBlurRadius * t,
            skyExposure: skyExposure * t,
            skySaturation: skySaturation * t
        )
    }
}

// MARK: - GeometryAdjustments

/// Non-destructive horizon straightening and crop parameters.
public struct GeometryAdjustments: Codable, Equatable, Hashable, Sendable {
    /// Horizon rotation in degrees (`-45.0 ... +45.0`, neutral `0.0`).
    public var straightenDegrees: Double
    /// Target aspect ratio preset (`"original"`, `"16:9"`, `"1:1"`, etc.).
    public var aspectRatio: AspectRatioPreset
    /// Normalized crop center offset relative to image center (`-0.5 ... +0.5` on each axis).
    public var cropCenterOffset: NormalizedPoint
    /// Crop zoom scale (`0.25 ... 1.0`, where `1.0` uses the maximal inscribed frame).
    public var cropScale: Double

    public static let identity = GeometryAdjustments()

    public init(
        straightenDegrees: Double = 0.0,
        aspectRatio: AspectRatioPreset = .original,
        cropCenterOffset: NormalizedPoint = .zero,
        cropScale: Double = 1.0
    ) {
        self.straightenDegrees = straightenDegrees
        self.aspectRatio = aspectRatio
        self.cropCenterOffset = cropCenterOffset
        self.cropScale = cropScale
    }

    private enum CodingKeys: String, CodingKey {
        case straightenDegrees, aspectRatio, cropCenterOffset, cropScale
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.straightenDegrees = c.decodeLossyDouble(forKey: .straightenDegrees) ?? 0.0
        self.aspectRatio = (try? c.decodeIfPresent(AspectRatioPreset.self, forKey: .aspectRatio)) ?? .original
        self.cropCenterOffset = (try? c.decodeIfPresent(NormalizedPoint.self, forKey: .cropCenterOffset)) ?? .zero
        self.cropScale = c.decodeLossyDouble(forKey: .cropScale) ?? 1.0
    }

    public func clamped() -> GeometryAdjustments {
        GeometryAdjustments(
            straightenDegrees: clampFinite(straightenDegrees, to: -45.0...45.0, fallback: 0.0),
            aspectRatio: aspectRatio,
            cropCenterOffset: cropCenterOffset.clamped(to: -0.5...0.5),
            cropScale: clampFinite(cropScale, to: 0.25...1.0, fallback: 1.0)
        )
    }
}
