import CoreGraphics
@preconcurrency import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

extension GradingEngine {

    // MARK: - Unified Non-Destructive Rendering DAG

    internal func applyUnifiedDAG(
        sourceImage: CIImage,
        recipe: ColorRecipe,
        masks: SemanticMasks?,
        depthMap: CIImage?,
        virtualApertureBlurRadius: Double,
        frameSeed: Int,
        rawHandledExposure: Bool,
        rawHandledWhiteBalance: Bool
    ) -> CIImage {
        // True zero-cost passthrough for identity recipes without virtual bokeh.
        if recipe.isIdentity && virtualApertureBlurRadius <= 0.05 && !rawHandledExposure && !rawHandledWhiteBalance {
            return sourceImage
        }

        // Stage 1: Geometry (straighten + maximal inscribed rect + aspect ratio + cropScale + offset)
        let geometryResult = applyGeometry(
            to: sourceImage,
            geometry: recipe.geometry,
            masks: masks,
            depthMap: depthMap
        )
        let safeExtent = Self.isValidFiniteExtent(geometryResult.image.extent)
            ? geometryResult.image.extent
            : sourceImage.extent
        var current = Self.isValidFiniteExtent(geometryResult.image.extent)
            ? geometryResult.image
            : sourceImage
        let alignedMasks = geometryResult.masks
        let alignedDepth = geometryResult.depthMap

        // Stage 2: Global Exposure, Tone, White Balance & Color
        current = applyGlobal(
            to: current,
            global: recipe.global,
            skipExposure: rawHandledExposure,
            skipWhiteBalance: rawHandledWhiteBalance
        )

        // Stage 2.5: 33×33×33 3D Film Color LUT (CIColorCubeWithColorSpace)
        if let lutID = recipe.film.lutID, recipe.film.lutIntensity > 0.0005 {
            current = FilmLUTEngine.applyLUT(
                id: lutID,
                intensity: recipe.film.lutIntensity,
                to: current,
                extent: safeExtent
            )
        }

        // Stage 3: Split Tone
        current = FilmEffects.applySplitTone(
            current,
            shadowHue: recipe.splitTone.shadowHue,
            shadowSaturation: recipe.splitTone.shadowSaturation,
            highlightHue: recipe.splitTone.highlightHue,
            highlightSaturation: recipe.splitTone.highlightSaturation,
            balance: recipe.splitTone.balance
        )

        // Stage 4: Local Semantic Masking (Subject / Background / Sky) & Depth/Mask Virtual Bokeh
        current = applyLocal(
            to: current,
            local: recipe.local,
            masks: alignedMasks,
            depthMap: alignedDepth,
            virtualApertureBlurRadius: virtualApertureBlurRadius
        )

        // Stage 5: Optical Halation, Organic Film Grain & Vignette
        current = FilmEffects.applyHalation(
            current,
            amount: recipe.film.halationAmount
        )
        current = FilmEffects.applyFilmGrain(
            current,
            amount: recipe.film.grainAmount,
            size: recipe.film.grainSize,
            seed: frameSeed
        )
        current = FilmEffects.applyVignette(
            current,
            intensity: recipe.film.vignetteIntensity
        )

        // Guarantee finite, non-empty, non-NaN output extent for every recipe.
        if !Self.isValidFiniteExtent(current.extent) {
            current = current.cropped(to: safeExtent)
        }
        return Self.isValidFiniteExtent(current.extent) ? current : sourceImage
    }

    // MARK: - Stage 1: Geometry (Straighten & Inscribed Crop)

    private struct GeometryTransformResult {
        let image: CIImage
        let masks: SemanticMasks?
        let depthMap: CIImage?
    }

