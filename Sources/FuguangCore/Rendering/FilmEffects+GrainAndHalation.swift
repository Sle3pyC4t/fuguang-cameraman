import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

extension FilmEffects {

    // MARK: - 4. Organic Luminance-Weighted Film Grain (Pre-Baked 256×256 Seamless Tile)

    private final class GrainTileHolder: @unchecked Sendable {
        let tile: CIImage
        init() {
            self.tile = FilmEffects.buildSeamlessSoftGrainTile(size: 256)
        }
    }

    private static let grainTileHolder = GrainTileHolder()

    /// Pre-bakes the seamless `256×256` Gaussian-softened grain texture off the render hot path.
    public static func prewarmGrainTile() {
        _ = grainTileHolder.tile
    }

    /// Adds silver-halide inspired monochrome grain weighted toward midtones and shadows.
    ///
    /// Uses a one-time pre-baked seamless `256×256` periodic-Gaussian zero-mean texture tiled
    /// via `CIAffineTile` (eliminating per-frame `CIRandomGenerator` + `CIGaussianBlur` overhead
    /// for ~7× faster 60fps live preview while preserving exact midtone luminance).
    ///
    /// - Parameters:
    ///   - image: Input image.
    ///   - amount: Grain visibility (`0...1`; `0` = bypass).
    ///   - size: Relative grain clumping scale (`0.5...3.0`, default `1.0`).
    ///   - seed: Deterministic phase & quarter-turn index so frames vary grain organically.
    public static func applyFilmGrain(
        _ image: CIImage,
        amount: Double,
        size: Double = 1.0,
        seed: Int = 0
    ) -> CIImage {
        let amt = clamp(amount, 0.0, 1.0)
        guard amt > 0.0005, !image.extent.isEmpty, !image.extent.isInfinite else {
            return image
        }

        let extent = image.extent
        let scale = clamp(size, 0.5, 3.0)
        let tile = grainTileHolder.tile

        // Deterministic per-frame prime offset + 90° quarter-turn rotation so consecutive frames
        // look like authentic cinema film frames rather than a sliding sheet.
        let unsignedSeed = UInt(bitPattern: seed)
        let offsetX = CGFloat((unsignedSeed &* 7919) % 256)
        let offsetY = CGFloat((unsignedSeed &* 6271) % 256)
        let quarterTurn = Int(unsignedSeed & 3)

        var tileTransform = CGAffineTransform(translationX: offsetX, y: offsetY)
        if quarterTurn != 0 {
            let angle = CGFloat(quarterTurn) * (.pi * 0.5)
            tileTransform = CGAffineTransform(rotationAngle: angle).concatenating(tileTransform)
        }
        if abs(scale - 1.0) > 0.01 {
            tileTransform = tileTransform.concatenating(CGAffineTransform(scaleX: scale, y: scale))
        }

        let affineTile = CIFilter.affineTile()
        affineTile.inputImage = tile
        affineTile.transform = tileTransform
        guard let tiledNoise = affineTile.outputImage?.cropped(to: extent) else {
            return image
        }

        // Scale zero-mean softened monochrome noise around perceptual neutral 0.50.
        let strength = CGFloat(amt * 0.42)
        let bias = 0.5 * (1.0 - strength)
        let monoNoise = CIFilter.colorMatrix()
        monoNoise.inputImage = tiledNoise
        let row = CIVector(x: strength, y: 0, z: 0, w: 0)
        monoNoise.rVector = row
        monoNoise.gVector = row
        monoNoise.bVector = row
        monoNoise.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        monoNoise.biasVector = CIVector(x: bias, y: bias, z: bias, w: 0)

        guard let perceptualGrain = monoNoise.outputImage?.cropped(to: extent) else {
            return image
        }

        // Blend perceptual grain onto perceptual image via Overlay:
        // E[overlay(bg, fg)] == bg for E[fg] == 0.50 (exact zero exposure drift), AND Overlay
        // naturally peaks at midtones while tapering smoothly to 0 at pure black & specular white.
        let perceptualImage = toPerceptual(image).cropped(to: extent)
        let overlay = CIFilter.overlayBlendMode()
        overlay.inputImage = perceptualGrain
        overlay.backgroundImage = perceptualImage

        guard let grainedPerceptual = overlay.outputImage?.cropped(to: extent) else {
            return image
        }

        return toLinear(grainedPerceptual).cropped(to: extent)
    }

