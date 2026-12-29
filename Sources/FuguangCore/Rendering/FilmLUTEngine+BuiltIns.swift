import Foundation

extension FilmLUTEngine {

    // MARK: - 33×33×33 Pro Film Color Science Generators

    internal static func generateCubeData(for lut: BuiltInFilmLUT, dimension n: Int) -> Data {
        var buffer = [Float](repeating: 0, count: n * n * n * 4)
        let denom = Double(n - 1)
        var offset = 0

        // Core Image CIColorCubeWithColorSpace ordering: R varies fastest, G middle, B slowest.
        for bIdx in 0..<n {
            let b = Double(bIdx) / denom
            for gIdx in 0..<n {
                let g = Double(gIdx) / denom
                for rIdx in 0..<n {
                    let r = Double(rIdx) / denom
                    let out = evaluate(lut: lut, r: r, g: g, b: b)
                    buffer[offset] = Float(clamp(out.r, 0.0, 1.0))
                    buffer[offset + 1] = Float(clamp(out.g, 0.0, 1.0))
                    buffer[offset + 2] = Float(clamp(out.b, 0.0, 1.0))
                    buffer[offset + 3] = 1.0
                    offset += 4
                }
            }
        }

        return buffer.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Evaluates the Display P3 perceptual color transformation `(r, g, b) -> (r, g, b)` for each built-in film stock.
    internal static func evaluate(
        lut: BuiltInFilmLUT,
        r: Double,
        g: Double,
        b: Double
    ) -> (r: Double, g: Double, b: Double) {
        switch lut {
        case .fujiClassicChrome:
            return evaluateFujiClassicChrome(r: r, g: g, b: b)
        case .kodakPortra400:
            return evaluateKodakPortra400(r: r, g: g, b: b)
        case .ricohPositive:
            return evaluateRicohPositive(r: r, g: g, b: b)
        case .cinestill800T:
            return evaluateCineStill800T(r: r, g: g, b: b)
        case .leicaMonochrom:
            return evaluateLeicaMonochrom(r: r, g: g, b: b)
        }
    }

    // MARK: 1. 富士经典 (Fuji Classic Chrome)

    private static func evaluateFujiClassicChrome(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHSL(r: r, g: g, b: b)
        let skinW = skinMask(h: hsl.h, r: r, g: g, b: b, l: hsl.l)
        let greenW = smoothHueMask(hue: hsl.h, center: 120.0, halfWidth: 50.0)
        let blueSkyW = smoothHueMask(hue: hsl.h, center: 218.0, halfWidth: 42.0)
        let redW = smoothHueMask(hue: hsl.h, center: 0.0, halfWidth: 24.0) * (1.0 - 0.85 * skinW)
        let yellowW = smoothHueMask(hue: hsl.h, center: 56.0, halfWidth: 22.0) * (1.0 - 0.70 * skinW)

        // Selective hue & saturation sculpting:
        // - Electric greens -> muted editorial olive
        // - Bright blue skies -> cool cyan-slate
        // - Deep ruby/crimson reds preserved & enriched (street signs / buses pop!)
        // - Clean neutral-warm skin protection
        var h = hsl.h
        h += -16.0 * greenW
        h += -13.0 * blueSkyW
        h += -5.0 * redW
        h += -6.0 * yellowW

        var s = hsl.s
        let satMultiplier = 1.0
            - 0.42 * greenW
            - 0.18 * blueSkyW
            + 0.16 * redW
            - 0.16 * yellowW
            - 0.06 * (1.0 - redW - skinW)
        s = clamp(s * satMultiplier, 0.0, 1.0)

        var l = hsl.l
        l += -0.055 * greenW * hsl.s
        l += -0.045 * blueSkyW * hsl.s
        l += -0.035 * redW * hsl.s
        l += 0.018 * skinW

        let sculpted = hslToRGB(h: h, s: s, l: clamp(l, 0.0, 1.0))

        // Filmic documentary tone curve: deep mid-shadows, crisp blacks, smooth highlight roll-off.
        var outR = filmToneCurve(sculpted.r, contrast: 1.18, pivot: 0.47, toeLift: 0.008, shoulderRoll: 0.038)
        var outG = filmToneCurve(sculpted.g, contrast: 1.18, pivot: 0.47, toeLift: 0.008, shoulderRoll: 0.038)
        var outB = filmToneCurve(sculpted.b, contrast: 1.18, pivot: 0.47, toeLift: 0.008, shoulderRoll: 0.038)

        let luma = displayP3Luma(r: outR, g: outG, b: outB)
        let shadowW = smoothstep(edge0: 0.46, edge1: 0.0, x: luma)
        let highlightW = smoothstep(edge0: 0.50, edge1: 0.94, x: luma)

        // Subtle cool steel shadow density + clean warm-paper highlights.
        let shadowCool = shadowW * (1.0 - 0.50 * skinW)
        outR += -0.016 * shadowCool + 0.014 * highlightW
        outG += 0.003 * shadowCool + 0.006 * highlightW
        outB += 0.024 * shadowCool - 0.012 * highlightW

        return (clamp(outR, 0, 1), clamp(outG, 0, 1), clamp(outB, 0, 1))
    }

    // MARK: 2. 柯达暖调 (Kodak Portra 400)

    private static func evaluateKodakPortra400(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHSL(r: r, g: g, b: b)
        let skinW = skinMask(h: hsl.h, r: r, g: g, b: b, l: hsl.l)
        let blueW = smoothHueMask(hue: hsl.h, center: 218.0, halfWidth: 44.0)
        let greenW = smoothHueMask(hue: hsl.h, center: 120.0, halfWidth: 42.0)
        let redW = smoothHueMask(hue: hsl.h, center: 2.0, halfWidth: 20.0) * (1.0 - 0.75 * skinW)

        // Selective Portra 400 colorimetry:
        // - Golden-peach luminous skin tones
        // - Soft pastel turquoise blues
        // - Soft sunlit sage greens
        var h = hsl.h
        h += 4.0 * skinW
        h += -18.0 * blueW
        h += -12.0 * greenW
        h += 4.0 * redW

        var s = hsl.s
        let satMultiplier = 1.0
            + 0.07 * skinW
            - 0.16 * blueW
            - 0.20 * greenW
            - 0.04 * redW
        s = clamp(s * satMultiplier, 0.0, 1.0)

        var l = hsl.l
        l += 0.048 * skinW
        l += 0.045 * blueW * hsl.s
        l += 0.024 * greenW * hsl.s

        let sculpted = hslToRGB(h: h, s: s, l: clamp(l, 0.0, 1.0))

        // Iconic Portra lifted matte charcoal toe (~0.046 floor), silky low-harshness contrast, creamy highlights.
        var outR = filmToneCurve(sculpted.r, contrast: 0.94, pivot: 0.46, toeLift: 0.046, shoulderRoll: 0.022)
        var outG = filmToneCurve(sculpted.g, contrast: 0.94, pivot: 0.46, toeLift: 0.046, shoulderRoll: 0.022)
        var outB = filmToneCurve(sculpted.b, contrast: 0.94, pivot: 0.46, toeLift: 0.046, shoulderRoll: 0.022)

        let luma = displayP3Luma(r: outR, g: outG, b: outB)
        let midW = 4.0 * luma * (1.0 - luma)
        let highlightW = smoothstep(edge0: 0.40, edge1: 0.90, x: luma)
        let shadowW = smoothstep(edge0: 0.35, edge1: 0.0, x: luma)

        // Warm golden sunlit highlights + soft warm-charcoal shadows + airy midtone lift.
        outR += 0.016 * shadowW + 0.020 * midW + 0.036 * highlightW
        outG += 0.011 * shadowW + 0.012 * midW + 0.016 * highlightW
        outB += 0.005 * shadowW - 0.008 * midW - 0.030 * highlightW

        return (clamp(outR, 0, 1), clamp(outG, 0, 1), clamp(outB, 0, 1))
    }

    // MARK: 3. 理光街头 (Ricoh GR Positive Film)

    private static func evaluateRicohPositive(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHSL(r: r, g: g, b: b)
        let skinW = skinMask(h: hsl.h, r: r, g: g, b: b, l: hsl.l)
        let redW = smoothHueMask(hue: hsl.h, center: 0.0, halfWidth: 24.0) * (1.0 - 0.75 * skinW)
        let yellowMudW = smoothHueMask(hue: hsl.h, center: 68.0, halfWidth: 24.0) * (1.0 - 0.60 * skinW)
        let greenW = smoothHueMask(hue: hsl.h, center: 132.0, halfWidth: 36.0)
        let cobaltW = smoothHueMask(hue: hsl.h, center: 224.0, halfWidth: 40.0)

        // GR Positive Film punch: bold reds & cobalt blues, cleaned yellows, rich deep greens, protected skin.
        var h = hsl.h
        h += -8.0 * yellowMudW
        h += 6.0 * cobaltW
        h += 4.0 * greenW

        var s = hsl.s
        let basePop = 1.14 - 0.14 * skinW
        let satMultiplier = basePop
            + 0.16 * redW
            + 0.10 * cobaltW
            - 0.18 * yellowMudW
            + 0.04 * greenW
        s = clamp(s * satMultiplier, 0.0, 1.0)

        var l = hsl.l
        l += -0.045 * cobaltW * hsl.s
        l += -0.040 * greenW * hsl.s
        l += -0.020 * redW * hsl.s
        l += 0.015 * skinW

        let sculpted = hslToRGB(h: h, s: s, l: clamp(l, 0.0, 1.0))

        // High-impact street S-curve calibrated to prevent red/blue/skin channel clipping.
        var outR = filmToneCurve(sculpted.r, contrast: 1.24, pivot: 0.48, toeLift: -0.008, shoulderRoll: 0.008)
        var outG = filmToneCurve(sculpted.g, contrast: 1.24, pivot: 0.48, toeLift: -0.008, shoulderRoll: 0.008)
        var outB = filmToneCurve(sculpted.b, contrast: 1.24, pivot: 0.48, toeLift: -0.008, shoulderRoll: 0.008)

        let luma = displayP3Luma(r: outR, g: outG, b: outB)
        let shadowW = smoothstep(edge0: 0.42, edge1: 0.02, x: luma) * (1.0 - 0.60 * skinW)
        let highlightW = smoothstep(edge0: 0.56, edge1: 0.94, x: luma)

        // Subtle cool indigo-slate shadow punch + crisp warm-neutral highlights.
        outR += -0.018 * shadowW + 0.014 * highlightW
        outG += -0.004 * shadowW + 0.008 * highlightW
        outB += 0.026 * shadowW - 0.008 * highlightW

        return (clamp(outR, 0, 1), clamp(outG, 0, 1), clamp(outB, 0, 1))
    }

    // MARK: 4. 港风青橙 (CineStill 800T)

    private static func evaluateCineStill800T(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHSL(r: r, g: g, b: b)
        let skinW = skinMask(h: hsl.h, r: r, g: g, b: b, l: hsl.l)
        let greenW = smoothHueMask(hue: hsl.h, center: 122.0, halfWidth: 48.0)
        let blueW = smoothHueMask(hue: hsl.h, center: 215.0, halfWidth: 44.0)
        let warmW = smoothHueMask(hue: hsl.h, center: 35.0, halfWidth: 30.0)

        // Cinema Hong Kong 800T colorimetry:
        // - Urban greens rotated distinctly into moody cinema emerald-teal
        // - Blues pulled toward deep cinema cyan-teal
        // - Tungsten oranges/yellows enriched warm amber
        // - Natural skin tones protected in midtones
        var h = hsl.h
        h += 28.0 * greenW
        h += -18.0 * blueW
        h += -4.0 * warmW * (1.0 - 0.70 * skinW)

        var s = hsl.s
        let satMultiplier = 1.0
            + 0.14 * greenW
            + 0.16 * blueW
            + 0.18 * warmW * (1.0 - 0.50 * skinW)
            + 0.04 * skinW
        s = clamp(s * satMultiplier, 0.0, 1.0)

        var l = hsl.l
        l += -0.045 * greenW * hsl.s
        l += -0.030 * blueW * hsl.s
        l += 0.025 * skinW

        let sculpted = hslToRGB(h: h, s: s, l: clamp(l, 0.0, 1.0))

        // Cinematic tungsten film curve anchored cleanly at black (0.0) and pure specular white (1.0).
        var outR = filmToneCurve(sculpted.r, contrast: 1.18, pivot: 0.46, toeLift: 0.0, shoulderRoll: 0.0)
        var outG = filmToneCurve(sculpted.g, contrast: 1.18, pivot: 0.46, toeLift: 0.0, shoulderRoll: 0.0)
        var outB = filmToneCurve(sculpted.b, contrast: 1.18, pivot: 0.46, toeLift: 0.0, shoulderRoll: 0.0)

        let luma = displayP3Luma(r: outR, g: outG, b: outB)
        // Taper shadow tint smoothly to 0.0 for luma <= 0.03 so pure black stays clean true black;
        // taper highlight tint smoothly to 0.0 for luma >= 0.94 so pure specular white stays clean white.
        let blackAnchor = smoothstep(edge0: 0.03, edge1: 0.10, x: luma)
        let whiteAnchor = smoothstep(edge0: 0.94, edge1: 0.86, x: luma)
        let shadowW = smoothstep(edge0: 0.52, edge1: 0.06, x: luma) * blackAnchor
        let highlightW = smoothstep(edge0: 0.46, edge1: 0.88, x: luma) * whiteAnchor

        // Signature CineStill 800T teal-cyan shadows + warm amber-tungsten highlights (skin protected!).
        let tealStrength = shadowW * (1.0 - 0.70 * skinW)
        outR += -0.072 * tealStrength + 0.076 * highlightW
        outG += 0.028 * tealStrength + 0.026 * highlightW
        outB += 0.074 * tealStrength - 0.070 * highlightW

        return (clamp(outR, 0, 1), clamp(outG, 0, 1), clamp(outB, 0, 1))
    }

    // MARK: 5. 徕卡黑白 (Leica Monochrom)

    private static func evaluateLeicaMonochrom(r: Double, g: Double, b: Double) -> (r: Double, g: Double, b: Double) {
        let hsl = rgbToHSL(r: r, g: g, b: b)
        let skinW = skinMask(h: hsl.h, r: r, g: g, b: b, l: hsl.l)
        let blueSkyW = smoothHueMask(hue: hsl.h, center: 220.0, halfWidth: 42.0)

        // True red-orange optical filter channel mixer (0.42 R + 0.50 G + 0.08 B):
        // darkens blue skies dramatically while keeping reds & portraits luminous.
        var mono = 0.42 * r + 0.50 * g + 0.08 * b
        mono -= 0.065 * blueSkyW * hsl.s * (0.4 + 0.6 * hsl.l)
        mono += 0.045 * skinW

        // Rich silver-halide S-curve with deep blacks and sparkling highlights (never flat gray).
        let finalLuma = filmToneCurve(
            clamp(mono, 0.0, 1.0),
            contrast: 1.38,
            pivot: 0.48,
            toeLift: -0.012,
            shoulderRoll: 0.0
        )
        return (finalLuma, finalLuma, finalLuma)
    }

    // MARK: - Analytic Film Tone & Color Space Math

    /// Smooth C¹ film tone curve combining midtone contrast around `pivot`, toe lift/crush, and highlight roll-off.
    internal static func filmToneCurve(
        _ x: Double,
        contrast: Double,
        pivot: Double,
        toeLift: Double,
        shoulderRoll: Double
    ) -> Double {
        let t = clamp(x, 0.0, 1.0)
        // Power S-curve centered cleanly at `pivot` (continuous value & slope at `pivot`).
        let curved: Double
        if t < pivot {
            let norm = t / max(pivot, 1e-6)
            curved = pivot * pow(norm, contrast)
        } else {
            let norm = (1.0 - t) / max(1.0 - pivot, 1e-6)
            curved = 1.0 - (1.0 - pivot) * pow(norm, contrast)
        }

        // Smooth toe lift (or subtle crush when negative) fading out through midtones.
        let toeInfluence = pow(1.0 - curved, 2.4)
        // Smooth highlight shoulder roll-off compressing upper highlights softly.
        let shoulderInfluence = pow(curved, 3.0)

        let result = curved + toeLift * toeInfluence - shoulderRoll * shoulderInfluence
        return clamp(result, 0.0, 1.0)
    }

    internal static func displayP3Luma(r: Double, g: Double, b: Double) -> Double {
        0.22897456 * r + 0.69173852 * g + 0.07928691 * b
    }

    internal static func hueToRGB(degrees: Double) -> (r: Double, g: Double, b: Double) {
        var h = degrees.truncatingRemainder(dividingBy: 360.0)
        if h < 0 { h += 360.0 }
        let sector = h / 60.0
        let x = 1.0 - abs(sector.truncatingRemainder(dividingBy: 2.0) - 1.0)
        switch sector {
        case 0..<1: return (1, x, 0)
        case 1..<2: return (x, 1, 0)
        case 2..<3: return (0, 1, x)
        case 3..<4: return (0, x, 1)
        case 4..<5: return (x, 0, 1)
        default:    return (1, 0, x)
        }
    }

    internal static func smoothstep(edge0: Double, edge1: Double, x: Double) -> Double {
        if abs(edge1 - edge0) < 1e-9 {
            return x >= edge1 ? 1.0 : 0.0
        }
        let t = clamp((x - edge0) / (edge1 - edge0), 0.0, 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    /// Smooth C¹ raised-cosine hue selection mask peaking at `1.0` at `center` and fading to `0.0` at `±halfWidth`.
    internal static func smoothHueMask(hue: Double, center: Double, halfWidth: Double) -> Double {
        var delta = (hue - center).truncatingRemainder(dividingBy: 360.0)
        if delta > 180.0 { delta -= 360.0 }
        if delta < -180.0 { delta += 360.0 }
        let dist = abs(delta)
        guard dist < halfWidth else { return 0.0 }
        return 0.5 * (1.0 + cos(.pi * dist / halfWidth))
    }

    /// Smooth skin-tone protection mask covering realistic dark-to-sunlit human skin hues (`~8°–44°`),
    /// using HSV chroma-over-max saturation (`sHSV`) so sunlit fair faces remain fully protected while
    /// vivid neon oranges (`sHSV > 0.78`) stay unaffected.
    internal static func skinMask(h: Double, r: Double, g: Double, b: Double, l: Double) -> Double {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let sHSV = maxC > 1e-6 ? (maxC - minC) / maxC : 0.0
        let hueW = smoothHueMask(hue: h, center: 24.0, halfWidth: 24.0)
        let satW = smoothstep(edge0: 0.08, edge1: 0.18, x: sHSV) * smoothstep(edge0: 0.78, edge1: 0.56, x: sHSV)
        let lumW = smoothstep(edge0: 0.16, edge1: 0.30, x: l) * smoothstep(edge0: 0.95, edge1: 0.84, x: l)
        return hueW * satW * lumW
    }

    internal static func rgbToHSL(r: Double, g: Double, b: Double) -> (h: Double, s: Double, l: Double) {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC
        let l = 0.5 * (maxC + minC)

        guard delta > 1e-7 else {
            return (0.0, 0.0, l)
        }

        let s = l < 0.5
            ? delta / max(maxC + minC, 1e-7)
            : delta / max(2.0 - maxC - minC, 1e-7)

        var h: Double
        if maxC == r {
            h = 60.0 * (((g - b) / delta).truncatingRemainder(dividingBy: 6.0))
        } else if maxC == g {
            h = 60.0 * (((b - r) / delta) + 2.0)
        } else {
            h = 60.0 * (((r - g) / delta) + 4.0)
        }
        if h < 0.0 { h += 360.0 }
        return (h, clamp(s, 0.0, 1.0), clamp(l, 0.0, 1.0))
    }

    internal static func hslToRGB(h: Double, s: Double, l: Double) -> (r: Double, g: Double, b: Double) {
        let sat = clamp(s, 0.0, 1.0)
        let lum = clamp(l, 0.0, 1.0)
        guard sat > 1e-7 else {
            return (lum, lum, lum)
        }

        var hue = h.truncatingRemainder(dividingBy: 360.0)
        if hue < 0.0 { hue += 360.0 }

        let c = (1.0 - abs(2.0 * lum - 1.0)) * sat
        let x = c * (1.0 - abs((hue / 60.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = lum - 0.5 * c

        let (r1, g1, b1): (Double, Double, Double)
        switch hue {
        case 0..<60:    (r1, g1, b1) = (c, x, 0)
        case 60..<120:  (r1, g1, b1) = (x, c, 0)
        case 120..<180: (r1, g1, b1) = (0, c, x)
        case 180..<240: (r1, g1, b1) = (0, x, c)
        case 240..<300: (r1, g1, b1) = (x, 0, c)
        default:        (r1, g1, b1) = (c, 0, x)
        }
        return (clamp(r1 + m, 0.0, 1.0), clamp(g1 + m, 0.0, 1.0), clamp(b1 + m, 0.0, 1.0))
    }
}