    private func applyGeometry(
        to image: CIImage,
        geometry: GeometryAdjustments,
        masks: SemanticMasks?,
        depthMap: CIImage?
    ) -> GeometryTransformResult {
        let srcExtent = image.extent
        let isIdentityGeometry = abs(geometry.straightenDegrees) < 0.001
            && geometry.aspectRatio == .original
            && abs(geometry.cropScale - 1.0) < 0.0005
            && abs(geometry.cropCenterOffset.x) < 0.0005
            && abs(geometry.cropCenterOffset.y) < 0.0005

        if isIdentityGeometry {
            let alignedMasks = alignMasks(masks, toExtent: srcExtent)
            let alignedDepth = depthMap.map { alignAuxiliaryImage($0, toExtent: srcExtent) }
            return GeometryTransformResult(image: image, masks: alignedMasks, depthMap: alignedDepth)
        }

        let width = Double(srcExtent.width)
        let height = Double(srcExtent.height)
        guard width > 1.0, height > 1.0 else {
            return GeometryTransformResult(image: image, masks: masks, depthMap: depthMap)
        }

        // Normalize origin to (0, 0) for clean center-based rotation & crop math.
        let toOrigin = CGAffineTransform(translationX: -srcExtent.origin.x, y: -srcExtent.origin.y)
        let radians = geometry.straightenDegrees * .pi / 180.0
        let cx = width * 0.5
        let cy = height * 0.5

        let rotateAroundCenter: CGAffineTransform
        if abs(radians) >= 1e-5 {
            rotateAroundCenter = CGAffineTransform(translationX: -cx, y: -cy)
                .concatenating(CGAffineTransform(rotationAngle: CGFloat(radians)))
                .concatenating(CGAffineTransform(translationX: cx, y: cy))
        } else {
            rotateAroundCenter = .identity
        }

        // Exact maximal inscribed axis-aligned rectangle of target aspect ratio `r` inside rotated (W, H):
        // w*cos + h*sin <= W and w*sin + h*cos <= H, with w = r*h.
        let targetRatio = geometry.aspectRatio.numericRatio ?? (width / height)
        let c = abs(cos(radians))
        let s = abs(sin(radians))
        let hMax = min(width / (targetRatio * c + s), height / (targetRatio * s + c))
        let wMax = targetRatio * hMax

        let scale = min(max(geometry.cropScale, 0.25), 1.0)
        let safeWMax = max(1.0, floor(wMax + 1e-6))
        let safeHMax = max(1.0, floor(hMax + 1e-6))

        let cropW = max(1.0, min(safeWMax, (wMax * scale).rounded()))
        let cropH = max(1.0, min(safeHMax, (hMax * scale).rounded()))

        // Clamp crop center offset strictly within the inscribed safe region (zero black borders).
        let maxShiftX = max(0.0, (wMax - cropW) * 0.5)
        let maxShiftY = max(0.0, (hMax - cropH) * 0.5)
        let shiftX = min(max(geometry.cropCenterOffset.x * wMax, -maxShiftX), maxShiftX)
        // Core Image Y points up while normalized UI/JSON Y points down.
        let shiftY = min(max(-geometry.cropCenterOffset.y * hMax, -maxShiftY), maxShiftY)

        let cropRect = CGRect(
            x: cx + shiftX - cropW * 0.5,
            y: cy + shiftY - cropH * 0.5,
            width: cropW,
            height: cropH
        )
        let normalizeOutput = CGAffineTransform(translationX: -cropRect.origin.x, y: -cropRect.origin.y)
        let finalExtent = CGRect(x: 0, y: 0, width: cropW, height: cropH)

        func transformLayer(_ layer: CIImage) -> CIImage {
            let normalized = layer.transformed(by: toOrigin)
            let rotated: CIImage
            if abs(radians) >= 1e-5 {
                rotated = normalized.clampedToExtent().transformed(by: rotateAroundCenter)
            } else {
                rotated = normalized
            }
            return rotated
                .cropped(to: cropRect)
                .transformed(by: normalizeOutput)
                .cropped(to: finalExtent)
        }

        let transformedImage = transformLayer(image)

        let transformedMasks: SemanticMasks? = masks.map { m in
            SemanticMasks(
                subjectMask: m.subjectMask.map { transformLayer(alignAuxiliaryImage($0, toExtent: srcExtent)) },
                backgroundMask: m.backgroundMask.map { transformLayer(alignAuxiliaryImage($0, toExtent: srcExtent)) },
                skyMask: m.skyMask.map { transformLayer(alignAuxiliaryImage($0, toExtent: srcExtent)) },
                skinMask: m.skinMask.map { transformLayer(alignAuxiliaryImage($0, toExtent: srcExtent)) },
                hairMask: m.hairMask.map { transformLayer(alignAuxiliaryImage($0, toExtent: srcExtent)) }
            )
        }

        let transformedDepth = depthMap.map { transformLayer(alignAuxiliaryImage($0, toExtent: srcExtent)) }

        return GeometryTransformResult(
            image: transformedImage,
            masks: transformedMasks,
            depthMap: transformedDepth
        )
    }

