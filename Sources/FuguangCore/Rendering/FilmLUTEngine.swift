import CoreGraphics
import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// Built-in 33×33×33 3D Color Cube LUT emulations calibrated for Display P3 cameras.
public enum BuiltInFilmLUT: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
    /// 富士经典 — editorial muted olive greens, cool cyan skies, deep ruby reds, protected skin.
    case fujiClassicChrome = "fuji_classic_chrome"
    /// 柯达暖调 — lifted matte charcoal toe, golden-peach skin tones, pastel turquoise blues, sunlit warmth.
    case kodakPortra400 = "kodak_portra_400"
    /// 理光街头 — high-impact GR Positive Film S-curve, deep blacks, crisp reds & cobalt blues, clean yellows.
    case ricohPositive = "ricoh_positive"
    /// 港风青橙 — dramatic Hong Kong cinema teal-cyan shadows, warm tungsten-amber highlights, emerald greens.
    case cinestill800T = "cinestill_800t"
    /// 徕卡黑白 — optical red-orange filter silver-halide monochrome (0.42R + 0.50G + 0.08B) with rich S-curve.
    case leicaMonochrom = "leica_monochrom"
}

/// GPU-accelerated 33×33×33 3D Color Cube LUT engine (`CIColorCubeWithColorSpace`).
///
/// Generates pro-calibrated 3D film color tables lazily on first use, caches them thread-safely
/// via `NSLock`, and executes native 3D texture lookups on Metal GPU (<0.3ms/frame at 60fps).
/// Also supports standard Adobe `.cube` 3D LUT parsing for custom film imports.
public enum FilmLUTEngine {
    public static let cubeDimension: Int = 33

    private final class LUTCache: @unchecked Sendable {
        private let lock = NSLock()
        private var tables: [String: (dimension: Int, data: Data)] = [:]

        func getOrBuild(id: String, builder: () -> (dimension: Int, data: Data)?) -> (dimension: Int, data: Data)? {
            lock.lock()
            if let existing = tables[id] {
                lock.unlock()
                return existing
            }
            lock.unlock()

            guard let built = builder() else { return nil }

            lock.lock()
            tables[id] = built
            lock.unlock()
            return built
        }

        func register(id: String, dimension: Int, data: Data) {
            lock.lock()
            tables[id] = (dimension, data)
            lock.unlock()
        }

        func contains(id: String) -> Bool {
            lock.lock()
            let exists = tables[id] != nil
            lock.unlock()
            return exists
        }
    }

    private static let cache = LUTCache()
    private static let lutColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

    // MARK: - Public API

    /// Returns all supported built-in 3D LUT identifiers.
    public static var builtInIDs: [String] {
        BuiltInFilmLUT.allCases.map(\.rawValue)
    }

    /// Returns `true` if `id` is a built-in film LUT or a currently registered custom / Film DNA LUT.
    public static func isLUTRegistered(id: String) -> Bool {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        if BuiltInFilmLUT(rawValue: trimmed) != nil {
            return true
        }
        return cache.contains(id: trimmed)
    }

