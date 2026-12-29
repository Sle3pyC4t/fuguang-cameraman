import CoreGraphics
@preconcurrency import CoreImage
import CoreVideo
import Foundation
import ImageIO
import FuguangCore

internal enum GradingTestHelpers {
    // MARK: - Synthetic Fixture Helpers

    internal static func makeSolidCGImage(
        width: Int,
        height: Int,
        r: UInt8,
        g: UInt8,
        b: UInt8,
        a: UInt8 = 255
    ) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            pixels[i] = r
            pixels[i + 1] = g
            pixels[i + 2] = b
            pixels[i + 3] = a
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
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
    }

    internal static func makeHorizontalGradientCGImage(width: Int, height: Int) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let v = UInt8(min(255, max(0, Int((Double(x) / Double(max(1, width - 1)) * 255.0).rounded()))))
                let idx = (y * width + x) * 4
                pixels[idx] = v
                pixels[idx + 1] = v
                pixels[idx + 2] = v
                pixels[idx + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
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
    }

    internal static func makeCheckerboardCGImage(width: Int, height: Int, tileSize: Int = 4) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let isLight = ((x / tileSize) + (y / tileSize)) % 2 == 0
                let v: UInt8 = isLight ? 235 : 20
                let idx = (y * width + x) * 4
                pixels[idx] = v
                pixels[idx + 1] = v
                pixels[idx + 2] = v
                pixels[idx + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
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
    }

    internal static func makeBrightSquareOnDarkCGImage(width: Int, height: Int, squareSize: Int) -> CGImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let minX = (width - squareSize) / 2
        let maxX = minX + squareSize
        let minY = (height - squareSize) / 2
        let maxY = minY + squareSize

        for y in 0..<height {
            for x in 0..<width {
                let inside = x >= minX && x < maxX && y >= minY && y < maxY
                let v: UInt8 = inside ? 255 : 12
                let idx = (y * width + x) * 4
                pixels[idx] = v
                pixels[idx + 1] = v
                pixels[idx + 2] = v
                pixels[idx + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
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
    }

    internal static func makeLeftWhiteRightBlackMask(width: Int, height: Int) -> CIImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let midX = width / 2
        for y in 0..<height {
            for x in 0..<width {
                let v: UInt8 = x < midX ? 255 : 0
                let idx = (y * width + x) * 4
                pixels[idx] = v
                pixels[idx + 1] = v
                pixels[idx + 2] = v
                pixels[idx + 3] = 255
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
        return CIImage(cgImage: cg)
    }

    internal static func makeTopWhiteBottomBlackMask(width: Int, height: Int) -> CIImage {
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let midY = height / 2
        for y in 0..<height {
            for x in 0..<width {
                let v: UInt8 = y < midY ? 255 : 0
                let idx = (y * width + x) * 4
                pixels[idx] = v
                pixels[idx + 1] = v
                pixels[idx + 2] = v
                pixels[idx + 3] = 255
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
        return CIImage(cgImage: cg)
    }

    internal static func makePixelBuffer(width: Int, height: Int, r: UInt8, g: UInt8, b: UInt8) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &buffer
        )
        try assertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try assertNotNil(buffer)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let base = CVPixelBufferGetBaseAddress(pixelBuffer)!.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow)
            for x in 0..<width {
                let p = row.advanced(by: x * 4)
                p[0] = b
                p[1] = g
                p[2] = r
                p[3] = 255
            }
        }
        return pixelBuffer
    }

    internal static func makePortraitScenePixelBuffer(width: Int = 1080, height: Int = 1440) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            width,
            height,
            kCVPixelFormatType_32BGRA,
            nil,
            &buffer
        )
        try assertEqual(status, kCVReturnSuccess)
        let pixelBuffer = try assertNotNil(buffer)
        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }
        let base = CVPixelBufferGetBaseAddress(pixelBuffer)!.assumingMemoryBound(to: UInt8.self)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        for y in 0..<height {
            let row = base.advanced(by: y * bytesPerRow)
            let isBrightBand = y < height / 6
            let isDarkBand = y > (height * 5) / 6
            for x in 0..<width {
                let p = row.advanced(by: x * 4)
                if isBrightBand {
                    p[0] = 248; p[1] = 250; p[2] = 255; p[3] = 255
                } else if isDarkBand {
                    p[0] = 28; p[1] = 24; p[2] = 22; p[3] = 255
                } else {
                    p[0] = 95; p[1] = 140; p[2] = 210; p[3] = 255
                }
            }
        }
        return pixelBuffer
    }

    internal static func renderFloatBuffer(engine: GradingEngine, of image: CIImage, rect: CGRect) -> [Float] {
        let bounds = rect.integral
        let w = max(1, Int(bounds.width))
        let h = max(1, Int(bounds.height))
        var rgba = [Float](repeating: 0, count: w * h * 4)
        rgba.withUnsafeMutableBytes { raw in
            engine.context.render(
                image,
                toBitmap: raw.baseAddress!,
                rowBytes: w * 4 * MemoryLayout<Float>.stride,
                bounds: bounds,
                format: .RGBAf,
                colorSpace: engine.outputColorSpace
            )
        }
        return rgba
    }

    internal static func makeMacbethChartCGImage() -> CGImage {
        let patchW = 80
        let patchH = 80
        let width = patchW * 4
        let height = patchH * 2
        let colorSpace = CGColorSpace(name: CGColorSpace.displayP3) ?? CGColorSpaceCreateDeviceRGB()

        let topRowPatches: [(UInt8, UInt8, UInt8)] = [
            (0, 0, 0),
            (46, 46, 46),
            (218, 218, 218),
            (38, 216, 52),
        ]
        let bottomRowPatches: [(UInt8, UInt8, UInt8)] = [
            (224, 38, 38),
            (38, 92, 228),
            (210, 158, 128),
            (230, 198, 52),
        ]

        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        for y in 0..<height {
            let rowPatches = (y < patchH) ? topRowPatches : bottomRowPatches
            for x in 0..<width {
                let col = min(3, x / patchW)
                let (r, g, b) = rowPatches[col]
                let idx = (y * width + x) * 4
                pixels[idx] = r
                pixels[idx + 1] = g
                pixels[idx + 2] = b
                pixels[idx + 3] = 255
            }
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(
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
    }

    internal static func macbethPatchRect(index: Int) -> CGRect {
        let col = index % 4
        let ciRowY = index < 4 ? 80 : 0
        return CGRect(x: col * 80 + 16, y: ciRowY + 16, width: 48, height: 48)
    }

    internal static func sampleRegionStats(
        engine: GradingEngine,
        of image: CIImage,
        rect: CGRect? = nil
    ) -> (meanR: Float, meanG: Float, meanB: Float, meanLuma: Float, lumaStdDev: Float, minAlpha: Float) {
        let bounds = (rect ?? image.extent).integral
        let w = max(1, Int(bounds.width))
        let h = max(1, Int(bounds.height))
        var rgba = [Float](repeating: 0, count: w * h * 4)
        rgba.withUnsafeMutableBytes { raw in
            engine.context.render(
                image,
                toBitmap: raw.baseAddress!,
                rowBytes: w * 4 * MemoryLayout<Float>.stride,
                bounds: bounds,
                format: .RGBAf,
                colorSpace: engine.outputColorSpace
            )
        }

        let count = w * h
        var sumR: Double = 0
        var sumG: Double = 0
        var sumB: Double = 0
        var sumL: Double = 0
        var lumas = [Double](repeating: 0, count: count)
        var minA: Float = 1.0

        for i in 0..<count {
            let r = Double(rgba[i * 4])
            let g = Double(rgba[i * 4 + 1])
            let b = Double(rgba[i * 4 + 2])
            let a = rgba[i * 4 + 3]
            let l = 0.22897456 * r + 0.69173852 * g + 0.07928691 * b
            sumR += r
            sumG += g
            sumB += b
            sumL += l
            lumas[i] = l
            if a < minA { minA = a }
        }

        let n = Double(count)
        let meanL = sumL / n
        var sqDiffSum: Double = 0
        for l in lumas {
            let d = l - meanL
            sqDiffSum += d * d
        }
        let stdDev = sqrt(sqDiffSum / n)

        return (
            meanR: Float(sumR / n),
            meanG: Float(sumG / n),
            meanB: Float(sumB / n),
            meanLuma: Float(meanL),
            lumaStdDev: Float(stdDev),
            minAlpha: minA
        )
    }
}