    // MARK: - Stage 2: Global Tone & Color

    private func applyGlobal(
        to image: CIImage,
        global: GlobalAdjustments,
        skipExposure: Bool,
        skipWhiteBalance: Bool
    ) -> CIImage {
        var current = image
        let extent = image.extent

        // 1. Exposure (EV)
        if !skipExposure && abs(global.exposure) > 1e-4 {
            let exposureFilter = CIFilter.exposureAdjust()
            exposureFilter.inputImage = current
            exposureFilter.ev = Float(global.exposure)
            if let out = exposureFilter.outputImage {
                current = out.cropped(to: extent)
            }
        }

        // 2. Highlights recovery & Shadows lift/deepen
        if global.highlights < -1e-4 || abs(global.shadows) > 1e-4 {
            let hs = CIFilter.highlightShadowAdjust()
            hs.inputImage = current
            hs.highlightAmount = global.highlights < 0 ? Float(max(0.0, 1.0 + global.highlights)) : 1.0
            hs.shadowAmount = Float(global.shadows)
            if let out = hs.outputImage {
                current = out.cropped(to: extent)
            }
        }

        // 3. Blacks, Whites & positive Highlights boost via smooth film curve
        let effectiveWhites = min(max(global.whites + max(0.0, global.highlights) * 0.45, -1.0), 1.0)
        if abs(global.blacks) > 1e-4 || abs(effectiveWhites) > 1e-4 {
            current = FilmEffects.applyFilmCurve(
                current,
                blacks: global.blacks,
                whites: effectiveWhites,
                filmStrength: 0.0
            )
        }

        // 4. Contrast & Saturation
        // Contrast uses a perceptual CIToneCurve anchored strictly at (0,0), (0.5,0.5), (1,1)
        // instead of linear-space CIColorControls (which pivots around linear 0.5 = 0.735 perceptual,
        // crushing shadows when contrast > 1 and washing out pure blacks when contrast < 1).
        if abs(global.contrast - 1.0) > 1e-4 {
            let delta = (global.contrast - 1.0) * 0.22
            let p1Y = min(max(0.25 - delta, 0.04), 0.44)
            let p3Y = min(max(0.75 + delta, 0.56), 0.96)
            let contrastCurve = CIFilter.toneCurve()
            contrastCurve.inputImage = current
            contrastCurve.point0 = CGPoint(x: 0.0, y: 0.0)
            contrastCurve.point1 = CGPoint(x: 0.25, y: p1Y)
            contrastCurve.point2 = CGPoint(x: 0.50, y: 0.50)
            contrastCurve.point3 = CGPoint(x: 0.75, y: p3Y)
            contrastCurve.point4 = CGPoint(x: 1.0, y: 1.0)
            if let out = contrastCurve.outputImage {
                current = out.cropped(to: extent)
            }
        }

        if abs(global.saturation) > 1e-4 {
            let controls = CIFilter.colorControls()
            controls.inputImage = current
            controls.contrast = 1.0
            controls.saturation = Float(max(0.0, 1.0 + global.saturation))
            controls.brightness = 0.0
            if let out = controls.outputImage {
                current = out.cropped(to: extent)
            }
        }

        // 5. Color Temperature & Tint
        if !skipWhiteBalance && (abs(global.temperatureDelta) > 0.5 || abs(global.tintDelta) > 0.05) {
            current = applyTemperatureAndTint(
                to: current,
                temperatureDelta: global.temperatureDelta,
                tintDelta: global.tintDelta
            )
        }

        // 6. Vibrance
        if abs(global.vibrance) > 1e-4 {
            let vibrance = CIFilter.vibrance()
            vibrance.inputImage = current
            vibrance.amount = Float(global.vibrance)
            if let out = vibrance.outputImage {
                current = out.cropped(to: extent)
            }
        }

        return current.cropped(to: extent)
    }

    // MARK: - Stage 4: Local Masking & Virtual Bokeh