    /// Generates a one-time seamlessly tileable `size×size` periodic-Gaussian monochrome grain tile
    /// normalized to exact mean `0.500` in linear working space (zero edge seams, zero per-frame blur).
    private static func buildSeamlessSoftGrainTile(size: Int) -> CIImage {
        let count = size * size
        var raw = [Double](repeating: 0, count: count)

        // Deterministic SplitMix64 PRNG -> uniform [0, 1]
        var state: UInt64 = 0x517C_C1B7_2722_0A95
        for i in 0..<count {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            z = z ^ (z >> 31)
            raw[i] = Double(z >> 11) * (1.0 / Double(1 << 53))
        }

        // Periodic 3×3 Gaussian kernel [1, 2, 1; 2, 4, 2; 1, 2, 1] / 16 wrapped modulo `size`
        // (eliminates all tile seams and converts flat uniform noise into smooth organic silver-halide grain).
        let mask = size - 1
        var blurred = [Double](repeating: 0, count: count)
        var sum: Double = 0
        for y in 0..<size {
            let ym = ((y - 1) & mask) * size
            let y0 = y * size
            let yp = ((y + 1) & mask) * size
            for x in 0..<size {
                let xm = (x - 1) & mask
                let xp = (x + 1) & mask
                let v = (
                    raw[ym + xm] + 2.0 * raw[ym + x] + raw[ym + xp]
                    + 2.0 * raw[y0 + xm] + 4.0 * raw[y0 + x] + 2.0 * raw[y0 + xp]
                    + raw[yp + xm] + 2.0 * raw[yp + x] + raw[yp + xp]
                ) * (1.0 / 16.0)
                blurred[y0 + x] = v
                sum += v
            }
        }

        // Normalize strictly to mean 0.500 and calibrated stdDev ~0.165 (organic silver-halide contrast).
        let mean = sum / Double(count)
        var varSum: Double = 0
        for v in blurred {
            let d = v - mean
            varSum += d * d
        }
        let stdDev = max(sqrt(varSum / Double(count)), 1e-6)
        let targetStdDev = 0.165
        let gain = targetStdDev / stdDev

        var rgba = [UInt8](repeating: 255, count: count * 4)
        for i in 0..<count {
            let normalized = clamp(0.5 + (blurred[i] - mean) * gain, 0.0, 1.0)
            let byte = UInt8(min(255, max(0, Int((normalized * 255.0).rounded()))))
            let idx = i * 4
            rgba[idx] = byte
            rgba[idx + 1] = byte
            rgba[idx + 2] = byte
            rgba[idx + 3] = 255
        }

        // Tag with linearSRGB so Core Image loads exact [0, 1] values directly into extendedLinearDisplayP3
        // without applying any sRGB gamma shift (neutral R=G=B is identical in linearSRGB & linearDisplayP3).
        let linearSpace = CGColorSpace(name: CGColorSpace.linearSRGB) ?? CGColorSpaceCreateDeviceRGB()
        let data = Data(rgba)
        if let provider = CGDataProvider(data: data as CFData),
           let cgImage = CGImage(
               width: size,
               height: size,
               bitsPerComponent: 8,
               bitsPerPixel: 32,
               bytesPerRow: size * 4,
               space: linearSpace,
               bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
               provider: provider,
               decode: nil,
               shouldInterpolate: true,
               intent: .defaultIntent
           ) {
            return CIImage(cgImage: cgImage)
        }
        return CIImage(color: CIColor(red: 0.5, green: 0.5, blue: 0.5, alpha: 1.0))
            .cropped(to: CGRect(x: 0, y: 0, width: size, height: size))
    }

    // MARK: - 5. Film Halation (Warm Highlight Bloom)

