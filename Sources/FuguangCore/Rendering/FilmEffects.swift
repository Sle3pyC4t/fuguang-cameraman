import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Modular GPU-accelerated film look effects built entirely on Apple's built-in Core Image filters.
///
/// Designed to run identically at 60fps in live preview and at full 48MP ProRAW export
/// on a shared Metal-backed `CIContext` using `extendedLinearDisplayP3` working space.
public enum FilmEffects {

    // MARK: - 1. Film S-Curve & Black/White Point Shaping

    /// Applies a smooth tone curve adjusting blacks, whites, and optional filmic S-curve roll-off.
    ///
    /// - Parameters:
    ///   - image: Input image in working space.
    ///   - blacks: Black point shift (`-1...1`; negative deepens blacks, positive lifts faded matte blacks).
    ///   - whites: White point shift (`-1...1`; positive lifts upper tones, negative rolls off highlights).
    ///   - filmStrength: Optional filmic S-curve intensity (`0...1`; `0` = linear when blacks/whites are 0).
    public static func applyFilmCurve(
        _ image: CIImage,
        blacks: Double = 0.0,
        whites: Double = 0.0,
        filmStrength: Double = 0.0
    ) -> CIImage {
        let b = clamp(blacks, -1.0, 1.0)
        let w = clamp(whites, -1.0, 1.0)
        let s = clamp(filmStrength, 0.0, 1.0)

        guard abs(b) > 0.0005 || abs(w) > 0.0005 || s > 0.0005 else {
            return image
        }

        // Core Image's CIToneCurve operates in perceptual display tone space natively
        // (handling linear <-> sRGB tone curve internally in extendedLinearDisplayP3).
        let toeLift = max(0.0, b) * 0.14 + s * 0.015
        let toeClipX = max(0.0, -b) * 0.10
        let p0 = CGPoint(x: toeClipX, y: clamp(toeLift, 0.0, 0.22))

        let p1Y = clamp(0.25 + b * 0.20 - s * 0.04, 0.02, 0.46)
        let p1 = CGPoint(x: 0.25, y: p1Y)

        let p2 = CGPoint(x: 0.50, y: 0.50)

        let p3Y = clamp(0.75 + w * 0.20 + s * 0.035, 0.54, 0.98)
        let p3 = CGPoint(x: 0.75, y: p3Y)

        let highlightRoll = max(0.0, -w) * 0.14 + s * 0.025
        let whiteClipX = 1.0 - max(0.0, w) * 0.10
        let p4 = CGPoint(x: clamp(whiteClipX, 0.82, 1.0), y: clamp(1.0 - highlightRoll, 0.78, 1.0))

        let curve = CIFilter.toneCurve()
        curve.inputImage = image
        curve.point0 = p0
        curve.point1 = p1
        curve.point2 = p2
        curve.point3 = p3
        curve.point4 = p4

        guard let curved = curve.outputImage else {
            return image
        }
        return curved.cropped(to: image.extent)
    }

    // MARK: - 2. Split Tone (Shadows / Highlights + Balance)

    /// Tints shadows and highlights independently using luminance-separated GPU masks and
    /// chroma-balanced `CIColorMatrix` shifts.
    ///
    /// - Parameters:
    ///   - image: Input image.
    ///   - shadowHue: Shadow tint hue in degrees (`0...360`).
    ///   - shadowSaturation: Shadow tint intensity (`0...1`).
    ///   - highlightHue: Highlight tint hue in degrees (`0...360`).
    ///   - highlightSaturation: Highlight tint intensity (`0...1`).
    ///   - balance: Crossover shift (`-1...1`; positive favors highlights, negative favors shadows).
    public static func applySplitTone(
        _ image: CIImage,
        shadowHue: Double,
        shadowSaturation: Double,
        highlightHue: Double,
        highlightSaturation: Double,
        balance: Double = 0.0
    ) -> CIImage {
        let sSat = clamp(shadowSaturation, 0.0, 1.0)
        let hSat = clamp(highlightSaturation, 0.0, 1.0)
        guard sSat > 0.0005 || hSat > 0.0005 else {
            return image
        }

        let extent = image.extent
        let bal = clamp(balance, -1.0, 1.0)

        // Build perceptual luminance map (0 = deep shadows, 1 = bright highlights).
        let lumaMatrix = CIFilter.colorMatrix()
        lumaMatrix.inputImage = image
        let lumaWeights = CIVector(x: 0.22897456, y: 0.69173852, z: 0.07928691, w: 0)
        lumaMatrix.rVector = lumaWeights
        lumaMatrix.gVector = lumaWeights
        lumaMatrix.bVector = lumaWeights
        lumaMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        lumaMatrix.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)

        let rawLuma = lumaMatrix.outputImage ?? image

        // Balance shifts the crossover midpoint in perceptual tone space (CIToneCurve maps linear -> perceptual):
        // balance > 0 moves midpoint lower (more highlight coverage), balance < 0 moves midpoint higher (more shadow coverage).
        let midpoint = clamp(0.5 - bal * 0.25, 0.18, 0.82)
        let weightCurve = CIFilter.toneCurve()
        weightCurve.inputImage = rawLuma
        weightCurve.point0 = CGPoint(x: 0.0, y: 0.0)
        weightCurve.point1 = CGPoint(x: midpoint * 0.5, y: 0.12)
        weightCurve.point2 = CGPoint(x: midpoint, y: 0.50)
        weightCurve.point3 = CGPoint(x: midpoint + (1.0 - midpoint) * 0.5, y: 0.88)
        weightCurve.point4 = CGPoint(x: 1.0, y: 1.0)

