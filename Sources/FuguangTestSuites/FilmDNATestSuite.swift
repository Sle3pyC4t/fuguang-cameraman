import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import FuguangCore

public enum FilmDNATestSuite {
    public static func runAll(_ runner: inout TestRunner) {
        let engine = GradingEngine()

        // 28. .cube DOMAIN Non-Rescaling, 65³ -> 33³ Trilinear Downsample & CineStill Clean Black/White Anchors
        runner.run("GradingEngineTests.testCubeDomainNonRescalingAnd65DownsampleAndCleanAnchors") {
            let domainCube = """
            TITLE "DomainIdentity"
            DOMAIN_MIN -0.1 -0.1 -0.1
            DOMAIN_MAX 1.5 1.5 1.5
            LUT_3D_SIZE 2

            0.0 0.0 0.0
            1.0 0.0 0.0
            0.0 1.0 0.0
            1.0 1.0 0.0
            0.0 0.0 1.0
            1.0 0.0 1.0
            0.0 1.0 1.0
            1.0 1.0 1.0
            """
            let parsedDomain = try assertNotNil(FilmLUTEngine.parseCubeFile(domainCube))
            try assertEqual(parsedDomain.dimension, 2)
            let domainFloats: [Float] = parsedDomain.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            try assertEqual(domainFloats[0], 0.0, accuracy: 0.001)
            try assertEqual(domainFloats[1], 0.0, accuracy: 0.001)
            try assertEqual(domainFloats[2], 0.0, accuracy: 0.001)
            let last = 7 * 4
            try assertEqual(domainFloats[last], 1.0, accuracy: 0.001)
            try assertEqual(domainFloats[last + 1], 1.0, accuracy: 0.001)
            try assertEqual(domainFloats[last + 2], 1.0, accuracy: 0.001)

            var lines: [String] = ["LUT_3D_SIZE 65"]
            lines.reserveCapacity(65 * 65 * 65 + 1)
            for b in 0..<65 {
                let bf = Double(b) / 64.0
                for g in 0..<65 {
                    let gf = Double(g) / 64.0
                    for r in 0..<65 {
                        let rf = Double(r) / 64.0
                        lines.append("\(bf) \(gf) \(rf)")
                    }
                }
            }
            let parsed65 = try assertNotNil(FilmLUTEngine.parseCubeFile(lines.joined(separator: "\n")))
            try assertEqual(parsed65.dimension, 33)
            try assertEqual(parsed65.data.count, 33 * 33 * 33 * 4 * MemoryLayout<Float>.stride)

            let redCI = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 32, height: 32, r: 220, g: 30, b: 30))
            let swapped = FilmLUTEngine.applyCubeData(
                dimension: parsed65.dimension,
                data: parsed65.data,
                intensity: 1.0,
                to: redCI,
                extent: redCI.extent
            )
            let swappedStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: swapped)
            try assertGreaterThan(swappedStats.meanB, swappedStats.meanR + 0.50)

            var cineRecipe = ColorRecipe.identity
            cineRecipe.film.lutID = BuiltInFilmLUT.cinestill800T.rawValue
            cineRecipe.film.lutIntensity = 1.0
            let pureBlack = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 32, height: 32, r: 0, g: 0, b: 0))
            let pureWhite = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 32, height: 32, r: 255, g: 255, b: 255))
            let cineBlack = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: pureBlack, recipe: cineRecipe))
            let cineWhite = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: pureWhite, recipe: cineRecipe))
            try assertLessThan(cineBlack.meanLuma, 0.01)
            try assertGreaterThan(cineWhite.meanLuma, 0.96)
            try assertEqual(cineWhite.meanR, cineWhite.meanB, accuracy: 0.02)
        }

        // 29. Pixel-Verified Portrait-Lock-Immune Upright AI Rotation
        runner.run("GradingEngineTests.testOrientPortraitFrameForAIPixelVerified") {
            let width = 120
            let height = 160
            let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let idx = (y * width + x) * 4
                    if y < 20 && x < 100 {
                        pixels[idx] = 20; pixels[idx + 1] = 40; pixels[idx + 2] = 240; pixels[idx + 3] = 255
                    } else if x >= 100 && y >= 20 {
                        pixels[idx] = 240; pixels[idx + 1] = 20; pixels[idx + 2] = 20; pixels[idx + 3] = 255
                    } else {
                        pixels[idx] = 128; pixels[idx + 1] = 128; pixels[idx + 2] = 128; pixels[idx + 3] = 255
                    }
                }
            }
            let provider = CGDataProvider(data: Data(pixels) as CFData)!
            let cg = CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )!
            let portraitCI = CIImage(cgImage: cg)

            let outPortrait = GradingEngine.orientPortraitFrameForAI(portraitCI, physicalOrientation: .portrait)
            try assertEqual(outPortrait.extent, CGRect(x: 0, y: 0, width: 120, height: 160))

            let outLR = GradingEngine.orientPortraitFrameForAI(portraitCI, physicalOrientation: .landscapeRight)
            try assertEqual(outLR.extent, CGRect(x: 0, y: 0, width: 160, height: 120))
            let lrTop = GradingTestHelpers.sampleRegionStats(engine: engine, of: outLR, rect: CGRect(x: 30, y: 104, width: 100, height: 12))
            let lrLeft = GradingTestHelpers.sampleRegionStats(engine: engine, of: outLR, rect: CGRect(x: 4, y: 20, width: 12, height: 70))
            try assertGreaterThan(lrTop.meanR, 0.80, "LandscapeRight must put portrait right (RED) at visual TOP")
            try assertLessThan(lrTop.meanB, 0.20)
            try assertGreaterThan(lrLeft.meanB, 0.80, "LandscapeRight must put portrait top (BLUE) at visual LEFT")
            try assertLessThan(lrLeft.meanR, 0.20)

            let outLL = GradingEngine.orientPortraitFrameForAI(portraitCI, physicalOrientation: .landscapeLeft)
            try assertEqual(outLL.extent, CGRect(x: 0, y: 0, width: 160, height: 120))
            let llRight = GradingTestHelpers.sampleRegionStats(engine: engine, of: outLL, rect: CGRect(x: 144, y: 20, width: 12, height: 70))
            let llBottom = GradingTestHelpers.sampleRegionStats(engine: engine, of: outLL, rect: CGRect(x: 30, y: 4, width: 100, height: 12))
            try assertGreaterThan(llRight.meanB, 0.80, "LandscapeLeft must put portrait top (BLUE) at visual RIGHT")
            try assertLessThan(llRight.meanR, 0.20)
            try assertGreaterThan(llBottom.meanR, 0.80, "LandscapeLeft must put portrait right (RED) at visual BOTTOM")
            try assertLessThan(llBottom.meanB, 0.20)
        }

        // 30. Prewarm Built-In LUTs & Pre-Baked Tiled Grain 100-Frame Stability
        runner.run("GradingEngineTests.testPrewarmBuiltInLUTsAndTiledGrain100FrameStability") {
            engine.prewarmBuiltInLUTs()
            for lut in BuiltInFilmLUT.allCases {
                _ = try assertNotNil(FilmLUTEngine.cubeData(for: lut.rawValue))
            }

            let fujiRecipe = UserPresetDTO.builtInPresets[1].recipe
            let frameCI = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 240, height: 320, r: 128, g: 128, b: 128))
            for frame in 0..<100 {
                let out = engine.renderPreview(
                    ciImage: frameCI,
                    recipe: fujiRecipe,
                    applyGeometry: false,
                    frameSeed: frame
                )
                try assertEqual(out.extent, frameCI.extent)
                if frame == 0 || frame == 99 {
                    let cg = try engine.createCGImage(from: out)
                    try assertEqual(cg.width, 240)
                    try assertEqual(cg.height, 320)
                }
            }
        }

        // 31. Visual Subject Annotation (Portrait 384×512, Landscape 512×384 & .landscapeRight End-to-End)
        runner.run("GradingEngineTests.testAnnotateSubjectSelectionPortraitLandscapeAndLandscapeRightEndToEnd") {
            let portraitBase = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 384, height: 512, r: 90, g: 110, b: 140))
            let portraitBox = NormalizedRect(x: 0.20, y: 0.15, w: 0.40, h: 0.30)
            let portraitSelection = UserSubjectSelection(
                name: "测试主角",
                normalizedBox: portraitBox,
                mode: .candidateTap
            )
            let annotatedPortrait = GradingEngine.annotateSubjectSelection(on: portraitBase, selection: portraitSelection)
            try assertEqual(annotatedPortrait.extent, portraitBase.extent)

            let pTopBorder = GradingTestHelpers.sampleRegionStats(engine: engine, of: annotatedPortrait, rect: CGRect(x: 100, y: 434, width: 100, height: 3))
            try assertGreaterThan(pTopBorder.meanR, 0.85)
            try assertGreaterThan(pTopBorder.meanG, 0.62)
            try assertLessThan(pTopBorder.meanB, 0.28)

            let pBottomBorder = GradingTestHelpers.sampleRegionStats(engine: engine, of: annotatedPortrait, rect: CGRect(x: 100, y: 280, width: 100, height: 3))
            try assertGreaterThan(pBottomBorder.meanR, 0.85)
            try assertGreaterThan(pBottomBorder.meanG, 0.62)
            try assertLessThan(pBottomBorder.meanB, 0.28)

            let pCorner = GradingTestHelpers.sampleRegionStats(engine: engine, of: annotatedPortrait, rect: CGRect(x: 10, y: 10, width: 32, height: 32))
            try assertGreaterThan(pCorner.meanB, pCorner.meanR + 0.12)

            let landscapeBase = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 512, height: 384, r: 80, g: 120, b: 100))
            let landscapeBox = NormalizedRect(x: 0.50, y: 0.55, w: 0.35, h: 0.30)
            let annotatedLandscape = GradingEngine.annotateSubjectSelection(
                on: landscapeBase,
                selection: UserSubjectSelection(name: "右侧主角", normalizedBox: landscapeBox, mode: .screenTap)
            )
            try assertEqual(annotatedLandscape.extent, landscapeBase.extent)
            let lTopBorder = GradingTestHelpers.sampleRegionStats(engine: engine, of: annotatedLandscape, rect: CGRect(x: 280, y: 171, width: 120, height: 3))
            try assertGreaterThan(lTopBorder.meanR, 0.85)
            try assertGreaterThan(lTopBorder.meanG, 0.62)
            try assertLessThan(lTopBorder.meanB, 0.28)

            let pW = 384, pH = 512
            let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            var pixels = [UInt8](repeating: 0, count: pW * pH * 4)
            for y in 0..<pH {
                let normY = Double(y) / Double(pH)
                for x in 0..<pW {
                    let normX = Double(x) / Double(pW)
                    let idx = (y * pW + x) * 4
                    if normX >= 0.80 && normX <= 0.96 && normY >= 0.20 && normY <= 0.80 {
                        pixels[idx] = 235; pixels[idx + 1] = 30; pixels[idx + 2] = 30; pixels[idx + 3] = 255
                    } else {
                        pixels[idx] = 96; pixels[idx + 1] = 104; pixels[idx + 2] = 112; pixels[idx + 3] = 255
                    }
                }
            }
            let provider = CGDataProvider(data: Data(pixels) as CFData)!
            let stripPortraitCG = CGImage(
                width: pW,
                height: pH,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: pW * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider,
                decode: nil,
                shouldInterpolate: true,
                intent: .defaultIntent
            )!
            let stripPortraitCI = CIImage(cgImage: stripPortraitCG)

            let portraitStripBox = NormalizedRect(x: 0.80, y: 0.20, w: 0.16, h: 0.60)
            let uprightStripBox = MotionMath.portraitNormalizedRectToUpright(portraitStripBox, orientation: .landscapeRight)
            let uprightLR = GradingEngine.orientPortraitFrameForAI(stripPortraitCI, physicalOrientation: .landscapeRight)
            try assertEqual(uprightLR.extent, CGRect(x: 0, y: 0, width: 512, height: 384))

            let annotatedLR = GradingEngine.annotateSubjectSelection(
                on: uprightLR,
                selection: UserSubjectSelection(name: "红色横条", normalizedBox: uprightStripBox, mode: .freehandLasso)
            )
            try assertEqual(annotatedLR.extent, uprightLR.extent)

            let lrTopGold = GradingTestHelpers.sampleRegionStats(engine: engine, of: annotatedLR, rect: CGRect(x: 140, y: 367, width: 220, height: 3))
            let lrBottomGold = GradingTestHelpers.sampleRegionStats(engine: engine, of: annotatedLR, rect: CGRect(x: 140, y: 306, width: 220, height: 3))
            let lrRedInterior = GradingTestHelpers.sampleRegionStats(engine: engine, of: annotatedLR, rect: CGRect(x: 140, y: 322, width: 80, height: 30))
            try assertGreaterThan(lrTopGold.meanR, 0.85)
            try assertGreaterThan(lrTopGold.meanG, 0.62)
            try assertLessThan(lrTopGold.meanB, 0.28)
            try assertGreaterThan(lrBottomGold.meanR, 0.85)
            try assertGreaterThan(lrBottomGold.meanG, 0.62)
            try assertLessThan(lrBottomGold.meanB, 0.28)
            try assertGreaterThan(lrRedInterior.meanR, 0.80)
            try assertLessThan(lrRedInterior.meanG, 0.22)
            try assertLessThan(lrRedInterior.meanB, 0.22)
        }

        // 32. V3.0 Look DNA 33×33×33 3D LUT Compiler (HK Neon, Warm Portrait + Skin Protection, High-Contrast Mono)
        runner.run("GradingEngineTests.testFilmDNACompilerThreeDistinctStocksSkinProtectionMonochromeAndDeterminism") {
            let chart = CIImage(cgImage: GradingTestHelpers.makeMacbethChartCGImage())
            let origPatches = (0..<8).map { GradingTestHelpers.sampleRegionStats(engine: engine, of: chart, rect: GradingTestHelpers.macbethPatchRect(index: $0)) }

            let hkDNA = FilmDNARecipe(
                id: "test_hk_neon_800t",
                name: "深宵便利店 800T",
                usageNote: "雨夜街拍与霓虹灯牌",
                redBand: FilmDNAColorBand(hueShiftDegrees: -6, saturationDelta: 0.15, luminanceDelta: 0.0),
                orangeBand: FilmDNAColorBand(hueShiftDegrees: 4, saturationDelta: 0.18, luminanceDelta: 0.04),
                yellowBand: FilmDNAColorBand(hueShiftDegrees: -8, saturationDelta: 0.10, luminanceDelta: 0.0),
                greenBand: FilmDNAColorBand(hueShiftDegrees: 28, saturationDelta: 0.12, luminanceDelta: -0.06),
                cyanBand: FilmDNAColorBand(hueShiftDegrees: -6, saturationDelta: 0.20, luminanceDelta: -0.04),
                blueBand: FilmDNAColorBand(hueShiftDegrees: -18, saturationDelta: 0.16, luminanceDelta: -0.06),
                skinProtection: 0.78,
                contrast: 1.18,
                pivot: 0.45,
                toeLift: 0.012,
                shoulderRoll: 0.12,
                isMonochrome: false,
                shadowTintHue: 195,
                shadowTintSat: 0.36,
                highlightTintHue: 36,
                highlightTintSat: 0.34,
                halation: 0.0,
                grain: 0.0,
                vignette: 0.0
            )

            let portraitDNA = FilmDNARecipe(
                id: "test_warm_portrait_dna",
                name: "午后奶油人像",
                usageNote: "自然光人像与柔焦皮肤",
                orangeBand: FilmDNAColorBand(hueShiftDegrees: 30, saturationDelta: 0.55, luminanceDelta: 0.0),
                greenBand: FilmDNAColorBand(hueShiftDegrees: -28, saturationDelta: -0.50, luminanceDelta: -0.08),
                cyanBand: FilmDNAColorBand(hueShiftDegrees: -20, saturationDelta: -0.30, luminanceDelta: 0.05),
                blueBand: FilmDNAColorBand(hueShiftDegrees: -25, saturationDelta: -0.40, luminanceDelta: 0.06),
                skinProtection: 0.85,
                contrast: 0.96,
                pivot: 0.44,
                toeLift: 0.045,
                shoulderRoll: 0.15,
                isMonochrome: false,
                shadowTintHue: 205,
                shadowTintSat: 0.12,
                highlightTintHue: 40,
                highlightTintSat: 0.18,
                halation: 0.0,
                grain: 0.0,
                vignette: 0.0
            )
            var unprotectedPortraitDNA = portraitDNA
            unprotectedPortraitDNA.id = "test_unprotected_portrait_dna"
            unprotectedPortraitDNA.lutID = "dna_test_unprotected_portrait_dna"
            unprotectedPortraitDNA.skinProtection = 0.0

            let monoDNA = FilmDNARecipe(
                id: "test_silver_mono_dna",
                name: "暗房银盐黑白",
                usageNote: "强烈明暗与建筑几何",
                blueBand: FilmDNAColorBand(hueShiftDegrees: 0, saturationDelta: 0, luminanceDelta: -0.25),
                skinProtection: 0.5,
                contrast: 1.36,
                pivot: 0.46,
                toeLift: 0.0,
                shoulderRoll: 0.05,
                isMonochrome: true,
                monochromeWeights: FilmDNASwatch(r: 0.45, g: 0.47, b: 0.08),
                shadowTintHue: 210,
                shadowTintSat: 0.30,
                highlightTintHue: 40,
                highlightTintSat: 0.30,
                halation: 0.25,
                grain: 0.0,
                vignette: 0.0
            )

            try assertFalse(FilmLUTEngine.isLUTRegistered(id: "dna_never_registered_\(UUID().uuidString)"))
            try assertTrue(FilmLUTEngine.isLUTRegistered(id: BuiltInFilmLUT.fujiClassicChrome.rawValue))

            let t0 = CFAbsoluteTimeGetCurrent()
            let firstCompile = FilmLUTEngine.compileFilmDNA(hkDNA)
            let compileMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            let secondCompile = FilmLUTEngine.compileFilmDNA(hkDNA)
            try assertEqual(firstCompile.dimension, 33)
            try assertEqual(firstCompile.data.count, 33 * 33 * 33 * 4 * MemoryLayout<Float>.stride)
            try assertEqual(firstCompile.data, secondCompile.data)
            #if DEBUG
            try assertLessThan(compileMs, 750.0)
            #else
            try assertLessThan(compileMs, 250.0)
            #endif

            let hkID = FilmLUTEngine.compileAndRegisterFilmDNA(hkDNA)
            let portraitID = FilmLUTEngine.compileAndRegisterFilmDNA(portraitDNA)
            let unprotectedID = FilmLUTEngine.compileAndRegisterFilmDNA(unprotectedPortraitDNA)
            let monoID = FilmLUTEngine.compileAndRegisterFilmDNA(monoDNA)
            try assertTrue(FilmLUTEngine.isLUTRegistered(id: hkID))
            try assertTrue(FilmLUTEngine.isLUTRegistered(id: portraitID))
            try assertTrue(FilmLUTEngine.isLUTRegistered(id: unprotectedID))
            try assertTrue(FilmLUTEngine.isLUTRegistered(id: monoID))

            func renderDNA(_ dna: FilmDNARecipe, useDirectToColorRecipe: Bool = false) throws -> [(r: Float, g: Float, b: Float, luma: Float)] {
                var recipe = dna.toColorRecipe()
                if !useDirectToColorRecipe {
                    recipe.film.lutIntensity = 1.0
                }
                let out = engine.renderPreview(ciImage: chart, recipe: recipe)
                try assertEqual(out.extent, chart.extent)
                let cg = try engine.createCGImage(from: out)
                try assertEqual(cg.width, Int(chart.extent.width))
                return (0..<8).map { idx in
                    let s = GradingTestHelpers.sampleRegionStats(engine: engine, of: out, rect: GradingTestHelpers.macbethPatchRect(index: idx))
                    return (s.meanR, s.meanG, s.meanB, s.meanLuma)
                }
            }

            let hkPatches = try renderDNA(hkDNA)
            let portraitPatches = try renderDNA(portraitDNA)
            let unprotectedPatches = try renderDNA(unprotectedPortraitDNA)
            let monoPatches = try renderDNA(monoDNA, useDirectToColorRecipe: true)

            // (a) HK Neon DNA: cyan shadows + warm amber highlights + non-crushed 0.20 gray
            try assertGreaterThan(hkPatches[1].b, hkPatches[1].r + 0.04)
            try assertGreaterThan(hkPatches[2].r, hkPatches[2].b + 0.04)
            let gray20 = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 48, height: 48, r: 51, g: 51, b: 51))
            var hkRecipe = hkDNA.toColorRecipe()
            hkRecipe.film.lutIntensity = 1.0
            let hkGray20 = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: gray20, recipe: hkRecipe))
            try assertGreaterThan(hkGray20.meanLuma, 0.10)

            // (b) Warm Portrait DNA: lifted matte toe + green shift + skinProtection preserves natural skin
            try assertGreaterThan(portraitPatches[0].luma, 0.035)
            let origGreenChroma = origPatches[3].meanG - max(origPatches[3].meanR, origPatches[3].meanB)
            let portGreenChroma = portraitPatches[3].g - max(portraitPatches[3].r, portraitPatches[3].b)
            try assertLessThan(portGreenChroma, origGreenChroma - 0.15)

            let skinDriftProtected = hypot(
                Double(portraitPatches[6].r - origPatches[6].meanR),
                hypot(Double(portraitPatches[6].g - origPatches[6].meanG), Double(portraitPatches[6].b - origPatches[6].meanB))
            )
            let skinDriftUnprotected = hypot(
                Double(unprotectedPatches[6].r - origPatches[6].meanR),
                hypot(Double(unprotectedPatches[6].g - origPatches[6].meanG), Double(unprotectedPatches[6].b - origPatches[6].meanB))
            )
            try assertLessThan(skinDriftProtected, skinDriftUnprotected - 0.03)

            // (c) High-Contrast Monochrome DNA: |R-G| < 0.01 && |G-B| < 0.01 across ALL 8 patches + rich contrast
            for k in 0..<8 {
                try assertEqual(monoPatches[k].r, monoPatches[k].g, accuracy: 0.01)
                try assertEqual(monoPatches[k].g, monoPatches[k].b, accuracy: 0.01)
            }
            let origSpread = origPatches[2].meanLuma - origPatches[1].meanLuma
            let monoSpread = monoPatches[2].luma - monoPatches[1].luma
            try assertGreaterThan(monoSpread, origSpread + 0.05)
            try assertGreaterThan(monoPatches[4].luma, monoPatches[5].luma + 0.15)

            // All 3 compiled DNA looks must be radically distinct from each other
            let triples = [hkPatches, portraitPatches, monoPatches]
            for i in 0..<triples.count {
                for j in (i + 1)..<triples.count {
                    var distSum: Double = 0
                    for k in 0..<8 {
                        let dr = Double(triples[i][k].r - triples[j][k].r)
                        let dg = Double(triples[i][k].g - triples[j][k].g)
                        let db = Double(triples[i][k].b - triples[j][k].b)
                        distSum += sqrt(dr * dr + dg * dg + db * db)
                    }
                    try assertGreaterThan(distSum / 8.0, 0.08)
                }
            }

            // (d) QA Regression #211 #2: Non-warm (green) highlight split-tone respects skinProtection on lit faces
            let matrixGreenProtected = FilmDNARecipe(
                id: "test_matrix_green_protected",
                name: "黑客帝国绿调",
                skinProtection: 0.95,
                contrast: 1.08,
                pivot: 0.45,
                toeLift: 0.015,
                shoulderRoll: 0.10,
                isMonochrome: false,
                shadowTintHue: 155,
                shadowTintSat: 0.32,
                highlightTintHue: 140,
                highlightTintSat: 0.38,
                halation: 0.0,
                grain: 0.0,
                vignette: 0.0
            )
            var matrixGreenUnprotected = matrixGreenProtected
            matrixGreenUnprotected.id = "test_matrix_green_unprotected"
            matrixGreenUnprotected.lutID = "dna_test_matrix_green_unprotected"
            matrixGreenUnprotected.skinProtection = 0.0

            FilmLUTEngine.compileAndRegisterFilmDNA(matrixGreenProtected)
            FilmLUTEngine.compileAndRegisterFilmDNA(matrixGreenUnprotected)
            let litSkin = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 48, height: 48, r: 238, g: 192, b: 161))
            var mpRec = matrixGreenProtected.toColorRecipe(); mpRec.film.lutIntensity = 1.0
            var muRec = matrixGreenUnprotected.toColorRecipe(); muRec.film.lutIntensity = 1.0
            let protSkinStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: litSkin, recipe: mpRec))
            let unprotSkinStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: litSkin, recipe: muRec))
            try assertGreaterThan(protSkinStats.meanR - protSkinStats.meanG, (unprotSkinStats.meanR - unprotSkinStats.meanG) + 0.035)

            // (e) QA Regression #211 #3: Smooth toeLift across 0.014 -> 0.016 -> 0.020 without binary jump or zero-clipping
            let pureBlack = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 32, height: 32, r: 0, g: 0, b: 0))
            func blackUnderToe(_ toe: Double, suffix: String) -> (r: Float, g: Float, b: Float) {
                var d = hkDNA
                d.id = "test_toe_\(suffix)"
                d.lutID = "dna_test_toe_\(suffix)"
                d.toeLift = toe
                FilmLUTEngine.compileAndRegisterFilmDNA(d)
                var rec = d.toColorRecipe(); rec.film.lutIntensity = 1.0
                let s = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: pureBlack, recipe: rec))
                return (s.meanR, s.meanG, s.meanB)
            }
            let b014 = blackUnderToe(0.014, suffix: "014")
            let b016 = blackUnderToe(0.016, suffix: "016")
            let b020 = blackUnderToe(0.020, suffix: "020")
            try assertLessThan(abs((b016.b - b016.r) - (b014.b - b014.r)), 0.015)
            try assertGreaterThan(b020.r, 0.012)
            try assertLessThan(b020.b - b020.r, 0.015)
        }
    }
}