    /// Simulates cinema film halation by extracting bright highlights, tinting them warm red-orange,
    /// blurring across the highlight boundary, and screening back onto the image.
    ///
    /// - Parameters:
    ///   - image: Input image.
    ///   - amount: Halation glow intensity (`0...1`; `0` = bypass).
    ///   - radius: Optional blur radius in pixels (defaults proportionally to image dimensions).
    public static func applyHalation(
        _ image: CIImage,
        amount: Double,
        radius: Double? = nil
    ) -> CIImage {
        let amt = clamp(amount, 0.0, 1.0)
        guard amt > 0.0005, !image.extent.isEmpty, !image.extent.isInfinite else {
            return image
        }

        let extent = image.extent

        // Step 1: Isolate true specular highlights / neon lights in linear working space (> 0.88 linear ≈ 0.945 P3)
        // so normal sunlit walls, clouds, skin, and white shirts NEVER produce spurious red bleed.
        let threshold: CGFloat = 0.88
        let gain: CGFloat = 1.0 / (1.0 - threshold)

        let highlightExtract = CIFilter.colorMatrix()
        highlightExtract.inputImage = image
        highlightExtract.rVector = CIVector(x: gain, y: 0, z: 0, w: 0)
        highlightExtract.gVector = CIVector(x: 0, y: gain, z: 0, w: 0)
        highlightExtract.bVector = CIVector(x: 0, y: 0, z: gain, w: 0)
        highlightExtract.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        highlightExtract.biasVector = CIVector(x: -threshold * gain, y: -threshold * gain, z: -threshold * gain, w: 0)

        let clampFilter = CIFilter.colorClamp()
        clampFilter.inputImage = highlightExtract.outputImage ?? image
        clampFilter.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        clampFilter.maxComponents = CIVector(x: 4.0, y: 4.0, z: 4.0, w: 1.0)
        let isolated = (clampFilter.outputImage ?? image).cropped(to: extent)

        // Step 2: Warm film crimson-orange emulsion bounce tint scaled moderately by amount.
        let tintScale = CGFloat(amt * 0.62)
        let warmTint = CIFilter.colorMatrix()
        warmTint.inputImage = isolated
        warmTint.rVector = CIVector(x: 1.00 * tintScale, y: 0, z: 0, w: 0)
        warmTint.gVector = CIVector(x: 0, y: 0.22 * tintScale, z: 0, w: 0)
        warmTint.bVector = CIVector(x: 0, y: 0, z: 0.05 * tintScale, w: 0)
        warmTint.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        warmTint.biasVector = CIVector(x: 0, y: 0, z: 0, w: 0)

        let tintedHighlights = warmTint.outputImage ?? isolated

        // Step 3: Tight optical bloom across specular highlight borders in linear light.
        // Downscale to 1/4 resolution before blurring and upscale back (~16x fewer pixels on GPU).
        let minDim = Double(min(extent.width, extent.height))
        let blurRadius = max(0.5, radius ?? min(max(minDim * 0.014, 4.0), 22.0))

        let bloom: CIImage
        if minDim >= 16.0 {
            let downsampleTarget: CGFloat = 0.25
            let downWidth = max(4.0, (extent.width * downsampleTarget).rounded())
            let downHeight = max(4.0, (extent.height * downsampleTarget).rounded())
            let scaleX = downWidth / extent.width
            let scaleY = downHeight / extent.height
            let downExtent = CGRect(x: 0, y: 0, width: downWidth, height: downHeight)

            let downscaled = tintedHighlights
                .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
                .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
                .cropped(to: downExtent)

            let scaledRadius = max(0.75, blurRadius * Double(min(scaleX, scaleY)))
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = downscaled.clampedToExtent()
            blur.radius = Float(scaledRadius)
            guard let blurredDown = blur.outputImage?.cropped(to: downExtent) else {
                return image
            }

            bloom = blurredDown
                .clampedToExtent()
                .transformed(by: CGAffineTransform(scaleX: 1.0 / scaleX, y: 1.0 / scaleY))
                .transformed(by: CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y))
                .cropped(to: extent)
        } else {
            let blur = CIFilter.gaussianBlur()
            blur.inputImage = tintedHighlights.clampedToExtent()
            blur.radius = Float(blurRadius)
            guard let fullBloom = blur.outputImage?.cropped(to: extent) else {
                return image
            }
            bloom = fullBloom
        }

        // Step 4: Screen blend warm optical bloom onto working-space image.
        let screen = CIFilter.screenBlendMode()
        screen.inputImage = bloom
        screen.backgroundImage = image
        guard let composited = screen.outputImage?.cropped(to: extent) else {
            return image
        }

        return composited.cropped(to: extent)
    }
}
