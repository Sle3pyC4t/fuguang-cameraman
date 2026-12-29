import CoreGraphics
import CoreImage
import Foundation

extension GradingEngine {

    // MARK: - AI Vision Subject Selection Annotation

    /// Renders a crisp high-contrast amber-gold target box (`~3px` stroke + `1px` dark outer contrast
    /// outline + corner bracket ticks + small center crosshair dot) directly onto an upright `<=512px`
    /// AI upload copy so DeepSeek Vision sees the exact user-selected subject unambiguously.
    ///
    /// - Parameters:
    ///   - uprightImage: Upright `CIImage` (after `orientPortraitFrameForAI`) to annotate.
    ///   - selection: User subject selection in upright top-left `[0..1]` normalized coordinates.
    /// - Returns: Composite `CIImage` with the golden target overlay (never mutates live preview or saved photos).
    public static func annotateSubjectSelection(
        on uprightImage: CIImage,
        selection: UserSubjectSelection
    ) -> CIImage {
        let extent = uprightImage.extent
        guard isValidFiniteExtent(extent) else {
            return uprightImage
        }

        let width = max(1, Int(extent.width.rounded()))
        let height = max(1, Int(extent.height.rounded()))
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        guard let cgContext = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return uprightImage
        }

        cgContext.setAllowsAntialiasing(true)
        cgContext.setShouldAntialias(true)
        cgContext.clear(CGRect(x: 0, y: 0, width: width, height: height))

        let clamped = selection.clamped()
        let imgW = CGFloat(width)
        let imgH = CGFloat(height)

        // Convert top-left [0..1] normalized coordinates into CGContext bottom-left pixel coordinates.
        let centerX = min(max(CGFloat(clamped.normalizedPoint.x) * imgW, 4.0), max(4.0, imgW - 4.0))
        let centerY = min(max((1.0 - CGFloat(clamped.normalizedPoint.y)) * imgH, 4.0), max(4.0, imgH - 4.0))

        let boxRect: CGRect
        if clamped.normalizedBox.w < 0.01 || clamped.normalizedBox.h < 0.01 {
            let side = max(18.0, min(imgW, imgH) * 0.16)
            let x = min(max(centerX - side * 0.5, 3.0), max(3.0, imgW - side - 3.0))
            let y = min(max(centerY - side * 0.5, 3.0), max(3.0, imgH - side - 3.0))
            boxRect = CGRect(x: x, y: y, width: min(side, max(4.0, imgW - 6.0)), height: min(side, max(4.0, imgH - 6.0)))
        } else {
            let rawX = CGFloat(clamped.normalizedBox.x) * imgW
            let rawW = max(12.0, CGFloat(clamped.normalizedBox.w) * imgW)
            let rawH = max(12.0, CGFloat(clamped.normalizedBox.h) * imgH)
            let rawY = (1.0 - CGFloat(clamped.normalizedBox.y) - CGFloat(clamped.normalizedBox.h)) * imgH

            let insetMargin: CGFloat = 2.5
            let safeMinX = min(max(rawX, insetMargin), max(insetMargin, imgW - insetMargin - 4.0))
            let safeMinY = min(max(rawY, insetMargin), max(insetMargin, imgH - insetMargin - 4.0))
            let safeMaxX = min(max(rawX + rawW, safeMinX + 4.0), max(safeMinX + 4.0, imgW - insetMargin))
            let safeMaxY = min(max(rawY + rawH, safeMinY + 4.0), max(safeMinY + 4.0, imgH - insetMargin))
            boxRect = CGRect(x: safeMinX, y: safeMinY, width: safeMaxX - safeMinX, height: safeMaxY - safeMinY)
        }

        let minDim = min(imgW, imgH)
        let strokeWidth = min(max(minDim * 0.008, 2.5), 4.0) // ~3px on 384–512px upload frame
        let outlineWidth = strokeWidth + 2.0                 // ~1px dark halo on each side
        let darkOutlineColor = CGColor(colorSpace: colorSpace, components: [0.0, 0.0, 0.0, 0.82])!
        let amberGoldColor = CGColor(colorSpace: colorSpace, components: [1.0, 0.78, 0.12, 1.0])!

        // 1. Dark outer contrast border so amber-gold stands out sharply on bright skies.
        cgContext.setStrokeColor(darkOutlineColor)
        cgContext.setLineWidth(outlineWidth)
        cgContext.setLineJoin(.round)
        cgContext.stroke(boxRect)

        // 2. Primary bright amber-gold target rectangle.
        cgContext.setStrokeColor(amberGoldColor)
        cgContext.setLineWidth(strokeWidth)
        cgContext.stroke(boxRect)

