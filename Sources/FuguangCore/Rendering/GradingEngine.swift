import CoreGraphics
@preconcurrency import CoreImage
import CoreImage.CIFilterBuiltins
import CoreVideo
import Foundation
import ImageIO
import Metal
import UniformTypeIdentifiers

/// Supported still photo export formats carrying Display P3 ICC profile and preserved EXIF metadata.
public enum GradingExportFormat: String, CaseIterable, Sendable {
    case jpeg
    case heic
    case png

    public var utTypeIdentifier: CFString {
        switch self {
        case .jpeg: return UTType.jpeg.identifier as CFString
        case .heic: return UTType.heic.identifier as CFString
        case .png:  return UTType.png.identifier as CFString
        }
    }
}

/// Errors emitted by full-resolution photo decoding and export operations.
public enum GradingError: Error, Equatable, Sendable, LocalizedError {
    case emptyImage
    case failedToDecodeImage
    case failedToCreateCGImage
    case failedToEncodeImage(format: GradingExportFormat)

    public var errorDescription: String? {
        switch self {
        case .emptyImage:
            return "Input image has an empty or infinite extent."
        case .failedToDecodeImage:
            return "Failed to decode source photo data."
        case .failedToCreateCGImage:
            return "Failed to render Core Image graph into a Display P3 CGImage."
        case .failedToEncodeImage(let format):
            return "Failed to encode rendered image as \(format.rawValue.uppercased())."
        }
    }
}

/// Unified GPU Core Image rendering pipeline shared identically between 60fps live viewfinder preview
/// and full-resolution (up to 48MP ProRAW / HEIF) photo export.
///
/// Operates in `extendedLinearDisplayP3` working color space (`RGBAh`) on a shared Metal-backed
/// `CIContext`, exporting cleanly into `displayP3` with zero preview-to-export color drift.
public final class GradingEngine: @unchecked Sendable {
    public static let shared = GradingEngine()

    public let context: CIContext
    public let workingColorSpace: CGColorSpace
    public let outputColorSpace: CGColorSpace
    public let mtlDevice: MTLDevice?

    public init(mtlDevice: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        let working = CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3) ?? CGColorSpaceCreateDeviceRGB()
        let output = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        self.workingColorSpace = working
        self.outputColorSpace = output
        self.mtlDevice = mtlDevice