    /// Registers a parsed custom 3D LUT under `id` so `applyLUT(id:...)` can render it at 60fps.
    /// Accepts dimensions `2...64` directly and trilinearly downsamples `65³` desktop cubes to `33³`
    /// so iOS `CIColorCubeWithColorSpace` (ceiling 64) never rejects valid 65³ imports.
    public static func registerCustomLUT(id: String, dimension: Int, data: Data) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              dimension >= 2, dimension <= 65,
              data.count == dimension * dimension * dimension * 4 * MemoryLayout<Float>.stride else {
            return
        }
        if dimension == 65 {
            let floats: [Float] = data.withUnsafeBytes { raw in
                Array(raw.bindMemory(to: Float.self))
            }
            let downsampled = resampleCubeTrilinear(source: floats, fromDimension: 65, toDimension: cubeDimension)
            let downData = downsampled.withUnsafeBufferPointer { Data(buffer: $0) }
            cache.register(id: trimmed, dimension: cubeDimension, data: downData)
        } else {
            cache.register(id: trimmed, dimension: dimension, data: data)
        }
    }

    /// Applies a cached built-in (or registered custom) 3D LUT to `image` using `CIColorCubeWithColorSpace`.
    ///
    /// - Parameters:
    ///   - id: Built-in LUT identifier (e.g. `"fuji_classic_chrome"`, `"kodak_portra_400"`, `"ricoh_positive"`,
    ///         `"cinestill_800t"`, `"leica_monochrom"`) or registered custom ID.
    ///   - intensity: Blend strength in `0...1` (`0` = untouched passthrough, `1` = full LUT).
    ///   - image: Input `CIImage` in `extendedLinearDisplayP3` working space.
    ///   - extent: Valid finite extent to crop the output to.
    public static func applyLUT(
        id: String,
        intensity: Double,
        to image: CIImage,
        extent: CGRect
    ) -> CIImage {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let alpha = clamp(intensity, 0.0, 1.0)
        guard !trimmedID.isEmpty, alpha > 0.0005, isValidFiniteExtent(extent) else {
            return image
        }

        guard let lut = cubeData(for: trimmedID) else {
            return image
        }

        return applyCubeData(
            dimension: lut.dimension,
            data: lut.data,
            intensity: alpha,
            to: image,
            extent: extent
        )
    }

    /// Applies raw Core Image RGBA-float 3D cube data directly on GPU with smooth HDR highlight roll-off
    /// into `[0, 1]` before cube lookup and smooth `intensity` blending.
    public static func applyCubeData(
        dimension: Int,
        data: Data,
        intensity: Double,
        to image: CIImage,
        extent: CGRect
    ) -> CIImage {
        let alpha = clamp(intensity, 0.0, 1.0)
        guard alpha > 0.0005,
              dimension >= 2,
              dimension <= 64,
              data.count == dimension * dimension * dimension * 4 * MemoryLayout<Float>.stride,
              isValidFiniteExtent(extent) else {
            return image
        }

        // Smoothly roll off extended linear HDR peaks (> 0.98 linear) into [0.98, 1.0] before 3D cube lookup
        // while keeping the entire SDR [0, 0.98] linear range (0...99.1% Display P3) bit-exact.
        let rolledInput = applyHDRSoftShoulder(to: image, extent: extent)

        let cubeFilter = CIFilter.colorCubeWithColorSpace()
        cubeFilter.inputImage = rolledInput
        cubeFilter.cubeDimension = Float(dimension)
        cubeFilter.cubeData = data
        cubeFilter.colorSpace = lutColorSpace

        guard let lutOutput = cubeFilter.outputImage?.cropped(to: extent) else {
            return image
        }

        if alpha >= 0.9995 {
            return lutOutput
        }

        let dissolve = CIFilter.dissolveTransition()
        dissolve.inputImage = image.cropped(to: extent)
        dissolve.targetImage = lutOutput
        dissolve.time = Float(alpha)

        return (dissolve.outputImage ?? lutOutput).cropped(to: extent)
    }

    /// Returns (and lazily caches) the 33×33×33 RGBA `Float32` cube table for a LUT ID.
    public static func cubeData(for id: String) -> (dimension: Int, data: Data)? {
        cache.getOrBuild(id: id) {
            guard let builtIn = BuiltInFilmLUT(rawValue: id) else {
                return nil
            }
            return (cubeDimension, generateCubeData(for: builtIn, dimension: cubeDimension))
        }
    }

    // MARK: - Standard Adobe .cube 3D LUT Parser

    /// Parses an Adobe `.cube` 3D LUT file into Core Image `CIColorCubeWithColorSpace` RGBA `Float32` data.
    ///
    /// Supports `LUT_3D_SIZE` (`2...65`, automatically trilinearly downsampling `65³` -> `33³` for iOS
    /// `CIColorCubeWithColorSpace`'s 64-cube ceiling), `DOMAIN_MIN` / `DOMAIN_MAX` (metadata only; per
    /// Adobe `.cube` spec, output RGB table entries are clamped directly to `[0, 1]` without rescaling),
    /// `TITLE`, and `#` comments.
    /// Returns `nil` for 1D LUTs, unsupported dimensions (`< 2` or `> 65`), or incomplete/malformed tables.
    public static func parseCubeFile(_ text: String) -> (dimension: Int, data: Data)? {
        var dimension: Int?
        var floats: [Float] = []

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") {
                continue
            }
            if line.hasPrefix("TITLE") {
                continue
            }
            if line.hasPrefix("LUT_1D_SIZE") {
                return nil
            }
            if line.hasPrefix("LUT_3D_SIZE") {
                let parts = line.split(whereSeparator: \.isWhitespace)
                guard parts.count >= 2, let n = Int(parts[1]), n >= 2, n <= 65 else {
                    return nil
                }
                dimension = n
                floats.reserveCapacity(n * n * n * 4)
                continue
            }
            if line.hasPrefix("DOMAIN_MIN") || line.hasPrefix("DOMAIN_MAX") {
                // Per Adobe Cube LUT 1.0 specification, DOMAIN_MIN/DOMAIN_MAX describe the input
                // coordinate domain, NOT output RGB value rescaling.
                continue
            }

            let parts = line.split(whereSeparator: \.isWhitespace)
            guard parts.count >= 3,
                  let r = Double(parts[0]),
                  let g = Double(parts[1]),
                  let b = Double(parts[2]),
                  r.isFinite, g.isFinite, b.isFinite else {
                return nil
            }

            floats.append(Float(clamp(r, 0.0, 1.0)))
            floats.append(Float(clamp(g, 0.0, 1.0)))
            floats.append(Float(clamp(b, 0.0, 1.0)))
            floats.append(1.0)
        }

        guard let n = dimension else {
            return nil
        }
        let expectedCount = n * n * n * 4
        guard floats.count == expectedCount else {
            return nil
        }

        if n > 64 {
            let downsampled = resampleCubeTrilinear(source: floats, fromDimension: n, toDimension: cubeDimension)
            let data = downsampled.withUnsafeBufferPointer { Data(buffer: $0) }
            return (dimension: cubeDimension, data: data)
        }

        let data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        return (dimension: n, data: data)
    }

    /// Trilinearly resamples a Core Image RGBA-float 3D color cube (R-fastest, G-middle, B-slowest)
    /// from `fromDimension` to `toDimension`.
    private static func resampleCubeTrilinear(
        source: [Float],
        fromDimension srcDim: Int,
        toDimension dstDim: Int
    ) -> [Float] {
        var dst = [Float](repeating: 0, count: dstDim * dstDim * dstDim * 4)
        let srcMax = Double(srcDim - 1)
        let dstMax = Double(dstDim - 1)

        @inline(__always)
        func sampleOffset(_ r: Int, _ g: Int, _ b: Int) -> Int {
            ((b * srcDim + g) * srcDim + r) * 4
        }

        var outOffset = 0
        for bIdx in 0..<dstDim {
            let w = (Double(bIdx) / dstMax) * srcMax
            let b0 = min(srcDim - 1, Int(floor(w)))
            let b1 = min(srcDim - 1, b0 + 1)
            let fb = Float(w - Double(b0))

            for gIdx in 0..<dstDim {
                let v = (Double(gIdx) / dstMax) * srcMax
                let g0 = min(srcDim - 1, Int(floor(v)))
                let g1 = min(srcDim - 1, g0 + 1)
                let fg = Float(v - Double(g0))

                for rIdx in 0..<dstDim {
                    let u = (Double(rIdx) / dstMax) * srcMax
                    let r0 = min(srcDim - 1, Int(floor(u)))
                    let r1 = min(srcDim - 1, r0 + 1)
                    let fr = Float(u - Double(r0))

                    let i000 = sampleOffset(r0, g0, b0)
                    let i100 = sampleOffset(r1, g0, b0)
                    let i010 = sampleOffset(r0, g1, b0)
                    let i110 = sampleOffset(r1, g1, b0)
                    let i001 = sampleOffset(r0, g0, b1)
                    let i101 = sampleOffset(r1, g0, b1)
                    let i011 = sampleOffset(r0, g1, b1)
                    let i111 = sampleOffset(r1, g1, b1)

                    for c in 0..<3 {
                        let c00 = source[i000 + c] * (1 - fr) + source[i100 + c] * fr
                        let c10 = source[i010 + c] * (1 - fr) + source[i110 + c] * fr
                        let c01 = source[i001 + c] * (1 - fr) + source[i101 + c] * fr
                        let c11 = source[i011 + c] * (1 - fr) + source[i111 + c] * fr
                        let c0 = c00 * (1 - fg) + c10 * fg
                        let c1 = c01 * (1 - fg) + c11 * fg
                        let val = c0 * (1 - fb) + c1 * fb
                        dst[outOffset + c] = min(max(val, 0.0), 1.0)
                    }
                    dst[outOffset + 3] = 1.0
                    outOffset += 4
                }
            }
        }
        return dst
    }

    /// Applies a smooth concave highlight shoulder compressing extended linear HDR values `> 0.98`
    /// into `[0.98, 1.0]` while keeping SDR `[0, 0.98]` linear (0...99.1% Display P3) bit-exact.
    private static func applyHDRSoftShoulder(to image: CIImage, extent: CGRect) -> CIImage {
        let knee: CGFloat = 0.98
        let hdrSpan: CGFloat = 3.02 // compresses up to linear 4.0 (+2 EV HDR) smoothly into [0.98, 1.0]

        // Base keeps [0, knee] untouched and clamps negatives to 0.
        let baseClamp = CIFilter.colorClamp()
        baseClamp.inputImage = image
        baseClamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        baseClamp.maxComponents = CIVector(x: knee, y: knee, z: knee, w: 1)
        let base = (baseClamp.outputImage ?? image).cropped(to: extent)

        // Normalized excess t = clamp((x - knee) / hdrSpan, 0, 1) -> strictly 0 for all x <= knee.
        let invSpan = 1.0 / hdrSpan
        let excessMatrix = CIFilter.colorMatrix()
        excessMatrix.inputImage = image
        excessMatrix.rVector = CIVector(x: invSpan, y: 0, z: 0, w: 0)
        excessMatrix.gVector = CIVector(x: 0, y: invSpan, z: 0, w: 0)
        excessMatrix.bVector = CIVector(x: 0, y: 0, z: invSpan, w: 0)
        excessMatrix.aVector = CIVector(x: 0, y: 0, z: 0, w: 1)
        excessMatrix.biasVector = CIVector(x: -knee * invSpan, y: -knee * invSpan, z: -knee * invSpan, w: 0)

        let excessClamp = CIFilter.colorClamp()
        excessClamp.inputImage = excessMatrix.outputImage ?? image
        excessClamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        excessClamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        let normalizedExcess = (excessClamp.outputImage ?? image).cropped(to: extent)

        // Concave shoulder t^0.32 gives smooth filmic HDR roll-off above knee while keeping 0^0.32 == 0.
        let gamma = CIFilter.gammaAdjust()
        gamma.inputImage = normalizedExcess
        gamma.power = 0.32
        let shoulder = (gamma.outputImage ?? normalizedExcess).cropped(to: extent)

        // Screen blend base + (1 - base) * shoulder: exact identity for x <= knee, monotonic smooth roll to 1.0.
        let screen = CIFilter.screenBlendMode()
        screen.inputImage = shoulder
        screen.backgroundImage = base

        let finalClamp = CIFilter.colorClamp()
        finalClamp.inputImage = screen.outputImage ?? base
        finalClamp.minComponents = CIVector(x: 0, y: 0, z: 0, w: 0)
        finalClamp.maxComponents = CIVector(x: 1, y: 1, z: 1, w: 1)
        return (finalClamp.outputImage ?? base).cropped(to: extent)
    }

    // MARK: - Shared Validation & Clamping

    internal static func isValidFiniteExtent(_ rect: CGRect) -> Bool {
        !rect.isEmpty
            && !rect.isInfinite
            && !rect.isNull
            && rect.origin.x.isFinite
            && rect.origin.y.isFinite
            && rect.size.width.isFinite
            && rect.size.height.isFinite
            && rect.size.width > 0
            && rect.size.height > 0
    }

    internal static func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        guard value.isFinite else { return lower }
        return min(max(value, lower), upper)
    }
}