        // 3. Subtle reinforced corner bracket ticks for unmistakable visual lock-on.
        let tickLen = min(max(min(boxRect.width, boxRect.height) * 0.22, 6.0), 16.0)
        let bracketPath = CGMutablePath()
        // Bottom-left
        bracketPath.move(to: CGPoint(x: boxRect.minX, y: boxRect.minY + tickLen))
        bracketPath.addLine(to: CGPoint(x: boxRect.minX, y: boxRect.minY))
        bracketPath.addLine(to: CGPoint(x: boxRect.minX + tickLen, y: boxRect.minY))
        // Bottom-right
        bracketPath.move(to: CGPoint(x: boxRect.maxX - tickLen, y: boxRect.minY))
        bracketPath.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.minY))
        bracketPath.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.minY + tickLen))
        // Top-left
        bracketPath.move(to: CGPoint(x: boxRect.minX, y: boxRect.maxY - tickLen))
        bracketPath.addLine(to: CGPoint(x: boxRect.minX, y: boxRect.maxY))
        bracketPath.addLine(to: CGPoint(x: boxRect.minX + tickLen, y: boxRect.maxY))
        // Top-right
        bracketPath.move(to: CGPoint(x: boxRect.maxX - tickLen, y: boxRect.maxY))
        bracketPath.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.maxY))
        bracketPath.addLine(to: CGPoint(x: boxRect.maxX, y: boxRect.maxY - tickLen))

        cgContext.setLineCap(.round)
        cgContext.setStrokeColor(amberGoldColor)
        cgContext.setLineWidth(strokeWidth + 1.0)
        cgContext.addPath(bracketPath)
        cgContext.strokePath()

        // 4. Small center crosshair dot inside the selected region.
        let dotCenter = CGPoint(x: centerX, y: centerY)
        let crossArm: CGFloat = 5.0
        cgContext.setStrokeColor(darkOutlineColor)
        cgContext.setLineWidth(3.0)
        cgContext.move(to: CGPoint(x: dotCenter.x - crossArm, y: dotCenter.y))
        cgContext.addLine(to: CGPoint(x: dotCenter.x + crossArm, y: dotCenter.y))
        cgContext.move(to: CGPoint(x: dotCenter.x, y: dotCenter.y - crossArm))
        cgContext.addLine(to: CGPoint(x: dotCenter.x, y: dotCenter.y + crossArm))
        cgContext.strokePath()

        cgContext.setStrokeColor(amberGoldColor)
        cgContext.setLineWidth(1.5)
        cgContext.move(to: CGPoint(x: dotCenter.x - crossArm, y: dotCenter.y))
        cgContext.addLine(to: CGPoint(x: dotCenter.x + crossArm, y: dotCenter.y))
        cgContext.move(to: CGPoint(x: dotCenter.x, y: dotCenter.y - crossArm))
        cgContext.addLine(to: CGPoint(x: dotCenter.x, y: dotCenter.y + crossArm))
        cgContext.strokePath()

        let outerDotRect = CGRect(x: dotCenter.x - 3.5, y: dotCenter.y - 3.5, width: 7.0, height: 7.0)
        cgContext.setFillColor(darkOutlineColor)
        cgContext.fillEllipse(in: outerDotRect)
        let innerDotRect = CGRect(x: dotCenter.x - 2.2, y: dotCenter.y - 2.2, width: 4.4, height: 4.4)
        cgContext.setFillColor(amberGoldColor)
        cgContext.fillEllipse(in: innerDotRect)

        guard let overlayCG = cgContext.makeImage() else {
            return uprightImage
        }

        var overlayCI = CIImage(cgImage: overlayCG)
        if abs(extent.origin.x) > 1e-4 || abs(extent.origin.y) > 1e-4 {
            overlayCI = overlayCI.transformed(by: CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y))
        }
        return overlayCI.composited(over: uprightImage).cropped(to: extent)
    }

    // MARK: - Pixel Extent & Auxiliary Layer Alignment Helpers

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

    internal func alignMasks(_ masks: SemanticMasks?, toExtent extent: CGRect) -> SemanticMasks? {
        guard let masks = masks else { return nil }
        return SemanticMasks(
            subjectMask: masks.subjectMask.map { alignAuxiliaryImage($0, toExtent: extent) },
            backgroundMask: masks.backgroundMask.map { alignAuxiliaryImage($0, toExtent: extent) },
            skyMask: masks.skyMask.map { alignAuxiliaryImage($0, toExtent: extent) },
            skinMask: masks.skinMask.map { alignAuxiliaryImage($0, toExtent: extent) },
            hairMask: masks.hairMask.map { alignAuxiliaryImage($0, toExtent: extent) }
        )
    }

    internal func alignAuxiliaryImage(_ aux: CIImage, toExtent targetExtent: CGRect) -> CIImage {
        guard !aux.extent.isEmpty, !aux.extent.isInfinite else {
            return aux.cropped(to: targetExtent)
        }
        if aux.extent.equalTo(targetExtent) {
            return aux
        }
        let scaleX = targetExtent.width / max(aux.extent.width, 1e-6)
        let scaleY = targetExtent.height / max(aux.extent.height, 1e-6)
        return aux
            .transformed(by: CGAffineTransform(translationX: -aux.extent.origin.x, y: -aux.extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
            .transformed(by: CGAffineTransform(translationX: targetExtent.origin.x, y: targetExtent.origin.y))
            .cropped(to: targetExtent)
    }
}
