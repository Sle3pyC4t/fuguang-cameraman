import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import FuguangCore

public enum GradingTestSuite {
    public static func runAll(_ runner: inout TestRunner) async {
        let engine = GradingEngine()
        let histogramAnalyzer = HistogramAnalyzer(ciContext: engine.context)

        // 1. Identity Passthrough
        runner.run("GradingEngineTests.testIdentityRecipePassthrough") {
            let cg = GradingTestHelpers.makeSolidCGImage(width: 128, height: 96, r: 120, g: 160, b: 200)
            let input = CIImage(cgImage: cg)
            let output = engine.renderPreview(ciImage: input, recipe: .identity)

            try assertEqual(output.extent, input.extent)

            let inStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: input)
            let outStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: output)

            try assertEqual(outStats.meanR, inStats.meanR, accuracy: 0.002)
            try assertEqual(outStats.meanG, inStats.meanG, accuracy: 0.002)
            try assertEqual(outStats.meanB, inStats.meanB, accuracy: 0.002)
        }

        // 2. Global Exposure Brightening & Darkening
        runner.run("GradingEngineTests.testExposureBrighteningAndDarkening") {
            let cg = GradingTestHelpers.makeSolidCGImage(width: 96, height: 96, r: 128, g: 128, b: 128)
            let input = CIImage(cgImage: cg)
            let baseStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: input)

            var brightRecipe = ColorRecipe.identity
            brightRecipe.global.exposure = 1.2
            let brightStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: input, recipe: brightRecipe))

            var darkRecipe = ColorRecipe.identity
            darkRecipe.global.exposure = -1.2
            let darkStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: input, recipe: darkRecipe))

            try assertGreaterThan(brightStats.meanLuma, baseStats.meanLuma + 0.15)
            try assertLessThan(darkStats.meanLuma, baseStats.meanLuma - 0.15)
        }

        // 3. White Balance Warmth & Coolness
        runner.run("GradingEngineTests.testWhiteBalanceWarmthAndCoolness") {
            let cg = GradingTestHelpers.makeSolidCGImage(width: 64, height: 64, r: 140, g: 140, b: 140)
            let input = CIImage(cgImage: cg)

            var warmRecipe = ColorRecipe.identity
            warmRecipe.global.temperatureDelta = 1500
            let warmStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: input, recipe: warmRecipe))
            try assertGreaterThan(warmStats.meanR, warmStats.meanB + 0.04, "Positive temperatureDelta should warm image (R > B)")

            var coolRecipe = ColorRecipe.identity
            coolRecipe.global.temperatureDelta = -1500
            let coolStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: input, recipe: coolRecipe))
            try assertGreaterThan(coolStats.meanB, coolStats.meanR + 0.04, "Negative temperatureDelta should cool image (B > R)")
        }

        // 4. Monochrome Saturation
        runner.run("GradingEngineTests.testMonochromeSaturation") {
            let cg = GradingTestHelpers.makeSolidCGImage(width: 64, height: 64, r: 220, g: 80, b: 60)
            let input = CIImage(cgImage: cg)

            var monoRecipe = ColorRecipe.identity
            monoRecipe.global.saturation = -1.0
            let stats = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: input, recipe: monoRecipe))

            try assertEqual(stats.meanR, stats.meanG, accuracy: 0.02)
            try assertEqual(stats.meanG, stats.meanB, accuracy: 0.02)
        }

        // 5. Split Tone Cool Shadow / Warm Highlight Shift
        runner.run("GradingEngineTests.testSplitToneShadowCoolAndHighlightWarmShift") {
            let darkCG = GradingTestHelpers.makeSolidCGImage(width: 64, height: 64, r: 52, g: 52, b: 52)
            let brightCG = GradingTestHelpers.makeSolidCGImage(width: 64, height: 64, r: 215, g: 215, b: 215)

            var recipe = ColorRecipe.identity
            recipe.splitTone = SplitToneAdjustments(
                shadowHue: 220,
                shadowSaturation: 0.75,
                highlightHue: 40,
                highlightSaturation: 0.75,
                balance: 0.0
            )

            let darkStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: CIImage(cgImage: darkCG), recipe: recipe))
            try assertGreaterThan(darkStats.meanB, darkStats.meanR + 0.03, "Shadows hue 220 should shift toward blue (B > R)")

            let brightStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: CIImage(cgImage: brightCG), recipe: recipe))
            try assertGreaterThan(brightStats.meanR, brightStats.meanB + 0.05, "Highlights hue 40 should shift toward gold (R > B)")
        }

        // 6. Geometry 16:9, 1:1 & Straighten Maximal Inscribed Crop
        runner.run("GradingEngineTests.testGeometryAspectRatio16x9And1x1AndStraighten") {
            let cg = GradingTestHelpers.makeSolidCGImage(width: 400, height: 300, r: 200, g: 180, b: 160)
            let input = CIImage(cgImage: cg)

            var recipe16x9 = ColorRecipe.identity
            recipe16x9.geometry.aspectRatio = .ratio16x9
            let out16x9 = engine.renderPreview(ciImage: input, recipe: recipe16x9)
            try assertEqual(out16x9.extent.origin, .zero)
            try assertEqual(Double(out16x9.extent.width / out16x9.extent.height), 16.0 / 9.0, accuracy: 0.02)
            try assertEqual(Double(out16x9.extent.width), 400.0, accuracy: 1.0)
            try assertEqual(Double(out16x9.extent.height), 225.0, accuracy: 1.0)

            var recipe1x1 = ColorRecipe.identity
            recipe1x1.geometry.aspectRatio = .ratio1x1
            let out1x1 = engine.renderPreview(ciImage: input, recipe: recipe1x1)
            try assertEqual(out1x1.extent.origin, .zero)
            try assertEqual(Double(out1x1.extent.width), 300.0, accuracy: 1.0)
            try assertEqual(Double(out1x1.extent.height), 300.0, accuracy: 1.0)

            var straightened = ColorRecipe.identity
            straightened.geometry = GeometryAdjustments(
                straightenDegrees: -8.0,
                aspectRatio: .ratio16x9,
                cropCenterOffset: NormalizedPoint(x: 0.05, y: -0.04),
                cropScale: 0.90
            )
            let outStraight = engine.renderPreview(ciImage: input, recipe: straightened)
            try assertEqual(outStraight.extent.origin, .zero)
            try assertLessThan(Double(outStraight.extent.width), 400.0)
            try assertGreaterThan(Double(outStraight.extent.width), 200.0)
            try assertEqual(Double(outStraight.extent.width / outStraight.extent.height), 16.0 / 9.0, accuracy: 0.03)

            let stats = GradingTestHelpers.sampleRegionStats(engine: engine, of: outStraight)
            try assertEqual(stats.minAlpha, 1.0, accuracy: 0.01)
            try assertGreaterThan(stats.meanLuma, 0.55)
        }

        // 7. Film Grain Luminance Variance & Midtone Preservation
        runner.run("GradingEngineTests.testFilmGrainAddsLuminanceVarianceWithoutCrash") {
            let cg = GradingTestHelpers.makeSolidCGImage(width: 128, height: 128, r: 128, g: 128, b: 128)
            let input = CIImage(cgImage: cg)
            let baseStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: input)
            try assertLessThan(baseStats.lumaStdDev, 0.005)

            var recipe = ColorRecipe.identity
            recipe.film.grainAmount = 0.7
            recipe.film.grainSize = 1.4
            let out = engine.renderPreview(ciImage: input, recipe: recipe)
            let outStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: out)

            try assertEqual(out.extent, input.extent)
            try assertGreaterThan(outStats.lumaStdDev, 0.025)
            try assertLessThan(outStats.lumaStdDev, 0.18)
            try assertEqual(outStats.meanLuma, baseStats.meanLuma, accuracy: 0.04)
        }

        // 8. Film Curve Blacks/Whites & Error Handling
        runner.run("GradingEngineTests.testFilmCurveBlacksWhitesAndErrorHandling") {
            let darkCG = GradingTestHelpers.makeSolidCGImage(width: 64, height: 64, r: 45, g: 45, b: 45)
            let darkCI = CIImage(cgImage: darkCG)
            let baseDark = GradingTestHelpers.sampleRegionStats(engine: engine, of: darkCI)

            var lifted = ColorRecipe.identity
            lifted.global.blacks = 0.4
            let liftedStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: darkCI, recipe: lifted))
            try assertGreaterThan(liftedStats.meanLuma, baseDark.meanLuma + 0.04)

            var crushed = ColorRecipe.identity
            crushed.global.blacks = -0.4
            let crushedStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: darkCI, recipe: crushed))
            try assertLessThan(crushedStats.meanLuma, baseDark.meanLuma - 0.04)

            let bogusData = Data("not-an-image".utf8)
            try assertThrows(try engine.renderPhoto(imageData: bogusData, isRAW: true, recipe: .identity))
            try assertThrows(try engine.renderPhoto(imageData: bogusData, isRAW: false, recipe: .identity))
        }

        // 9. Halation Warm Crimson Bloom
        runner.run("GradingEngineTests.testHalationCreatesWarmRedBloomAroundBrightHighlight") {
            let cg = GradingTestHelpers.makeBrightSquareOnDarkCGImage(width: 160, height: 160, squareSize: 40)
            let input = CIImage(cgImage: cg)

            let haloBand = CGRect(x: 102, y: 70, width: 12, height: 20)
            let baseHalo = GradingTestHelpers.sampleRegionStats(engine: engine, of: input, rect: haloBand)

            var recipe = ColorRecipe.identity
            recipe.film.halationAmount = 0.85
            let out = engine.renderPreview(ciImage: input, recipe: recipe)
            let halationHalo = GradingTestHelpers.sampleRegionStats(engine: engine, of: out, rect: haloBand)

            try assertEqual(out.extent, input.extent)
            try assertGreaterThan(halationHalo.meanR, baseHalo.meanR + 0.04)
            try assertGreaterThan(halationHalo.meanR, halationHalo.meanB + 0.03)

            let farCornerBase = GradingTestHelpers.sampleRegionStats(engine: engine, of: input, rect: CGRect(x: 0, y: 0, width: 16, height: 16))
            let farCornerOut = GradingTestHelpers.sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 0, y: 0, width: 16, height: 16))
            try assertEqual(farCornerOut.meanLuma, farCornerBase.meanLuma, accuracy: 0.02)
        }

        // 10. Optical Vignette
        runner.run("GradingEngineTests.testVignetteDarkensCornersRelativeToCenter") {
            let cg = GradingTestHelpers.makeSolidCGImage(width: 160, height: 160, r: 160, g: 160, b: 160)
            let input = CIImage(cgImage: cg)

            var recipe = ColorRecipe.identity
            recipe.film.vignetteIntensity = 0.85
            let out = engine.renderPreview(ciImage: input, recipe: recipe)

            let centerStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 64, y: 64, width: 32, height: 32))
            let cornerStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 0, y: 0, width: 20, height: 20))
            try assertGreaterThan(centerStats.meanLuma, cornerStats.meanLuma + 0.08)
        }

        // 11. Local Semantic Mask Compositing + Geometry Alignment
        runner.run("GradingEngineTests.testLocalMaskCompositingSubjectBackgroundAndSky") {
            let cg = GradingTestHelpers.makeSolidCGImage(width: 160, height: 160, r: 128, g: 128, b: 128)
            let input = CIImage(cgImage: cg)

            let rawSubjectMask = GradingTestHelpers.makeLeftWhiteRightBlackMask(width: 160, height: 160)
            let featheredSubject = VisionMaskEngine.featherMask(rawSubjectMask, toExtent: input.extent, radius: 2.0)
            let skyMask = GradingTestHelpers.makeTopWhiteBottomBlackMask(width: 160, height: 160)
            let masks = SemanticMasks(subjectMask: featheredSubject, skyMask: skyMask)

            var recipe = ColorRecipe.identity
            recipe.local.subjectExposure = 1.0
            recipe.local.subjectWarmth = 1000
            recipe.local.backgroundExposure = -1.0

            let out = engine.renderPreview(ciImage: input, recipe: recipe, masks: masks)
            let leftSubject = GradingTestHelpers.sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 10, y: 40, width: 45, height: 80))
            let rightBackground = GradingTestHelpers.sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 105, y: 40, width: 45, height: 80))

            try assertGreaterThan(leftSubject.meanLuma, rightBackground.meanLuma + 0.25)
            try assertGreaterThan(leftSubject.meanR, leftSubject.meanB + 0.02)

            var skyRecipe = ColorRecipe.identity
            skyRecipe.local.skyExposure = -1.2
            let skyOut = engine.renderPreview(ciImage: input, recipe: skyRecipe, masks: masks)
            let topSky = GradingTestHelpers.sampleRegionStats(engine: engine, of: skyOut, rect: CGRect(x: 30, y: 110, width: 100, height: 40))
            let bottomGround = GradingTestHelpers.sampleRegionStats(engine: engine, of: skyOut, rect: CGRect(x: 30, y: 10, width: 100, height: 40))
            try assertLessThan(topSky.meanLuma, bottomGround.meanLuma - 0.15)

            var croppedLocal = ColorRecipe.identity
            croppedLocal.geometry.aspectRatio = .ratio16x9
            croppedLocal.geometry.straightenDegrees = -3.0
            croppedLocal.local.subjectExposure = 1.0
            croppedLocal.local.backgroundExposure = -1.0
            let croppedOut = engine.renderPreview(ciImage: input, recipe: croppedLocal, masks: masks)
            let w = croppedOut.extent.width
            let h = croppedOut.extent.height
            let croppedLeft = GradingTestHelpers.sampleRegionStats(engine: engine, of: croppedOut, rect: CGRect(x: 6, y: h * 0.25, width: w * 0.30, height: h * 0.50))
            let croppedRight = GradingTestHelpers.sampleRegionStats(engine: engine, of: croppedOut, rect: CGRect(x: w * 0.65, y: h * 0.25, width: w * 0.30, height: h * 0.50))
            try assertGreaterThan(croppedLeft.meanLuma, croppedRight.meanLuma + 0.20)
        }

        // 12. Virtual Bokeh (CIMaskedVariableBlur)
        runner.run("GradingEngineTests.testVirtualBokehBlursBackgroundWhileKeepingSubjectSharp") {
            let checkerboard = GradingTestHelpers.makeCheckerboardCGImage(width: 160, height: 160, tileSize: 4)
            let input = CIImage(cgImage: checkerboard)

            let subjectMask = GradingTestHelpers.makeLeftWhiteRightBlackMask(width: 160, height: 160)
            let masks = SemanticMasks(subjectMask: subjectMask)

            var recipe = ColorRecipe.identity
            recipe.local.backgroundBlurRadius = 10.0

            let out = engine.renderPreview(ciImage: input, recipe: recipe, masks: masks)
            let subjectRegion = GradingTestHelpers.sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 12, y: 20, width: 48, height: 120))
            let blurredBackground = GradingTestHelpers.sampleRegionStats(engine: engine, of: out, rect: CGRect(x: 100, y: 20, width: 48, height: 120))

            try assertGreaterThan(subjectRegion.lumaStdDev, 0.25)
            try assertLessThan(blurredBackground.lumaStdDev, 0.12)
            try assertGreaterThan(subjectRegion.lumaStdDev, blurredBackground.lumaStdDev * 2.5)

            let depthMap = VisionMaskEngine.invertMask(subjectMask, extent: input.extent)
            let virtualBokehRadius = GradingEngine.virtualBlurRadius(forTargetAperture: 1.4, physicalAperture: 2.8)
            try assertGreaterThan(virtualBokehRadius, 4.0)

            let virtualOut = engine.renderPreview(
                ciImage: input,
                recipe: .identity,
                masks: nil,
                depthMap: depthMap,
                virtualApertureBlurRadius: virtualBokehRadius
            )
            let virtualBg = GradingTestHelpers.sampleRegionStats(engine: engine, of: virtualOut, rect: CGRect(x: 100, y: 20, width: 48, height: 120))
            try assertLessThan(virtualBg.lumaStdDev, 0.15)
        }

        // 13. Full-Res Photo Render, JPEG/HEIC/PNG Export, Display P3 & EXIF Preservation
        runner.run("GradingEngineTests.testPhotoRenderAndExportPreservesMetadataAndDisplayP3") {
            let cg = GradingTestHelpers.makeHorizontalGradientCGImage(width: 160, height: 120)
            let sourceCI = CIImage(cgImage: cg)

            let fakeMetadata: [String: Any] = [
                kCGImagePropertyTIFFDictionary as String: [
                    kCGImagePropertyTIFFMake as String: "Apple",
                    kCGImagePropertyTIFFModel as String: "iPhone 18 Pro",
                ],
                kCGImagePropertyExifDictionary as String: [
                    kCGImagePropertyExifISOSpeedRatings as String: [100],
                    kCGImagePropertyExifFNumber as String: 1.8,
                ],
            ]
            let inputJPEG = try engine.exportData(
                from: sourceCI,
                format: .jpeg,
                compressionQuality: 0.95,
                metadata: fakeMetadata
            )

            var recipe = ColorRecipe.identity
            recipe.global.exposure = 0.25
            recipe.splitTone = SplitToneAdjustments(shadowHue: 210, shadowSaturation: 0.2, highlightHue: 38, highlightSaturation: 0.15)
            recipe.geometry.aspectRatio = .ratio16x9

            let exportedJPEG = try engine.renderAndExport(
                imageData: inputJPEG,
                isRAW: false,
                recipe: recipe,
                format: .jpeg,
                compressionQuality: 0.92,
                preserveMetadata: true
            )
            try assertGreaterThan(exportedJPEG.count, 500)

            let jpegSource = try assertNotNil(CGImageSourceCreateWithData(exportedJPEG as CFData, nil))
            let props = try assertNotNil(CGImageSourceCopyPropertiesAtIndex(jpegSource, 0, nil) as? [String: Any])
            let tiff = try assertNotNil(props[kCGImagePropertyTIFFDictionary as String] as? [String: Any])
            try assertEqual(tiff[kCGImagePropertyTIFFModel as String] as? String, "iPhone 18 Pro")

            let decodedCG = try assertNotNil(CGImageSourceCreateImageAtIndex(jpegSource, 0, nil))
            try assertEqual(decodedCG.width, 160)
            try assertEqual(decodedCG.height, 90)
            try assertEqual(decodedCG.colorSpace?.name as String?, CGColorSpace.displayP3 as String)

            let renderedCI = try engine.renderPhoto(imageData: inputJPEG, isRAW: false, recipe: recipe)
            let exportedPNG = try engine.exportData(from: renderedCI, format: .png)
            try assertGreaterThan(exportedPNG.count, 500)

            let exportedHEIC = try engine.exportData(from: renderedCI, format: .heic, compressionQuality: 0.90)
            try assertGreaterThan(exportedHEIC.count, 200)

            let previewFromData = engine.renderPreview(ciImage: CIImage(data: inputJPEG)!, recipe: recipe)
            let previewStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: previewFromData)
            let photoStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: renderedCI)
            try assertEqual(previewStats.meanLuma, photoStats.meanLuma, accuracy: 0.01)
        }

        // 14. HistogramAnalyzer (Dark / Bright / Mid / Gradient / CVPixelBuffer)
        runner.run("GradingEngineTests.testHistogramAnalyzerOnDarkBrightMidAndGradient") {
            let darkCG = GradingTestHelpers.makeSolidCGImage(width: 256, height: 192, r: 2, g: 2, b: 2)
            let darkStats = histogramAnalyzer.analyze(cgImage: darkCG)
            try assertGreaterThan(darkStats.shadowClipPct, 99.0)
            try assertEqual(darkStats.highlightClipPct, 0.0, accuracy: 0.01)
            try assertLessThan(darkStats.meanLuma, 0.02)
            try assertLessThanOrEqual(darkStats.sampledPixelCount, 128 * 128)

            let brightCG = GradingTestHelpers.makeSolidCGImage(width: 256, height: 192, r: 254, g: 254, b: 254)
            let brightStats = histogramAnalyzer.analyze(cgImage: brightCG)
            try assertGreaterThan(brightStats.highlightClipPct, 99.0)
            try assertEqual(brightStats.shadowClipPct, 0.0, accuracy: 0.01)
            try assertGreaterThan(brightStats.meanLuma, 0.98)

            let midCG = GradingTestHelpers.makeSolidCGImage(width: 200, height: 200, r: 128, g: 128, b: 128)
            let midStats = histogramAnalyzer.analyze(cgImage: midCG)
            try assertEqual(midStats.highlightClipPct, 0.0, accuracy: 0.01)
            try assertEqual(midStats.shadowClipPct, 0.0, accuracy: 0.01)
            try assertEqual(midStats.meanLuma, 0.502, accuracy: 0.02)

            let gradCG = GradingTestHelpers.makeHorizontalGradientCGImage(width: 300, height: 100)
            let gradStats = histogramAnalyzer.analyze(cgImage: gradCG)
            try assertEqual(gradStats.meanLuma, 0.50, accuracy: 0.03)
            try assertGreaterThan(gradStats.highlightClipPct, 0.5)
            try assertLessThan(gradStats.highlightClipPct, 5.0)
            try assertGreaterThan(gradStats.shadowClipPct, 0.5)
            try assertLessThan(gradStats.shadowClipPct, 5.0)
            try assertEqual(gradStats.lumaBins.count, HistogramAnalyzer.defaultBinCount)
            let binSum = gradStats.lumaBins.reduce(0, +)
            try assertEqual(binSum, 1.0, accuracy: 0.001)

            let pixelBuffer = try GradingTestHelpers.makePixelBuffer(width: 192, height: 108, r: 255, g: 255, b: 255)
            let pbStats = histogramAnalyzer.analyze(pixelBuffer: pixelBuffer)
            try assertGreaterThan(pbStats.highlightClipPct, 99.0)
            try assertGreaterThan(pbStats.meanLuma, 0.98)
        }

        // 15. GuideBoxSmoother EMA Convergence, Deadzone & Snap
        runner.run("GradingEngineTests.testGuideBoxSmootherEMAConvergenceAndJitterDeadzone") {
            var smoother = GuideBoxSmoother(
                configuration: GuideBoxSmoother.Configuration(
                    alpha: 0.30,
                    jitterDeadzone: 0.01,
                    snapThreshold: 0.40,
                    acquireFrameCount: 1,
                    lossCooldownSeconds: 0.5,
                    reappearCooldownSeconds: 0.2
                )
            )

            let initial = CGRect(x: 0.20, y: 0.20, width: 0.30, height: 0.40)
            let first = smoother.update(target: initial, timestamp: 1.0)
            try assertEqual(first, initial)
            try assertEqual(smoother.state, .visible)

            let tinyJitter = CGRect(x: 0.205, y: 0.204, width: 0.304, height: 0.396)
            let afterJitter = smoother.update(target: tinyJitter, timestamp: 1.1)
            try assertEqual(afterJitter, initial)

            let target = CGRect(x: 0.35, y: 0.25, width: 0.32, height: 0.42)
            var prevDist = abs(Double(initial.origin.x - target.origin.x))
            var latest = initial
            for step in 1...15 {
                latest = try assertNotNil(smoother.update(target: target, timestamp: 1.2 + Double(step) * 0.1))
                let dist = abs(Double(latest.origin.x - target.origin.x))
                try assertLessThanOrEqual(dist, prevDist + 1e-6)
                prevDist = dist
            }
            try assertEqual(Double(latest.origin.x), Double(target.origin.x), accuracy: 0.015)
            try assertEqual(Double(latest.origin.y), Double(target.origin.y), accuracy: 0.015)

            let farTarget = CGRect(x: 0.80, y: 0.10, width: 0.15, height: 0.20)
            let snapped = try assertNotNil(smoother.update(target: farTarget, timestamp: 5.0))
            try assertEqual(Double(snapped.origin.x), 0.80, accuracy: 1e-6)
        }

        // 16. GuideBoxSmoother Hysteresis & Cooldown State Machine
        runner.run("GradingEngineTests.testGuideBoxSmootherHysteresisAndCooldownStateMachine") {
            var smoother = GuideBoxSmoother(
                configuration: GuideBoxSmoother.Configuration(
                    alpha: 0.5,
                    jitterDeadzone: 0.005,
                    snapThreshold: 0.4,
                    acquireFrameCount: 2,
                    lossCooldownSeconds: 0.6,
                    reappearCooldownSeconds: 0.3
                )
            )

            let box = GuideBox(x: 0.3, y: 0.2, w: 0.3, h: 0.5)

            try assertNil(smoother.update(guideBox: box, timestamp: 10.0))
            try assertEqual(smoother.state, .acquiring(frames: 1))
            try assertFalse(smoother.isVisible)

            try assertNotNil(smoother.update(guideBox: box, timestamp: 10.1))
            try assertEqual(smoother.state, .visible)
            try assertTrue(smoother.isVisible)

            try assertNotNil(smoother.update(guideBox: nil, timestamp: 10.2))
            try assertEqual(smoother.state, .holding(lostAt: 10.2))
            try assertNotNil(smoother.update(guideBox: nil, timestamp: 10.5))
            try assertTrue(smoother.isVisible)

            try assertNil(smoother.update(guideBox: nil, timestamp: 10.85))
            try assertEqual(smoother.state, .hidden)
            try assertFalse(smoother.isVisible)

            try assertNil(smoother.update(guideBox: box, timestamp: 11.0))
            try assertEqual(smoother.state, .hidden)

            try assertNil(smoother.update(guideBox: box, timestamp: 11.2))
            try assertEqual(smoother.state, .acquiring(frames: 1))
            try assertNotNil(smoother.update(guideBox: box, timestamp: 11.3))
            try assertEqual(smoother.state, .visible)
        }

        // 17. VisionMaskEngine Feathering, Inversion & Safe Execution
        runner.run("GradingEngineTests.testVisionMaskEngineFeatheringInversionAndSafeExecution") {
            let mask = GradingTestHelpers.makeLeftWhiteRightBlackMask(width: 80, height: 60)
            let targetExtent = CGRect(x: 0, y: 0, width: 160, height: 120)

            let feathered = VisionMaskEngine.featherMask(mask, toExtent: targetExtent, radius: 4.0)
            try assertEqual(feathered.extent, targetExtent)

            let seam = GradingTestHelpers.sampleRegionStats(engine: engine, of: feathered, rect: CGRect(x: 78, y: 40, width: 4, height: 40))
            try assertGreaterThan(seam.meanLuma, 0.20)
            try assertLessThan(seam.meanLuma, 0.80)

            let inverted = VisionMaskEngine.invertMask(feathered, extent: targetExtent)
            let leftInv = GradingTestHelpers.sampleRegionStats(engine: engine, of: inverted, rect: CGRect(x: 5, y: 20, width: 30, height: 80))
            let rightInv = GradingTestHelpers.sampleRegionStats(engine: engine, of: inverted, rect: CGRect(x: 125, y: 20, width: 30, height: 80))
            try assertLessThan(leftInv.meanLuma, 0.05)
            try assertGreaterThan(rightInv.meanLuma, 0.95)

            let visionEngine = VisionMaskEngine(ciContext: engine.context)
            let blank = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 128, height: 128, r: 100, g: 100, b: 100))
            let masks = visionEngine.extractMasks(from: blank)
            if let subject = masks.subjectMask {
                try assertEqual(subject.extent, blank.extent)
            }
        }

        // 18. All 6 Built-In Presets on CIImage & Portrait 1080x1440 CVPixelBuffer at strengths 0.0 / 0.5 / 1.0
        runner.run("GradingEngineTests.testAllBuiltInPresetsOnCIImageAndPortraitPixelBufferAtMultipleStrengths") {
            let presets = UserPresetDTO.builtInPresets
            try assertEqual(presets.count, 6)

            let ciInput = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 160, height: 213, r: 210, g: 140, b: 95))
            let portraitBuffer = try GradingTestHelpers.makePortraitScenePixelBuffer(width: 1080, height: 1440)
            let strengths: [Double] = [0.0, 0.5, 1.0]

            for (index, preset) in presets.enumerated() {
                for strength in strengths {
                    let interpolated = preset.recipe.interpolated(strength: strength)

                    let ciOut = engine.renderPreview(
                        ciImage: ciInput,
                        recipe: interpolated,
                        applyGeometry: false,
                        frameSeed: index + 1
                    )
                    try assertFalse(ciOut.extent.isEmpty)
                    try assertFalse(ciOut.extent.isInfinite)
                    try assertEqual(Double(ciOut.extent.width), 160.0, accuracy: 0.5)
                    try assertEqual(Double(ciOut.extent.height), 213.0, accuracy: 0.5)

                    let ciCG = try engine.createCGImage(from: ciOut)
                    try assertEqual(ciCG.width, 160)
                    try assertEqual(ciCG.height, 213)
                    try assertEqual(ciCG.colorSpace?.name as String?, CGColorSpace.displayP3 as String)

                    let pbOut = engine.renderPreview(
                        pixelBuffer: portraitBuffer,
                        recipe: interpolated,
                        applyGeometry: false,
                        frameSeed: index * 7 + Int(strength * 10)
                    )
                    try assertFalse(pbOut.extent.isEmpty)
                    try assertFalse(pbOut.extent.isInfinite)
                    try assertEqual(Double(pbOut.extent.width), 1080.0, accuracy: 0.5)
                    try assertEqual(Double(pbOut.extent.height), 1440.0, accuracy: 0.5)

                    if strength == 1.0 || strength == 0.0 {
                        let pbCG = try engine.createCGImage(from: pbOut)
                        try assertEqual(pbCG.width, 1080)
                        try assertEqual(pbCG.height, 1440)
                        try assertEqual(pbCG.colorSpace?.name as String?, CGColorSpace.displayP3 as String)
                    }

                    if preset.name == "徕卡黑白" {
                        let stats = GradingTestHelpers.sampleRegionStats(engine: engine, of: ciOut)
                        if strength == 1.0 {
                            try assertEqual(stats.meanR, stats.meanB, accuracy: 0.025)
                        } else if strength == 0.0 {
                            try assertGreaterThan(stats.meanR, stats.meanB + 0.20)
                        }
                    }
                }
            }
        }

        // 19. applyGeometry: false preserves 1080x1440 portrait viewfinder framing even for 16:9 cropped presets
        runner.run("GradingEngineTests.testRenderPreviewApplyGeometryFalsePreservesPortraitDimensions") {
            let portraitBuffer = try GradingTestHelpers.makePortraitScenePixelBuffer(width: 1080, height: 1440)
            var croppedPreset = ColorRecipe.identity
            croppedPreset.global.contrast = 1.12
            croppedPreset.geometry = GeometryAdjustments(
                straightenDegrees: -7.5,
                aspectRatio: .ratio16x9,
                cropCenterOffset: NormalizedPoint(x: 0.05, y: -0.05),
                cropScale: 0.80
            )

            let liveOut = engine.renderPreview(
                pixelBuffer: portraitBuffer,
                recipe: croppedPreset,
                applyGeometry: false
            )
            try assertEqual(Double(liveOut.extent.width), 1080.0, accuracy: 0.5)
            try assertEqual(Double(liveOut.extent.height), 1440.0, accuracy: 0.5)

            let liveCG = try engine.createCGImage(from: liveOut)
            try assertEqual(liveCG.width, 1080)
            try assertEqual(liveCG.height, 1440)

            let croppedOut = engine.renderPreview(
                pixelBuffer: portraitBuffer,
                recipe: croppedPreset,
                applyGeometry: true
            )
            try assertGreaterThan(Double(croppedOut.extent.width), Double(croppedOut.extent.height))
            try assertEqual(Double(croppedOut.extent.width / croppedOut.extent.height), 16.0 / 9.0, accuracy: 0.03)
        }

        // 20. Animated frameSeed varies grain pattern per frame deterministically
        runner.run("GradingEngineTests.testAnimatedFrameSeedVariesGrainPixelsPerFrame") {
            let cg = GradingTestHelpers.makeSolidCGImage(width: 128, height: 128, r: 128, g: 128, b: 128)
            let input = CIImage(cgImage: cg)

            var grainyRecipe = ColorRecipe.identity
            grainyRecipe.film.grainAmount = 0.65
            grainyRecipe.film.grainSize = 1.1

            let frame1 = engine.renderPreview(ciImage: input, recipe: grainyRecipe, frameSeed: 1)
            let frame2 = engine.renderPreview(ciImage: input, recipe: grainyRecipe, frameSeed: 2)
            let frame1Repeat = engine.renderPreview(ciImage: input, recipe: grainyRecipe, frameSeed: 1)
            let frameNeg = engine.renderPreview(ciImage: input, recipe: grainyRecipe, frameSeed: -42)

            let buf1 = GradingTestHelpers.renderFloatBuffer(engine: engine, of: frame1, rect: input.extent)
            let buf2 = GradingTestHelpers.renderFloatBuffer(engine: engine, of: frame2, rect: input.extent)
            let buf1Repeat = GradingTestHelpers.renderFloatBuffer(engine: engine, of: frame1Repeat, rect: input.extent)
            let bufNeg = GradingTestHelpers.renderFloatBuffer(engine: engine, of: frameNeg, rect: input.extent)

            var sqDiff12: Double = 0
            var sqDiff11: Double = 0
            var sqDiff1Neg: Double = 0
            let pixelCount = 128 * 128
            for i in 0..<pixelCount {
                let d12 = Double(buf1[i * 4] - buf2[i * 4])
                let d11 = Double(buf1[i * 4] - buf1Repeat[i * 4])
                let d1n = Double(buf1[i * 4] - bufNeg[i * 4])
                sqDiff12 += d12 * d12
                sqDiff11 += d11 * d11
                sqDiff1Neg += d1n * d1n
            }
            let rms12 = sqrt(sqDiff12 / Double(pixelCount))
            let rms11 = sqrt(sqDiff11 / Double(pixelCount))
            let rms1Neg = sqrt(sqDiff1Neg / Double(pixelCount))

            try assertGreaterThan(rms12, 0.025, "Different frameSeed values must produce animated per-frame grain")
            try assertGreaterThan(rms1Neg, 0.025, "Negative frameSeed must produce distinct valid grain without overflow")
            try assertLessThan(rms11, 0.0005, "Identical frameSeed must remain deterministic")
        }

        // 21. Concurrent multi-task GPU rendering safety across all 6 built-in presets
        await runner.runAsync("GradingEngineTests.testConcurrentMultiTaskRenderingSafety") {
            let presets = UserPresetDTO.builtInPresets
            let sharedEngine = GradingEngine()
            let baseCG = GradingTestHelpers.makeSolidCGImage(width: 240, height: 320, r: 190, g: 150, b: 120)

            try await withThrowingTaskGroup(of: (Int, Int, String?).self) { group in
                for idx in 0..<(presets.count * 2) {
                    let preset = presets[idx % presets.count]
                    let strength = (idx < presets.count) ? 1.0 : 0.5
                    let seed = idx + 100
                    group.addTask {
                        let recipe = preset.recipe.interpolated(strength: strength)
                        let ciOut = sharedEngine.renderPreview(
                            ciImage: CIImage(cgImage: baseCG),
                            recipe: recipe,
                            applyGeometry: false,
                            frameSeed: seed
                        )
                        let cg = try sharedEngine.createCGImage(from: ciOut)
                        return (cg.width, cg.height, cg.colorSpace?.name as String?)
                    }
                }

                var completed = 0
                for try await (w, h, colorSpaceName) in group {
                    try assertEqual(w, 240)
                    try assertEqual(h, 320)
                    try assertEqual(colorSpaceName, CGColorSpace.displayP3 as String)
                    completed += 1
                }
                try assertEqual(completed, presets.count * 2)
            }
        }

        // 22. Quarter-res halation tiny extent fallback & non-finite parameter safety
        runner.run("GradingEngineTests.testQuarterResHalationTinyExtentAndNonFiniteParameterSafety") {
            let tinyCG = GradingTestHelpers.makeBrightSquareOnDarkCGImage(width: 12, height: 12, squareSize: 4)
            let offsetTiny = CIImage(cgImage: tinyCG).transformed(by: CGAffineTransform(translationX: 30, y: 15))
            let tinyOut = FilmEffects.applyHalation(offsetTiny, amount: 0.8)
            try assertEqual(tinyOut.extent, offsetTiny.extent)
            let tinyExport = try engine.createCGImage(from: tinyOut)
            try assertEqual(tinyExport.width, 12)
            try assertEqual(tinyExport.height, 12)

            let base = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 64, height: 64, r: 140, g: 140, b: 140))
            let mask = GradingTestHelpers.makeLeftWhiteRightBlackMask(width: 64, height: 64)
            let nanOut = engine.renderPreview(
                ciImage: base,
                recipe: UserPresetDTO.builtInPresets[3].recipe,
                masks: SemanticMasks(subjectMask: mask),
                virtualApertureBlurRadius: .nan
            )
            try assertFalse(nanOut.extent.isEmpty)
            try assertFalse(nanOut.extent.isInfinite)
            try assertEqual(nanOut.extent, base.extent)
        }

        // 23. All 5 Pro 33×33×33 3D Film LUTs Distinct Colorimetry on 8-Patch Macbeth Chart
        runner.run("GradingEngineTests.testAllFive3DLUTsDistinctColorimetryOnMacbethChart") {
            let chart = CIImage(cgImage: GradingTestHelpers.makeMacbethChartCGImage())
            let origPatches = (0..<8).map { GradingTestHelpers.sampleRegionStats(engine: engine, of: chart, rect: GradingTestHelpers.macbethPatchRect(index: $0)) }

            var zeroRecipe = ColorRecipe.identity
            zeroRecipe.film.lutID = BuiltInFilmLUT.cinestill800T.rawValue
            zeroRecipe.film.lutIntensity = 0.0
            let zeroOut = engine.renderPreview(ciImage: chart, recipe: zeroRecipe)
            for idx in 0..<8 {
                let p = GradingTestHelpers.sampleRegionStats(engine: engine, of: zeroOut, rect: GradingTestHelpers.macbethPatchRect(index: idx))
                try assertEqual(p.meanR, origPatches[idx].meanR, accuracy: 0.003)
                try assertEqual(p.meanG, origPatches[idx].meanG, accuracy: 0.003)
                try assertEqual(p.meanB, origPatches[idx].meanB, accuracy: 0.003)
            }

            var lutVectors: [BuiltInFilmLUT: [(r: Float, g: Float, b: Float, luma: Float)]] = [:]
            for lut in BuiltInFilmLUT.allCases {
                var recipe = ColorRecipe.identity
                recipe.film.lutID = lut.rawValue
                recipe.film.lutIntensity = 1.0
                let rendered = engine.renderPreview(ciImage: chart, recipe: recipe)
                try assertEqual(rendered.extent, chart.extent)

                let patches = (0..<8).map { idx -> (r: Float, g: Float, b: Float, luma: Float) in
                    let s = GradingTestHelpers.sampleRegionStats(engine: engine, of: rendered, rect: GradingTestHelpers.macbethPatchRect(index: idx))
                    return (s.meanR, s.meanG, s.meanB, s.meanLuma)
                }
                lutVectors[lut] = patches
            }

            let allLUTs = BuiltInFilmLUT.allCases
            for i in 0..<allLUTs.count {
                for j in (i + 1)..<allLUTs.count {
                    let a = lutVectors[allLUTs[i]]!
                    let b = lutVectors[allLUTs[j]]!
                    var distSum: Double = 0
                    for k in 0..<8 {
                        let dr = Double(a[k].r - b[k].r)
                        let dg = Double(a[k].g - b[k].g)
                        let db = Double(a[k].b - b[k].b)
                        distSum += sqrt(dr * dr + dg * dg + db * db)
                    }
                    let meanRGBDist = distSum / 8.0
                    try assertGreaterThan(
                        meanRGBDist,
                        0.05,
                        "\(allLUTs[i].rawValue) and \(allLUTs[j].rawValue) must be clearly distinct on Macbeth chart"
                    )
                }
            }

            // leica_monochrom: neutral monochrome + red-orange filter (red >> blue)
            let leica = lutVectors[.leicaMonochrom]!
            for k in 0..<8 {
                try assertEqual(leica[k].r, leica[k].g, accuracy: 0.015)
                try assertEqual(leica[k].g, leica[k].b, accuracy: 0.015)
            }
            try assertGreaterThan(leica[4].luma, leica[5].luma + 0.15)

            // cinestill_800t: teal shadows + warm tungsten highlights
            let cine = lutVectors[.cinestill800T]!
            try assertGreaterThan(cine[1].b, cine[1].r + 0.06)
            try assertGreaterThan(cine[2].r, cine[2].b + 0.06)

            // kodak_portra_400: lifted matte charcoal blacks + warm highlights
            let portra = lutVectors[.kodakPortra400]!
            try assertGreaterThan(portra[0].luma, 0.04)
            try assertLessThan(portra[0].luma, 0.14)
            try assertGreaterThan(portra[2].r, portra[2].b + 0.02)

            // fuji_classic_chrome: tames bright green while preserving vivid ruby red
            let fuji = lutVectors[.fujiClassicChrome]!
            let origGreenChroma = origPatches[3].meanG - max(origPatches[3].meanR, origPatches[3].meanB)
            let fujiGreenChroma = fuji[3].g - max(fuji[3].r, fuji[3].b)
            try assertLessThan(fujiGreenChroma, origGreenChroma - 0.12)
            let fujiRedChroma = fuji[4].r - max(fuji[4].g, fuji[4].b)
            try assertGreaterThan(fujiRedChroma, 0.55)

            // ricoh_positive: bold contrast punch expanding shadow-to-highlight spread
            let ricoh = lutVectors[.ricohPositive]!
            let origSpread = origPatches[2].meanLuma - origPatches[1].meanLuma
            let ricohSpread = ricoh[2].luma - ricoh[1].luma
            try assertGreaterThan(ricohSpread, origSpread + 0.05)
        }

        // 24. Adobe .cube 3D LUT Parser & Custom LUT Registration
        runner.run("GradingEngineTests.testParseCubeFileAndCustomLUTApplication") {
            let cubeText = """
            # Custom Test LUT
            TITLE "SwapRB"
            DOMAIN_MIN 0.0 0.0 0.0
            DOMAIN_MAX 1.0 1.0 1.0
            LUT_3D_SIZE 2

            0.0 0.0 0.0
            0.0 0.0 1.0
            0.0 1.0 0.0
            0.0 1.0 1.0
            1.0 0.0 0.0
            1.0 0.0 1.0
            1.0 1.0 0.0
            1.0 1.0 1.0
            """

            let parsed = try assertNotNil(FilmLUTEngine.parseCubeFile(cubeText))
            try assertEqual(parsed.dimension, 2)
            try assertEqual(parsed.data.count, 2 * 2 * 2 * 4 * MemoryLayout<Float>.stride)

            let customID = "test_swap_rb_cube"
            FilmLUTEngine.registerCustomLUT(id: customID, dimension: parsed.dimension, data: parsed.data)

            let redCI = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 64, height: 64, r: 225, g: 30, b: 30))
            var recipe = ColorRecipe.identity
            recipe.film.lutID = customID
            recipe.film.lutIntensity = 1.0

            let swapped = engine.renderPreview(ciImage: redCI, recipe: recipe)
            let stats = GradingTestHelpers.sampleRegionStats(engine: engine, of: swapped)
            try assertGreaterThan(stats.meanB, stats.meanR + 0.50)

            try assertNil(FilmLUTEngine.parseCubeFile("LUT_1D_SIZE 16\n0 0 0"))
            try assertNil(FilmLUTEngine.parseCubeFile("LUT_3D_SIZE 2\n0 0 0\n1 1 1"))
            try assertNil(FilmLUTEngine.parseCubeFile("not a cube file"))
        }

        // 25. Perceptual Contrast Preserves Shadows & Pure Black
        runner.run("GradingEngineTests.testPerceptualContrastPreservesShadowsAndPureBlack") {
            let gray20 = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 64, height: 64, r: 51, g: 51, b: 51))
            let pureBlack = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 64, height: 64, r: 0, g: 0, b: 0))
            let gray75 = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 64, height: 64, r: 191, g: 191, b: 191))

            var highContrast = ColorRecipe.identity
            highContrast.global.contrast = 1.15
            let hcShadow = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: gray20, recipe: highContrast))
            let hcHighlight = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: gray75, recipe: highContrast))
            try assertGreaterThan(hcShadow.meanLuma, 0.10)
            try assertGreaterThan(hcHighlight.meanLuma - hcShadow.meanLuma, 0.56)

            var lowContrast = ColorRecipe.identity
            lowContrast.global.contrast = 0.95
            let lcBlack = GradingTestHelpers.sampleRegionStats(engine: engine, of: engine.renderPreview(ciImage: pureBlack, recipe: lowContrast))
            try assertLessThan(lcBlack.meanLuma, 0.02)
        }

        // 26. Perceptual Zero-Mean Film Grain Preserves Gray50 & Avoids Harsh Static
        runner.run("GradingEngineTests.testPerceptualFilmGrainPreservesMidtoneAndAvoidsHarshStatic") {
            let midGray = CIImage(cgImage: GradingTestHelpers.makeSolidCGImage(width: 128, height: 128, r: 128, g: 128, b: 128))
            let baseStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: midGray)

            var recipe = ColorRecipe.identity
            recipe.film.grainAmount = 0.20
            recipe.film.grainSize = 1.0
            let out = engine.renderPreview(ciImage: midGray, recipe: recipe)
            let outStats = GradingTestHelpers.sampleRegionStats(engine: engine, of: out)

            try assertEqual(outStats.meanLuma, baseStats.meanLuma, accuracy: 0.008)
            try assertGreaterThan(outStats.lumaStdDev, 0.004)
            try assertLessThan(outStats.lumaStdDev, 0.032)
        }

        // 27. Specular-Only Halation Ignores Beige Wall & Glows on Specular Lights
        runner.run("GradingEngineTests.testHalationIgnoresBeigeWallAndGlowsOnSpecularLights") {
            let width = 160
            let height = 160
            let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            for y in 0..<height {
                for x in 0..<width {
                    let idx = (y * width + x) * 4
                    if x < width / 2 {
                        pixels[idx] = 224; pixels[idx + 1] = 214; pixels[idx + 2] = 194; pixels[idx + 3] = 255
                    } else {
                        pixels[idx] = 13; pixels[idx + 1] = 13; pixels[idx + 2] = 13; pixels[idx + 3] = 255
                    }
                }
            }
            let provider = CGDataProvider(data: Data(pixels) as CFData)!
            let wallDoorCG = CGImage(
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
            let wallDoorCI = CIImage(cgImage: wallDoorCG)
            let doorwayEdge = CGRect(x: 82, y: 40, width: 14, height: 80)
            let baseDoorway = GradingTestHelpers.sampleRegionStats(engine: engine, of: wallDoorCI, rect: doorwayEdge)

            var halationRecipe = ColorRecipe.identity
            halationRecipe.film.halationAmount = 0.30
            let outWallDoor = engine.renderPreview(ciImage: wallDoorCI, recipe: halationRecipe)
            let gradedDoorway = GradingTestHelpers.sampleRegionStats(engine: engine, of: outWallDoor, rect: doorwayEdge)
            try assertLessThan(gradedDoorway.meanR - baseDoorway.meanR, 0.01)

            let specularCI = CIImage(cgImage: GradingTestHelpers.makeBrightSquareOnDarkCGImage(width: 160, height: 160, squareSize: 40))
            let tightHalo = CGRect(x: 101, y: 70, width: 8, height: 20)
            let baseSpecHalo = GradingTestHelpers.sampleRegionStats(engine: engine, of: specularCI, rect: tightHalo)
            let outSpec = engine.renderPreview(ciImage: specularCI, recipe: halationRecipe)
            let gradedSpecHalo = GradingTestHelpers.sampleRegionStats(engine: engine, of: outSpec, rect: tightHalo)
            try assertGreaterThan(gradedSpecHalo.meanR, baseSpecHalo.meanR + 0.02)
            try assertGreaterThan(gradedSpecHalo.meanR, gradedSpecHalo.meanB + 0.015)
        }
    }
}