        // Convert curve result to perceptual [0, 1] mask weights so CIBlendWithMask interpolates linearly with display tone.
        let highlightWeight = toPerceptual(weightCurve.outputImage ?? rawLuma).cropped(to: extent)
        let invertFilter = CIFilter.colorInvert()
        invertFilter.inputImage = highlightWeight
        let shadowWeight = (invertFilter.outputImage ?? highlightWeight).cropped(to: extent)

        var current = image

        if sSat > 0.0005 {
            let shadowTinted = applyChromaTint(
                to: current,
                hueDegrees: shadowHue,
                strength: sSat * 0.65,
                toeBias: sSat * 0.035
            )
            let blend = CIFilter.blendWithMask()
            blend.inputImage = shadowTinted
            blend.backgroundImage = current
            blend.maskImage = shadowWeight
            if let blended = blend.outputImage {
                current = blended.cropped(to: extent)
            }
        }

        if hSat > 0.0005 {
            let highlightTinted = applyChromaTint(
                to: current,
                hueDegrees: highlightHue,
                strength: hSat * 0.55,
                toeBias: 0.0
            )
            let blend = CIFilter.blendWithMask()
            blend.inputImage = highlightTinted
            blend.backgroundImage = current
            blend.maskImage = highlightWeight
            if let blended = blend.outputImage {
                current = blended.cropped(to: extent)
            }
        }

        return current.cropped(to: extent)
    }

    // MARK: - 3. Optical Vignette

    /// Applies a smooth radial lens vignette centered on `image.extent`.
    public static func applyVignette(
        _ image: CIImage,
        intensity: Double,
        radiusFraction: Double = 0.72,
        falloff: Double = 0.55
    ) -> CIImage {
        let clampedIntensity = clamp(intensity, -1.0, 1.0)
        guard abs(clampedIntensity) > 0.0005, !image.extent.isEmpty, !image.extent.isInfinite else {
            return image
        }

        let extent = image.extent
        let halfDiagonal = hypot(Double(extent.width), Double(extent.height)) * 0.5
        let radius = max(1.0, halfDiagonal * clamp(radiusFraction, 0.1, 1.5))

        let vignette = CIFilter.vignetteEffect()
        vignette.inputImage = image
        vignette.center = CGPoint(x: extent.midX, y: extent.midY)
        vignette.radius = Float(radius)
        vignette.intensity = Float(clampedIntensity)
        vignette.falloff = Float(clamp(falloff, 0.0, 1.0))

        return (vignette.outputImage ?? image).cropped(to: extent)
    }

    // MARK: - Color & Tone Helpers

    /// Converts hue angle in degrees (`0...360`) to fully saturated RGB `(r, g, b)` in `[0, 1]`.
    public static func hueToRGB(degrees: Double) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        var h = degrees.truncatingRemainder(dividingBy: 360.0)
        if h < 0 { h += 360.0 }
        let sector = h / 60.0
        let x = 1.0 - abs(sector.truncatingRemainder(dividingBy: 2.0) - 1.0)

        let (r, g, b): (Double, Double, Double)
        switch sector {
        case 0..<1: (r, g, b) = (1, x, 0)
        case 1..<2: (r, g, b) = (x, 1, 0)
        case 2..<3: (r, g, b) = (0, 1, x)
        case 3..<4: (r, g, b) = (0, x, 1)
        case 4..<5: (r, g, b) = (x, 0, 1)
        default:    (r, g, b) = (1, 0, x)
        }
        return (CGFloat(r), CGFloat(g), CGFloat(b))
    }

    /// Applies a luminance-preserving chromatic shift toward `hueDegrees` via `CIColorMatrix`.
    private static func applyChromaTint(
        to image: CIImage,
        hueDegrees: Double,
        strength: Double,
        toeBias: Double
    ) -> CIImage {
        let rgb = hueToRGB(degrees: hueDegrees)
        let luma = 0.22897456 * rgb.r + 0.69173852 * rgb.g + 0.07928691 * rgb.b
        let dr = rgb.r - luma
        let dg = rgb.g - luma
        let db = rgb.b - luma

        let k = CGFloat(strength)
        let rScale = max(0.25, 1.0 + dr * k)
        let gScale = max(0.25, 1.0 + dg * k)
        let bScale = max(0.25, 1.0 + db * k)

        let bFactor = CGFloat(toeBias)
        let rBias = dr * bFactor
        let gBias = dg * bFactor
        let bBias = db * bFactor

        let matrix = CIFilter.colorMatrix()
        matrix.inputImage = image
        matrix.rVector = CIVector(x: rScale, y: 0, z: 0, w: 0)
        matrix.gVector = CIVector(x: 0, y: gScale, z: 0, w: 0)
        matrix.bVector = CIVector(x: 0, y: 0, z: bScale, w: 0)
        matrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        matrix.biasVector = CIVector(x: rBias, y: gBias, z: bBias, w: 0)

        let clamped = CIFilter.colorClamp()
        clamped.inputImage = matrix.outputImage ?? image
        clamped.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clamped.maxComponents = CIVector(x: 16, y: 16, z: 16, w: 1)
        return (clamped.outputImage ?? image).cropped(to: image.extent)
    }

    internal static func toPerceptual(_ image: CIImage) -> CIImage {
        let filter = CIFilter.linearToSRGBToneCurve()
        filter.inputImage = image
        return filter.outputImage ?? image
    }

    internal static func toLinear(_ image: CIImage) -> CIImage {
        let filter = CIFilter.sRGBToneCurveToLinear()
        filter.inputImage = image
        return filter.outputImage ?? image
    }

    internal static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(max(value, lower), upper)
    }
}