        let options: [CIContextOption: Any] = [
            .workingColorSpace: working,
            .outputColorSpace: output,
            .cacheIntermediates: false,
            .highQualityDownsample: true,
        ]
        if let device = mtlDevice {
            self.context = CIContext(mtlDevice: device, options: options)
        } else {
            self.context = CIContext(options: options)
        }
    }

    public init(
        context: CIContext,
        workingColorSpace: CGColorSpace? = nil,
        outputColorSpace: CGColorSpace? = nil,
        mtlDevice: MTLDevice? = nil
    ) {
        self.context = context
        self.workingColorSpace = workingColorSpace
            ?? CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)
            ?? CGColorSpaceCreateDeviceRGB()
        self.outputColorSpace = outputColorSpace
            ?? CGColorSpace(name: CGColorSpace.displayP3)
            ?? CGColorSpaceCreateDeviceRGB()
        self.mtlDevice = mtlDevice
    }

    // MARK: - Live Preview Entry Points (60fps Zero-Copy)

    /// Renders a live viewfinder frame through the unified non-destructive grading DAG.
    ///
    /// - Parameters:
    ///   - ciImage: Input camera or working preview image.
    ///   - recipe: Parametric grading recipe.
    ///   - masks: Optional aligned semantic matte masks.
    ///   - depthMap: Optional depth blur matte.
    ///   - virtualApertureBlurRadius: Extra virtual bokeh blur radius for fixed-aperture lenses.
    ///   - applyGeometry: Pass `false` in live portrait viewfinder so `16:9`/cropped presets never distort preview framing.
    ///   - frameSeed: Per-frame seed forwarded to `FilmEffects.applyFilmGrain` so live film grain animates organically.
    public func renderPreview(
        ciImage: CIImage,
        recipe: ColorRecipe,
        masks: SemanticMasks? = nil,
        depthMap: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0,
        applyGeometry: Bool = true,
        frameSeed: Int = 0
    ) -> CIImage {
        guard Self.isValidFiniteExtent(ciImage.extent) else {
            return ciImage
        }
        let clamped = recipe.clamped()
        let effectiveRecipe = applyGeometry ? clamped : clamped.ignoringGeometry()
        let safeBlurRadius = virtualApertureBlurRadius.isFinite ? max(0.0, virtualApertureBlurRadius) : 0.0
        return applyUnifiedDAG(
            sourceImage: ciImage,
            recipe: effectiveRecipe,
            masks: masks,
            depthMap: depthMap,
            virtualApertureBlurRadius: safeBlurRadius,
            frameSeed: frameSeed,
            rawHandledExposure: false,
            rawHandledWhiteBalance: false
        )
    }

    /// Convenience zero-copy overload accepting a live `CVPixelBuffer` directly from `AVCaptureVideoDataOutput`.
    public func renderPreview(
        pixelBuffer: CVPixelBuffer,
        recipe: ColorRecipe,
        masks: SemanticMasks? = nil,
        depthMap: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0,
        applyGeometry: Bool = true,
        frameSeed: Int = 0
    ) -> CIImage {
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        return renderPreview(
            ciImage: ciImage,
            recipe: recipe,
            masks: masks,
            depthMap: depthMap,
            virtualApertureBlurRadius: virtualApertureBlurRadius,
            applyGeometry: applyGeometry,
            frameSeed: frameSeed
        )
    }

    // MARK: - Full-Resolution Photo Export Entry Points

    /// Decodes HEIF/JPEG or 12-bit ProRAW/DNG (`CIRAWFilter`) and applies the exact same grading DAG.
    public func renderPhoto(
        imageData: Data,
        isRAW: Bool,
        recipe: ColorRecipe,
        masks: SemanticMasks? = nil,
        depthData: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0
    ) throws -> CIImage {
        let sanitized = recipe.clamped()
        var rawHandledExposure = false
        var rawHandledWhiteBalance = false
        var decodedImage: CIImage?

        if isRAW,
           let rawFilter = CIRAWFilter(imageData: imageData),
           rawFilter.nativeSize.width > 0,
           rawFilter.nativeSize.height > 0 {
            // Apply exposure and white-balance delta directly inside 12-bit linear RAW demosaic
            // to maximize highlight recovery and shadow latitude before downstream grading.
            var appliedExposure = false
            var appliedWhiteBalance = false
            if abs(sanitized.global.exposure) > 1e-4 {
                rawFilter.exposure = Float(sanitized.global.exposure)
                appliedExposure = true
            }
            if abs(sanitized.global.temperatureDelta) > 0.5 || abs(sanitized.global.tintDelta) > 0.05 {
                let baseTemp = rawFilter.neutralTemperature
                let validBaseTemp: Float = (baseTemp.isFinite && baseTemp >= 1500 && baseTemp <= 15_000) ? baseTemp : 6500
                let baseTint = rawFilter.neutralTint.isFinite ? rawFilter.neutralTint : 0
                rawFilter.neutralTemperature = min(max(validBaseTemp + Float(sanitized.global.temperatureDelta), 2000), 12_000)
                rawFilter.neutralTint = min(max(baseTint + Float(sanitized.global.tintDelta), -150), 150)
                appliedWhiteBalance = true
            }
            if let rawOutput = rawFilter.outputImage, !rawOutput.extent.isEmpty, !rawOutput.extent.isInfinite {
                decodedImage = rawOutput
                rawHandledExposure = appliedExposure
                rawHandledWhiteBalance = appliedWhiteBalance
            }
        }

        if decodedImage == nil {
            decodedImage = CIImage(data: imageData, options: [.applyOrientationProperty: true])
        }

        guard let sourceImage = decodedImage, Self.isValidFiniteExtent(sourceImage.extent) else {
            throw GradingError.failedToDecodeImage
        }

        let safeBlurRadius = virtualApertureBlurRadius.isFinite ? max(0.0, virtualApertureBlurRadius) : 0.0
        return applyUnifiedDAG(
            sourceImage: sourceImage,
            recipe: sanitized,
            masks: masks,
            depthMap: depthData,
            virtualApertureBlurRadius: safeBlurRadius,
            frameSeed: 0,
            rawHandledExposure: rawHandledExposure,
            rawHandledWhiteBalance: rawHandledWhiteBalance
        )
    }

    /// Renders full-resolution photo data and encodes to JPEG, HEIC, or PNG with Display P3 ICC profile
    /// and preserved EXIF/TIFF/GPS metadata inside an `autoreleasepool` to cap peak memory usage.
    public func renderAndExport(
        imageData: Data,
        isRAW: Bool,
        recipe: ColorRecipe,
        masks: SemanticMasks? = nil,
        depthData: CIImage? = nil,
        virtualApertureBlurRadius: Double = 0.0,
        format: GradingExportFormat = .jpeg,
        compressionQuality: Double = 0.92,
        preserveMetadata: Bool = true
    ) throws -> Data {
        try autoreleasepool {
            let rendered = try renderPhoto(
                imageData: imageData,
                isRAW: isRAW,
                recipe: recipe,
                masks: masks,
                depthData: depthData,
                virtualApertureBlurRadius: virtualApertureBlurRadius
            )
            let metadata = preserveMetadata ? extractMetadata(from: imageData) : nil
            return try exportData(
                from: rendered,
                format: format,
                compressionQuality: compressionQuality,
                metadata: metadata
            )
        }
    }

    // MARK: - Export & Metadata Utilities

    /// Materializes a `CIImage` into a `CGImage` tagged with `outputColorSpace` (`Display P3`).
    public func createCGImage(from ciImage: CIImage) throws -> CGImage {
        let extent = ciImage.extent
        guard Self.isValidFiniteExtent(extent) else {
            throw GradingError.emptyImage
        }
        guard let cgImage = context.createCGImage(
            ciImage,
            from: extent,
            format: .RGBA8,
            colorSpace: outputColorSpace
        ) else {
            throw GradingError.failedToCreateCGImage
        }
        return cgImage
    }

    /// Encodes a graded `CIImage` into JPEG, HEIC, or PNG `Data` with embedded Display P3 ICC profile
    /// and optional preserved image metadata.
    public func exportData(
        from ciImage: CIImage,
        format: GradingExportFormat = .jpeg,
        compressionQuality: Double = 0.92,
        metadata: [String: Any]? = nil
    ) throws -> Data {
        let cgImage = try createCGImage(from: ciImage)
        let mutableData = NSMutableData()

        guard let destination = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            format.utTypeIdentifier,
            1,
            nil
        ) else {
            throw GradingError.failedToEncodeImage(format: format)
        }

        var properties: [CFString: Any] = [:]
        if let metadata = metadata {
            for (key, value) in metadata {
                properties[key as CFString] = value
            }
        }
        // Rendered pixels are already oriented upright and cropped.
        properties[kCGImagePropertyOrientation] = 1
        properties[kCGImagePropertyPixelWidth] = cgImage.width
        properties[kCGImagePropertyPixelHeight] = cgImage.height

        if format != .png {
            let quality = min(max(compressionQuality, 0.1), 1.0)
            properties[kCGImageDestinationLossyCompressionQuality] = quality
        }

        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw GradingError.failedToEncodeImage(format: format)
        }

        return mutableData as Data
    }

    /// Extracts source EXIF/TIFF/GPS/IPTC metadata while stripping stale orientation/dimension properties.
    public func extractMetadata(from imageData: Data) -> [String: Any]? {
        guard let source = CGImageSourceCreateWithData(imageData as CFData, nil),
              let raw = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else {
            return nil
        }
        var sanitized = raw
        sanitized.removeValue(forKey: kCGImagePropertyOrientation as String)
        sanitized.removeValue(forKey: kCGImagePropertyPixelWidth as String)
        sanitized.removeValue(forKey: kCGImagePropertyPixelHeight as String)
        if var tiff = sanitized[kCGImagePropertyTIFFDictionary as String] as? [String: Any] {
            tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation as String)
            sanitized[kCGImagePropertyTIFFDictionary as String] = tiff
        }
        return sanitized
    }

    /// Maps a virtual aperture request (when driving fixed-aperture lenses) into a sensible blur radius.
    public static func virtualBlurRadius(
        forTargetAperture targetAperture: Float,
        physicalAperture: Float = 1.6
    ) -> Double {
        guard targetAperture.isFinite, physicalAperture.isFinite, targetAperture > 0 else {
            return 0.0
        }
        guard targetAperture < physicalAperture else {
            return 0.0
        }
        let stopsDelta = log2(Double(physicalAperture / targetAperture))
        return min(max(stopsDelta * 8.0, 0.0), 30.0)
    }

    /// Pre-warms all 5 built-in 33×33×33 3D film LUTs and the seamless `256×256` soft grain tile
    /// asynchronously off the UI thread so the first filter tap has zero CPU hitch.
    public func prewarmBuiltInLUTs() {
        for lut in BuiltInFilmLUT.allCases {
            _ = FilmLUTEngine.cubeData(for: lut.rawValue)
        }
        FilmEffects.prewarmGrainTile()
    }

    /// Rotates a Portrait (`90°`-locked) camera frame upright according to the physical gravity
    /// orientation so DeepSeek Vision always inspects a true upright landscape/portrait image
    /// even when iOS Portrait Orientation Lock is enabled.
    ///
    /// - `.portrait`: unchanged (origin normalized if needed).
    /// - `.landscapeRight` (Dynamic Island on left, right edge pointing up): rotates 90° CCW (`oriented(.left)`),
    ///   moving the portrait right edge to visual top and portrait top edge to visual left.
    /// - `.landscapeLeft` (Dynamic Island on right, left edge pointing up): rotates 90° CW (`oriented(.right)`),
    ///   moving the portrait left edge to visual top and portrait top edge to visual right.
    public static func orientPortraitFrameForAI(
        _ image: CIImage,
        physicalOrientation: CameraInterfaceOrientation
    ) -> CIImage {
        guard isValidFiniteExtent(image.extent) else {
            return image
        }
        let rotated: CIImage
        switch physicalOrientation {
        case .portrait:
            rotated = image
        case .landscapeRight:
            rotated = image.oriented(.left)
        case .landscapeLeft:
            rotated = image.oriented(.right)
        }
        let ext = rotated.extent
        if abs(ext.origin.x) > 1e-4 || abs(ext.origin.y) > 1e-4 {
            return rotated.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
        }
        return rotated
    }
}