    private func applyLocal(
        to image: CIImage,
        local: LocalAdjustments,
        masks: SemanticMasks?,
        depthMap: CIImage?,
        virtualApertureBlurRadius: Double
    ) -> CIImage {
        let extent = image.extent
        var current = image

        let subjectMask = masks?.subjectMask
        let backgroundMask: CIImage? = masks?.backgroundMask ?? subjectMask.map {
            VisionMaskEngine.invertMask($0, extent: extent)
        }
        let skyMask = masks?.skyMask

        // 1. Virtual Bokeh / Depth-Driven Background Blur
        let effectiveBlurRadius = max(local.backgroundBlurRadius, virtualApertureBlurRadius)
        if effectiveBlurRadius > 0.1, let blurMask = depthMap ?? backgroundMask {
            let variableBlur = CIFilter.maskedVariableBlur()
            variableBlur.inputImage = current.clampedToExtent()
            variableBlur.mask = blurMask.cropped(to: extent)
            variableBlur.radius = Float(min(effectiveBlurRadius, 30.0))
            if let blurred = variableBlur.outputImage {
                current = blurred.cropped(to: extent)
            }
        }

        // 2. Background Exposure
        if abs(local.backgroundExposure) > 1e-4, let bgMask = backgroundMask {
            let exposure = CIFilter.exposureAdjust()
            exposure.inputImage = current
            exposure.ev = Float(local.backgroundExposure)
            if let adjusted = exposure.outputImage {
                let blend = CIFilter.blendWithMask()
                blend.inputImage = adjusted.cropped(to: extent)
                blend.backgroundImage = current
                blend.maskImage = bgMask.cropped(to: extent)
                if let out = blend.outputImage {
                    current = out.cropped(to: extent)
                }
            }
        }

        // 3. Subject Exposure & Warmth
        if (abs(local.subjectExposure) > 1e-4 || abs(local.subjectWarmth) > 0.5), let subjMask = subjectMask {
            var adjusted = current
            if abs(local.subjectExposure) > 1e-4 {
                let exposure = CIFilter.exposureAdjust()
                exposure.inputImage = adjusted
                exposure.ev = Float(local.subjectExposure)
                adjusted = (exposure.outputImage ?? adjusted).cropped(to: extent)
            }
            if abs(local.subjectWarmth) > 0.5 {
                adjusted = applyTemperatureAndTint(
                    to: adjusted,
                    temperatureDelta: local.subjectWarmth,
                    tintDelta: 0.0
                )
            }
            let blend = CIFilter.blendWithMask()
            blend.inputImage = adjusted.cropped(to: extent)
            blend.backgroundImage = current
            blend.maskImage = subjMask.cropped(to: extent)
            if let out = blend.outputImage {
                current = out.cropped(to: extent)
            }
        }

        // 4. Sky Exposure & Saturation
        if (abs(local.skyExposure) > 1e-4 || abs(local.skySaturation) > 1e-4), let sky = skyMask {
            var adjusted = current
            if abs(local.skyExposure) > 1e-4 {
                let exposure = CIFilter.exposureAdjust()
                exposure.inputImage = adjusted
                exposure.ev = Float(local.skyExposure)
                adjusted = (exposure.outputImage ?? adjusted).cropped(to: extent)
            }
            if abs(local.skySaturation) > 1e-4 {
                let controls = CIFilter.colorControls()
                controls.inputImage = adjusted
                controls.saturation = Float(max(0.0, 1.0 + local.skySaturation))
                controls.contrast = 1.0
                controls.brightness = 0.0
                adjusted = (controls.outputImage ?? adjusted).cropped(to: extent)
            }
            let blend = CIFilter.blendWithMask()
            blend.inputImage = adjusted.cropped(to: extent)
            blend.backgroundImage = current
            blend.maskImage = sky.cropped(to: extent)
            if let out = blend.outputImage {
                current = out.cropped(to: extent)
            }
        }

        return current.cropped(to: extent)
    }

    private func applyTemperatureAndTint(
        to image: CIImage,
        temperatureDelta: Double,
        tintDelta: Double
    ) -> CIImage {
        let baseKelvin = 6500.0
        let sourceKelvin = min(max(baseKelvin + temperatureDelta, 2000.0), 12_000.0)
        let sourceTint = min(max(tintDelta, -150.0), 150.0)

        let filter = CIFilter.temperatureAndTint()
        filter.inputImage = image
        filter.neutral = CIVector(x: CGFloat(sourceKelvin), y: CGFloat(sourceTint))
        filter.targetNeutral = CIVector(x: CGFloat(baseKelvin), y: 0.0)
        return (filter.outputImage ?? image).cropped(to: image.extent)
    }
}
