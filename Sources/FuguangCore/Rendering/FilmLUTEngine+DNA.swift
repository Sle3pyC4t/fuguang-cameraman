import Foundation

extension FilmLUTEngine {

    // MARK: - V3.0 Look DNA Compiler (33×33×33 Display P3)

    /// Compiles any `FilmDNARecipe` into a deterministic 33×33×33 Display P3 3D Color Cube (`RGBAf`).
    ///
    /// Applies smooth cosine-squared 6-band HSL sculpting with skin-tone protection, perceptual
    /// film S-curve (`contrast`, `pivot`, `toeLift`, `shoulderRoll`), balanced shadow/highlight
    /// split-toning, or silver-halide optical channel mixing when `isMonochrome == true`.
    public static func compileFilmDNA(_ dna: FilmDNARecipe) -> (dimension: Int, data: Data) {
        let clamped = dna.clamped()
        let n = cubeDimension
        var buffer = [Float](repeating: 0, count: n * n * n * 4)
        let denom = Double(n - 1)

        // Precompute split-tone zero-luma chroma vectors and monochrome weights outside the 33³ loop.
        let monoWeights = clamped.monochromeWeights.normalizedWeights()
        let shadowRGB = hueToRGB(degrees: clamped.shadowTintHue)
        let shadowLuma = displayP3Luma(r: shadowRGB.r, g: shadowRGB.g, b: shadowRGB.b)
        let sDR = shadowRGB.r - shadowLuma
        let sDG = shadowRGB.g - shadowLuma
        let sDB = shadowRGB.b - shadowLuma

        let highlightRGB = hueToRGB(degrees: clamped.highlightTintHue)
        let highlightLuma = displayP3Luma(r: highlightRGB.r, g: highlightRGB.g, b: highlightRGB.b)
        let hDR = highlightRGB.r - highlightLuma
        let hDG = highlightRGB.g - highlightLuma
        let hDB = highlightRGB.b - highlightLuma

        let effectiveShoulder = clamped.shoulderRoll * 0.22
        let highlightWarmth = smoothHueMask(hue: clamped.highlightTintHue, center: 34.0, halfWidth: 36.0)
        // Strongly suppress non-warm (green/cyan/blue/magenta) highlight tint over lit human faces while
        // still allowing tasteful golden sunlight warmth on portrait highlights.
        let highlightSkinAttenFactor = 0.82 - 0.35 * highlightWarmth
        let maxNegativeShadowChroma = max(max(-sDR, max(-sDG, -sDB)), 0.01)

        let red = clamped.redBand
        let orange = clamped.orangeBand
        let yellow = clamped.yellowBand
        let green = clamped.greenBand
        let cyan = clamped.cyanBand
        let blue = clamped.blueBand

        var offset = 0
        // Core Image CIColorCubeWithColorSpace ordering: R fastest, G middle, B slowest.
        for bIdx in 0..<n {
            let b = Double(bIdx) / denom
            for gIdx in 0..<n {
                let g = Double(gIdx) / denom
                for rIdx in 0..<n {
                    let r = Double(rIdx) / denom

                    let out: (r: Double, g: Double, b: Double)
                    if clamped.isMonochrome {
                        let hsl = rgbToHSL(r: r, g: g, b: b)
                        let wRed = smoothHueMask(hue: hsl.h, center: 0.0, halfWidth: 38.0)
                        let wOrange = smoothHueMask(hue: hsl.h, center: 30.0, halfWidth: 28.0)
                        let wYellow = smoothHueMask(hue: hsl.h, center: 60.0, halfWidth: 32.0)
                        let wGreen = smoothHueMask(hue: hsl.h, center: 120.0, halfWidth: 52.0)
                        let wCyan = smoothHueMask(hue: hsl.h, center: 180.0, halfWidth: 40.0)
                        let wBlue = smoothHueMask(hue: hsl.h, center: 240.0, halfWidth: 64.0)
                        let wSum = max(1.0, wRed + wOrange + wYellow + wGreen + wCyan + wBlue)

                        let bandLum = (
                            wRed * red.luminanceDelta
                            + wOrange * orange.luminanceDelta
                            + wYellow * yellow.luminanceDelta
                            + wGreen * green.luminanceDelta
                            + wCyan * cyan.luminanceDelta
                            + wBlue * blue.luminanceDelta
                        ) / wSum

                        let baseMono = monoWeights.r * r + monoWeights.g * g + monoWeights.b * b
                        let filteredMono = clamp(baseMono + bandLum * hsl.s * 0.35, 0.0, 1.0)
                        let finalLuma = filmToneCurve(
                            filteredMono,
                            contrast: clamped.contrast,
                            pivot: clamped.pivot,
                            toeLift: clamped.toeLift,
                            shoulderRoll: effectiveShoulder
                        )
                        out = (finalLuma, finalLuma, finalLuma)
                    } else {
                        let hsl = rgbToHSL(r: r, g: g, b: b)
                        let skinW = skinMask(h: hsl.h, r: r, g: g, b: b, l: hsl.l)
                        let skinProtect = skinW * clamped.skinProtection
                        let hueSatAtten = 1.0 - 0.85 * skinProtect

                        let wRed = smoothHueMask(hue: hsl.h, center: 0.0, halfWidth: 38.0)
                        let wOrange = smoothHueMask(hue: hsl.h, center: 30.0, halfWidth: 28.0)
                        let wYellow = smoothHueMask(hue: hsl.h, center: 60.0, halfWidth: 32.0)
                        let wGreen = smoothHueMask(hue: hsl.h, center: 120.0, halfWidth: 52.0)
                        let wCyan = smoothHueMask(hue: hsl.h, center: 180.0, halfWidth: 40.0)
                        let wBlue = smoothHueMask(hue: hsl.h, center: 240.0, halfWidth: 64.0)
                        let wSum = max(1.0, wRed + wOrange + wYellow + wGreen + wCyan + wBlue)

                        let hueShift = (
                            wRed * red.hueShiftDegrees
                            + wOrange * orange.hueShiftDegrees
                            + wYellow * yellow.hueShiftDegrees
                            + wGreen * green.hueShiftDegrees
                            + wCyan * cyan.hueShiftDegrees
                            + wBlue * blue.hueShiftDegrees
                        ) / wSum

                        let satDelta = (
                            wRed * red.saturationDelta
                            + wOrange * orange.saturationDelta
                            + wYellow * yellow.saturationDelta
                            + wGreen * green.saturationDelta
                            + wCyan * cyan.saturationDelta
                            + wBlue * blue.saturationDelta
                        ) / wSum

                        let lumDelta = (
                            wRed * red.luminanceDelta
                            + wOrange * orange.luminanceDelta
                            + wYellow * yellow.luminanceDelta
                            + wGreen * green.luminanceDelta
                            + wCyan * cyan.luminanceDelta
                            + wBlue * blue.luminanceDelta
                        ) / wSum

                        let sculptedH = hsl.h + hueShift * hueSatAtten
                        let sculptedS = clamp(hsl.s * (1.0 + satDelta * hueSatAtten), 0.0, 1.0)
                        let sculptedL = clamp(hsl.l + lumDelta * hsl.s * 0.45 * (1.0 - 0.50 * skinProtect), 0.0, 1.0)
                        let sculpted = hslToRGB(h: sculptedH, s: sculptedS, l: sculptedL)

                        var outR = filmToneCurve(
                            sculpted.r,
                            contrast: clamped.contrast,
                            pivot: clamped.pivot,
                            toeLift: clamped.toeLift,
                            shoulderRoll: effectiveShoulder
                        )
                        var outG = filmToneCurve(
                            sculpted.g,
                            contrast: clamped.contrast,
                            pivot: clamped.pivot,
                            toeLift: clamped.toeLift,
                            shoulderRoll: effectiveShoulder
                        )
                        var outB = filmToneCurve(
                            sculpted.b,
                            contrast: clamped.contrast,
                            pivot: clamped.pivot,
                            toeLift: clamped.toeLift,
                            shoulderRoll: effectiveShoulder
                        )

                        if clamped.shadowTintSat > 0.0005 || clamped.highlightTintSat > 0.0005 {
                            let luma = displayP3Luma(r: outR, g: outG, b: outB)
                            // Continuous smoothstep gate on deep blacks (eliminates binary toeLift discontinuity)
                            // + safe floor bound so shadow split-toning can never zero-clip a channel into neon cyan.
                            let blackAnchor = smoothstep(edge0: 0.015, edge1: 0.11, x: luma)
                            let whiteAnchor = smoothstep(edge0: 0.96, edge1: 0.87, x: luma)

                            let shadowW = smoothstep(edge0: 0.52, edge1: 0.05, x: luma)
                                * blackAnchor
                                * (1.0 - 0.72 * skinProtect)
                            let highlightW = smoothstep(edge0: 0.46, edge1: 0.88, x: luma)
                                * whiteAnchor
                                * (1.0 - highlightSkinAttenFactor * skinProtect)

                            let rawShadowScale = shadowW * clamped.shadowTintSat * 0.30
                            let maxSafeShadowScale = (luma * 0.65) / maxNegativeShadowChroma
                            let shadowScale = min(rawShadowScale, maxSafeShadowScale)
                            let highlightScale = highlightW * clamped.highlightTintSat * 0.30

                            outR = clamp(outR + sDR * shadowScale + hDR * highlightScale, 0.0, 1.0)
                            outG = clamp(outG + sDG * shadowScale + hDG * highlightScale, 0.0, 1.0)
                            outB = clamp(outB + sDB * shadowScale + hDB * highlightScale, 0.0, 1.0)
                        }
                        out = (outR, outG, outB)
                    }

                    buffer[offset] = Float(clamp(out.r, 0.0, 1.0))
                    buffer[offset + 1] = Float(clamp(out.g, 0.0, 1.0))
                    buffer[offset + 2] = Float(clamp(out.b, 0.0, 1.0))
                    buffer[offset + 3] = 1.0
                    offset += 4
                }
            }
        }

        let data = buffer.withUnsafeBufferPointer { Data(buffer: $0) }
        return (dimension: n, data: data)
    }

    /// Compiles a `FilmDNARecipe` into a 33×33×33 Display P3 3D LUT, registers it thread-safely
    /// under `dna.lutID` for immediate 60fps preview & export, and returns the registered `lutID`.
    @discardableResult
    public static func compileAndRegisterFilmDNA(_ dna: FilmDNARecipe) -> String {
        let clamped = dna.clamped()
        let compiled = compileFilmDNA(clamped)
        registerCustomLUT(id: clamped.lutID, dimension: compiled.dimension, data: compiled.data)
        return clamped.lutID
    }
}
